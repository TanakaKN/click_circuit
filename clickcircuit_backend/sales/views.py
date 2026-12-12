from decimal import Decimal, ROUND_HALF_UP
from uuid import UUID

from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from creditors.models import Creditor, CreditTransaction
from inventory.models import BranchStock, Product, StockMovement
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import (
    transaction_timestamps,
    with_trusted_transaction_time,
)

from .serializers import CheckoutInputSerializer, SaleOutputSerializer
from .models import Sale, SaleItem

CENT = Decimal("0.01")


def _shop_context(user):
    if user.role == "shopowner":
        shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
        if shops.count() != 1:
            raise PermissionDenied(
                "Your account must have exactly one active shop for checkout."
            )
        return shops.first(), None

    if user.role in ("branchmanager", "teller"):
        assignment = (
            BranchStaffAssignment.objects.filter(
                user=user,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
            )
            .select_related("branch", "branch__shop")
            .first()
        )
        if assignment is None:
            raise PermissionDenied("You do not have an active branch assignment.")
        return assignment.branch.shop, assignment.branch

    raise PermissionDenied("Your role is not permitted to make sales.")


def _money(value):
    return value.quantize(CENT, rounding=ROUND_HALF_UP)


def _checkout_matches_sale(sale, data, branch):
    existing_items = {
        str(item.product_id): item.quantity
        for item in sale.items.all()
    }
    requested_items = {
        str(item["product_id"]): item["quantity"]
        for item in data["items"]
    }
    return (
        sale.branch_id == branch.id
        and sale.payment_method == data["payment_method"]
        and sale.amount_paid == data["amount_paid"]
        and sale.creditor_id == data.get("creditor_id")
        and existing_items == requested_items
    )


