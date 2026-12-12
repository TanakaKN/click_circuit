from math import ceil
from datetime import timedelta

from django.db import IntegrityError, transaction
from django.db.models import Case, IntegerField, Q, Value, When
from django.shortcuts import get_object_or_404
from django.utils import timezone

from rest_framework import status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView
from rest_framework.authtoken.models import Token

from accounts.api.permissions import IsPlatformAdmin
from accounts.models import AuditLog, User
from shops.models import (
    BranchStaffAssignment,
    Shop,
    ShopClosureRequest,
    ShopLifecycleEvent,
)


def _record_lifecycle_event(
    closure,
    event_type,
    actor,
    reason="",
    details=None,
    *,
    occurred_at,
):
    shop = closure.shop
    ShopLifecycleEvent.objects.create(
        request_id=str(closure.pk),
        shop_id=closure.shop_id_snapshot or str(closure.shop_id or ""),
        shop_name=shop.name if shop else closure.shop_name_snapshot,
        shop_code=shop.code if shop else closure.shop_code_snapshot,
        event_type=event_type,
        actor=actor,
        actor_username_snapshot=actor.username if actor else "",
        reason=reason,
        details=details or {},
        occurred_at=occurred_at,
    )


class OwnerClosureRequestView(APIView):
    permission_classes = [IsAuthenticated]

    def _owner_shop(self, user):
        if user.role != User.Role.SHOP_OWNER:
            return None
        shops = Shop.objects.filter(owner=user).order_by("created_at")
        return shops.first() if shops.count() == 1 else None

    def get(self, request):
        shop = self._owner_shop(request.user)
        if shop is None:
            if request.user.role == User.Role.SHOP_OWNER:
                closure = ShopClosureRequest.objects.filter(
                    requested_by=request.user,
                ).first()
                if closure is not None:
                    return Response(self._serialize(closure))
            return Response({"detail": "Shop owner access is required."}, status=403)
        closure = shop.closure_requests.first()
        return Response(self._serialize(closure))

    def post(self, request):
        shop = self._owner_shop(request.user)
        if shop is None:
            return Response({"detail": "Shop owner access is required."}, status=403)
        reason = request.data.get("reason")
        if not isinstance(reason, str) or not reason.strip():
            return Response({"reason": "A closure reason is required."}, status=400)
        reason = reason.strip()
        if len(reason) > 5000:
            return Response({"reason": "The reason cannot exceed 5000 characters."}, status=400)

        with transaction.atomic():
            shop = Shop.objects.select_for_update().get(pk=shop.pk)
            if shop.status != Shop.Status.ACTIVE:
                return Response({"detail": "This shop is not active."}, status=409)
            pending = shop.closure_requests.filter(
                status=ShopClosureRequest.Status.PENDING,
            ).first()
            if pending is not None:
                return Response(self._serialize(pending), status=200)
            try:
                with transaction.atomic():
                    closure = ShopClosureRequest.objects.create(
                        shop=shop,
                        requested_by=request.user,
                        reason=reason,
                    )
            except IntegrityError:
                closure = shop.closure_requests.get(
                    status=ShopClosureRequest.Status.PENDING,
                )
                return Response(self._serialize(closure), status=200)
            AuditLog.objects.create(
                actor=request.user,
                actor_username_snapshot=request.user.username,
                action="shop.closure_requested",
                target_type="Shop",
                target_id=str(shop.pk),
                details={"request_id": str(closure.pk), "reason": reason},
            )
            _record_lifecycle_event(
                closure,
                ShopLifecycleEvent.EventType.REQUESTED,
                request.user,
                reason,
                occurred_at=closure.requested_at,
            )
        return Response(self._serialize(closure), status=201)

    def patch(self, request):
        shop = self._owner_shop(request.user)
        if shop is None:
            return Response({"detail": "Shop owner access is required."}, status=403)
        if request.data.get("action") != "cancel":
            return Response({"action": "Only cancel is supported."}, status=400)
        with transaction.atomic():
            closure = get_object_or_404(
                ShopClosureRequest.objects.select_for_update(),
                shop=shop,
                status=ShopClosureRequest.Status.PENDING,
            )
            closure.status = ShopClosureRequest.Status.CANCELLED
            closure.decided_by = request.user
            closure.decided_at = timezone.now()
            closure.decision_reason = "Cancelled by the shop owner."
            closure.save(update_fields=[
                "status", "decided_by", "decided_at", "decision_reason",
                "updated_at",
            ])
            _record_lifecycle_event(
                closure,
                ShopLifecycleEvent.EventType.CANCELLED,
                request.user,
                closure.decision_reason,
                occurred_at=closure.decided_at,
            )
            AuditLog.objects.create(
                actor=request.user,
                actor_username_snapshot=request.user.username,
                action="shop.closure_cancelled",
                target_type="ShopClosureRequest",
                target_id=str(closure.pk),
                details={"shop_id": str(shop.pk)},
            )
        return Response(self._serialize(closure))

    @staticmethod
    def _serialize(closure):
        if closure is None:
            return {"request": None}
        return {
            "id": str(closure.pk),
            "shop_id": closure.shop_id_snapshot or str(closure.shop_id or ""),
            "shop_name": closure.shop_name_snapshot,
            "shop_code": closure.shop_code_snapshot,
            "status": closure.status,
            "reason": closure.reason,
            "requested_at": closure.requested_at.isoformat(),
            "requested_by_username": closure.requested_by_username_snapshot,
            "decided_at": (
                closure.decided_at.isoformat() if closure.decided_at else None
            ),
            "decision_reason": closure.decision_reason,
            "scheduled_deletion_at": (
                closure.scheduled_deletion_at.isoformat()
                if closure.scheduled_deletion_at
                else None
            ),
            "restored_at": (
                closure.restored_at.isoformat() if closure.restored_at else None
            ),
            "deletion_completed_at": (
                closure.deletion_completed_at.isoformat()
                if closure.deletion_completed_at
                else None
            ),
        }


