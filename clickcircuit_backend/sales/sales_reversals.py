"""Owner-only sales records, atomic full reversals and reversal reports.

All stock, creditor and cash effects are posted in one database transaction.
The original sale and line items are never deleted. Partial reversals are NOT
supported; credit sales with insufficient outstanding debt are declined.
"""
from datetime import date, timedelta
from decimal import Decimal
from uuid import UUID

from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from rest_framework import serializers, status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from creditors.models import Creditor, CreditTransaction
from inventory.models import BranchStock, StockMovement
from shops.models import Shop
from shops.operating_hours import (
    transaction_timestamps,
    transaction_time_integrity,
    transaction_time_source,
    with_trusted_transaction_time,
)

from .cash_book_models import CashAdjustment, CashCount
from .models import Sale
from .sales_reversal_models import SaleReversal

CENT = Decimal('0.01')


def money(value):
    return str((value or Decimal('0')).quantize(CENT))


def active_owner_shop(user):
    if getattr(user, 'role', None) != 'shopowner':
        return None
    shops = Shop.objects.filter(owner=user, status=Shop.Status.ACTIVE)
    if shops.count() != 1:
        return None
    return shops.first()


def date_filters(request):
    today = timezone.localdate()
    try:
        start = date.fromisoformat(request.query_params.get('start_date') or today.isoformat())
        end = date.fromisoformat(request.query_params.get('end_date') or today.isoformat())
    except ValueError:
        raise serializers.ValidationError({'detail': 'Dates must be YYYY-MM-DD.'})
    if start > end or end - start > timedelta(days=366):
        raise serializers.ValidationError({'detail': 'Select a valid period of 367 days or less.'})
    return start, end


def scoped_branch_id(request, shop):
    value = (request.query_params.get('branch_id') or '').strip()
    if not value:
        return None
    try:
        branch_id = UUID(value)
    except (ValueError, AttributeError, TypeError):
        raise serializers.ValidationError({'branch_id': 'Invalid branch ID.'})
    if not shop.branches.filter(id=branch_id).exists():
        raise serializers.ValidationError({'branch_id': 'Branch does not belong to your shop.'})
    return branch_id


def serialize_sale(sale):
    reversal = getattr(sale, 'reversal', None)
    return {
        'id': str(sale.pk),
        'receipt_number': sale.receipt_number,
        'branch_id': str(sale.branch_id),
        'branch_name': sale.branch.name,
        'cashier': sale.cashier.username,
        'created_at': sale._trusted_transaction_at.isoformat(),
        'occurred_at': sale.occurred_at.isoformat(),
        'client_created_at': (
            sale.client_created_at.isoformat()
            if sale.client_created_at else None
        ),
        'server_accepted_at': (
            sale.server_accepted_at.isoformat()
            if sale.server_accepted_at else None
        ),
        'timestamp_source': transaction_time_source(
            sale.client_created_at,
            sale.server_accepted_at,
            sale.created_at
            if sale.server_accepted_at is None
            else None,
        ),
        'payment_method': sale.payment_method,
        'status': 'reversed' if reversal is not None else sale.status,
        'total': money(sale.total),
        'amount_paid': money(sale.amount_paid),
        'change_given': money(sale.change_given),
        'creditor_name': sale.creditor.name if sale.creditor_id else None,
        'items': [{
            'product_id': str(item.product_id),
            'product_name': item.product_name,
            'sku': item.sku,
            'quantity': str(item.quantity),
            'unit_price': money(item.unit_price),
            'line_total': money(item.line_total),
        } for item in sale.items.all()],
        'reversal': ({
            'id': str(reversal.pk),
            'reversed_at': reversal.reversed_at.isoformat(),
            'reason': reversal.reason,
            'reversed_by': reversal.reversed_by.username,
        } if reversal else None),
    }


class SalesRecordsView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop = active_owner_shop(request.user)
        if shop is None:
            return Response({'detail': 'Only the active shop owner can view these records.'}, status=403)
        start, end = date_filters(request)
        branch_id = scoped_branch_id(request, shop)
        product_name = (request.query_params.get('product_name') or '').strip()
        if len(product_name) > 200:
            raise serializers.ValidationError({'product_name': 'Search is too long.'})
        method = (request.query_params.get('payment_method') or '').strip()
        if method not in ('', 'cash', 'credit'):
            raise serializers.ValidationError({'payment_method': 'Choose cash, credit or all.'})
        state = (request.query_params.get('status') or '').strip()
        if state not in ('', 'completed', 'reversed'):
            raise serializers.ValidationError({'status': 'Choose completed, reversed or all.'})
        try:
            page = int(request.query_params.get('page', '1'))
        except (TypeError, ValueError):
            page = 0
        if page < 1 or page > 100000:
            raise serializers.ValidationError({'page': 'Invalid page.'})
        page_size = 50
        sales = with_trusted_transaction_time(
            Sale.objects.filter(shop=shop)
        ).filter(_trusted_transaction_at__date__range=(start, end))
        if branch_id:
            sales = sales.filter(branch_id=branch_id)
        if method:
            sales = sales.filter(payment_method=method)
        if product_name:
            sales = sales.filter(items__product_name__icontains=product_name).distinct()
        if state == 'reversed':
            sales = sales.filter(reversal__isnull=False)
        elif state == 'completed':
            sales = sales.filter(status=Sale.Status.COMPLETED, reversal__isnull=True)
        total = sales.count()
        rows = (
            sales.select_related('branch', 'cashier', 'creditor', 'reversal__reversed_by')
            .prefetch_related('items')
            .order_by('-_trusted_transaction_at', '-pk')[(page - 1) * page_size:page * page_size]
        )
        return Response({
            'start_date': start.isoformat(), 'end_date': end.isoformat(),
            'count': total, 'page': page, 'page_size': page_size,
            'transaction_time_integrity': transaction_time_integrity(sales),
            'results': [serialize_sale(sale) for sale in rows],
        })


