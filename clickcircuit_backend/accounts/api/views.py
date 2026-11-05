
import secrets
import string

from django.contrib.auth import authenticate, get_user_model
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError
from django.db import transaction
from django.shortcuts import get_object_or_404
from rest_framework import status
from rest_framework.authentication import TokenAuthentication
from rest_framework.authtoken.models import Token
from rest_framework.permissions import AllowAny, IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from shops.models import Branch, BranchStaffAssignment, Shop
from accounts.models import AuditLog
from .serializers import (
    FirstPasswordChangeSerializer,
    LoginSerializer,
    StaffCreateSerializer,
)

User = get_user_model()


def generate_temporary_password(length=12):
    alphabet = string.ascii_letters + string.digits + "!@#$%"
    return "".join(secrets.choice(alphabet) for _ in range(length))


class LoginView(APIView):
    permission_classes = [AllowAny]

    def post(self, request):
        serializer = LoginSerializer(
            data=request.data,
            context={"request": request},
        )
        serializer.is_valid(raise_exception=True)
        user = serializer.validated_data["user"]

        token, _ = Token.objects.get_or_create(user=user)

        return Response({
            "message": "Login successful.",
            "token": token.key,
            "user": {
                "id": user.pk,
                "username": user.username,
                "first_name": user.first_name,
                "last_name": user.last_name,
                "role": user.role,
                "must_change_password": user.must_change_password,
            },
        })


class FirstPasswordChangeView(APIView):
    permission_classes = [AllowAny]

    def post(self, request):
        serializer = FirstPasswordChangeSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)

        user = serializer.validated_data["user"]
        user.set_password(serializer.validated_data["new_password"])
        user.must_change_password = False
        user.save(update_fields=["password", "must_change_password"])

        # Invalidate existing tokens so the user must log in again.
        Token.objects.filter(user=user).delete()

        return Response({
            "message": "Password changed successfully. Please log in again."
        })


