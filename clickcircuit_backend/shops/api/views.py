
import re
import secrets
import string
from copy import copy

from django.contrib.auth import get_user_model
from django.core.exceptions import ValidationError
from django.core.validators import validate_email
from datetime import time
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.db import IntegrityError, transaction
from django.db.models import Sum
from django.shortcuts import get_object_or_404
from django.utils import timezone

from rest_framework import status
from rest_framework.authtoken.models import Token
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.api.permissions import IsPlatformAdmin
from accounts.models import AuditLog
from shops.models import (
    Branch,
    BranchStaffAssignment,
    BranchTransferRequest,
    DeletedBranchArchive,
    DeletedShopArchive,
    Shop,
    ShopClosureRequest,
)
from shops.operating_hours import operating_hours_denial, valid_operating_hours
from inventory.models import BranchStock, Product, StockMovement

from .serializers import ShopRegistrationSerializer


User = get_user_model()


def generate_temporary_password(length=16):
    """Generate a cryptographically secure temporary password."""
    alphabet = string.ascii_letters + string.digits + "!@#$%&*_-"

    while True:
        password = "".join(
            secrets.choice(alphabet) for _ in range(length)
        )

        if (
            any(char.islower() for char in password)
            and any(char.isupper() for char in password)
            and any(char.isdigit() for char in password)
            and any(char in "!@#$%&*_- " for char in password)
        ):
            return password


class ShopRegistrationView(APIView):
    permission_classes = [IsPlatformAdmin]

    def post(self, request):
        serializer = ShopRegistrationSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data

        temporary_password = generate_temporary_password()

        with transaction.atomic():
            owner = User(
                username=data["owner_username"],
                role=User.Role.SHOP_OWNER,
                must_change_password=True,
                is_active=True,
            )
            owner.set_password(temporary_password)
            owner.save()

            shop = Shop.objects.create(
                code=data["shop_code"],
                name=data["shop_name"],
                owner=owner,
                phone=data.get("phone", ""),
                email=data.get("email", ""),
                address=data.get("address", ""),
            )

            AuditLog.objects.create(
                actor=request.user,
                action="shop.registered",
                target_type="Shop",
                target_id=str(shop.id),
                details={
                    "shop_code": shop.code,
                    "shop_name": shop.name,
                    "owner_username": owner.username,
                    "status": shop.status,
                },
            )

        return Response(
            {
                "message": "Shop and owner account created successfully.",
                "shop": {
                    "id": str(shop.id),
                    "code": shop.code,
                    "name": shop.name,
                    "status": shop.status,
                },
                "owner": {
                    "username": owner.username,
                    "role": owner.role,
                    "must_change_password": owner.must_change_password,
                },
                "temporary_password": temporary_password,
                "password_notice": (
                    "Copy this temporary password securely. "
                    "It will not be displayed again by this endpoint."
                ),
            },
            status=status.HTTP_201_CREATED,
        )


class ShopListView(APIView):
    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        shops = Shop.objects.select_related("owner").all()

        results = [
            {
                "id": str(shop.id),
                "code": shop.code,
                "name": shop.name,
                "owner_username": shop.owner.username,
                "phone": shop.phone,
                "email": shop.email,
                "status": shop.status,
                "created_at": shop.created_at.isoformat(),
            }
            for shop in shops
        ]

        return Response(
            {
                "count": len(results),
                "shops": results,
            },
            status=status.HTTP_200_OK,
        )


class PlatformAdminDashboardSummaryView(APIView):
    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        shops = Shop.objects.all()
        users = User.objects.all()
        return Response(
            {
                "shops": {
                    "total": shops.count(),
                    "active": shops.filter(status=Shop.Status.ACTIVE).count(),
                    "suspended": shops.filter(
                        status=Shop.Status.SUSPENDED
                    ).count(),
                    "closed": shops.filter(status=Shop.Status.CLOSED).count(),
                },
                "users": {
                    "total": users.count(),
                    "active": users.filter(is_active=True).count(),
                    "inactive": users.filter(is_active=False).count(),
                },
                "deactivation_requests": {
                    "pending": ShopClosureRequest.objects.filter(
                        status=ShopClosureRequest.Status.PENDING
                    ).count(),
                },
                "pending_shop_registrations_supported": False,
            },
            status=status.HTTP_200_OK,
        )


