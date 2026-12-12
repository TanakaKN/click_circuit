import hashlib
import json
import uuid
from datetime import date, timedelta
from decimal import Decimal, ROUND_HALF_UP
from uuid import UUID

from django.db import IntegrityError, transaction
from django.db.models import F
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers, status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from creditors.models import Creditor, CreditTransaction
from shops.models import Branch, Shop
from shops.operating_hours import transaction_timestamps

from .models import (
    BranchStock,
    Product,
    StockMovement,
    StockTransfer,
    StockTransferItem,
)


CENT = Decimal("0.01")
ZERO = Decimal("0.00")
MAX_TRANSFER_VALUE = Decimal("999999999999.99")
MAX_CREDITOR_ENTRY = Decimal("9999999999.99")
MAX_STOCK_QUANTITY = Decimal("999999999.999")


class TransferItemInputSerializer(serializers.Serializer):
    product_id = serializers.UUIDField()
    quantity = serializers.DecimalField(
        max_digits=12,
        decimal_places=3,
        min_value=Decimal("0.001"),
    )


class StockTransferInputSerializer(serializers.Serializer):
    client_event_id = serializers.UUIDField()
    transfer_type = serializers.ChoiceField(choices=StockTransfer.TransferType.choices)
    source_branch_id = serializers.UUIDField()
    destination_branch_id = serializers.UUIDField(
        required=False,
        allow_null=True,
    )
    creditor_id = serializers.UUIDField(required=False, allow_null=True)
    reason = serializers.CharField(required=False, allow_blank=True, max_length=1000)
    items = TransferItemInputSerializer(many=True, allow_empty=False)

    def validate(self, attrs):
        transfer_type = attrs["transfer_type"]
        if transfer_type == StockTransfer.TransferType.BRANCH_TO_BRANCH:
            if not attrs.get("destination_branch_id"):
                raise serializers.ValidationError(
                    {"destination_branch_id": "Choose a destination branch."}
                )
            if attrs.get("creditor_id"):
                raise serializers.ValidationError(
                    {"creditor_id": "A branch transfer cannot specify a creditor."}
                )
        elif transfer_type == StockTransfer.TransferType.BRANCH_TO_CREDITOR:
            if not attrs.get("creditor_id"):
                raise serializers.ValidationError(
                    {"creditor_id": "Choose a registered creditor."}
                )
            if attrs.get("destination_branch_id"):
                raise serializers.ValidationError(
                    {"destination_branch_id": "A creditor transfer cannot specify a branch."}
                )
        ids = [row["product_id"] for row in attrs["items"]]
        if len(set(ids)) != len(ids):
            raise serializers.ValidationError(
                {"items": "Each product may appear only once in a transfer."}
            )
        return attrs


def _owner_shop(user):
    if user.role != "shopowner":
        raise PermissionDenied("Only the shop owner can create or view stock transfers.")
    shops = Shop.objects.filter(owner=user, status=Shop.Status.ACTIVE)
    if shops.count() != 1:
        raise PermissionDenied("Your account must have exactly one active shop.")
    return shops.first()


def _money(value):
    return str((value or ZERO).quantize(CENT, rounding=ROUND_HALF_UP))


def _quantity(value):
    return str(value.quantize(Decimal("0.001")))


def serialize_transfer(transfer):
    items = list(transfer.items.all())
    return {
        "id": str(transfer.id),
        "reference": transfer.reference,
        "transfer_type": transfer.transfer_type,
        "transfer_type_display": transfer.get_transfer_type_display(),
        "status": transfer.status,
        "source_branch_id": str(transfer.source_branch_id),
        "source_branch": transfer.source_branch_name,
        "destination_branch_id": (
            str(transfer.destination_branch_id)
            if transfer.destination_branch_id else None
        ),
        "destination_branch": transfer.destination_branch_name or None,
        "creditor_id": str(transfer.creditor_id) if transfer.creditor_id else None,
        "creditor": transfer.creditor_name or None,
        "performed_by": transfer.performed_by_username,
        "occurred_at": transfer.occurred_at.isoformat(),
        "reason": transfer.reason,
        "total_cost": _money(transfer.total_cost),
        "creditor_balance_before": (
            _money(transfer.creditor_balance_before)
            if transfer.creditor_balance_before is not None else None
        ),
        "creditor_balance_after": (
            _money(transfer.creditor_balance_after)
            if transfer.creditor_balance_after is not None else None
        ),
        "product_count": len(items),
        "items": [
            {
                "product_id": str(item.product_id),
                "product_name": item.product_name,
                "product_sku": item.product_sku,
                "quantity": _quantity(item.quantity),
                "unit_cost_price": _money(item.unit_cost_price),
                "total_cost": _money(item.total_cost),
            }
            for item in items
        ],
    }


