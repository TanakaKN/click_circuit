"""Cash-on-hand reconciliation from owner counts and existing transaction data.

The reported amount is server-tracked, not a guarantee of physical cash: unsynced
mobile events, unentered transfers, and cash mistakes are not represented. An
owner should perform another physical cash count to reconcile discrepancies.
"""
from decimal import Decimal
from uuid import UUID

from django.db import transaction
from django.db.models import Sum
from django.utils import timezone
from rest_framework import serializers, status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from creditors.models import CreditorPayment
from shops.models import Branch, BranchStaffAssignment, Shop

from .cash_book_models import CashAdjustment, CashCount
from .models import CashOutEntry, Sale

ZERO = Decimal("0.00")


def _money(amount):
    return str((amount or ZERO).quantize(Decimal("0.01")))


def _sum_amount(queryset, field="amount"):
    return queryset.aggregate(total=Sum(field))["total"] or ZERO


def _shop_context(user):
    role = str(getattr(user, "role", "")).lower()
    if role == "shopowner":
        shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
        if shops.count() != 1:
            raise PermissionDenied("Your account must have exactly one active shop.")
        return shops.first(), None
    if role in ("branchmanager", "teller"):
        assignment = (
            BranchStaffAssignment.objects.select_related("branch", "branch__shop")
            .filter(
                user=user,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
            )
            .first()
        )
        if assignment is None:
            raise PermissionDenied("No active assigned branch found.")
        return assignment.branch.shop, assignment.branch
    raise PermissionDenied("Access denied.")


def _scoped_branches(shop, assigned_branch=None, branch_id=None):
    branches = Branch.objects.filter(shop=shop, status=Branch.Status.ACTIVE)
    if assigned_branch is not None:
        if branch_id and str(assigned_branch.id) != str(branch_id):
            raise PermissionDenied("You cannot view another branch's cash balance.")
        branches = branches.filter(pk=assigned_branch.pk)
    elif branch_id:
        try:
            branch_uuid = UUID(str(branch_id))
        except (ValueError, AttributeError, TypeError):
            raise serializers.ValidationError(
                {"branch_id": "Select a valid branch identifier."}
            )
        branches = branches.filter(pk=branch_uuid)
        if not branches.exists():
            raise serializers.ValidationError(
                {"branch_id": "Select an active branch belonging to your shop."}
            )
    return branches.order_by("name", "id")


def _branch_cash_position(branch, now=None):
    """Balance based on latest physical count plus post-count cash movements."""
    now = now or timezone.now()
    count = CashCount.objects.filter(
        branch=branch, occurred_at__lte=now
    ).order_by("-occurred_at", "-id").first()
    if count is None:
        return {
            "branch_id": str(branch.id),
            "branch_name": branch.name,
            "cash_available_now": None,
            "counted_cash": None,
            "last_cash_count_at": None,
            "cash_sales_since_count": None,
            "cash_repayments_since_count": None,
            "cash_outs_since_count": None,
            "cash_adjustments_net_since_count": None,
            "status": "not_counted",
        }

    start = count.occurred_at
    # The checkout's 'amount_paid' can include change given, so 'total' is
    # the cash that stays in the till for a cash sale.
    cash_sales = _sum_amount(
        Sale.objects.filter(
            branch=branch,
            status=Sale.Status.COMPLETED,
            payment_method=Sale.PaymentMethod.CASH,
            occurred_at__gt=start,
            occurred_at__lte=now,
        ), "total"
    )
    # Non-cash payments clear debt, but do not increase physical cash.
    cash_repayments = _sum_amount(
        CreditorPayment.objects.filter(
            branch=branch,
            creditor__shop=branch.shop,
            payment_method="cash",
            occurred_at__gt=start,
            occurred_at__lte=now,
        )
    )
    cash_outs = _sum_amount(
        CashOutEntry.objects.filter(
            branch=branch,
            shop=branch.shop,
            occurred_at__gt=start,
            occurred_at__lte=now,
        )
    )
    adjustments = CashAdjustment.objects.filter(
        branch=branch, occurred_at__gt=start, occurred_at__lte=now
    )
    adjustment_in = _sum_amount(
        adjustments.filter(direction=CashAdjustment.Direction.IN)
    )
    adjustment_out = _sum_amount(
        adjustments.filter(direction=CashAdjustment.Direction.OUT)
    )
    adjustment_net = adjustment_in - adjustment_out
    available = (
        count.amount + cash_sales + cash_repayments - cash_outs + adjustment_net
    )
    return {
        "branch_id": str(branch.id),
        "branch_name": branch.name,
        "cash_available_now": _money(available),
        "counted_cash": _money(count.amount),
        "last_cash_count_at": count.occurred_at.isoformat(),
        "cash_sales_since_count": _money(cash_sales),
        "cash_repayments_since_count": _money(cash_repayments),
        "cash_outs_since_count": _money(cash_outs),
        "cash_adjustments_net_since_count": _money(adjustment_net),
        "status": "tracked",
    }


