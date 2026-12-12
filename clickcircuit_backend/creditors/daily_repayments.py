"""Daily creditor collections, scoped to the authenticated user's shop/branch."""
from decimal import Decimal

from django.db.models import Count, Sum
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from creditors.models import CreditorPayment, CreditorPaymentReversal
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import (
    transaction_time_integrity,
    with_trusted_transaction_time,
)


def _money_text(value):
    return str(value.quantize(Decimal('0.01')))


class DailyCreditorRepaymentsView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        role = getattr(user, 'role', '')
        if role == 'shopowner':
            shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
            if shops.count() != 1:
                return Response({'detail': 'Your account must have exactly one active shop.'}, status=403)
            shop = shops.first()
            assigned_branch = None
        elif role in ('branchmanager', 'teller'):
            assignment = (BranchStaffAssignment.objects.select_related('branch', 'branch__shop')
                          .filter(user=user, status=BranchStaffAssignment.Status.ACTIVE,
                                  branch__status=Branch.Status.ACTIVE,
                                  branch__shop__status=Shop.Status.ACTIVE).first())
            if assignment is None:
                return Response({'detail': 'No active assigned branch found.'}, status=403)
            shop = assignment.branch.shop
            assigned_branch = assignment.branch
        else:
            return Response({'detail': 'Access denied.'}, status=403)

        branch_id = request.query_params.get('branch_id', '').strip()
        if assigned_branch is not None:
            if branch_id and branch_id != str(assigned_branch.id):
                return Response({'detail': 'You cannot view another branch.'}, status=403)
            branch_id = str(assigned_branch.id)
        elif branch_id:
            if not Branch.objects.filter(shop=shop, id=branch_id).exists():
                return Response({'detail': 'Invalid branch for this shop.'}, status=400)

        today = timezone.localdate()
        payment_history = with_trusted_transaction_time(
            CreditorPayment.objects.filter(creditor__shop=shop)
        )
        if branch_id:
            payment_history = payment_history.filter(branch_id=branch_id)
        payments = payment_history.filter(_trusted_transaction_at__date=today)
        totals = payments.aggregate(total=Sum('amount'), count=Count('id'))
        reversals = CreditorPaymentReversal.objects.filter(
            payment__creditor__shop=shop,
            occurred_at__date=today,
        )
        if branch_id:
            reversals = reversals.filter(payment__branch_id=branch_id)
        reversal_totals = reversals.aggregate(
            total=Sum('amount'), count=Count('id'),
        )
        reversal_total = reversal_totals['total'] or Decimal('0.00')
        cash_reversal_total = reversals.filter(
            payment__payment_method='cash',
        ).aggregate(total=Sum('amount'))['total'] or Decimal('0.00')
        by_branch = []
        if assigned_branch is None and not branch_id:
            branch_totals = {}
            for row in payments.values(
                'branch_id', 'branch__name',
            ).annotate(total=Sum('amount'), count=Count('id')).order_by():
                branch_totals[row['branch_id']] = {
                    'branch_id': row['branch_id'],
                    'branch_name': row['branch__name'],
                    'total_repayments': row['total'] or Decimal('0.00'),
                    'total_reversals': Decimal('0.00'),
                    'payment_count': row['count'],
                    'reversal_count': 0,
                }
            for row in reversals.values(
                'payment__branch_id', 'payment__branch__name',
            ).annotate(total=Sum('amount'), count=Count('id')).order_by():
                branch = branch_totals.setdefault(
                    row['payment__branch_id'],
                    {
                        'branch_id': row['payment__branch_id'],
                        'branch_name': row['payment__branch__name'],
                        'total_repayments': Decimal('0.00'),
                        'total_reversals': Decimal('0.00'),
                        'payment_count': 0,
                        'reversal_count': 0,
                    },
                )
                branch['total_reversals'] = row['total'] or Decimal('0.00')
                branch['reversal_count'] = row['count']
            by_branch = [
                {
                    'branch_id': str(row['branch_id']),
                    'branch_name': row['branch_name'],
                    'total_repayments': str(row['total_repayments']),
                    'total_reversals': _money_text(row['total_reversals']),
                    'net_repayments': _money_text(
                        row['total_repayments'] - row['total_reversals']
                    ),
                    'payment_count': row['payment_count'],
                    'reversal_count': row['reversal_count'],
                }
                for row in sorted(
                    branch_totals.values(),
                    key=lambda item: item['branch_name'],
                )
            ]
        return Response({
            'date': today.isoformat(), 'branch_id': branch_id or None,
            'total_repayments': str(totals['total'] or Decimal('0.00')),
            'total_reversals': _money_text(reversal_total),
            'net_repayments': _money_text(
                (totals['total'] or Decimal('0.00')) - reversal_total
            ),
            'cash_reversals_total': _money_text(cash_reversal_total),
            'cash_net_repayments': _money_text(
                (payments.filter(payment_method='cash').aggregate(
                    total=Sum('amount'),
                )['total'] or Decimal('0.00')) - cash_reversal_total
            ),
            'payment_count': totals['count'], 'by_branch': by_branch,
            'reversal_count': reversal_totals['count'],
            'transaction_time_integrity': transaction_time_integrity(
                payment_history
            ),
            'currency': 'USD',
        })
