"""Daily creditor collections, scoped to the authenticated user's shop/branch."""
from decimal import Decimal

from django.db.models import Count, Sum
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from creditors.models import CreditorPayment
from shops.models import Branch, BranchStaffAssignment, Shop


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
        payments = CreditorPayment.objects.filter(creditor__shop=shop, occurred_at__date=today)
        if branch_id:
            payments = payments.filter(branch_id=branch_id)
        totals = payments.aggregate(total=Sum('amount'), count=Count('id'))
        by_branch = []
        if assigned_branch is None and not branch_id:
            by_branch = [
                {'branch_id': str(row['branch_id']), 'branch_name': row['branch__name'],
                 'total_repayments': str(row['total'] or Decimal('0.00')),
                 'payment_count': row['count']}
                for row in payments.values('branch_id', 'branch__name').annotate(
                    total=Sum('amount'), count=Count('id')).order_by('branch__name')
            ]
        return Response({
            'date': today.isoformat(), 'branch_id': branch_id or None,
            'total_repayments': str(totals['total'] or Decimal('0.00')),
            'payment_count': totals['count'], 'by_branch': by_branch,
            'currency': 'USD',
        })