class CheckoutView(APIView):
    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request):
        serializer = CheckoutInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data
        shop, assigned_branch = _shop_context(request.user)

        branch = get_object_or_404(
            Branch.objects.select_related("shop"),
            id=data["branch_id"],
            shop=shop,
            status=Branch.Status.ACTIVE,
            shop__status=Shop.Status.ACTIVE,
        )
        if assigned_branch is not None and branch.id != assigned_branch.id:
            raise PermissionDenied("You can make sales only at your assigned branch.")

        client_event_id = data.get("client_event_id")
        if client_event_id is not None:
            existing_sale = (
                Sale.objects.filter(
                    client_event_id=client_event_id,
                )
                .select_related("shop", "branch", "cashier", "creditor")
                .prefetch_related("items")
                .first()
            )
            if existing_sale is not None:
                if (
                    existing_sale.shop_id != shop.id
                    or not _checkout_matches_sale(existing_sale, data, branch)
                ):
                    return Response(
                        {
                            "detail": (
                                "This request identifier was already used "
                                "with different transaction details."
                            )
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                return Response(
                    {
                        "message": "Sale was already synchronized.",
                        "sale": SaleOutputSerializer(existing_sale).data,
                    },
                    status=status.HTTP_200_OK,
                )

        product_ids = [row["product_id"] for row in data["items"]]
        products = {
            product.id: product
            for product in Product.objects.filter(
                id__in=product_ids, shop=shop, active=True
            )
        }
        missing = [str(pid) for pid in product_ids if pid not in products]
        if missing:
            return Response(
                {
                    "error": "One or more products are inactive or outside your shop.",
                    "product_ids": missing,
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            creditor = None
            outstanding_before = Decimal("0.00")
            if data["payment_method"] == Sale.PaymentMethod.CREDIT:
                creditor = get_object_or_404(
                    Creditor.objects.select_for_update(),
                    id=data["creditor_id"],
                    shop=shop,
                    active=True,
                )
                outstanding_before = creditor.outstanding_balance

            stock_rows = {}
            for product_id in sorted(product_ids, key=str):
                stock = (
                    BranchStock.objects.select_for_update()
                    .filter(branch=branch, product_id=product_id)
                    .first()
                )
                if stock is None:
                    return Response(
                        {
                            "error": "A product has no stock record at this branch.",
                            "product_id": str(product_id),
                        },
                        status=status.HTTP_400_BAD_REQUEST,
                    )
                stock_rows[product_id] = stock

            line_data = []
            subtotal = Decimal("0.00")
            for row in data["items"]:
                product = products[row["product_id"]]
                quantity = row["quantity"]
                stock = stock_rows[row["product_id"]]
                if stock.quantity - quantity < Decimal("-2"):
                    return Response(
                        {
                            "error": f"Insufficient stock for {product.name}.",
                            "product_id": str(product.id),
                            "available_quantity": str(stock.quantity),
                            "requested_quantity": str(quantity),
                        },
                        status=status.HTTP_400_BAD_REQUEST,
                    )
                unit_price = product.standard_price
                line_total = _money(unit_price * quantity)
                subtotal += line_total
                line_data.append({
                    "product": product,
                    "stock": stock,
                    "quantity": quantity,
                    "cost_price": product.cost_price,
                    "unit_price": unit_price,
                    "line_total": line_total,
                })

            total = _money(subtotal)
            amount_paid = data.get("amount_paid", Decimal("0.00"))
            if data["payment_method"] == Sale.PaymentMethod.CASH:
                if amount_paid < total:
                    return Response(
                        {
                            "error": "The amount paid is less than the sale total.",
                            "total": str(total),
                            "amount_paid": str(amount_paid),
                            "amount_short": str(_money(total - amount_paid)),
                        },
                        status=status.HTTP_400_BAD_REQUEST,
                    )
                change_given = _money(amount_paid - total)
            else:
                change_given = Decimal("0.00")
                if outstanding_before + total > creditor.credit_limit:
                    available = creditor.credit_limit - outstanding_before
                    return Response(
                        {
                            "error": "This credit sale exceeds the creditor's available credit.",
                            "credit_limit": str(creditor.credit_limit),
                            "outstanding_balance": str(outstanding_before),
                            "available_credit": str(available),
                            "sale_total": str(total),
                        },
                        status=status.HTTP_400_BAD_REQUEST,
                    )
                amount_paid = Decimal("0.00")

            timestamps = transaction_timestamps(
                request.user,
                data.get("client_created_at"),
                branch=branch,
            )
            sale = Sale.objects.create(
                shop=shop,
                branch=branch,
                cashier=request.user,
                client_event_id=client_event_id,
                **timestamps,
                payment_method=data["payment_method"],
                creditor=creditor,
                subtotal=total,
                total=total,
                amount_paid=amount_paid,
                change_given=change_given,
            )

            for line in line_data:
                SaleItem.objects.create(
                    sale=sale,
                    product=line["product"],
                    product_name=line["product"].name,
                    sku=line["product"].sku,
                    quantity=line["quantity"],
                    cost_price=line["cost_price"],
                    unit_price=line["unit_price"],
                    line_total=line["line_total"],
                )
                stock = line["stock"]
                before = stock.quantity
                after = before - line["quantity"]
                stock.quantity = after
                stock.save(update_fields=["quantity", "updated_at"])
                StockMovement.objects.create(
                    branch_stock=stock,
                    movement_type=StockMovement.MovementType.SOLD,
                    quantity_change=line["quantity"],
                    quantity_before=before,
                    quantity_after=after,
                    reference=sale.receipt_number,
                    notes=f"Sale {sale.receipt_number}",
                    performed_by=request.user,
                    client_created_at=sale.client_created_at,
                    server_accepted_at=sale.server_accepted_at,
                )

            credit_transaction = None
            if creditor is not None:
                credit_transaction = CreditTransaction.objects.create(
                    creditor=creditor,
                    branch=branch,
                    occurred_at=sale.occurred_at,
                    client_created_at=sale.client_created_at,
                    server_accepted_at=sale.server_accepted_at,
                    transaction_type=CreditTransaction.TransactionType.CREDIT_SALE,
                    amount=total,
                    reference=sale.receipt_number,
                    description=f"POS sale {sale.receipt_number}",
                    recorded_by=request.user,
                )

            AuditLog.objects.create(
                actor=request.user,
                action="sale.completed",
                target_type="Sale",
                target_id=str(sale.id),
                details={
                    "shop_id": str(shop.id),
                    "branch_id": str(branch.id),
                    "receipt_number": sale.receipt_number,
                    "payment_method": sale.payment_method,
                    "total": str(total),
                    "amount_paid": str(amount_paid),
                    "change_given": str(change_given),
                    "creditor_id": str(creditor.id) if creditor else None,
                    "credit_transaction_id": (
                        str(credit_transaction.id) if credit_transaction else None
                    ),
                    "items": [
                        {
                            "product_id": str(line["product"].id),
                            "product_name": line["product"].name,
                            "quantity": str(line["quantity"]),
                            "unit_price": str(line["unit_price"]),
                            "line_total": str(line["line_total"]),
                        }
                        for line in line_data
                    ],
                },
            )

        sale = (
            Sale.objects.select_related("shop", "branch", "cashier", "creditor")
            .prefetch_related("items")
            .get(pk=sale.pk)
        )
        return Response(
            {
                "message": "Sale completed successfully.",
                "sale": SaleOutputSerializer(sale).data,
                "creditor_outstanding_balance": (
                    str(creditor.outstanding_balance) if creditor else None
                ),
            },
            status=status.HTTP_201_CREATED,
        )



from django.db.models import Sum
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from .models import Sale
from .serializers import SaleOutputSerializer


class SalesHistoryView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user

        role = str(getattr(user, "role", "")).lower()

        if role not in (
            "shopowner",
            "branchmanager",
            "teller",
        ):
            return Response(
                {"detail": "You cannot view sales records."},
                status=403,
            )

        requested_branch = request.query_params.get("branch_id")
        if role == "shopowner":
            shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
            if shops.count() != 1:
                return Response(
                    {"detail": "Your account must have exactly one active shop."},
                    status=403,
                )
            shop = shops.first()
            queryset = Sale.objects.filter(shop=shop)
            if requested_branch:
                if not Branch.objects.filter(shop=shop, id=requested_branch).exists():
                    return Response({"detail": "The selected branch does not belong to your shop."}, status=400)
                queryset = queryset.filter(branch_id=requested_branch)
        else:
            assignment = (
                BranchStaffAssignment.objects
                .select_related("branch", "branch__shop")
                .filter(
                    user=user,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__status=Branch.Status.ACTIVE,
                    branch__shop__status=Shop.Status.ACTIVE,
                )
                .first()
            )
            if assignment is None:
                return Response({"detail": "No active branch is assigned to this account."}, status=403)
            branch = assignment.branch
            if requested_branch and str(branch.pk) != str(requested_branch):
                return Response({"detail": "You cannot view another branch's sales."}, status=403)
            queryset = Sale.objects.filter(branch=branch)

        queryset = with_trusted_transaction_time(queryset).filter(
            status="completed",
        ).order_by("-_trusted_transaction_at")

        today = timezone.localdate()

        today_sales = queryset.filter(_trusted_transaction_at__date=today)

        today_total = today_sales.aggregate(
            total=Sum("total"),
        )["total"] or 0

        serializer = SaleOutputSerializer(
            queryset[:500],
            many=True,
        )

        return Response(
            {
                "sales": serializer.data,
                "today": {
                    "date": today.isoformat(),
                    "total_sales": str(today_total),
                    "transaction_count": today_sales.count(),
                },
            }
        )


class BestSellingProductsView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop, assigned_branch = _shop_context(request.user)
        try:
            branch_id = UUID(request.query_params.get("branch_id", ""))
        except (ValueError, TypeError):
            return Response({"detail": "Select a valid branch."}, status=400)
        branch = get_object_or_404(
            Branch, id=branch_id, shop=shop, status=Branch.Status.ACTIVE
        )
        if assigned_branch is not None and branch.id != assigned_branch.id:
            raise PermissionDenied("You can view only your assigned branch.")
        products = (
            SaleItem.objects.filter(
                sale__branch=branch,
                sale__status=Sale.Status.COMPLETED,
                sale__reversal__isnull=True,
            )
            .values("product_id")
            .annotate(quantity_sold=Sum("quantity"))
            .order_by("-quantity_sold", "product_id")
        )
        return Response({
            "products": [
                {"product_id": str(row["product_id"]), "quantity_sold": str(row["quantity_sold"])}
                for row in products
            ]
        })
