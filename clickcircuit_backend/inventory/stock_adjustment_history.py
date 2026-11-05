"""Shop owner stock adjustment history; no database migration required for this endpoint."""
from datetime import date, timedelta
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView
from inventory.models import StockMovement
from shops.models import Shop


class StockAdjustmentHistoryView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        if user.role != 'shopowner':
            return Response({'detail': 'Only shop owners can view stock adjustment history.'}, status=403)
        shops = Shop.objects.filter(owner=user, status=Shop.Status.ACTIVE)
        if shops.count() != 1:
            return Response({'detail': 'Exactly one active shop is required.'}, status=403)
        shop = shops.first()
        today = timezone.localdate()
        try:
            start = date.fromisoformat(request.query_params.get('start_date', str(today.replace(day=1))))
            end = date.fromisoformat(request.query_params.get('end_date', str(today)))
        except ValueError:
            return Response({'detail': 'Dates must be YYYY-MM-DD.'}, status=400)
        if start > end or end - start > timedelta(days=366):
            return Response({'detail': 'Invalid date range (maximum 367 days).'}, status=400)
        branch_id = request.query_params.get('branch_id', '').strip()
        if branch_id and not shop.branches.filter(pk=branch_id).exists():
            return Response({'detail': 'Branch does not belong to your shop.'}, status=400)
        product_name = request.query_params.get('product_name', '').strip()
        if len(product_name) > 200:
            return Response({'detail': 'Product name filter is too long.'}, status=400)
        records = StockMovement.objects.filter(
            movement_type=StockMovement.MovementType.ADJUSTMENT,
            branch_stock__branch__shop=shop,
            created_at__date__range=(start, end),
        ).select_related('branch_stock__branch', 'branch_stock__product', 'performed_by')
        if branch_id:
            records = records.filter(branch_stock__branch_id=branch_id)
        if product_name:
            records = records.filter(branch_stock__product__name__icontains=product_name)
        rows = []
        for movement in records.order_by('-created_at', '-pk')[:500]:
            stock = movement.branch_stock
            # Derive signed change from before/after, including historical records.
            difference = movement.quantity_after - movement.quantity_before
            rows.append({
                'id': str(movement.pk),
                'branch_id': str(stock.branch_id),
                'branch_name': stock.branch.name,
                'product_id': str(stock.product_id),
                'product_name': stock.product.name,
                'product_sku': stock.product.sku,
                'quantity_change': str(difference),
                'quantity_before': str(movement.quantity_before),
                'quantity_after': str(movement.quantity_after),
                'reference': movement.reference,
                'notes': movement.notes,
                'performed_by': movement.performed_by.username,
                'adjusted_at': movement.created_at.isoformat(),
            })
        return Response({'results': rows, 'count': len(rows), 'limit': 500})
