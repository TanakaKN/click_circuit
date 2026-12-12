
from django.urls import path
from .branch_licensing_views import OwnerBranchExpansionView, AdminBranchExpansionView, AdminBranchAllowanceView
from .receipt_settings_views import BranchReceiptSettingsView

from .deletion_views import (
    PlatformAdminShopArchiveView,
    PlatformAdminShopPermanentDeleteView,
)

from .transfer_views import (
    BranchTransferRequestListCreateView,
    BranchTransferReviewView,
)
from .views import (
    DeletedBranchArchiveListView,
    DeletedShopArchiveListView,
    ShopListView,
    ShopOwnerBranchDeleteView,
    ShopOwnerBranchDetailView,
    ShopOwnerBranchListCreateView,
    ShopOwnerBranchStatusView,
    ShopOwnerDashboardView,
    ShopOwnerListView,
    ShopOwnerPasswordResetView,
    ShopSyncSettingsView,
    ShopRegistrationView,
    ShopStatusView,
    PlatformAdminDashboardSummaryView,
)
from .lifecycle_views import (
    AdminClosureDecisionView,
    AdminClosureRequestsView,
    OwnerClosureRequestView,
)
from .reset_views import OwnerShopResetView

urlpatterns = [
    path("owners/branch-expansion-requests/", OwnerBranchExpansionView.as_view(), name="owner-branch-expansion"),
    path("admin/branch-expansion-requests/", AdminBranchExpansionView.as_view(), name="admin-branch-expansion"),
    path("admin/shops/<uuid:shop_id>/branch-allowance/", AdminBranchAllowanceView.as_view(), name="admin-branch-allowance"),
    path("branches/<uuid:branch_id>/receipt-settings/", BranchReceiptSettingsView.as_view(), name="branch-receipt-settings"),
    path("", ShopListView.as_view(), name="shop-list"),
    path("register/", ShopRegistrationView.as_view(), name="shop-register"),
    path("owners/", ShopOwnerListView.as_view(), name="shop-owner-list"),
    path(
        "admin/dashboard-summary/",
        PlatformAdminDashboardSummaryView.as_view(),
        name="platform-admin-dashboard-summary",
    ),
    path(
        "owners/dashboard/",
        ShopOwnerDashboardView.as_view(),
        name="shop-owner-dashboard",
    ),
    path(
        "owners/sync-settings/",
        ShopSyncSettingsView.as_view(),
        name="shop-sync-settings",
    ),
    path(
        "owners/closure-request/",
        OwnerClosureRequestView.as_view(),
        name="owner-shop-closure-request",
    ),
    path(
        "owners/reset/",
        OwnerShopResetView.as_view(),
        name="owner-shop-reset",
    ),
    path(
        "admin/closure-requests/",
        AdminClosureRequestsView.as_view(),
        name="admin-shop-closure-requests",
    ),
    path(
        "admin/closure-requests/<uuid:request_id>/decision/",
        AdminClosureDecisionView.as_view(),
        name="admin-shop-closure-decision",
    ),
    path(
        "admin/closure-requests/<uuid:request_id>/permanent-delete/",
        PlatformAdminShopPermanentDeleteView.as_view(),
        name="admin-shop-permanent-delete",
    ),
    path(
        "owners/branches/",
        ShopOwnerBranchListCreateView.as_view(),
        name="shop-owner-branches",
    ),
    path(
        "owners/<int:owner_id>/reset-password/",
        ShopOwnerPasswordResetView.as_view(),
        name="shop-owner-password-reset",
    ),
    path(
        "<uuid:shop_id>/status/",
        ShopStatusView.as_view(),
        name="shop-status",
    ),
    path(
        "owners/branches/<uuid:branch_id>/",
        ShopOwnerBranchDetailView.as_view(),
        name="shop-owner-branch-detail",
    ),
    path(
        "owners/branches/<uuid:branch_id>/status/",
        ShopOwnerBranchStatusView.as_view(),
        name="shop-owner-branch-status",
    ),
    path(
        "owners/branches/<uuid:branch_id>/permanent-delete/",
        ShopOwnerBranchDeleteView.as_view(),
        name="shop-owner-branch-permanent-delete",
    ),
    path(
        "deleted-branches/",
        DeletedBranchArchiveListView.as_view(),
        name="deleted-branch-archive-list",
    ),
    path(
        "deleted-shops/",
        DeletedShopArchiveListView.as_view(),
        name="deleted-shop-archive-list",
    ),
    path(
        "transfers/",
        BranchTransferRequestListCreateView.as_view(),
        name="branch-transfer-list-create",
    ),
    path(
        "transfers/<uuid:transfer_id>/review/",
        BranchTransferReviewView.as_view(),
        name="branch-transfer-review",
    ),

    path(
    "<uuid:shop_id>/archive/",
    PlatformAdminShopArchiveView.as_view(),
    name="shop-archive",
    ),
]
