
from django.db import transaction
from django.db.models import Sum
from django.shortcuts import get_object_or_404

from rest_framework import status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.api.permissions import IsPlatformAdmin
from accounts.models import AuditLog
from inventory.models import BranchStock, Product, StockMovement
from shops.models import (
    Branch,
    BranchStaffAssignment,
    DeletedShopArchive,
    Shop,
)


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