class AccountUsernameChangeView(APIView):
    """Allow an authenticated user to change their own username."""

    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def post(self, request):
        user = request.user
        new_username = str(request.data.get("username", "")).strip()
        current_password = request.data.get("current_password", "")

        if not new_username:
            return Response(
                {"username": "A new username is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not current_password or not user.check_password(current_password):
            return Response(
                {"current_password": "Your current password is incorrect."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if new_username == user.username:
            return Response(
                {"username": "That is already your current username."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if User.objects.filter(username__iexact=new_username).exclude(pk=user.pk).exists():
            return Response(
                {"username": "That username is already in use."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        old_username = user.username
        user.username = new_username

        try:
            user.full_clean(
                validate_unique=False,
                validate_constraints=False,
            )
        except ValidationError as exc:
            return Response(
                {"username": exc.messages},
                status=status.HTTP_400_BAD_REQUEST,
            )

        user.save(update_fields=["username"])

        AuditLog.objects.create(
            actor=user,
            actor_username_snapshot=old_username,
            action="account.username_changed",
            target_type="User",
            target_id=str(user.pk),
            details={
                "old_username": old_username,
                "new_username": new_username,
            },
        )

        return Response(
            {
                "message": "Username changed successfully.",
                "username": user.username,
            },
            status=status.HTTP_200_OK,
        )


class AccountPasswordChangeView(APIView):
    """Allow an authenticated user to change their own password."""

    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def post(self, request):
        user = request.user
        current_password = request.data.get("current_password", "")
        new_password = request.data.get("new_password", "")
        confirm_password = request.data.get("confirm_password", "")

        if not current_password or not user.check_password(current_password):
            return Response(
                {"current_password": "Your current password is incorrect."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not new_password:
            return Response(
                {"new_password": "A new password is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if new_password != confirm_password:
            return Response(
                {"confirm_password": "The password confirmation does not match."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            validate_password(new_password, user=user)
        except ValidationError as exc:
            return Response(
                {"new_password": exc.messages},
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            user.set_password(new_password)
            user.must_change_password = False
            user.save(update_fields=["password", "must_change_password"])

            AuditLog.objects.create(
                actor=user,
                actor_username_snapshot=user.username,
                action="account.password_changed",
                target_type="User",
                target_id=str(user.pk),
                details={"username": user.username},
            )

            # Require a fresh login on every device after a password change.
            Token.objects.filter(user=user).delete()

        return Response(
            {
                "message": "Password changed successfully. Please sign in again.",
                "requires_login": True,
            },
            status=status.HTTP_200_OK,
        )


class CurrentUserView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user

        response_data = {
            "id": user.pk,
            "username": user.username,
            "first_name": user.first_name,
            "last_name": user.last_name,
            "email": user.email,
            "role": user.role,
            "must_change_password": user.must_change_password,
        }

        # Branch managers and tellers are assigned to branches through
        # BranchStaffAssignment, not directly on the User model.
        if user.role in [User.Role.BRANCH_MANAGER, User.Role.TELLER]:
            assignment = (
                BranchStaffAssignment.objects.select_related(
                    "branch",
                    "branch__shop",
                )
                .filter(
                    user=user,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__status=Branch.Status.ACTIVE,
                    branch__shop__status=Shop.Status.ACTIVE,
                )
                .first()
            )

            if assignment is not None:
                response_data.update({
                    "branch_id": str(assignment.branch_id),
                    "branch_name": assignment.branch.name,
                    "shop_id": str(assignment.branch.shop_id),
                    "shop_name": assignment.branch.shop.name,
                })
            else:
                response_data.update({
                    "branch_id": None,
                    "branch_name": None,
                    "shop_id": None,
                    "shop_name": None,
                })

        return Response(response_data)

class PlatformAdminCheckView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def get(self, request):
        return Response({
            "is_platform_admin": (
                request.user.role == User.Role.PLATFORM_ADMIN
            )
        })


class AuditLogListView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user

        if user.role == User.Role.PLATFORM_ADMIN:
            logs = AuditLog.objects.select_related("actor").all()

        elif user.role == User.Role.SHOP_OWNER:
            logs = AuditLog.objects.select_related("actor").filter(
                actor__role__in=[
                    User.Role.SHOP_OWNER,
                    User.Role.BRANCH_MANAGER,
                    User.Role.TELLER,
                ]
            )

        else:
            return Response(
                {"detail": "You are not permitted to view audit logs."},
                status=status.HTTP_403_FORBIDDEN,
            )

        logs = logs[:200]

        return Response([
            {
                "id": log.pk,
                "actor": (
                    log.actor.username
                    if log.actor_id
                    else log.actor_username_snapshot or "Deleted account"
                ),
                "actor_username": (
                    log.actor.username
                    if log.actor_id
                    else log.actor_username_snapshot or "Deleted account"
                ),
                "action": log.action,
                "target_type": log.target_type,
                "target_id": log.target_id,
                "details": log.details,
                "created_at": log.created_at,
            }
            for log in logs
        ])


class StaffListCreateView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user

        if user.role == User.Role.SHOP_OWNER:
            assignments = BranchStaffAssignment.objects.select_related(
                "user", "branch", "branch__shop"
            ).filter(
                branch__shop__owner=user,
                branch__shop__status=Shop.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                status=BranchStaffAssignment.Status.ACTIVE,
                user__role__in=[
                    User.Role.BRANCH_MANAGER,
                    User.Role.TELLER,
                ],
            )

        elif user.role == User.Role.BRANCH_MANAGER:
            manager_assignment = (
                BranchStaffAssignment.objects.select_related(
                    "branch", "branch__shop"
                ).filter(
                    user=user,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__status=Branch.Status.ACTIVE,
                    branch__shop__status=Shop.Status.ACTIVE,
                ).first()
            )

            if manager_assignment is None:
                return Response(
                    {"detail": "You do not have an active branch assignment."},
                    status=status.HTTP_403_FORBIDDEN,
                )

            assignments = BranchStaffAssignment.objects.select_related(
                "user", "branch", "branch__shop"
            ).filter(
                branch=manager_assignment.branch,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
                user__role=User.Role.TELLER,
            )

        else:
            return Response(
                {"detail": "You are not permitted to view staff."},
                status=status.HTTP_403_FORBIDDEN,
            )

        return Response([
            {
                "id": assignment.user.pk,
                "username": assignment.user.username,
                "first_name": assignment.user.first_name,
                "last_name": assignment.user.last_name,
                "email": assignment.user.email,
                "role": assignment.user.role,
                "branch_id": str(assignment.branch_id),
                "branch_name": assignment.branch.name,
                "must_change_password": assignment.user.must_change_password,
            }
            for assignment in assignments
        ])

    def post(self, request):
        if request.user.role not in [
            User.Role.SHOP_OWNER,
            User.Role.BRANCH_MANAGER,
        ]:
            return Response(
                {"detail": "You are not permitted to create staff."},
                status=status.HTTP_403_FORBIDDEN,
            )

        if (request.user.role == User.Role.BRANCH_MANAGER
                and request.data.get("role") != User.Role.TELLER):
            return Response(
                {"detail": "Branch managers can create teller accounts only."},
                status=status.HTTP_403_FORBIDDEN,
            )

        serializer = StaffCreateSerializer(
            data=request.data,
            context={"request": request},
        )
        serializer.is_valid(raise_exception=True)

        data = serializer.validated_data
        temporary_password = generate_temporary_password()

        with transaction.atomic():
            staff_user = User(
                username=data["username"],
                first_name=data.get("first_name", ""),
                last_name=data.get("last_name", ""),
                email=data.get("email", ""),
                role=data["role"],
                must_change_password=True,
                is_active=True,
            )
            staff_user.set_password(temporary_password)
            staff_user.save()

            assignment = BranchStaffAssignment.objects.create(
                user=staff_user,
                branch=data["branch"],
                status=BranchStaffAssignment.Status.ACTIVE,
            )

            AuditLog.objects.create(
                actor=request.user,
                action="staff.created",
                target_type="User",
                target_id=str(staff_user.pk),
                details={
                    "username": staff_user.username,
                    "role": staff_user.role,
                    "branch_id": str(assignment.branch_id),
                },
            )

        return Response(
            {
                "message": "Staff account created successfully.",
                "staff": {
                    "id": staff_user.pk,
                    "username": staff_user.username,
                    "role": staff_user.role,
                    "branch_id": str(assignment.branch_id),
                    "branch_name": assignment.branch.name,
                    "must_change_password": True,
                },
                "temporary_password": temporary_password,
            },
            status=status.HTTP_201_CREATED,
        )


class StaffPasswordResetView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def post(self, request, user_id):
        actor = request.user

        if actor.role not in [
            User.Role.SHOP_OWNER,
            User.Role.BRANCH_MANAGER,
        ]:
            return Response(
                {"detail": "You are not permitted to reset staff passwords."},
                status=status.HTTP_403_FORBIDDEN,
            )

        if actor.pk == user_id:
            return Response(
                {"detail": "Use the password-change process for your own account."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            target = get_object_or_404(
                User.objects.select_for_update(),
                pk=user_id,
                role__in=[
                    User.Role.BRANCH_MANAGER,
                    User.Role.TELLER,
                ],
                is_active=True,
            )

            assignments = BranchStaffAssignment.objects.select_related(
                "branch", "branch__shop"
            ).filter(
                user=target,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
            )

            if actor.role == User.Role.SHOP_OWNER:
                assignments = assignments.filter(
                    branch__shop__owner=actor
                )

            elif actor.role == User.Role.BRANCH_MANAGER:
                if target.role != User.Role.TELLER:
                    return Response(
                        {"detail": "Branch managers can reset teller passwords only."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

                manager_assignment = (
                    BranchStaffAssignment.objects.filter(
                        user=actor,
                        status=BranchStaffAssignment.Status.ACTIVE,
                        branch__status=Branch.Status.ACTIVE,
                        branch__shop__status=Shop.Status.ACTIVE,
                    ).first()
                )

                if manager_assignment is None:
                    return Response(
                        {"detail": "You do not have an active branch assignment."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

                assignments = assignments.filter(
                    branch_id=manager_assignment.branch_id
                )

            assignment = assignments.first()

            if assignment is None:
                return Response(
                    {"detail": "Staff account not found in your permitted area."},
                    status=status.HTTP_404_NOT_FOUND,
                )

            temporary_password = generate_temporary_password()

            target.set_password(temporary_password)
            target.must_change_password = True
            target.save(update_fields=["password", "must_change_password"])

            # Revoke existing login tokens after the password reset.
            Token.objects.filter(user=target).delete()

            AuditLog.objects.create(
                actor=actor,
                action="staff.password_reset",
                target_type="User",
                target_id=str(target.pk),
                details={
                    "username": target.username,
                    "role": target.role,
                    "branch_id": str(assignment.branch_id),
                },
            )

        return Response({
            "message": "Staff password reset successfully.",
            "staff": {
                "id": target.pk,
                "username": target.username,
                "role": target.role,
                "must_change_password": True,
            },
            "temporary_password": temporary_password,
        })



class StaffStatusView(APIView):
    """
    Allow authorised users to deactivate or reactivate accounts
    within their permitted area.
    """

    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def patch(self, request, user_id):
        actor = request.user
        new_is_active = request.data.get("is_active")

        if not isinstance(new_is_active, bool):
            return Response(
                {"detail": "Provide is_active as true or false."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if actor.pk == user_id:
            return Response(
                {"detail": "You cannot change your own account status here."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if actor.role not in [
            User.Role.PLATFORM_ADMIN,
            User.Role.SHOP_OWNER,
            User.Role.BRANCH_MANAGER,
        ]:
            return Response(
                {"detail": "You are not permitted to change account status."},
                status=status.HTTP_403_FORBIDDEN,
            )

        with transaction.atomic():
            target = get_object_or_404(
                User.objects.select_for_update(),
                pk=user_id,
            )

            # Platform administrators may manage shop-owner accounts.
            if actor.role == User.Role.PLATFORM_ADMIN:
                if target.role != User.Role.SHOP_OWNER:
                    return Response(
                        {"detail": "Platform admins can manage shop-owner accounts here."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

            # Shop owners may manage staff assigned to their own shops.
            elif actor.role == User.Role.SHOP_OWNER:
                if target.role not in [
                    User.Role.BRANCH_MANAGER,
                    User.Role.TELLER,
                ]:
                    return Response(
                        {"detail": "You can manage branch managers and tellers only."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

                permitted = BranchStaffAssignment.objects.filter(
                    user=target,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__shop__owner=actor,
                ).exists()

                if not permitted:
                    return Response(
                        {"detail": "Staff account not found in your shop."},
                        status=status.HTTP_404_NOT_FOUND,
                    )

            # Branch managers may manage tellers in their own active branch.
            elif actor.role == User.Role.BRANCH_MANAGER:
                if target.role != User.Role.TELLER:
                    return Response(
                        {"detail": "Branch managers can manage tellers only."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

                manager_assignment = (
                    BranchStaffAssignment.objects.select_related(
                        "branch", "branch__shop"
                    ).filter(
                        user=actor,
                        status=BranchStaffAssignment.Status.ACTIVE,
                        branch__status=Branch.Status.ACTIVE,
                        branch__shop__status=Shop.Status.ACTIVE,
                    ).first()
                )

                if manager_assignment is None:
                    return Response(
                        {"detail": "You do not have an active branch assignment."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

                permitted = BranchStaffAssignment.objects.filter(
                    user=target,
                    branch_id=manager_assignment.branch_id,
                    status=BranchStaffAssignment.Status.ACTIVE,
                ).exists()

                if not permitted:
                    return Response(
                        {"detail": "Staff account not found in your branch."},
                        status=status.HTTP_404_NOT_FOUND,
                    )

            previous_is_active = target.is_active

            if previous_is_active == new_is_active:
                return Response(
                    {
                        "message": "The account already has this status.",
                        "user_id": target.pk,
                        "username": target.username,
                        "is_active": target.is_active,
                    },
                    status=status.HTTP_200_OK,
                )

            target.is_active = new_is_active
            target.save(update_fields=["is_active"])

            if not new_is_active:
                # Invalidate the account's existing login token.
                Token.objects.filter(user=target).delete()

            action = (
                "user.reactivated"
                if new_is_active
                else "user.deactivated"
            )

            AuditLog.objects.create(
                actor=actor,
                action=action,
                target_type="User",
                target_id=str(target.pk),
                details={
                    "username": target.username,
                    "role": target.role,
                    "previous_is_active": previous_is_active,
                    "new_is_active": new_is_active,
                },
            )

        return Response(
            {
                "message": (
                    "User reactivated successfully."
                    if new_is_active
                    else "User deactivated successfully."
                ),
                "user": {
                    "id": target.pk,
                    "username": target.username,
                    "role": target.role,
                    "is_active": target.is_active,
                },
            },
            status=status.HTTP_200_OK,
        )
