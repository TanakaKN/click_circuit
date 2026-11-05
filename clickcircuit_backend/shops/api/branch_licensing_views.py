from django.db import transaction, IntegrityError
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.views import APIView
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework import status
from accounts.api.permissions import IsPlatformAdmin
from accounts.models import AuditLog
from shops.models import Shop, Branch, BranchExpansionRequest


def payload(item):
    return {
        'id': str(item.id), 'shop_id': str(item.shop_id),
        'shop_name': item.shop.name, 'requested_limit': item.requested_limit,
        'reason': item.reason, 'status': item.status,
        'requested_by': item.requested_by.username,
        'reviewed_by': item.reviewed_by.username if item.reviewed_by_id else None,
        'review_note': item.review_note, 'created_at': item.created_at.isoformat(),
    }


def positive_limit(value):
    if isinstance(value, bool) or not isinstance(value, int) or value < 1 or value > 100000:
        return None
    return value


class OwnerBranchExpansionView(APIView):
    permission_classes = [IsAuthenticated]

    def _shop(self, request):
        if request.user.role != 'shopowner':
            return None
        qs = Shop.objects.filter(owner=request.user)
        return qs.first() if qs.count() == 1 else None

    def get(self, request):
        shop = self._shop(request)
        if not shop:
            return Response({'error': 'Exactly one owned shop is required.'}, status=403)
        return Response({
            'branch_count': Branch.objects.filter(shop=shop).count(),
            'branch_limit': shop.branch_limit,
            'requests': [payload(r) for r in BranchExpansionRequest.objects.filter(shop=shop).select_related('shop', 'requested_by', 'reviewed_by')[:50]],
        })

    def post(self, request):
        shop = self._shop(request)
        if not shop or shop.status != Shop.Status.ACTIVE:
            return Response({'error': 'An active, uniquely owned shop is required.'}, status=403)
        requested = positive_limit(request.data.get('requested_limit'))
        reason = request.data.get('reason', '')
        if requested is None or not isinstance(reason, str) or len(reason) > 2000:
            return Response({'error': 'Supply an integer requested_limit (1–100000) and a reason of at most 2000 characters.'}, status=400)
        try:
            with transaction.atomic():
                locked = Shop.objects.select_for_update().get(pk=shop.pk)
                if requested <= locked.branch_limit:
                    return Response({'error': 'Requested total must exceed your current allowance.'}, status=400)
                if BranchExpansionRequest.objects.filter(shop=locked, status='pending').exists():
                    return Response({'error': 'An expansion request is already pending.'}, status=409)
                item = BranchExpansionRequest.objects.create(shop=locked, requested_by=request.user, requested_limit=requested, reason=reason.strip())
                AuditLog.objects.create(actor=request.user, action='branch_expansion.requested', target_type='Shop', target_id=str(shop.pk), details={'requested_limit': requested, 'request_id': str(item.pk)})
        except IntegrityError:
            return Response({'error': 'An expansion request is already pending.'}, status=409)
        return Response({'message': 'Branch expansion request submitted.', 'request': payload(item)}, status=201)


class AdminBranchExpansionView(APIView):
    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        qs = BranchExpansionRequest.objects.select_related('shop', 'requested_by', 'reviewed_by')
        state = request.query_params.get('status')
        if state in ('pending', 'approved', 'rejected'):
            qs = qs.filter(status=state)
        return Response({'requests': [payload(item) for item in qs[:200]]})

    def patch(self, request):
        request_id = request.data.get('request_id')
        decision = request.data.get('decision')
        note = request.data.get('review_note', '')
        if decision not in ('approved', 'rejected') or not isinstance(note, str) or len(note) > 2000:
            return Response({'error': 'Provide request_id, decision (approved/rejected), and optional review_note.'}, status=400)
        with transaction.atomic():
            item = get_object_or_404(BranchExpansionRequest.objects.select_for_update(), pk=request_id)
            shop = Shop.objects.select_for_update().get(pk=item.shop_id)
            if item.status != 'pending':
                return Response({'error': 'Request has already been reviewed.'}, status=409)
            approved_limit = None
            if decision == 'approved':
                approved_limit = positive_limit(request.data.get('approved_limit', item.requested_limit))
                if approved_limit is None or approved_limit <= shop.branch_limit:
                    return Response({'error': 'Approved total must exceed the current allowance.'}, status=400)
                shop.branch_limit = approved_limit
                shop.save(update_fields=['branch_limit', 'updated_at'])
            item.status = decision
            item.reviewed_by = request.user
            item.reviewed_at = timezone.now()
            item.review_note = note.strip()
            item.save(update_fields=['status', 'reviewed_by', 'reviewed_at', 'review_note'])
            AuditLog.objects.create(actor=request.user, action='branch_expansion.' + decision, target_type='Shop', target_id=str(shop.pk), details={'request_id': str(item.pk), 'approved_limit': approved_limit, 'review_note': note})
        return Response({'request': payload(item), 'branch_limit': shop.branch_limit})


class AdminBranchAllowanceView(APIView):
    permission_classes = [IsPlatformAdmin]

    def get(self, request, shop_id):
        shop = get_object_or_404(Shop, pk=shop_id)
        return Response({'shop_id': str(shop.pk), 'branch_limit': shop.branch_limit, 'branch_count': Branch.objects.filter(shop=shop).count()})

    def patch(self, request, shop_id):
        limit = positive_limit(request.data.get('branch_limit'))
        if limit is None:
            return Response({'error': 'branch_limit must be an integer from 1 to 100000.'}, status=400)
        with transaction.atomic():
            shop = get_object_or_404(Shop.objects.select_for_update(), pk=shop_id)
            used = Branch.objects.filter(shop=shop).count()
            if limit < used:
                return Response({'error': 'Allowance cannot be less than the number of existing branches.', 'branch_count': used}, status=400)
            previous = shop.branch_limit
            shop.branch_limit = limit
            shop.save(update_fields=['branch_limit', 'updated_at'])
            AuditLog.objects.create(actor=request.user, action='branch_allowance.updated', target_type='Shop', target_id=str(shop.pk), details={'previous_limit': previous, 'new_limit': limit, 'branch_count': used})
        return Response({'shop_id': str(shop.pk), 'branch_limit': limit, 'branch_count': used})
