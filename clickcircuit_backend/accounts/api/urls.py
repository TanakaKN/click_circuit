from django.urls import path

from .views import (
    AccountPasswordChangeView,
    AccountUsernameChangeView,
    AuditLogListView,
    CurrentUserView,
    FirstPasswordChangeView,
    LoginView,
    PlatformAdminCheckView,
    StaffListCreateView,
    StaffBranchAssignmentView,
    StaffPasswordResetView,
    StaffStatusView,
)

urlpatterns = [
    path("login/", LoginView.as_view(), name="login"),
    path(
        "first-password-change/",
        FirstPasswordChangeView.as_view(),
        name="first-password-change",
    ),
    path(
        "account/change-username/",
        AccountUsernameChangeView.as_view(),
        name="account-change-username",
    ),
    path(
        "account/change-password/",
        AccountPasswordChangeView.as_view(),
        name="account-change-password",
    ),
    path("me/", CurrentUserView.as_view(), name="current-user"),
    path(
        "platform-admin/check/",
        PlatformAdminCheckView.as_view(),
        name="platform-admin-check",
    ),
    path("audit-logs/", AuditLogListView.as_view(), name="audit-logs"),
    path("staff/", StaffListCreateView.as_view(), name="staff-list-create"),
    path(
        "staff/<int:user_id>/reset-password/",
        StaffPasswordResetView.as_view(),
        name="staff-password-reset",
    ),
    path(
        "staff/<int:user_id>/status/",
        StaffStatusView.as_view(),
        name="staff-status",
    ),
    path(
        "staff/<int:user_id>/branch/",
        StaffBranchAssignmentView.as_view(),
        name="staff-branch-assignment",
    ),
]