def _request_fingerprint(data):
    payload = {
        "transfer_type": data["transfer_type"],
        "source_branch_id": str(data["source_branch_id"]),
        "destination_branch_id": (
            str(data["destination_branch_id"])
            if data.get("destination_branch_id") else None
        ),
        "creditor_id": str(data["creditor_id"]) if data.get("creditor_id") else None,
        "reason": data.get("reason", "").strip(),
        "items": sorted(
            (
                str(row["product_id"]),
                _quantity(row["quantity"]),
            )
            for row in data["items"]
        ),
    }
    return hashlib.sha256(
        json.dumps(payload, sort_keys=True).encode("utf-8")
    ).hexdigest()


def _transfer_for_event(shop, event_id, fingerprint):
    existing = (
        StockTransfer.objects.filter(shop=shop, client_event_id=event_id)
        .prefetch_related("items")
        .first()
    )
    if existing is None:
        return None
    if existing.request_hash != fingerprint:
        raise serializers.ValidationError({
            "client_event_id": "This request identifier was already used for a different transfer."
        })
    return existing


class StockTransferListCreateView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop = _owner_shop(request.user)
        today = timezone.localdate()
        try:
            start = date.fromisoformat(request.query_params["start_date"]) \
                if request.query_params.get("start_date") else None
            end = date.fromisoformat(request.query_params["end_date"]) \
                if request.query_params.get("end_date") else None
        except ValueError:
            raise serializers.ValidationError({"date": "Dates must be YYYY-MM-DD."})
        if start and end and (start > end or end - start > timedelta(days=366)):
            raise serializers.ValidationError({"date": "Select a valid date range."})
        if start and start > today:
            raise serializers.ValidationError({"start_date": "Future dates are not allowed."})
        if start and end is None and (today - start).days > 366:
            raise serializers.ValidationError({"date": "Select a valid date range."})
        if end and end > today:
            raise serializers.ValidationError({"end_date": "Future dates are not allowed."})

        transfers = StockTransfer.objects.filter(shop=shop).select_related(
            "source_branch", "destination_branch", "creditor", "performed_by"
        ).prefetch_related("items")
        if start:
            transfers = transfers.filter(occurred_at__date__gte=start)
        if end:
            transfers = transfers.filter(occurred_at__date__lte=end)
        filters = (
            ("source_branch_id", "source_branch_id"),
            ("destination_branch_id", "destination_branch_id"),
            ("creditor_id", "creditor_id"),
            ("transfer_type", "transfer_type"),
        )
        for param, field in filters:
            value = (request.query_params.get(param) or "").strip()
            if value:
                if param.endswith("_id"):
                    try:
                        UUID(value)
                    except (ValueError, TypeError, AttributeError):
                        raise serializers.ValidationError({
                            param: "Select a valid identifier."
                        })
                transfers = transfers.filter(**{field: value})
        if (
            request.query_params.get("transfer_type")
            and request.query_params["transfer_type"]
            not in StockTransfer.TransferType.values
        ):
            raise serializers.ValidationError({
                "transfer_type": "Choose a valid transfer type."
            })
        reference = (request.query_params.get("reference") or "").strip()
        if reference:
            transfers = transfers.filter(reference__icontains=reference)
        event_id = (request.query_params.get("client_event_id") or "").strip()
        if event_id:
            try:
                uuid.UUID(event_id)
            except ValueError:
                raise serializers.ValidationError({
                    "client_event_id": "Select a valid request identifier."
                })
            transfers = transfers.filter(client_event_id=event_id)
        transfers = transfers.order_by("-occurred_at", "-id")[:500]
        return Response({
            "date": today.isoformat(),
            "count": len(transfers),
            "results": [serialize_transfer(transfer) for transfer in transfers],
        })

    @retry_sqlite_transaction
    def post(self, request):
        shop = _owner_shop(request.user)
        serializer = StockTransferInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data
        fingerprint = _request_fingerprint(data)
        event_id = data["client_event_id"]

        existing = _transfer_for_event(shop, event_id, fingerprint)
        if existing is not None:
            return Response({
                "message": "Transfer already completed.",
                "transfer": serialize_transfer(existing),
            }, status=status.HTTP_200_OK)

        source = get_object_or_404(
            Branch.objects.filter(
                shop=shop,
                status=Branch.Status.ACTIVE,
                shop__status=Shop.Status.ACTIVE,
            ),
            pk=data["source_branch_id"],
        )
        destination = None
        creditor = None
        if data["transfer_type"] == StockTransfer.TransferType.BRANCH_TO_BRANCH:
            destination = get_object_or_404(
                Branch.objects.filter(
                    shop=shop,
                    status=Branch.Status.ACTIVE,
                    shop__status=Shop.Status.ACTIVE,
                ),
                pk=data["destination_branch_id"],
            )
            if destination.pk == source.pk:
                raise serializers.ValidationError({
                    "destination_branch_id": "Source and destination branches must be different."
                })
        else:
            creditor = get_object_or_404(
                Creditor.objects.filter(shop=shop, active=True),
                pk=data["creditor_id"],
            )

        product_ids = [row["product_id"] for row in data["items"]]
        products = {
            product.pk: product
            for product in Product.objects.filter(
                shop=shop,
                active=True,
                pk__in=product_ids,
            )
        }
        missing = [str(product_id) for product_id in product_ids if product_id not in products]
        if missing:
            raise serializers.ValidationError({
                "items": "One or more products are inactive or outside your shop.",
                "product_ids": missing,
            })

        try:
            with transaction.atomic():
                # Serialize stock-transfer creation for this shop so both
                # idempotency checks and missing destination stock rows are safe.
                locked_shop = Shop.objects.select_for_update().get(pk=shop.pk)
                now = transaction_timestamps(request.user)["server_accepted_at"]
                existing = _transfer_for_event(locked_shop, event_id, fingerprint)
                if existing is not None:
                    return Response({
                        "message": "Transfer already completed.",
                        "transfer": serialize_transfer(existing),
                    }, status=status.HTTP_200_OK)

                branch_ids = [source.pk]
                if destination is not None:
                    branch_ids.append(destination.pk)
                list(
                    Branch.objects.select_for_update()
                    .filter(pk__in=branch_ids)
                    .order_by("pk")
                )
                products = {
                    product.pk: product
                    for product in Product.objects.select_for_update().filter(
                        shop=locked_shop,
                        active=True,
                        pk__in=product_ids,
                    )
                }
                missing = [
                    str(product_id)
                    for product_id in product_ids
                    if product_id not in products
                ]
                if missing:
                    raise serializers.ValidationError({
                        "items": (
                            "One or more products are inactive or outside your shop."
                        ),
                        "product_ids": missing,
                    })

                locked_creditor = None
                balance_before = None
                if creditor is not None:
                    locked_creditor = Creditor.objects.select_for_update().get(
                        pk=creditor.pk, shop=locked_shop, active=True
                    )
                    balance_before = locked_creditor.outstanding_balance

                source_stocks = {
                    stock.product_id: stock
                    for stock in BranchStock.objects.select_for_update()
                    .filter(branch=source, product_id__in=product_ids)
                    .order_by("product_id")
                }
                if len(source_stocks) != len(product_ids):
                    raise serializers.ValidationError({
                        "items": "A selected product has no stock record at the source branch."
                    })

                prepared_items = []
                total_cost = ZERO
                for row in data["items"]:
                    product = products[row["product_id"]]
                    stock = source_stocks[product.pk]
                    quantity = row["quantity"]
                    if stock.quantity < quantity:
                        raise serializers.ValidationError({
                            "items": f"Insufficient stock for {product.name}.",
                            "product_id": str(product.pk),
                            "available_quantity": _quantity(stock.quantity),
                        })
                    if product.cost_price is None:
                        raise serializers.ValidationError({
                            "items": f"A cost price must be set for {product.name} before transfer."
                        })
                    line_total = (quantity * product.cost_price).quantize(
                        CENT, rounding=ROUND_HALF_UP
                    )
                    total_cost += line_total
                    if total_cost > MAX_TRANSFER_VALUE:
                        raise serializers.ValidationError({
                            "items": "The total transfer value exceeds the supported monetary range."
                        })
                    prepared_items.append({
                        "product": product,
                        "stock": stock,
                        "quantity": quantity,
                        "unit_cost": product.cost_price,
                        "line_total": line_total,
                    })

                if locked_creditor is not None:
                    if total_cost <= ZERO:
                        raise serializers.ValidationError({
                            "items": (
                                "A creditor stock transfer must have a positive "
                                "total cost to create a valid ledger transaction."
                            )
                        })
                    if total_cost > MAX_CREDITOR_ENTRY:
                        raise serializers.ValidationError({
                            "items": (
                                "The transfer value exceeds the supported "
                                "creditor transaction range."
                            )
                        })
                    balance_after = balance_before + total_cost
                    if balance_after > locked_creditor.credit_limit:
                        raise serializers.ValidationError({
                            "creditor_id": (
                                "This transfer exceeds the creditor's available credit."
                            ),
                            "credit_limit": _money(locked_creditor.credit_limit),
                            "outstanding_balance": _money(balance_before),
                            "available_credit": _money(
                                locked_creditor.credit_limit - balance_before
                            ),
                            "transfer_value": _money(total_cost),
                        })
                else:
                    balance_after = None

                transfer = StockTransfer.objects.create(
                    shop=locked_shop,
                    reference=f"ST-{uuid.uuid4().hex.upper()}",
                    client_event_id=event_id,
                    request_hash=fingerprint,
                    transfer_type=data["transfer_type"],
                    status=StockTransfer.Status.COMPLETED,
                    source_branch=source,
                    destination_branch=destination,
                    creditor=locked_creditor,
                    source_branch_name=source.name,
                    destination_branch_name=destination.name if destination else "",
                    creditor_name=locked_creditor.name if locked_creditor else "",
                    performed_by=request.user,
                    performed_by_username=request.user.get_username(),
                    total_cost=total_cost,
                    creditor_balance_before=balance_before,
                    creditor_balance_after=balance_after,
                    reason=data.get("reason", "").strip(),
                    occurred_at=now,
                )

                destination_stocks = {}
                if destination is not None:
                    destination_stocks = {
                        stock.product_id: stock
                        for stock in BranchStock.objects.select_for_update()
                        .filter(branch=destination, product_id__in=product_ids)
                        .order_by("product_id")
                    }

                for row in prepared_items:
                    product = row["product"]
                    source_stock = row["stock"]
                    quantity = row["quantity"]
                    source_before = source_stock.quantity
                    source_after = source_before - quantity
                    changed = BranchStock.objects.filter(
                        pk=source_stock.pk,
                        quantity=source_before,
                        quantity__gte=quantity,
                    ).update(
                        quantity=F("quantity") - quantity,
                        updated_at=now,
                    )
                    if changed != 1:
                        raise serializers.ValidationError({
                            "items": (
                                f"Stock for {product.name} changed during this "
                                "transfer. Refresh and retry."
                            )
                        })
                    source_stock.quantity = source_after
                    source_stock.updated_at = now
                    item = StockTransferItem.objects.create(
                        transfer=transfer,
                        product=product,
                        product_name=product.name,
                        product_sku=product.sku,
                        quantity=quantity,
                        unit_cost_price=row["unit_cost"],
                        total_cost=row["line_total"],
                    )
                    StockMovement.objects.create(
                        branch_stock=source_stock,
                        transfer=transfer,
                        movement_type=StockMovement.MovementType.TRANSFER_OUT,
                        quantity_change=source_after - source_before,
                        quantity_before=source_before,
                        quantity_after=source_after,
                        reference=transfer.reference,
                        notes=data.get("reason", "").strip(),
                        performed_by=request.user,
                        server_accepted_at=now,
                    )
                    if destination is not None:
                        destination_stock = destination_stocks.get(product.pk)
                        if destination_stock is None:
                            destination_stock = BranchStock.objects.create(
                                branch=destination,
                                product=product,
                                quantity=Decimal("0.000"),
                            )
                            destination_stocks[product.pk] = destination_stock
                        destination_before = destination_stock.quantity
                        destination_after = destination_before + quantity
                        if destination_after > MAX_STOCK_QUANTITY:
                            raise serializers.ValidationError({
                                "items": (
                                    f"Destination stock for {product.name} "
                                    "would exceed the supported stock quantity."
                                )
                            })
                        changed = BranchStock.objects.filter(
                            pk=destination_stock.pk,
                            quantity=destination_before,
                        ).update(
                            quantity=F("quantity") + quantity,
                            updated_at=now,
                        )
                        if changed != 1:
                            raise serializers.ValidationError({
                                "items": (
                                    f"Destination stock for {product.name} "
                                    "changed during this transfer. Refresh and retry."
                                )
                            })
                        destination_stock.quantity = destination_after
                        destination_stock.updated_at = now
                        StockMovement.objects.create(
                            branch_stock=destination_stock,
                            transfer=transfer,
                            movement_type=StockMovement.MovementType.TRANSFER_IN,
                            quantity_change=destination_after - destination_before,
                            quantity_before=destination_before,
                            quantity_after=destination_after,
                            reference=transfer.reference,
                            notes=data.get("reason", "").strip(),
                            performed_by=request.user,
                            server_accepted_at=now,
                        )

                if locked_creditor is not None:
                    CreditTransaction.objects.create(
                        creditor=locked_creditor,
                        branch=source,
                        transaction_type=CreditTransaction.TransactionType.STOCK_TRANSFER,
                        amount=total_cost,
                        reference=transfer.reference,
                        description=(
                            f"Stock transfer {transfer.reference} from {source.name}"
                            + (f": {transfer.reason}" if transfer.reason else "")
                        ),
                        recorded_by=request.user,
                        stock_transfer=transfer,
                        occurred_at=now,
                        server_accepted_at=now,
                    )

                AuditLog.objects.create(
                    actor=request.user,
                    action="stock.transfer.completed",
                    target_type="StockTransfer",
                    target_id=str(transfer.pk),
                    details={
                        "reference": transfer.reference,
                        "transfer_type": transfer.transfer_type,
                        "source_branch_id": str(source.pk),
                        "destination_branch_id": (
                            str(destination.pk) if destination else None
                        ),
                        "creditor_id": (
                            str(locked_creditor.pk) if locked_creditor else None
                        ),
                        "total_cost": _money(total_cost),
                        "client_event_id": str(event_id),
                        "item_count": len(prepared_items),
                    },
                )
                transfer = (
                    StockTransfer.objects.select_related(
                        "source_branch", "destination_branch", "creditor", "performed_by"
                    )
                    .prefetch_related("items")
                    .get(pk=transfer.pk)
                )
        except IntegrityError:
            # A concurrent replay can win the unique idempotency constraint.
            existing = _transfer_for_event(shop, event_id, fingerprint)
            if existing is None:
                raise
            return Response({
                "message": "Transfer already completed.",
                "transfer": serialize_transfer(existing),
            }, status=status.HTTP_200_OK)

        return Response(
            {"message": "Stock transfer completed.", "transfer": serialize_transfer(transfer)},
            status=status.HTTP_201_CREATED,
        )


class StockTransferDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, transfer_id):
        shop = _owner_shop(request.user)
        transfer = get_object_or_404(
            StockTransfer.objects.filter(shop=shop)
            .select_related("source_branch", "destination_branch", "creditor", "performed_by")
            .prefetch_related("items"),
            pk=transfer_id,
        )
        return Response({"transfer": serialize_transfer(transfer)})
