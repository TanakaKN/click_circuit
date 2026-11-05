from django.shortcuts import get_object_or_404
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView
from accounts.models import AuditLog
from shops.models import Branch, BranchStaffAssignment, BranchReceiptSettings, Shop


class BranchReceiptSettingsView(APIView):
    permission_classes = [IsAuthenticated]

    def _branch(self, user, branch_id):
        if user.role == 'shopowner':
            return get_object_or_404(Branch, id=branch_id, shop__owner=user,
                                     status=Branch.Status.ACTIVE, shop__status=Shop.Status.ACTIVE)
        assignment = get_object_or_404(
            BranchStaffAssignment.objects.select_related('branch'),
            user=user, branch_id=branch_id, status=BranchStaffAssignment.Status.ACTIVE,
            branch__status=Branch.Status.ACTIVE, branch__shop__status=Shop.Status.ACTIVE)
        return assignment.branch

    def get(self, request, branch_id):
        branch = self._branch(request.user, branch_id)
        settings, _ = BranchReceiptSettings.objects.get_or_create(branch=branch)
        return Response(settings.as_payload())

    def patch(self, request, branch_id):
        if request.user.role not in ('branchmanager', 'shopowner'):
            return Response({'detail': 'Only branch managers and shop owners may edit receipts.'}, status=403)
        branch = self._branch(request.user, branch_id)
        settings, _ = BranchReceiptSettings.objects.get_or_create(branch=branch)
        allowed = {'business_name': 200, 'branch_name': 200, 'phone_numbers': 200,
                   'address': 500, 'footer_message': 300}
        changes = {}
        for field, limit in allowed.items():
            if field in request.data:
                value = request.data[field]
                if not isinstance(value, str) or len(value.strip()) > limit:
                    return Response({field: f'Must be text of at most {limit} characters.'}, status=400)
                changes[field] = value.strip()
        if not changes:
            return Response({'detail': 'No receipt settings supplied.'}, status=400)
        before = {field: getattr(settings, field) for field in changes}
        for field, value in changes.items():
            setattr(settings, field, value)
        settings.save()
        AuditLog.objects.create(actor=request.user, action='receipt.settings_updated',
                                target_type='BranchReceiptSettings', target_id=str(settings.pk),
                                details={'branch_id': str(branch.id), 'before': before, 'after': changes})
        return Response(settings.as_payload())