def get_cash_available_summary(shop, branch=None, branch_id=None):
    """Return null unless *every* requested active branch has a cash count."""
    now = timezone.now()
    branches = list(_scoped_branches(shop, branch, branch_id))
    positions = [_branch_cash_position(item, now) for item in branches]
    uncounted = [row["branch_id"] for row in positions if row["status"] != "tracked"]
    if not positions:
        status_value = "no_active_branches"
        available = None
    elif uncounted:
        status_value = "not_counted" if len(uncounted) == len(positions) else "partial"
        available = None
    else:
        status_value = "tracked"
        available = _money(sum(
            (Decimal(row["cash_available_now"]) for row in positions), ZERO
        ))
    return {
        "cash_available_now": available,
        "cash_available_status": status_value,
        "cash_available_as_of": now.isoformat(),
        "cash_uncounted_branch_ids": uncounted,
        "cash_available_branches": positions,
    }


class CashBookInputSerializer(serializers.Serializer):
    action = serializers.ChoiceField(choices=("count", "adjust"))
    branch_id = serializers.UUIDField()
    amount = serializers.DecimalField(
        max_digits=14, decimal_places=2, min_value=ZERO
    )
    direction = serializers.ChoiceField(
        choices=CashAdjustment.Direction.choices, required=False
    )
    notes = serializers.CharField(required=False, allow_blank=True, max_length=500, default="")
    reason = serializers.CharField(required=False, allow_blank=True, max_length=300, default="")
    client_event_id = serializers.UUIDField(required=False)

    def validate(self, data):
        if data["action"] == "adjust":
            if data["amount"] <= ZERO:
                raise serializers.ValidationError({"amount": "Enter a positive amount."})
            if not data.get("direction"):
                raise serializers.ValidationError({"direction": "Choose cash in or cash out."})
            if not data.get("reason", "").strip():
                raise serializers.ValidationError({"reason": "Explain the cash adjustment."})
        return data


class CashBookView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop, assigned_branch = _shop_context(request.user)
        branch_id = request.query_params.get("branch_id", "").strip() or None
        result = get_cash_available_summary(shop, assigned_branch, branch_id)
        if branch_id or assigned_branch is not None:
            scoped = list(_scoped_branches(shop, assigned_branch, branch_id))
            if scoped:
                target = scoped[0]
                result["recent_cash_counts"] = [
                    {
                        "id": str(item.id),
                        "amount": _money(item.amount),
                        "occurred_at": item.occurred_at.isoformat(),
                        "notes": item.notes,
                    }
                    for item in CashCount.objects.filter(branch=target)[:10]
                ]
                result["recent_cash_adjustments"] = [
                    {
                        "id": str(item.id),
                        "direction": item.direction,
                        "amount": _money(item.amount),
                        "occurred_at": item.occurred_at.isoformat(),
                        "reason": item.reason,
                    }
                    for item in CashAdjustment.objects.filter(branch=target)[:20]
                ]
        result["currency"] = "USD"
        result["detail"] = (
            "Server-tracked cash position. Pending offline events and unrecorded "
            "physical cash movements are excluded."
        )
        return Response(result)

    @retry_sqlite_transaction
    def post(self, request):
        if str(getattr(request.user, "role", "")).lower() != "shopowner":
            raise PermissionDenied("Only the shop owner can record cash counts or adjustments.")
        shop, _ = _shop_context(request.user)
        serializer = CashBookInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data
        branch = _scoped_branches(shop, branch_id=data["branch_id"]).first()
        # The count/adjustment is immutable. Replaying a known event cannot
        # duplicate a cash movement, including if the original HTTP reply failed.
        event_id = data.get("client_event_id")
        with transaction.atomic():
            Branch.objects.select_for_update().get(pk=branch.pk)
            if data["action"] == "count":
                existing = (
                    CashCount.objects.filter(client_event_id=event_id).first()
                    if event_id is not None else None
                )
                if existing is not None:
                    if existing.branch_id != branch.id:
                        raise PermissionDenied("Event ID already belongs to another branch.")
                    return Response({"id": str(existing.id), "detail": "Already recorded."})
                entry = CashCount.objects.create(
                    branch=branch, amount=data["amount"],
                    recorded_by=request.user, notes=data["notes"],
                    client_event_id=event_id, occurred_at=timezone.now(),
                )
            else:
                existing = (
                    CashAdjustment.objects.filter(client_event_id=event_id).first()
                    if event_id is not None else None
                )
                if existing is not None:
                    if existing.branch_id != branch.id:
                        raise PermissionDenied("Event ID already belongs to another branch.")
                    return Response({"id": str(existing.id), "detail": "Already recorded."})
                entry = CashAdjustment.objects.create(
                    branch=branch, amount=data["amount"],
                    direction=data["direction"], reason=data["reason"].strip(),
                    recorded_by=request.user, client_event_id=event_id,
                    occurred_at=timezone.now(),
                )
            AuditLog.objects.create(
                actor=request.user,
                action="cash_book.count.recorded" if data["action"] == "count"
                else "cash_book.adjustment.recorded",
                target_type=entry.__class__.__name__,
                target_id=str(entry.pk),
                details={
                    "branch_id": str(branch.id),
                    "amount": _money(entry.amount),
                    "direction": getattr(entry, "direction", None),
                    "client_event_id": str(event_id) if event_id else None,
                },
            )
        return Response(
            {"id": str(entry.id), "action": data["action"],
             "cash_book": get_cash_available_summary(shop, branch_id=branch.id)},
            status=status.HTTP_201_CREATED,
        )
