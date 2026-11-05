
from rest_framework.permissions import BasePermission


class IsPlatformAdmin(BasePermission):
    message = "Access denied. Platform administrator privileges are required."

    def has_permission(self, request, view):
        user = request.user

        return bool(
            user
            and user.is_authenticated
            and user.is_active
            and user.role == "platformadmin"
            and user.is_staff
            and user.is_superuser
        )
