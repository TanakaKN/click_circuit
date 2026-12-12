from decimal import Decimal

from django.db import transaction
from django.shortcuts import get_object_or_404
from rest_framework import serializers, status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import transaction_timestamps

from .models import CashOutCategory, CashOutEntry


def _shop_context(user):
    if user.role == "shopowner":
        shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
        if shops.count() != 1:
            raise PermissionDenied("Your account must have one active shop.")
        return shops.first(), None
    if user.role in ("branchmanager", "teller"):
        assignment = (
            BranchStaffAssignment.objects.filter(
                user=user,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
            )
            .select_related("branch", "branch__shop")
            .first()
        )
        if assignment is None:
            raise PermissionDenied("You do not have an active branch assignment.")
        return assignment.branch.shop, assignment.branch
    raise PermissionDenied("Your role cannot access cash-out records.")


class CashOutCategoryInputSerializer(serializers.Serializer):
    kind = serializers.ChoiceField(choices=CashOutCategory.Kind.choices)
    name = serializers.CharField(max_length=100, trim_whitespace=True)

    def validate_name(self, value):
        if not value:
            raise serializers.ValidationError("Enter a category name.")
        return value


class CashOutEntryInputSerializer(serializers.Serializer):
    client_event_id = serializers.UUIDField(required=False)
    client_created_at = serializers.DateTimeField(required=False)
    branch_id = serializers.UUIDField()
    category_id = serializers.UUIDField()
    amount = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.01"),
    )
    notes = serializers.CharField(required=False, allow_blank=True, default="")


class CashOutCategoryListCreateView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop, _branch = _shop_context(request.user)
        categories = CashOutCategory.objects.filter(shop=shop, active=True)
        return Response({
            "categories": [
                {
                    "id": str(item.id),
                    "kind": item.kind,
                    "name": item.name,
                }
                for item in categories
            ]
        })

    def post(self, request):
        if request.user.role != "shopowner":
            raise PermissionDenied("Only the shop owner can define cash-out categories.")
        shop, _branch = _shop_context(request.user)
        serializer = CashOutCategoryInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        category, created = CashOutCategory.objects.get_or_create(
            shop=shop,
            kind=serializer.validated_data["kind"],
            name=serializer.validated_data["name"],
        )
        AuditLog.objects.create(
            actor=request.user,
            action="cash_out_category.created" if created else "cash_out_category.reused",
            target_type="CashOutCategory",
            target_id=str(category.id),
            details={"kind": category.kind, "name": category.name},
        )
        return Response(
            {"id": str(category.id), "kind": category.kind, "name": category.name},
            status=status.HTTP_201_CREATED if created else status.HTTP_200_OK,
        )


class CashOutEntryCreateView(APIView):
    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request):
        shop, assigned_branch = _shop_context(request.user)
        serializer = CashOutEntryInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data
        branch = get_object_or_404(
            Branch.objects.filter(shop=shop, status=Branch.Status.ACTIVE),
            id=data["branch_id"],
        )
        if assigned_branch is not None and branch.id != assigned_branch.id:
            raise PermissionDenied("You can record cash-outs only at your assigned branch.")

        event_id = data.get("client_event_id")
        if event_id is not None:
            existing = CashOutEntry.objects.filter(client_event_id=event_id).first()
            if existing is not None:
                if (
                    existing.shop_id != shop.id
                    or existing.branch_id != branch.id
                    or existing.category_id != data["category_id"]
                    or existing.amount != data["amount"]
                    or existing.notes != data["notes"]
                ):
                    return Response(
                        {
                            "detail": (
                                "This request identifier was already used "
                                "with different cash-out details."
                            )
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                return Response({
                    "entry_id": str(existing.id),
                    "detail": "Already synchronized.",
                })

        category = get_object_or_404(
            CashOutCategory,
            id=data["category_id"],
            shop=shop,
            active=True,
        )
        with transaction.atomic():
            timestamps = transaction_timestamps(
                request.user,
                data.get("client_created_at"),
                branch=branch,
            )
            entry = CashOutEntry.objects.create(
                client_event_id=event_id,
                shop=shop,
                branch=branch,
                category=category,
                kind=category.kind,
                amount=data["amount"],
                notes=data["notes"],
                recorded_by=request.user,
                **timestamps,
            )
            AuditLog.objects.create(
                actor=request.user,
                action=f"cash_out.{entry.kind}.recorded",
                target_type="CashOutEntry",
                target_id=str(entry.id),
                details={
                    "branch_id": str(branch.id),
                    "category_id": str(category.id),
                    "amount": str(entry.amount),
                    "client_event_id": str(event_id) if event_id else None,
                },
            )
        return Response(
            {
                "entry_id": str(entry.id),
                "kind": entry.kind,
                "amount": str(entry.amount),
                "category": category.name,
                "client_created_at": entry.client_created_at,
                "server_accepted_at": entry.server_accepted_at,
            },
            status=status.HTTP_201_CREATED,
        )