import uuid
from datetime import time

from django.db import IntegrityError, transaction
from django.db.models.deletion import ProtectedError
from django.utils import timezone

from rest_framework import status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView
from rest_framework.authtoken.models import Token

from accounts.models import AuditLog, User
from creditors.models import (
    Creditor,
    CreditorPayment,
    CreditorPaymentReversal,
    CreditTransaction,
)
from inventory.models import (
    BranchStock,
    Product,
    StockMovement,
    StockTransfer,
    StockTransferItem,
)
from sales.models import (
    CashAdjustment,
    CashCount,
    CashOutCategory,
    CashOutEntry,
    Sale,
    SaleItem,
    SaleReversal,
)
from shops.models import (
    Branch,
    BranchReceiptSettings,
    BranchStaffAssignment,
    BranchTransferRequest,
    Shop,
    ShopResetAudit,
)


class OwnerShopResetView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        if request.user.role != User.Role.SHOP_OWNER:
            return Response({"detail": "Only the shop owner can reset a shop."}, status=403)

        password = request.data.get("current_password")
        request_id = request.data.get("request_id")
        confirmation = request.data.get("confirmation")
        if not isinstance(password, str) or not request.user.check_password(password):
            return Response({"current_password": "The password is incorrect."}, status=400)
        try:
            request_id = uuid.UUID(str(request_id))
        except (ValueError, TypeError, AttributeError):
            return Response({"request_id": "Provide a valid reset request ID."}, status=400)

        try:
            with transaction.atomic():
                shops = Shop.objects.select_for_update().filter(owner=request.user)
                if shops.count() != 1:
                    return Response(
                        {"detail": "Reset requires exactly one registered shop."},
                        status=409,
                    )
                shop = shops.first()
                existing = ShopResetAudit.objects.filter(
                    request_id=request_id,
                ).first()
                if existing:
                    if existing.shop_id != shop.pk:
                        return Response(
                            {"detail": "This request ID belongs to another shop."},
                            status=409,
                        )
                    return Response(
                        self._result(existing, replay=True),
                        status=200,
                    )
                if confirmation != f"RESET {shop.code}":
                    return Response(
                        {
                            "confirmation": (
                                f"Type RESET {shop.code} exactly to confirm."
                            )
                        },
                        status=400,
                    )
                if shop.status != Shop.Status.ACTIVE:
                    return Response(
                        {"detail": "Only an active shop can be reset."},
                        status=409,
                    )

                branches = Branch.objects.filter(shop=shop)
                branch_ids = list(branches.values_list("pk", flat=True))
                products = Product.objects.filter(shop=shop)
                product_ids = list(products.values_list("pk", flat=True))
                creditors = Creditor.objects.filter(shop=shop)
                creditor_ids = list(creditors.values_list("pk", flat=True))
                staff_ids = list(
                    BranchStaffAssignment.objects.filter(
                        branch_id__in=branch_ids,
                        user__role__in=(
                            User.Role.TELLER,
                            User.Role.BRANCH_MANAGER,
                        ),
                    ).values_list("user_id", flat=True).distinct()
                )
                deleted_counts = {}

                def clear(queryset, key):
                    count, _details = queryset.delete()
                    deleted_counts[key] = count

                clear(
                    BranchTransferRequest.objects.filter(
                        current_branch_id__in=branch_ids,
                    ) | BranchTransferRequest.objects.filter(
                        destination_branch_id__in=branch_ids,
                    ),
                    "branch_transfer_requests",
                )
                clear(SaleReversal.objects.filter(sale__shop=shop), "sale_reversals")
                clear(
                    SaleItem.objects.filter(sale__shop=shop),
                    "sale_items",
                )
                clear(
                    CreditorPaymentReversal.objects.filter(
                        payment__creditor_id__in=creditor_ids,
                    ),
                    "creditor_payment_reversals",
                )
                clear(
                    CreditTransaction.objects.filter(
                        creditor_id__in=creditor_ids,
                    ),
                    "credit_transactions",
                )
                clear(
                    CreditorPayment.objects.filter(
                        creditor_id__in=creditor_ids,
                    ),
                    "creditor_payments",
                )
                clear(CashOutEntry.objects.filter(shop=shop), "cash_out_entries")
                clear(
                    CashCount.objects.filter(branch_id__in=branch_ids),
                    "cash_counts",
                )
                clear(
                    CashAdjustment.objects.filter(branch_id__in=branch_ids),
                    "cash_adjustments",
                )
                clear(
                    StockMovement.objects.filter(
                        branch_stock__branch_id__in=branch_ids,
                    ),
                    "stock_movements",
                )
                clear(
                    StockTransferItem.objects.filter(
                        transfer__shop=shop,
                    ),
                    "stock_transfer_items",
                )
                clear(StockTransfer.objects.filter(shop=shop), "stock_transfers")
                clear(Sale.objects.filter(shop=shop), "sales")
                clear(
                    BranchStock.objects.filter(branch_id__in=branch_ids),
                    "branch_stock",
                )
                clear(CashOutCategory.objects.filter(shop=shop), "cash_out_categories")
                clear(creditors, "creditors")
                clear(products, "products")
                clear(
                    BranchStaffAssignment.objects.filter(
                        branch_id__in=branch_ids,
                    ),
                    "branch_assignments",
                )
                clear(
                    BranchReceiptSettings.objects.filter(
                        branch_id__in=branch_ids,
                    ),
                    "branch_receipt_settings",
                )
                staff_ids = list(
                    User.objects.filter(
                        pk__in=staff_ids,
                        branch_assignments__isnull=True,
                    ).values_list("pk", flat=True)
                )
                for staff in User.objects.filter(pk__in=staff_ids):
                    AuditLog.objects.filter(
                        actor=staff,
                        actor_username_snapshot="",
                    ).update(actor_username_snapshot=staff.username)
                Token.objects.filter(user_id__in=staff_ids).delete()
                clear(
                    User.objects.filter(pk__in=staff_ids).exclude(pk=request.user.pk),
                    "shop_users",
                )

                shop.sync_interval = Shop.SyncInterval.INSTANT
                shop.operating_hours_enabled = False
                shop.opening_time = time(8, 0)
                shop.closing_time = time(18, 0)
                shop.operating_days = []
                shop.business_timezone = timezone.get_default_timezone_name()
                shop.save(update_fields=[
                    "sync_interval", "operating_hours_enabled",
                    "opening_time", "closing_time", "operating_days",
                    "business_timezone", "updated_at",
                ])

                reset = ShopResetAudit.objects.create(
                    shop=shop,
                    performed_by=request.user,
                    performed_by_username=request.user.username,
                    request_id=request_id,
                    summary={
                        "deleted_counts": deleted_counts,
                        "preserved_shop": True,
                        "preserved_owner": True,
                    },
                )
                AuditLog.objects.create(
                    actor=request.user,
                    actor_username_snapshot=request.user.username,
                    action="shop.operational_data_reset",
                    target_type="Shop",
                    target_id=str(shop.pk),
                    details={
                        "reset_audit_id": str(reset.pk),
                        "request_id": str(request_id),
                        "deleted_counts": deleted_counts,
                    },
                )
        except ProtectedError:
            return Response(
                {
                    "detail": (
                        "The reset was rolled back because one or more shop "
                        "users are still referenced by protected records. "
                        "No data was reset."
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )
        except IntegrityError:
            existing = ShopResetAudit.objects.filter(
                request_id=request_id,
                shop__owner=request.user,
            ).first()
            if existing is not None:
                return Response(self._result(existing, replay=True), status=200)
            return Response(
                {"detail": "The reset could not be completed due to a data conflict."},
                status=status.HTTP_409_CONFLICT,
            )

        return Response(self._result(reset), status=200)

    @staticmethod
    def _result(reset, replay=False):
        return {
            "message": (
                "The reset request was already completed."
                if replay
                else "Shop operational data was reset."
            ),
            "reset_audit_id": str(reset.pk),
            "request_id": str(reset.request_id),
            "reset_at": reset.reset_at.isoformat(),
            "summary": reset.summary,
        }