class SaleReverseInput(serializers.Serializer):
    reason = serializers.CharField(min_length=5, max_length=500, trim_whitespace=True)
    cash_refund_confirmed = serializers.BooleanField(default=False)


class SaleReverseView(APIView):
    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request, sale_id):
        shop = active_owner_shop(request.user)
        if shop is None:
            return Response({'detail': 'Only the active shop owner can reverse sales.'}, status=403)
        data_serializer = SaleReverseInput(data=request.data)
        data_serializer.is_valid(raise_exception=True)
        data = data_serializer.validated_data
        with transaction.atomic():
            sale = (
                Sale.objects.select_for_update()
                .select_related('branch', 'creditor')
                .filter(pk=sale_id, shop=shop)
                .first()
            )
            if sale is None:
                return Response({'detail': 'Sale not found in your shop.'}, status=404)
            accepted_at = transaction_timestamps(
                request.user,
                branch=(
                    sale.branch
                    if sale.payment_method == Sale.PaymentMethod.CASH
                    else None
                ),
            )["server_accepted_at"]
            if SaleReversal.objects.filter(sale=sale).exists() or sale.status == 'reversed':
                return Response({'detail': 'This sale has already been reversed.'}, status=409)
            if sale.status != Sale.Status.COMPLETED:
                return Response({'detail': 'Only completed sales can be reversed.'}, status=409)
            if sale.payment_method == Sale.PaymentMethod.CASH and not data['cash_refund_confirmed']:
                return Response({
                    'detail': 'Confirm that the cash refund has actually been given to the customer.'
                }, status=400)

            credit_return = None
            if sale.payment_method == Sale.PaymentMethod.CREDIT:
                if not sale.creditor_id:
                    return Response({'detail': 'Credit sale has no associated creditor.'}, status=409)
                creditor = Creditor.objects.select_for_update().get(pk=sale.creditor_id, shop=shop)
                # Credit repayments are held at account level, not individually
                # linked to sale items. A return that creates a negative debt
                # requires a separate refund/credit-note workflow.
                if creditor.outstanding_balance < sale.total:
                    return Response({
                        'detail': 'Cannot reverse this credit sale: the creditor has insufficient unpaid balance. Reconcile existing payments/refunds first; repayment history will not be deleted.'
                    }, status=409)
                available_types = {
                    str(key) for key, _ in CreditTransaction.TransactionType.choices
                }
                credit_return = next((kind for kind in ('sale_return', 'credit_adjustment')
                                      if kind in available_types), None)
                if credit_return is None:
                    return Response({
                        'detail': 'The installed creditors model has no supported debt-reducing transaction type. No reversal was applied.'
                    }, status=409)

            items = list(sale.items.all().order_by('product_id', 'pk'))
            if not items:
                return Response({'detail': 'Sale has no stock lines to reverse.'}, status=409)
            stock_by_product = {}
            # Lock stock in a stable order; preserves atomicity when concurrent
            # checkouts/transfers adjust the same products.
            for pid in sorted({item.product_id for item in items}, key=str):
                stock = (BranchStock.objects.select_for_update()
                         .filter(branch=sale.branch, product_id=pid).first())
                if stock is None:
                    return Response({
                        'detail': 'A sold product no longer has a branch stock record. Restore its record before reversing this sale.'
                    }, status=409)
                stock_by_product[pid] = stock

            reversed_at = accepted_at
            reversal = SaleReversal.objects.create(
                sale=sale, reason=data['reason'], reversed_by=request.user,
                cash_refund=sale.total if sale.payment_method == Sale.PaymentMethod.CASH else Decimal('0'),
                creditor_debit_reversed=sale.total if credit_return is not None else Decimal('0'),
            )
            changes = []
            for item in items:
                stock = stock_by_product[item.product_id]
                before = stock.quantity
                after = before + item.quantity
                stock.quantity = after
                stock.save(update_fields=['quantity', 'updated_at'])
                StockMovement.objects.create(
                    branch_stock=stock,
                    movement_type=StockMovement.MovementType.ADJUSTMENT,
                    quantity_change=item.quantity,
                    quantity_before=before,
                    quantity_after=after,
                    reference=sale.receipt_number,
                    notes=f'[SALE_REVERSAL] Stock reversed. {sale.receipt_number}. {data["reason"][:120]}',
                    performed_by=request.user,
                    server_accepted_at=accepted_at,
                )
                changes.append({
                    'product_id': str(item.product_id),
                    'product_name': item.product_name,
                    'quantity_returned': str(item.quantity),
                })

            if credit_return is not None:
                CreditTransaction.objects.create(
                    creditor=creditor, branch=sale.branch,
                    occurred_at=reversed_at,
                    transaction_type=credit_return,
                    amount=sale.total,
                    reference=sale.receipt_number,
                    description=f'Sale reversal {sale.receipt_number}: {data["reason"][:150]}',
                    recorded_by=request.user,
                    server_accepted_at=accepted_at,
                )
            elif sale.payment_method == Sale.PaymentMethod.CASH:
                # If a cash count was recorded *after* the original sale, the
                # sale proceeds were included in that physical count. Refunds
                # after that count must be posted as a new cash OUT movement.
                last_count = (
                    with_trusted_transaction_time(
                        CashCount.objects.filter(branch=sale.branch),
                        legacy_server_time_field='occurred_at',
                    )
                    .filter(_trusted_transaction_at__isnull=False)
                    .order_by('-_trusted_transaction_at', '-id')
                    .first()
                )
                sale_accepted_at = sale.server_accepted_at or sale.created_at
                if (
                    last_count is not None
                    and sale_accepted_at <= last_count._trusted_transaction_at
                ):
                    CashAdjustment.objects.create(
                        branch=sale.branch,
                        direction=CashAdjustment.Direction.OUT,
                        amount=sale.total,
                        reason=f'Cash refund, reversed sale {sale.receipt_number}',
                        recorded_by=request.user,
                        occurred_at=reversed_at,
                        server_accepted_at=accepted_at,
                    )
                # Otherwise the original post-count sale is excluded by
                # status=reversed, which nets the cash refund to zero.

            sale.status = 'reversed'
            sale.save(update_fields=['status'])
            AuditLog.objects.create(
                actor=request.user,
                action='sale.reversed',
                target_type='Sale', target_id=str(sale.id),
                details={
                    'reversal_id': str(reversal.id), 'receipt_number': sale.receipt_number,
                    'shop_id': str(shop.pk), 'branch_id': str(sale.branch_id),
                    'payment_method': sale.payment_method,
                    'total': money(sale.total), 'reason': data['reason'],
                    'cash_refund': money(reversal.cash_refund),
                    'debt_reversed': money(reversal.creditor_debit_reversed),
                    'stock_restored': changes,
                },
            )
        return Response({
            'message': 'Sale reversed. Stock, sales and applicable financial ledger updated.',
            'reversal_id': str(reversal.id),
            'sale_id': str(sale.pk),
            'cash_refund': money(reversal.cash_refund),
            'creditor_debit_reversed': money(reversal.creditor_debit_reversed),
        }, status=status.HTTP_201_CREATED)