class ShopOwnerDashboardView(APIView):
    """Return only shops belonging to the authenticated shop owner."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        if request.user.role != User.Role.SHOP_OWNER:
            return Response(
                {
                    "error": "Only shop owners can access this endpoint."
                },
                status=status.HTTP_403_FORBIDDEN,
            )

        shops = Shop.objects.filter(
            owner=request.user
        ).order_by("name")

        results = [
            {
                "id": str(shop.id),
                "code": shop.code,
                "name": shop.name,
                "phone": shop.phone,
                "email": shop.email,
                "address": shop.address,
                "status": shop.status,
                "created_at": shop.created_at.isoformat(),
            }
            for shop in shops
        ]

        return Response(
            {
                "username": request.user.username,
                "role": request.user.role,
                "shop_count": len(results),
                "shops": results,
            },
            status=status.HTTP_200_OK,
        )


class ShopSyncSettingsView(APIView):
    permission_classes = [IsAuthenticated]

    def _shop_for_user(self, user):
        if user.role == User.Role.SHOP_OWNER:
            shops = Shop.objects.filter(owner=user, status=Shop.Status.ACTIVE)
            return shops.first() if shops.count() == 1 else None
        if user.role in (User.Role.BRANCH_MANAGER, User.Role.TELLER):
            assignment = (
                BranchStaffAssignment.objects
                .filter(
                    user=user,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__status=Branch.Status.ACTIVE,
                    branch__shop__status=Shop.Status.ACTIVE,
                )
                .select_related("branch__shop")
                .first()
            )
            return assignment.branch.shop if assignment else None
        return None

    def get(self, request):
        shop = self._shop_for_user(request.user)
        if shop is None:
            return Response({"detail": "No active shop is assigned."}, status=403)
        return Response(self._settings_data(shop))

    def patch(self, request):
        if request.user.role != User.Role.SHOP_OWNER:
            return Response({"detail": "Only the shop owner can change sync settings."}, status=403)
        shop = self._shop_for_user(request.user)
        if shop is None:
            return Response({"detail": "No active shop is assigned."}, status=403)
        valid_intervals = {value for value, _label in Shop.SyncInterval.choices}
        updates = {}
        errors = {}

        if "sync_interval" in request.data:
            interval = request.data["sync_interval"]
            if not isinstance(interval, str) or interval not in valid_intervals:
                errors["sync_interval"] = "Select a supported sync interval."
            else:
                updates["sync_interval"] = interval

        if "operating_hours_enabled" in request.data:
            enabled = request.data["operating_hours_enabled"]
            if not isinstance(enabled, bool):
                errors["operating_hours_enabled"] = "Enter true or false."
            else:
                updates["operating_hours_enabled"] = enabled

        for field in ("opening_time", "closing_time"):
            if field not in request.data:
                continue
            try:
                value = time.fromisoformat(str(request.data[field]))
                if value.tzinfo is not None:
                    raise ValueError
                updates[field] = value
            except (TypeError, ValueError):
                errors[field] = "Enter a time in HH:MM format."

        if "operating_days" in request.data:
            days = request.data["operating_days"]
            if not isinstance(days, list):
                errors["operating_days"] = "Enter a list of weekdays from 0 to 6."
            else:
                updates["operating_days"] = days

        if "business_timezone" in request.data:
            zone = request.data["business_timezone"]
            try:
                if not isinstance(zone, str) or not zone.strip():
                    raise ZoneInfoNotFoundError
                ZoneInfo(zone)
                updates["business_timezone"] = zone
            except (ZoneInfoNotFoundError, ValueError):
                errors["business_timezone"] = "Select a valid IANA timezone."

        if errors:
            return Response(errors, status=400)
        if not updates:
            return Response(
                {"detail": "Provide at least one supported setting."},
                status=400,
            )

        opening = updates.get("opening_time", shop.opening_time)
        closing = updates.get("closing_time", shop.closing_time)
        days = updates.get("operating_days", shop.operating_days)
        enabled = updates.get(
            "operating_hours_enabled",
            shop.operating_hours_enabled,
        )
        if not isinstance(days, list) or not all(
            isinstance(day, int)
            and not isinstance(day, bool)
            and 0 <= day <= 6
            for day in days
        ) or len(days) != len(set(days)):
            return Response(
                {"operating_days": "Select unique weekdays from 0 to 6."},
                status=400,
            )
        if enabled and not valid_operating_hours(opening, closing, days):
            return Response(
                {
                    "operating_hours": (
                        "Set different opening and closing times and select "
                        "at least one valid operating day."
                    )
                },
                status=400,
            )
        with transaction.atomic():
            shop = Shop.objects.select_for_update().get(pk=shop.pk)
            now = timezone.now()
            shop_is_closed = (
                shop.operating_hours_enabled
                and operating_hours_denial(shop, now=now) is not None
            )
            if (
                updates.get("operating_hours_enabled") is False
                and shop_is_closed
            ):
                return Response(
                    {
                        "operating_hours_enabled": (
                            "Operating hours cannot be disabled while the shop "
                            "is closed. Configure the next opening period instead."
                        )
                    },
                    status=403,
                )
            if shop_is_closed:
                proposed_schedule = copy(shop)
                for field in (
                    "opening_time",
                    "closing_time",
                    "operating_days",
                    "business_timezone",
                ):
                    if field in updates:
                        setattr(proposed_schedule, field, updates[field])
                if operating_hours_denial(proposed_schedule, now=now) is None:
                    return Response(
                        {
                            "operating_hours": (
                                "A closed shop's schedule can be changed for "
                                "the next opening, but cannot be used to reopen "
                                "the current closed period."
                            )
                        },
                        status=403,
                    )
            for field, value in updates.items():
                setattr(shop, field, value)
            shop.save(update_fields=[*updates.keys(), "updated_at"])
        return Response(self._settings_data(shop))

    @staticmethod
    def _settings_data(shop):
        return {
            "sync_interval": shop.sync_interval,
            "operating_hours_enabled": shop.operating_hours_enabled,
            "opening_time": shop.opening_time.strftime("%H:%M"),
            "closing_time": shop.closing_time.strftime("%H:%M"),
            "operating_days": shop.operating_days,
            "business_timezone": shop.business_timezone,
        }


class ShopOwnerBranchListCreateView(APIView):
    """List and create branches under the authenticated owner's main shop."""

    permission_classes = [IsAuthenticated]

    def get_main_shop(self, request):
        if request.user.role != User.Role.SHOP_OWNER:
            return None, Response(
                {"error": "Only shop owners can manage branches."},
                status=status.HTTP_403_FORBIDDEN,
            )

        shops = Shop.objects.filter(owner=request.user)

        if shops.count() != 1:
            return None, Response(
                {
                    "error": (
                        "Branch management requires exactly one main shop. "
                        "Contact the platform administrator to resolve "
                        "your shop assignments."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        return shops.first(), None

    def get(self, request):
        shop, error_response = self.get_main_shop(request)

        if error_response:
            return error_response

        branches = Branch.objects.filter(shop=shop).order_by("name")

        results = [
            {
                "id": str(branch.id),
                "shop_id": str(shop.id),
                "shop_name": shop.name,
                "code": branch.code,
                "name": branch.name,
                "phone": branch.phone,
                "email": branch.email,
                "address": branch.address,
                "status": branch.status,
                "created_at": branch.created_at.isoformat(),
            }
            for branch in branches
        ]

        return Response(
            {
                "shop": {
                    "id": str(shop.id),
                    "code": shop.code,
                    "name": shop.name,
                },
                "branch_count": len(results),
                "branch_limit": shop.branch_limit,
                "remaining_branch_slots": max(0, shop.branch_limit - len(results)),
                "branches": results,
            },
            status=status.HTTP_200_OK,
        )

    def post(self, request):
        shop, error_response = self.get_main_shop(request)

        if error_response:
            return error_response

        if shop.status != Shop.Status.ACTIVE:
            return Response(
                {
                    "error": (
                        "Branches cannot be created because the main "
                        "shop is not active."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        code = str(request.data.get("code", "")).strip().lower()
        name = str(request.data.get("name", "")).strip()
        phone = str(request.data.get("phone", "")).strip()
        email = str(request.data.get("email", "")).strip()
        address = str(request.data.get("address", "")).strip()

        if not code or not name:
            return Response(
                {"error": "Both branch code and branch name are required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if len(code) > 50 or not re.fullmatch(
            r"[a-z0-9_-]+", code
        ):
            return Response(
                {
                    "error": (
                        "Branch code must be at most 50 characters and "
                        "contain only letters, numbers, hyphens or "
                        "underscores."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        if len(name) > 200:
            return Response(
                {"error": "Branch name cannot exceed 200 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if len(phone) > 30:
            return Response(
                {"error": "Phone number cannot exceed 30 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if email:
            try:
                validate_email(email)
            except ValidationError:
                return Response(
                    {"error": "Enter a valid email address."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        if len(address) > 10000:
            return Response(
                {"error": "Address is too long."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            with transaction.atomic():
                # Serialize concurrent branch creation against the parent shop.
                locked_shop = Shop.objects.select_for_update().get(pk=shop.pk)
                used = Branch.objects.filter(shop=locked_shop).count()
                if used >= locked_shop.branch_limit:
                    return Response({
                        "error": "Branch allowance reached. Request additional branches from the platform administrator.",
                        "branch_count": used,
                        "branch_limit": locked_shop.branch_limit,
                        "request_endpoint": "/api/shops/owners/branch-expansion-requests/",
                    }, status=status.HTTP_403_FORBIDDEN)
                branch = Branch.objects.create(
                    shop=shop,
                    code=code,
                    name=name,
                    phone=phone,
                    email=email,
                    address=address,
                )

                AuditLog.objects.create(
                    actor=request.user,
                    action="branch.created",
                    target_type="Branch",
                    target_id=str(branch.id),
                    details={
                        "branch_code": branch.code,
                        "branch_name": branch.name,
                        "shop_id": str(shop.id),
                        "shop_code": shop.code,
                    },
                )

        except IntegrityError:
            return Response(
                {
                    "error": (
                        "A branch with this code already exists "
                        "under your main shop."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        return Response(
            {
                "message": "Branch created successfully.",
                "branch": {
                    "id": str(branch.id),
                    "shop_id": str(shop.id),
                    "shop_name": shop.name,
                    "code": branch.code,
                    "name": branch.name,
                    "phone": branch.phone,
                    "email": branch.email,
                    "address": branch.address,
                    "status": branch.status,
                    "created_at": branch.created_at.isoformat(),
                },
            },
            status=status.HTTP_201_CREATED,
        )


class ShopOwnerBranchDetailView(APIView):
    """Allow a shop owner to edit details of their own branch."""

    permission_classes = [IsAuthenticated]

    def patch(self, request, branch_id):
        if request.user.role != User.Role.SHOP_OWNER:
            return Response(
                {"error": "Only shop owners can edit branches."},
                status=status.HTTP_403_FORBIDDEN,
            )

        shops = Shop.objects.filter(owner=request.user)

        if shops.count() != 1:
            return Response(
                {
                    "error": (
                        "Branch management requires exactly one main shop. "
                        "Contact the platform administrator to resolve "
                        "your shop assignments."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        shop = shops.first()

        if shop.status != Shop.Status.ACTIVE:
            return Response(
                {
                    "error": (
                        "Branches cannot be edited because the main "
                        "shop is not active."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        branch = get_object_or_404(
            Branch,
            id=branch_id,
            shop=shop,
        )

        if branch.status == Branch.Status.CLOSED:
            return Response(
                {"error": "A closed branch cannot be edited."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        allowed_fields = {"code", "name", "phone", "email", "address"}
        data = {}

        for field in allowed_fields:
            if field in request.data:
                value = request.data[field]

                if not isinstance(value, str):
                    return Response(
                        {"error": f"{field} must be text."},
                        status=status.HTTP_400_BAD_REQUEST,
                    )

                data[field] = value.strip()

        if not data:
            return Response(
                {"error": "Provide at least one branch detail to update."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if "code" in data:
            data["code"] = data["code"].lower()

            if (
                not data["code"]
                or len(data["code"]) > 50
                or not re.fullmatch(r"[a-z0-9_-]+", data["code"])
            ):
                return Response(
                    {
                        "error": (
                            "Branch code must be 1–50 characters and contain "
                            "only letters, numbers, hyphens or underscores."
                        )
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

            if Branch.objects.filter(
                shop=shop,
                code=data["code"],
            ).exclude(id=branch.id).exists():
                return Response(
                    {
                        "error": (
                            "A branch with this code already exists "
                            "under your main shop."
                        )
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

        if "name" in data and (
            not data["name"] or len(data["name"]) > 200
        ):
            return Response(
                {
                    "error": (
                        "Branch name is required and cannot exceed "
                        "200 characters."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        if "phone" in data and len(data["phone"]) > 30:
            return Response(
                {"error": "Phone number cannot exceed 30 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if "email" in data and data["email"]:
            try:
                validate_email(data["email"])
            except ValidationError:
                return Response(
                    {"error": "Enter a valid email address."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        if "address" in data and len(data["address"]) > 10000:
            return Response(
                {"error": "Address is too long."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        previous_values = {
            field: getattr(branch, field)
            for field in data
        }

        try:
            with transaction.atomic():
                for field, value in data.items():
                    setattr(branch, field, value)

                branch.save()

                AuditLog.objects.create(
                    actor=request.user,
                    action="branch.updated",
                    target_type="Branch",
                    target_id=str(branch.id),
                    details={
                        "shop_id": str(shop.id),
                        "branch_id": str(branch.id),
                        "previous_values": previous_values,
                        "updated_values": data,
                    },
                )

        except IntegrityError:
            return Response(
                {
                    "error": (
                        "A branch with this code already exists "
                        "under your main shop."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        return Response(
            {
                "message": "Branch details updated successfully.",
                "branch": {
                    "id": str(branch.id),
                    "shop_id": str(shop.id),
                    "shop_name": shop.name,
                    "code": branch.code,
                    "name": branch.name,
                    "phone": branch.phone,
                    "email": branch.email,
                    "address": branch.address,
                    "status": branch.status,
                    "created_at": branch.created_at.isoformat(),
                },
            },
            status=status.HTTP_200_OK,
        )


class ShopStatusView(APIView):
    permission_classes = [IsPlatformAdmin]

    def post(self, request, shop_id):
        new_status = request.data.get("status")

        allowed_statuses = {
            Shop.Status.ACTIVE,
            Shop.Status.SUSPENDED,
            Shop.Status.CLOSED,
        }

        if new_status not in allowed_statuses:
            return Response(
                {
                    "error": (
                        "Invalid status. Choose active, suspended, "
                        "or closed."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            shop = get_object_or_404(
                Shop.objects.select_for_update(),
                id=shop_id,
            )

            previous_status = shop.status

            if previous_status == new_status:
                return Response(
                    {
                        "message": "Shop already has this status.",
                        "shop_id": str(shop.id),
                        "status": shop.status,
                    },
                    status=status.HTTP_200_OK,
                )

            shop.status = new_status
            shop.save(update_fields=["status", "updated_at"])

            action = {
                Shop.Status.SUSPENDED: "shop.suspended",
                Shop.Status.ACTIVE: "shop.reactivated",
                Shop.Status.CLOSED: "shop.closed",
            }[new_status]

            AuditLog.objects.create(
                actor=request.user,
                action=action,
                target_type="Shop",
                target_id=str(shop.id),
                details={
                    "shop_code": shop.code,
                    "previous_status": previous_status,
                    "new_status": shop.status,
                },
            )

        return Response(
            {
                "message": "Shop status updated successfully.",
                "shop_id": str(shop.id),
                "shop_code": shop.code,
                "status": shop.status,
            },
            status=status.HTTP_200_OK,
        )


class ShopOwnerListView(APIView):
    """List shop owners for the platform administrator."""

    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        owners = User.objects.filter(
            role=User.Role.SHOP_OWNER
        ).order_by("username")

        results = []

        for owner in owners:
            shops = Shop.objects.filter(owner=owner)

            results.append(
                {
                    "id": owner.id,
                    "username": owner.username,
                    "is_active": owner.is_active,
                    "must_change_password": owner.must_change_password,
                    "shops": [
                        {
                            "id": str(shop.id),
                            "code": shop.code,
                            "name": shop.name,
                            "status": shop.status,
                        }
                        for shop in shops
                    ],
                }
            )

        return Response(
            {
                "count": len(results),
                "owners": results,
            },
            status=status.HTTP_200_OK,
        )


class ShopOwnerPasswordResetView(APIView):
    """Reset a shop owner's password and require a new password at login."""

    permission_classes = [IsPlatformAdmin]

    def post(self, request, owner_id):
        with transaction.atomic():
            owner = get_object_or_404(
                User.objects.select_for_update(),
                id=owner_id,
                role=User.Role.SHOP_OWNER,
            )

            temporary_password = generate_temporary_password()

            owner.set_password(temporary_password)
            owner.must_change_password = True
            owner.save(
                update_fields=["password", "must_change_password"]
            )

            Token.objects.filter(user=owner).delete()

            AuditLog.objects.create(
                actor=request.user,
                action="owner.password_reset",
                target_type="User",
                target_id=str(owner.id),
                details={
                    "owner_username": owner.username,
                    "shops": list(
                        Shop.objects.filter(owner=owner).values_list(
                            "code", flat=True
                        )
                    ),
                },
            )

        return Response(
            {
                "message": "Owner password reset successfully.",
                "owner": {
                    "id": owner.id,
                    "username": owner.username,
                    "must_change_password": True,
                },
                "temporary_password": temporary_password,
                "password_notice": (
                    "Copy this temporary password securely. "
                    "It will not be displayed again by this endpoint. "
                    "The owner must change it at their next login."
                ),
            },
            status=status.HTTP_200_OK,
        )


class ShopOwnerBranchStatusView(APIView):
    """Allow a shop owner to suspend, reactivate, or close their own branch."""

    permission_classes = [IsAuthenticated]

    def patch(self, request, branch_id):
        if request.user.role != User.Role.SHOP_OWNER:
            return Response(
                {"error": "Only shop owners can change branch status."},
                status=status.HTTP_403_FORBIDDEN,
            )

        shops = Shop.objects.filter(owner=request.user)

        if shops.count() != 1:
            return Response(
                {
                    "error": (
                        "Branch management requires exactly one main shop. "
                        "Contact the platform administrator to resolve "
                        "your shop assignments."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        shop = shops.first()

        if shop.status != Shop.Status.ACTIVE:
            return Response(
                {
                    "error": (
                        "Branch status cannot be changed because "
                        "your main shop is not active."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        branch = get_object_or_404(
            Branch,
            id=branch_id,
            shop=shop,
        )

        new_status = request.data.get("status")
        allowed_statuses = {
            Branch.Status.ACTIVE,
            Branch.Status.SUSPENDED,
            Branch.Status.CLOSED,
        }

        if new_status not in allowed_statuses:
            return Response(
                {
                    "error": (
                        "Status must be active, suspended, or closed."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        if branch.status == Branch.Status.CLOSED:
            return Response(
                {
                    "error": (
                        "A closed branch cannot be reactivated or changed. "
                        "Contact the platform administrator if this closure "
                        "needs to be reviewed."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        if new_status == branch.status:
            return Response(
                {
                    "message": "The branch already has this status.",
                    "branch_id": str(branch.id),
                    "status": branch.status,
                },
                status=status.HTTP_200_OK,
            )

        if new_status == Branch.Status.CLOSED:
            active_staff_count = BranchStaffAssignment.objects.filter(
                branch=branch,
                status=BranchStaffAssignment.Status.ACTIVE,
                user__is_active=True,
            ).count()

            if active_staff_count:
                return Response(
                    {
                        "error": (
                            "This branch cannot be closed while it has "
                            "active staff assignments. Reassign or "
                            "deactivate its staff first."
                        ),
                        "active_staff_count": active_staff_count,
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

        previous_status = branch.status

        with transaction.atomic():
            branch.status = new_status
            branch.save(update_fields=["status", "updated_at"])

            action_by_status = {
                Branch.Status.ACTIVE: "branch.reactivated",
                Branch.Status.SUSPENDED: "branch.suspended",
                Branch.Status.CLOSED: "branch.closed",
            }

            AuditLog.objects.create(
                actor=request.user,
                action=action_by_status[new_status],
                target_type="Branch",
                target_id=str(branch.id),
                details={
                    "branch_code": branch.code,
                    "branch_name": branch.name,
                    "shop_id": str(shop.id),
                    "previous_status": previous_status,
                    "new_status": new_status,
                },
            )

        return Response(
            {
                "message": "Branch status updated successfully.",
                "branch": {
                    "id": str(branch.id),
                    "shop_id": str(shop.id),
                    "code": branch.code,
                    "name": branch.name,
                    "status": branch.status,
                },
            },
            status=status.HTTP_200_OK,
        )


class ShopOwnerBranchDeleteView(APIView):
    """
    Permanently delete a branch owned by the authenticated shop owner,
    after preserving a summary in DeletedBranchArchive.

    The shop and its product catalogue are deliberately retained.
    """

    permission_classes = [IsAuthenticated]

    def delete(self, request, branch_id):
        if request.user.role != User.Role.SHOP_OWNER:
            return Response(
                {"error": "Only shop owners can permanently delete branches."},
                status=status.HTTP_403_FORBIDDEN,
            )

        reason = request.data.get("reason", "")
        if not isinstance(reason, str) or not reason.strip():
            return Response(
                {"error": "A deletion reason is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        reason = reason.strip()
        if len(reason) > 5000:
            return Response(
                {"error": "The deletion reason cannot exceed 5000 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            shops = Shop.objects.select_for_update().filter(owner=request.user)

            if shops.count() != 1:
                return Response(
                    {
                        "error": (
                            "Branch deletion requires exactly one main shop. "
                            "Contact the platform administrator to resolve "
                            "your shop assignments."
                        )
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

            shop = shops.first()
            branch = get_object_or_404(
                Branch.objects.select_for_update().select_related("shop"),
                id=branch_id,
                shop=shop,
            )

            # Capture branch-specific figures before deleting operational rows.
            assignments = BranchStaffAssignment.objects.filter(branch=branch)
            employee_count = assignments.values("user_id").distinct().count()
            if employee_count:
                return Response(
                    {
                        "error": (
                            "Reassign staff before deleting this branch so "
                            "their accounts remain linked to the shop."
                        )
                    },
                    status=status.HTTP_409_CONFLICT,
                )

            stock_rows = BranchStock.objects.filter(branch=branch)
            product_count = stock_rows.values("product_id").distinct().count()
            stock_quantity_total = stock_rows.aggregate(
                total=Sum("quantity")
            )["total"] or 0

            movement_summary = {
                "movement_count": StockMovement.objects.filter(
                    branch_stock__branch=branch
                ).count(),
                "movement_types": {},
            }
            for movement_type, _label in StockMovement.MovementType.choices:
                movement_summary["movement_types"][movement_type] = (
                    StockMovement.objects.filter(
                        branch_stock__branch=branch,
                        movement_type=movement_type,
                    ).count()
                )

            branch_snapshot = {
                "branch_id": str(branch.id),
                "branch_code": branch.code,
                "branch_name": branch.name,
                "branch_status": branch.status,
                "shop_id": str(shop.id),
                "shop_code": shop.code,
                "shop_name": shop.name,
                "phone": branch.phone,
                "email": branch.email,
                "address": branch.address,
                "employee_count": employee_count,
                "product_count": product_count,
                "stock_quantity_total": str(stock_quantity_total),
                "stock_movements": movement_summary,
                "created_at": (
                    branch.created_at.isoformat()
                    if branch.created_at
                    else None
                ),
                "deleted_at_note": (
                    "The archive record's deleted_at field stores the "
                    "actual deletion timestamp."
                ),
                "sales_total": None,
                "sales_total_note": (
                    "Unavailable because sales functionality is not yet "
                    "implemented."
                ),
            }

            DeletedBranchArchive.objects.create(
                original_branch_id=str(branch.id),
                branch_code=branch.code,
                branch_name=branch.name,
                original_shop_id=str(shop.id),
                shop_code=shop.code,
                shop_name=shop.name,
                original_created_at=branch.created_at,
                deleted_by_username=request.user.username,
                deletion_reason=reason,
                employee_count=employee_count,
                product_count=product_count,
                stock_quantity_total=stock_quantity_total,
                sales_total=None,
                summary=branch_snapshot,
            )

            branch_id_text = str(branch.id)
            branch_code = branch.code
            branch_name = branch.name
            shop_id_text = str(shop.id)

            # These rows reference the branch with PROTECT and are operational
            # records. The archive and audit log are retained separately.
            StockMovement.objects.filter(
                branch_stock__branch=branch
            ).delete()
            stock_rows.delete()
            assignments.delete()
            BranchTransferRequest.objects.filter(
                current_branch=branch
            ).delete()
            BranchTransferRequest.objects.filter(
                destination_branch=branch
            ).delete()

            AuditLog.objects.create(
                actor=request.user,
                actor_username_snapshot=request.user.username,
                action="branch.permanently_deleted",
                target_type="Branch",
                target_id=branch_id_text,
                details={
                    "branch_code": branch_code,
                    "branch_name": branch_name,
                    "shop_id": shop_id_text,
                    "shop_code": shop.code,
                    "shop_name": shop.name,
                    "deletion_reason": reason,
                    "archive_created": True,
                    "employee_count": employee_count,
                    "product_count": product_count,
                    "stock_quantity_total": str(stock_quantity_total),
                    "stock_movements": movement_summary,
                },
            )

            branch.delete()

        return Response(
            {
                "message": "Branch permanently deleted and archived.",
                "deleted_branch": {
                    "id": branch_id_text,
                    "code": branch_code,
                    "name": branch_name,
                    "shop_id": shop_id_text,
                    "archive_created": True,
                    "employee_count": employee_count,
                    "product_count": product_count,
                    "stock_quantity_total": str(stock_quantity_total),
                    "sales_total": None,
                },
            },
            status=status.HTTP_200_OK,
        )



class DeletedBranchArchiveListView(APIView):
    """List archived branches for the platform administrator."""

    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        archives = DeletedBranchArchive.objects.all().order_by("-deleted_at")

        results = [
            {
                "id": str(archive.id),
                "original_branch_id": archive.original_branch_id,
                "branch_code": archive.branch_code,
                "branch_name": archive.branch_name,
                "original_shop_id": archive.original_shop_id,
                "shop_code": archive.shop_code,
                "shop_name": archive.shop_name,
                "original_created_at": (
                    archive.original_created_at.isoformat()
                    if archive.original_created_at
                    else None
                ),
                "deleted_at": (
                    archive.deleted_at.isoformat()
                    if archive.deleted_at
                    else None
                ),
                "deleted_by_username": archive.deleted_by_username,
                "deletion_reason": archive.deletion_reason,
                "employee_count": archive.employee_count,
                "product_count": archive.product_count,
                "stock_quantity_total": str(
                    archive.stock_quantity_total
                ),
                "sales_total": (
                    str(archive.sales_total)
                    if archive.sales_total is not None
                    else None
                ),
                "summary": archive.summary,
            }
            for archive in archives
        ]

        return Response(
            {
                "count": len(results),
                "archives": results,
            },
            status=status.HTTP_200_OK,
        )


class DeletedShopArchiveListView(APIView):
    """List archived shops for the platform administrator."""

    permission_classes = [IsPlatformAdmin]

    def get(self, request):
        archives = DeletedShopArchive.objects.all().order_by("-deleted_at")

        results = [
            {
                "id": str(archive.id),
                "original_shop_id": archive.original_shop_id,
                "shop_code": archive.shop_code,
                "shop_name": archive.shop_name,
                "owner_username": archive.owner_username,
                "owner_display_name": archive.owner_display_name,
                "original_created_at": (
                    archive.original_created_at.isoformat()
                    if archive.original_created_at
                    else None
                ),
                "deleted_at": (
                    archive.deleted_at.isoformat()
                    if archive.deleted_at
                    else None
                ),
                "deleted_by_username": archive.deleted_by_username,
                "deletion_reason": archive.deletion_reason,
                "branch_count": archive.branch_count,
                "employee_count": archive.employee_count,
                "product_count": archive.product_count,
                "stock_quantity_total": str(
                    archive.stock_quantity_total
                ),
                "sales_total": (
                    str(archive.sales_total)
                    if archive.sales_total is not None
                    else None
                ),
                "summary": archive.summary,
            }
            for archive in archives
        ]

        return Response(
            {
                "count": len(results),
                "archives": results,
            },
            status=status.HTTP_200_OK,
        )
