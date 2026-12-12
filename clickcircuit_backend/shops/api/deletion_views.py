
from django.apps import apps
from django.conf import settings
from django.contrib.auth import get_user_model
from django.db import IntegrityError, transaction
from django.db.models import Q, Sum
from django.db.models.deletion import ProtectedError
from django.shortcuts import get_object_or_404
from django.utils import timezone

from rest_framework import status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.api.permissions import IsPlatformAdmin
from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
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
    BranchExpansionRequest,
    BranchReceiptSettings,
    BranchStaffAssignment,
    BranchTransferRequest,
    DeletedBranchArchive,
    DeletedShopArchive,
    Shop,
    ShopClosureRequest,
    ShopDeletionTombstone,
    ShopLifecycleEvent,
    ShopResetAudit,
)


class CrossShopBranchTransferError(Exception):
    pass


class PlatformAdminShopArchiveView(APIView):
    """
    Close a shop and archive a summary without deleting its
    operational records.
    """

    permission_classes = [IsPlatformAdmin]

    def post(self, request, shop_id):
        reason = request.data.get("reason", "")

        if not isinstance(reason, str) or not reason.strip():
            return Response(
                {"error": "A reason for archiving the shop is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        reason = reason.strip()

        if len(reason) > 5000:
            return Response(
                {"error": "The reason cannot exceed 5000 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            shop = get_object_or_404(
                Shop.objects.select_for_update().select_related("owner"),
                id=shop_id,
            )

            if shop.status == Shop.Status.CLOSED:
                return Response(
                    {
                        "error": "This shop is already closed.",
                        "shop_id": str(shop.id),
                    },
                    status=status.HTTP_409_CONFLICT,
                )

            branches = Branch.objects.filter(shop=shop)
            branch_ids = list(branches.values_list("id", flat=True))

            products = Product.objects.filter(shop=shop)
            product_ids = list(products.values_list("id", flat=True))

            stock_rows = BranchStock.objects.filter(
                branch_id__in=branch_ids,
                product_id__in=product_ids,
            )

            stock_total = stock_rows.aggregate(
                total=Sum("quantity")
            )["total"] or 0

            movement_count = StockMovement.objects.filter(
                branch_stock__in=stock_rows
            ).count()

            employee_count = BranchStaffAssignment.objects.filter(
                branch_id__in=branch_ids
            ).values("user_id").distinct().count()

            summary = {
                "branch_ids": [str(value) for value in branch_ids],
                "product_ids": [str(value) for value in product_ids],
                "stock_row_count": stock_rows.count(),
                "stock_movement_count": movement_count,
                "branch_codes": list(
                    branches.values_list("code", flat=True)
                ),
                "status_before_archive": shop.status,
                "operational_records_preserved": True,
            }

            DeletedShopArchive.objects.create(
                original_shop_id=str(shop.id),
                shop_code=shop.code,
                shop_name=shop.name,
                owner_username=shop.owner.username,
                owner_display_name=shop.owner.get_full_name(),
                original_created_at=shop.created_at,
                deleted_by_username=request.user.username,
                deletion_reason=reason,
                branch_count=len(branch_ids),
                employee_count=employee_count,
                product_count=len(product_ids),
                stock_quantity_total=stock_total,
                summary=summary,
            )

            previous_status = shop.status
            shop.status = Shop.Status.CLOSED
            shop.save(update_fields=["status", "updated_at"])

            AuditLog.objects.create(
                actor=request.user,
                actor_username_snapshot=request.user.username,
                action="shop.archived",
                target_type="Shop",
                target_id=str(shop.id),
                details={
                    "shop_code": shop.code,
                    "shop_name": shop.name,
                    "owner_username": shop.owner.username,
                    "previous_status": previous_status,
                    "new_status": shop.status,
                    "reason": reason,
                    "branch_count": len(branch_ids),
                    "employee_count": employee_count,
                    "product_count": len(product_ids),
                    "stock_quantity_total": str(stock_total),
                    "stock_movement_count": movement_count,
                    "operational_records_preserved": True,
                },
            )

        return Response(
            {
                "message": "Shop archived successfully. Operational records were preserved.",
                "shop_id": str(shop.id),
                "shop_code": shop.code,
                "status": shop.status,
            },
            status=status.HTTP_200_OK,
        )


class PlatformAdminShopPermanentDeleteView(APIView):
    permission_classes = [IsPlatformAdmin]

    @staticmethod
    def _user_ids_in(querysets):
        user_model = get_user_model()
        user_ids = set()
        for queryset in querysets:
            for field in queryset.model._meta.fields:
                if (
                    field.is_relation
                    and field.remote_field
                    and field.remote_field.model == user_model
                ):
                    user_ids.update(
                        value
                        for value in queryset.values_list(
                            field.attname,
                            flat=True,
                        )
                        if value is not None
                    )
        return user_ids

    @staticmethod
    def _has_remaining_user_references(user_id):
        user_model = get_user_model()
        for model in apps.get_models():
            if model == user_model or model._meta.auto_created:
                continue
            if model._meta.label_lower == "authtoken.token":
                continue
            for field in model._meta.fields:
                if (
                    field.is_relation
                    and field.remote_field
                    and field.remote_field.model == user_model
                    and model._default_manager.filter(
                        **{field.attname: user_id}
                    ).exists()
                ):
                    return True
        return False

    @classmethod
    def _delete_exclusive_user_accounts(cls, user_ids):
        user_model = get_user_model()
        eligible_users = user_model.objects.select_for_update().filter(
            pk__in=user_ids,
            is_staff=False,
            is_superuser=False,
        ).exclude(role=user_model.Role.PLATFORM_ADMIN)
        eligible_ids = {
            user.pk
            for user in eligible_users
            if not cls._has_remaining_user_references(user.pk)
        }

        for user in eligible_users.filter(pk__in=eligible_ids):
            user_logs = AuditLog.objects.filter(
                target_type="User",
                target_id=str(user.pk),
            )
            user_logs.delete()
            user.delete()

    @classmethod
    def _delete_shop_records(cls, shop, branch_ids, transfer_ids, sale_ids):
        affected_transfers = (
            BranchTransferRequest.objects.select_for_update(of=("self",))
            .filter(
                Q(current_branch_id__in=branch_ids)
                | Q(destination_branch_id__in=branch_ids)
            )
            .select_related("current_branch", "destination_branch")
        )
        if any(
            transfer.current_branch.shop_id != shop.pk
            or transfer.destination_branch.shop_id != shop.pk
            for transfer in affected_transfers
        ):
            raise CrossShopBranchTransferError

        branch_transfers = BranchTransferRequest.objects.filter(
            current_branch__shop=shop,
            destination_branch__shop=shop,
        )
        payment_ids = list(
            CreditorPayment.objects.filter(
                Q(creditor__shop=shop) | Q(branch_id__in=branch_ids)
            ).values_list("pk", flat=True)
        )
        closure_requests = ShopClosureRequest.objects.filter(shop=shop)
        lifecycle_events = ShopLifecycleEvent.objects.filter(
            shop_id=str(shop.pk)
        )
        querysets = [
            Shop.objects.filter(pk=shop.pk),
            closure_requests,
            lifecycle_events,
            DeletedShopArchive.objects.filter(
                original_shop_id=str(shop.pk)
            ),
            DeletedBranchArchive.objects.filter(
                original_shop_id=str(shop.pk)
            ),
            ShopResetAudit.objects.filter(shop=shop),
            BranchExpansionRequest.objects.filter(shop=shop),
            branch_transfers,
            BranchStaffAssignment.objects.filter(branch_id__in=branch_ids),
            BranchReceiptSettings.objects.filter(branch_id__in=branch_ids),
            Branch.objects.filter(pk__in=branch_ids),
            Product.objects.filter(shop=shop),
            BranchStock.objects.filter(branch_id__in=branch_ids),
            StockMovement.objects.filter(
                Q(branch_stock__branch_id__in=branch_ids)
                | Q(transfer_id__in=transfer_ids)
            ),
            StockTransfer.objects.filter(pk__in=transfer_ids),
            StockTransferItem.objects.filter(transfer_id__in=transfer_ids),
            Sale.objects.filter(pk__in=sale_ids),
            SaleItem.objects.filter(sale_id__in=sale_ids),
            SaleReversal.objects.filter(sale_id__in=sale_ids),
            Creditor.objects.filter(shop=shop),
            CreditTransaction.objects.filter(
                Q(creditor__shop=shop) | Q(branch_id__in=branch_ids)
            ),
            CreditorPayment.objects.filter(pk__in=payment_ids),
            CreditorPaymentReversal.objects.filter(
                payment_id__in=payment_ids
            ),
            CashOutCategory.objects.filter(shop=shop),
            CashOutEntry.objects.filter(
                Q(shop=shop) | Q(branch_id__in=branch_ids)
            ),
            CashCount.objects.filter(branch_id__in=branch_ids),
            CashAdjustment.objects.filter(branch_id__in=branch_ids),
        ]
        user_ids = cls._user_ids_in(querysets)

        audit_queries = []
        for queryset in querysets:
            record_ids = [
                str(value)
                for value in queryset.values_list("pk", flat=True)
            ]
            if record_ids:
                audit_queries.append(
                    Q(
                        target_type=queryset.model.__name__,
                        target_id__in=record_ids,
                    )
                )
        if audit_queries:
            audit_filter = audit_queries[0]
            for query in audit_queries[1:]:
                audit_filter |= query
            AuditLog.objects.filter(audit_filter).delete()

        user_model = get_user_model()
        shop_user_ids = list(
            user_model.objects.filter(
                pk__in=user_ids,
                is_staff=False,
                is_superuser=False,
            )
            .exclude(role=user_model.Role.PLATFORM_ADMIN)
            .values_list("pk", flat=True)
        )
        if shop_user_ids:
            AuditLog.objects.filter(
                target_type="User",
                target_id__in=[str(value) for value in shop_user_ids],
                actor_id__in=shop_user_ids,
            ).delete()

        closure_requests.delete()
        lifecycle_events.delete()
        DeletedShopArchive.objects.filter(
            original_shop_id=str(shop.pk)
        ).delete()
        DeletedBranchArchive.objects.filter(
            original_shop_id=str(shop.pk)
        ).delete()
        CreditorPaymentReversal.objects.filter(
            payment_id__in=payment_ids
        ).delete()
        SaleReversal.objects.filter(sale_id__in=sale_ids).delete()
        SaleItem.objects.filter(sale_id__in=sale_ids).delete()
        StockMovement.objects.filter(
            Q(branch_stock__branch_id__in=branch_ids)
            | Q(transfer_id__in=transfer_ids)
        ).delete()
        StockTransferItem.objects.filter(
            transfer_id__in=transfer_ids
        ).delete()
        CreditTransaction.objects.filter(
            Q(creditor__shop=shop) | Q(branch_id__in=branch_ids)
        ).delete()
        CreditorPayment.objects.filter(pk__in=payment_ids).delete()
        CashOutEntry.objects.filter(
            Q(shop=shop) | Q(branch_id__in=branch_ids)
        ).delete()
        CashCount.objects.filter(branch_id__in=branch_ids).delete()
        CashAdjustment.objects.filter(branch_id__in=branch_ids).delete()
        branch_transfers.delete()
        BranchStaffAssignment.objects.filter(
            branch_id__in=branch_ids
        ).delete()
        BranchReceiptSettings.objects.filter(
            branch_id__in=branch_ids
        ).delete()
        BranchStock.objects.filter(branch_id__in=branch_ids).delete()
        Sale.objects.filter(pk__in=sale_ids).delete()
        StockTransfer.objects.filter(pk__in=transfer_ids).delete()
        Product.objects.filter(shop=shop).delete()
        Creditor.objects.filter(shop=shop).delete()
        CashOutCategory.objects.filter(shop=shop).delete()
        BranchExpansionRequest.objects.filter(shop=shop).delete()
        ShopResetAudit.objects.filter(shop=shop).delete()
        Branch.objects.filter(pk__in=branch_ids).delete()
        return user_ids

    @staticmethod
    def _already_deleted_response(request_key, tombstone):
        return Response(
            {
                "message": "Shop data was already deleted.",
                "request_id": request_key,
                "archive_id": None,
                "deleted_at": tombstone.deleted_at.isoformat(),
                "already_deleted": True,
            },
            status=status.HTTP_200_OK,
        )

    @retry_sqlite_transaction
    def post(self, request, request_id):
        return self.process_request(request_id)

    @classmethod
    def process_request(cls, request_id):
        if not settings.SHOP_PERMANENT_DELETION_ENABLED:
            return Response(
                {
                    "detail": (
                        "Permanent shop deletion is disabled pending legal "
                        "retention-policy approval."
                    )
                },
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )
        request_key = str(request_id)
        try:
            with transaction.atomic():
                tombstone = ShopDeletionTombstone.objects.filter(
                    pk=request_key
                ).first()
                if tombstone is not None:
                    return cls._already_deleted_response(
                        request_key,
                        tombstone,
                    )

                closure = (
                    ShopClosureRequest.objects.select_for_update().select_related(
                        "shop",
                        "shop__owner",
                        "requested_by",
                    )
                    .filter(pk=request_id)
                    .first()
                )
                if closure is None:
                    tombstone = ShopDeletionTombstone.objects.filter(
                        pk=request_key
                    ).first()
                    if tombstone is not None:
                        return cls._already_deleted_response(
                            request_key,
                            tombstone,
                        )
                    return Response(
                        {"detail": "Closure request not found."},
                        status=status.HTTP_404_NOT_FOUND,
                    )
                if closure.status == ShopClosureRequest.Status.DELETED:
                    if closure.shop_id is not None:
                        return Response(
                            {
                                "detail": (
                                    "The request is marked deleted but its shop "
                                    "record still exists; manual review is required."
                                )
                            },
                            status=status.HTTP_409_CONFLICT,
                        )
                    now = timezone.now()
                    shop_id_snapshot = closure.shop_id_snapshot
                    related_closures = (
                        ShopClosureRequest.objects.filter(
                            shop_id_snapshot=shop_id_snapshot
                        )
                        if shop_id_snapshot
                        else ShopClosureRequest.objects.filter(pk=closure.pk)
                    )
                    related_request_ids = [
                        str(value)
                        for value in related_closures.values_list(
                            "pk",
                            flat=True,
                        )
                    ]
                    branch_archives = DeletedBranchArchive.objects.filter(
                        original_shop_id=shop_id_snapshot
                    )
                    branch_ids = list(
                        branch_archives.values_list(
                            "original_branch_id",
                            flat=True,
                        )
                    )
                    ShopLifecycleEvent.objects.filter(
                        Q(request_id__in=related_request_ids)
                        | Q(shop_id=shop_id_snapshot)
                    ).delete()
                    DeletedShopArchive.objects.filter(
                        Q(original_shop_id=shop_id_snapshot)
                        | Q(closure_request_id__in=related_request_ids)
                    ).delete()
                    audit_filter = (
                        Q(
                            target_type="ShopClosureRequest",
                            target_id__in=related_request_ids,
                        )
                        | Q(target_type="Shop", target_id=shop_id_snapshot)
                        | Q(target_type="Branch", target_id__in=branch_ids)
                    )
                    if shop_id_snapshot:
                        audit_filter |= Q(details__shop_id=shop_id_snapshot)
                    AuditLog.objects.filter(
                        audit_filter
                    ).delete()
                    requested_by_ids = set(
                        related_closures.values_list(
                            "requested_by_id",
                            flat=True,
                        )
                    )
                    requested_by_ids.discard(None)
                    related_closures.delete()
                    branch_archives.delete()
                    DeletedShopArchive.objects.filter(
                        original_shop_id=shop_id_snapshot
                    ).delete()
                    ShopDeletionTombstone.objects.create(
                        request_id=request_key,
                        deleted_at=now,
                    )
                    cls._delete_exclusive_user_accounts(
                        requested_by_ids
                    )
                    return Response(
                        {
                            "message": "Shop data was already deleted.",
                            "request_id": request_key,
                            "archive_id": None,
                            "deleted_at": now.isoformat(),
                            "already_deleted": True,
                        },
                        status=status.HTTP_200_OK,
                    )

                if closure.status != ShopClosureRequest.Status.APPROVED:
                    return Response(
                        {"detail": "Only approved requests can be permanently deleted."},
                        status=status.HTTP_409_CONFLICT,
                    )
                if closure.scheduled_deletion_at is None:
                    return Response(
                        {
                            "detail": (
                                "This legacy approval has no verified hold-off "
                                "date and is not eligible for deletion."
                            )
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                now = timezone.now()
                if now < closure.scheduled_deletion_at:
                    return Response(
                        {
                            "detail": "The 30-day hold-off period has not elapsed.",
                            "scheduled_deletion_at": (
                                closure.scheduled_deletion_at.isoformat()
                            ),
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                if closure.shop_id is None:
                    return Response(
                        {"detail": "The shop no longer exists."},
                        status=status.HTTP_409_CONFLICT,
                    )

                shop = Shop.objects.select_for_update().select_related(
                    "owner"
                ).get(pk=closure.shop_id)
                if shop.status != Shop.Status.CLOSED:
                    return Response(
                        {"detail": "The shop is not in the scheduled state."},
                        status=status.HTTP_409_CONFLICT,
                    )

                branches = Branch.objects.filter(shop=shop)
                branch_ids = list(branches.values_list("pk", flat=True))
                transfers = StockTransfer.objects.filter(shop=shop)
                transfer_ids = list(transfers.values_list("pk", flat=True))
                sales = Sale.objects.filter(shop=shop)
                sale_ids = list(sales.values_list("pk", flat=True))
                request_key = str(closure.pk)
                user_ids = cls._delete_shop_records(
                    shop,
                    branch_ids,
                    transfer_ids,
                    sale_ids,
                )
                ShopDeletionTombstone.objects.create(
                    request_id=request_key,
                    deleted_at=now,
                )
                shop.delete()
                cls._delete_exclusive_user_accounts(user_ids)

            return Response(
                {
                    "message": (
                        "Shop data and identifying audit records were erased."
                    ),
                    "request_id": request_key,
                    "archive_id": None,
                    "deleted_at": now.isoformat(),
                    "already_deleted": False,
                },
                status=status.HTTP_200_OK,
            )
        except CrossShopBranchTransferError:
            return Response(
                {
                    "detail": (
                        "Deletion was not completed because a branch transfer "
                        "references another shop. Manual review is required."
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )
        except ProtectedError:
            return Response(
                {
                    "detail": (
                        "Deletion was not completed because records outside "
                        "this shop still reference its data."
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )
        except IntegrityError:
            tombstone = ShopDeletionTombstone.objects.filter(
                pk=request_key
            ).first()
            if tombstone is not None:
                return cls._already_deleted_response(request_key, tombstone)
            raise