class SalesReversalReportView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop = active_owner_shop(request.user)
        if shop is None:
            return Response({'detail': 'Only the active shop owner can view reversals.'}, status=403)
        start, end = date_filters(request)
        branch_id = scoped_branch_id(request, shop)
        name = (request.query_params.get('product_name') or '').strip()
        if len(name) > 200:
            raise serializers.ValidationError({'product_name': 'Search is too long.'})
        qs = SaleReversal.objects.filter(
            sale__shop=shop, reversed_at__date__range=(start, end),
        )
        if branch_id:
            qs = qs.filter(sale__branch_id=branch_id)
        if name:
            qs = qs.filter(sale__items__product_name__icontains=name).distinct()
        count = qs.count()
        qs = (qs.select_related('sale__branch', 'reversed_by', 'sale__creditor')
              .prefetch_related('sale__items')
              .order_by('-reversed_at', '-pk')[:500])
        return Response({
            'results': [{
                'id': str(r.pk),
                'sale_id': str(r.sale_id),
                'receipt_number': r.sale.receipt_number,
                'branch_name': r.sale.branch.name,
                'payment_method': r.sale.payment_method,
                'sale_total': money(r.sale.total),
                'cash_refund': money(r.cash_refund),
                'creditor_debit_reversed': money(r.creditor_debit_reversed),
                'reason': r.reason,
                'reversed_by': r.reversed_by.username,
                'reversed_at': r.reversed_at.isoformat(),
                'items': [{
                    'name': i.product_name, 'quantity': str(i.quantity),
                } for i in r.sale.items.all()],
            } for r in qs],
            'count': count, 'limit': 500,
        })
