from decimal import Decimal

from django.shortcuts import get_object_or_404
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from inventory.models import BranchStock, Product, StockMovement
from shops.models import Branch, BranchStaffAssignment

from .views import ProductAccessMixin

class ProductStockHistoryView(ProductAccessMixin, APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, product_id):
        shop = self.get_user_shop()
        product = get_object_or_404(
            Product.objects.filter(shop=shop),
            id=product_id,
        )
        branch_id = request.query_params.get("branch_id")
        branch_filter = {"shop": shop}

        if request.user.role == "shopowner":
            if branch_id:
                branch = get_object_or_404(Branch, id=branch_id, shop=shop)
                branch_filter["id"] = branch.id
        else:
            assignment = (
                BranchStaffAssignment.objects.select_related("branch")
                .filter(
                    user=request.user,
                    user__is_active=True,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__shop=shop,
                    branch__status=Branch.Status.ACTIVE,
                )
                .first()
            )
            if assignment is None:
                raise PermissionDenied("You do not have an active branch assignment.")
            if branch_id and str(branch_id) != str(assignment.branch_id):
                raise PermissionDenied("You cannot view stock history for another branch.")
            branch_filter["id"] = assignment.branch_id

        try:
            limit = min(max(int(request.query_params.get("limit", 50)), 1), 100)
            offset = max(int(request.query_params.get("offset", 0)), 0)
        except ValueError:
            return Response({"detail": "limit and offset must be integers."}, status=400)

        stock_rows = list(
            BranchStock.objects.filter(
                branch__in=Branch.objects.filter(**branch_filter),
                product=product,
            ).select_related("branch").order_by("branch__name", "id")
        )
        stock_by_id = {row.id: row for row in stock_rows}
        movement_queryset = StockMovement.objects.filter(
            branch_stock_id__in=list(stock_by_id),
        )

        integrity_complete = True
        opening_recorded = True
        if not stock_rows:
            integrity_complete = False
            opening_recorded = False

        seen_stock_ids = set()
        current_stock_id = None
        first_quantity_before = None
        previous_after = None

        def finish_stock_chain(stock_id, first_before, final_after):
            nonlocal integrity_complete, opening_recorded
            stock = stock_by_id[stock_id]
            if first_before != Decimal("0"):
                opening_recorded = False
            if final_after != stock.quantity:
                integrity_complete = False

        for movement in movement_queryset.only(
            "branch_stock_id",
            "movement_type",
            "quantity_change",
            "quantity_before",
            "quantity_after",
        ).order_by(
            "branch_stock_id", "created_at", "id",
        ).iterator(chunk_size=1000):
            if movement.branch_stock_id != current_stock_id:
                if current_stock_id is not None:
                    finish_stock_chain(
                        current_stock_id,
                        first_quantity_before,
                        previous_after,
                    )
                current_stock_id = movement.branch_stock_id
                first_quantity_before = movement.quantity_before
                previous_after = None
                seen_stock_ids.add(current_stock_id)

            actual_change = movement.quantity_after - movement.quantity_before
            if previous_after is not None and movement.quantity_before != previous_after:
                integrity_complete = False
            if movement.movement_type == StockMovement.MovementType.SOLD:
                change_matches = abs(movement.quantity_change) == abs(actual_change)
            else:
                change_matches = movement.quantity_change == actual_change
            if not change_matches:
                integrity_complete = False
            previous_after = movement.quantity_after

        if current_stock_id is not None:
            finish_stock_chain(
                current_stock_id,
                first_quantity_before,
                previous_after,
            )
        for stock in stock_rows:
            if stock.id not in seen_stock_ids:
                integrity_complete = False
                opening_recorded = False

        movement_count = movement_queryset.count()
        page_movements = (
            movement_queryset.select_related(
                "branch_stock__branch", "performed_by",
            )
            .order_by("-created_at", "-id")[offset:offset + limit]
        )
        page = []
        for movement in page_movements:
            actual_change = movement.quantity_after - movement.quantity_before
            page.append({
                "id": str(movement.id),
                "created_at": movement.created_at,
                "client_created_at": movement.client_created_at,
                "server_accepted_at": movement.server_accepted_at,
                "movement_type": movement.movement_type,
                "movement_type_display": movement.get_movement_type_display(),
                "description": self._description(movement, actual_change),
                "quantity_change": str(actual_change),
                "quantity_before": str(movement.quantity_before),
                "quantity_after": str(movement.quantity_after),
                "branch_id": str(movement.branch_stock.branch_id),
                "branch_name": movement.branch_stock.branch.name,
                "responsible_user": (
                    movement.performed_by.username
                    if movement.performed_by_id else None
                ),
                "reference": movement.reference,
                "notes": movement.notes,
            })
        next_offset = (
            offset + limit if offset + limit < movement_count else None
        )

        return Response({
            "product_id": str(product.id),
            "product_name": product.name,
            "scope": "selected_branch" if len(branch_filter) > 1 else "all_branches",
            "history_complete": integrity_complete and opening_recorded,
            "balances_reconcile": integrity_complete,
            "opening_balance_recorded": opening_recorded,
            "opening_balance_limitation": (
                None if opening_recorded
                else "Opening stock history is missing or cannot be verified from recorded movements."
            ),
            "current_stock": [
                {
                    "branch_id": str(stock.branch_id),
                    "branch_name": stock.branch.name,
                    "quantity": str(stock.quantity),
                }
                for stock in stock_rows
            ],
            "count": movement_count,
            "next_offset": next_offset,
            "results": page,
        })

    @staticmethod
    def _description(movement, actual_change):
        quantity = abs(actual_change)
        quantity_text = format(quantity.normalize(), "f")
        if quantity == 1:
            unit = "item"
        else:
            unit = "items"
        if movement.movement_type == StockMovement.MovementType.SOLD:
            return f"Sold {quantity_text} {unit}"
        if movement.movement_type == StockMovement.MovementType.RECEIVED:
            return f"Received {quantity_text} {unit}"
        if movement.movement_type == StockMovement.MovementType.TRANSFER_IN:
            return f"Transferred in {quantity_text} {unit}"
        if movement.movement_type == StockMovement.MovementType.TRANSFER_OUT:
            return f"Transferred out {quantity_text} {unit}"
        if movement.movement_type == StockMovement.MovementType.RETURNED:
            return f"Returned {quantity_text} {unit}"
        if actual_change > 0:
            return f"Stock increased by {quantity_text} {unit}"
        if actual_change < 0:
            return f"Stock decreased by {quantity_text} {unit}"
        return "Stock adjustment (no quantity change)"