class AdminClosureRequestsView(APIView):
    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        selected_status = request.query_params.get("status", "pending")
        allowed_statuses = {value for value, _label in ShopClosureRequest.Status.choices}
        if selected_status != "all" and selected_status not in allowed_statuses:
            return Response(
                {"status": "Choose a supported request status or all."},
                status=400,
            )

        requests = ShopClosureRequest.objects.select_related(
            "shop",
            "shop__owner",
            "requested_by",
            "decided_by",
            "restored_by",
        )
        if selected_status != "all":
            requests = requests.filter(status=selected_status)

        search = request.query_params.get("search", "").strip()
        if search:
            if len(search) > 200:
                return Response(
                    {"search": "Search text cannot exceed 200 characters."},
                    status=400,
                )
            requests = requests.filter(
                Q(shop__name__icontains=search)
                | Q(shop__code__icontains=search)
                | Q(shop__owner__username__icontains=search)
                | Q(requested_by__username__icontains=search)
                | Q(shop_name_snapshot__icontains=search)
                | Q(shop_code_snapshot__icontains=search)
                | Q(shop_owner_username_snapshot__icontains=search)
                | Q(reason__icontains=search)
            )

        requests = list(requests)
        now = timezone.now()
        event_map = {}
        for event in ShopLifecycleEvent.objects.filter(
            request_id__in=[str(closure.pk) for closure in requests],
        ).select_related("actor").annotate(
            _lifecycle_order=Case(
                When(
                    event_type=ShopLifecycleEvent.EventType.REQUESTED,
                    then=Value(0),
                ),
                When(
                    event_type__in=(
                        ShopLifecycleEvent.EventType.APPROVED,
                        ShopLifecycleEvent.EventType.REJECTED,
                        ShopLifecycleEvent.EventType.CANCELLED,
                    ),
                    then=Value(1),
                ),
                When(
                    event_type=ShopLifecycleEvent.EventType.RESTORED,
                    then=Value(2),
                ),
                When(
                    event_type=ShopLifecycleEvent.EventType.DELETED,
                    then=Value(3),
                ),
                default=Value(4),
                output_field=IntegerField(),
            )
        ).order_by("occurred_at", "_lifecycle_order", "id"):
            event_map.setdefault(event.request_id, []).append(
                {
                    "event_type": event.event_type,
                    "actor_username": (
                        event.actor.username
                        if event.actor_id
                        else event.actor_username_snapshot or "Unknown"
                    ),
                    "reason": event.reason,
                    "occurred_at": event.occurred_at.isoformat(),
                    "details": event.details,
                }
            )

        results = [
            {
                **OwnerClosureRequestView._serialize(closure),
                "shop_name": (
                    closure.shop.name if closure.shop else closure.shop_name_snapshot
                ),
                "shop_code": (
                    closure.shop.code if closure.shop else closure.shop_code_snapshot
                ),
                "shop_status": (
                    closure.shop.status
                    if closure.shop
                    else (
                        Shop.Status.CLOSED
                        if closure.status == ShopClosureRequest.Status.APPROVED
                        else closure.status
                    )
                ),
                "shop_owner_username": (
                    closure.shop.owner.username
                    if closure.shop
                    else closure.shop_owner_username_snapshot
                ),
                "shop_owner_name": (
                    closure.shop.owner.get_full_name() if closure.shop else ""
                ),
                "shop_owner_email": closure.shop.owner.email if closure.shop else "",
                "owner_username": (
                    closure.requested_by.username
                    if closure.requested_by_id
                    else closure.requested_by_username_snapshot
                ),
                "owner_email": (
                    closure.requested_by.email if closure.requested_by_id else ""
                ),
                "decided_by_username": (
                    closure.decided_by.username if closure.decided_by else None
                ),
                "decided_by_name": (
                    closure.decided_by.get_full_name()
                    if closure.decided_by
                    else None
                ),
                "restored_by_username": (
                    closure.restored_by.username if closure.restored_by else None
                ),
                "restoration_reason": closure.restoration_reason,
                "restored_at": (
                    closure.restored_at.isoformat()
                    if closure.restored_at
                    else None
                ),
                "remaining_days": (
                    max(
                        0,
                        ceil(
                            (
                                closure.scheduled_deletion_at - now
                            ).total_seconds()
                            / 86400
                        ),
                    )
                    if closure.scheduled_deletion_at
                    else None
                ),
                "history": event_map.get(str(closure.pk), []),
            }
            for closure in requests
        ]
        return Response({"count": len(results), "requests": results})


class AdminClosureDecisionView(APIView):
    permission_classes = [IsPlatformAdmin]

    def post(self, request, request_id):
        decision = request.data.get("decision")
        reason = request.data.get("reason", "")
        if decision not in (
            ShopClosureRequest.Status.APPROVED,
            ShopClosureRequest.Status.REJECTED,
            ShopClosureRequest.Status.RESTORED,
        ):
            return Response(
                {"decision": "Choose approved, rejected or restored."},
                status=400,
            )
        if not isinstance(reason, str) or len(reason) > 5000:
            return Response(
                {"reason": "Decision reason must be 5000 characters or fewer."},
                status=400,
            )
        if (
            decision
            in (
                ShopClosureRequest.Status.REJECTED,
                ShopClosureRequest.Status.RESTORED,
            )
            and not reason.strip()
        ):
            return Response(
                {"reason": "A reason is required for this decision."},
                status=400,
            )

        with transaction.atomic():
            closure = get_object_or_404(
                ShopClosureRequest.objects.select_for_update().select_related(
                    "shop"
                ),
                pk=request_id,
            )
            if decision == ShopClosureRequest.Status.RESTORED:
                if closure.status != ShopClosureRequest.Status.APPROVED:
                    return Response(
                        {
                            "detail": (
                                "Only an approved deactivation can be restored."
                            )
                        },
                        status=409,
                    )
                now = timezone.now()
                if (
                    closure.scheduled_deletion_at is not None
                    and now >= closure.scheduled_deletion_at
                ):
                    return Response(
                        {
                            "detail": (
                                "The restoration period has ended; this request "
                                "is no longer eligible for restoration."
                            )
                        },
                        status=409,
                    )
                if closure.shop_id is None:
                    return Response(
                        {"detail": "The shop no longer exists."},
                        status=409,
                    )
                shop = Shop.objects.select_for_update().get(pk=closure.shop_id)
                if shop.status != Shop.Status.CLOSED:
                    return Response(
                        {"detail": "The shop is not in the scheduled state."},
                        status=409,
                    )
                shop.status = Shop.Status.ACTIVE
                shop.save(update_fields=["status", "updated_at"])
                closure.status = ShopClosureRequest.Status.RESTORED
                closure.restored_at = now
                closure.restored_by = request.user
                closure.restoration_reason = reason.strip()
                closure.save(
                    update_fields=[
                        "status",
                        "restored_at",
                        "restored_by",
                        "restoration_reason",
                        "updated_at",
                    ]
                )
                event_type = ShopLifecycleEvent.EventType.RESTORED
                action = "shop.closure_restored"
            else:
                if closure.status != ShopClosureRequest.Status.PENDING:
                    return Response(
                        {"detail": "This closure request is no longer pending."},
                        status=409,
                    )
                if closure.shop_id is None:
                    return Response(
                        {"detail": "The shop no longer exists."},
                        status=409,
                    )
                shop = Shop.objects.select_for_update().get(pk=closure.shop_id)
                now = timezone.now()
                if decision == ShopClosureRequest.Status.APPROVED:
                    if shop.status != Shop.Status.ACTIVE:
                        return Response(
                            {"detail": "The shop is not active."},
                            status=409,
                        )
                    shop.status = Shop.Status.CLOSED
                    shop.save(update_fields=["status", "updated_at"])
                    closure.scheduled_deletion_at = now + timedelta(days=30)
                    user_ids = BranchStaffAssignment.objects.filter(
                        branch__shop=shop,
                    ).values_list("user_id", flat=True)
                    Token.objects.filter(user_id__in=user_ids).delete()
                    event_type = ShopLifecycleEvent.EventType.APPROVED
                    action = "shop.closure_approved"
                else:
                    event_type = ShopLifecycleEvent.EventType.REJECTED
                    action = "shop.closure_rejected"

                closure.status = decision
                closure.decided_by = request.user
                closure.decided_at = now
                closure.decision_reason = reason.strip()
                closure.save(
                    update_fields=[
                        "status",
                        "decided_by",
                        "decided_at",
                        "decision_reason",
                        "scheduled_deletion_at",
                        "updated_at",
                    ]
                )

            _record_lifecycle_event(
                closure,
                event_type,
                request.user,
                reason.strip(),
                {
                    "scheduled_deletion_at": (
                        closure.scheduled_deletion_at.isoformat()
                        if closure.scheduled_deletion_at
                        else None
                    )
                },
                occurred_at=(
                    closure.restored_at
                    if event_type == ShopLifecycleEvent.EventType.RESTORED
                    else closure.decided_at
                ),
            )
            AuditLog.objects.create(
                actor=request.user,
                actor_username_snapshot=request.user.username,
                action=action,
                target_type="ShopClosureRequest",
                target_id=str(closure.pk),
                details={
                    "shop_id": closure.shop_id_snapshot,
                    "shop_code": closure.shop_code_snapshot,
                    "decision_reason": (
                        closure.restoration_reason
                        if decision == ShopClosureRequest.Status.RESTORED
                        else closure.decision_reason
                    ),
                    "scheduled_deletion_at": (
                        closure.scheduled_deletion_at.isoformat()
                        if closure.scheduled_deletion_at
                        else None
                    ),
                },
            )
        return Response({
            **OwnerClosureRequestView._serialize(closure),
            "shop_status": shop.status if closure.shop_id else "deleted",
        })
