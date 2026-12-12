from rest_framework.authentication import TokenAuthentication
from rest_framework.exceptions import AuthenticationFailed
from django.urls import Resolver404, resolve

from accounts.models import User
from shops.operating_hours import (
    SyncDeferredShopClosed,
    shop_access_denial,
    shop_sync_denial,
)

OFFLINE_TRANSACTION_PATHS = {
    "/api/sales/checkout/",
    "/api/creditors/payments/",
    "/api/sales/cash-outs/",
    "/api/sales/cash-book/",
    "/api/inventory/stock/receive/",
    "/api/inventory/stock/adjust/",
}

OWNER_TRANSACTION_URL_NAMES = {
    "creditor-balance-adjustment",
    "credit-sale-create",
    "creditor-payment-reverse",
    "stock-transfer-list-create",
    "owner-sale-reverse",
    "owner-shop-reset",
}

OWNER_CATALOG_MUTATION_URL_NAMES = {
    "product-list-create",
    "product-detail",
    "product-deactivate",
}

OWNER_INVENTORY_DELETE_URL_NAMES = {
    "shop-owner-branch-permanent-delete",
}


def _is_transaction_request(request):
    if request.path in OFFLINE_TRANSACTION_PATHS and request.method == "POST":
        return True
    try:
        url_name = resolve(request.path_info).url_name
    except Resolver404:
        return False
    if request.method == "POST" and url_name in OWNER_TRANSACTION_URL_NAMES:
        return True
    if (
        request.method == "DELETE"
        and url_name in OWNER_INVENTORY_DELETE_URL_NAMES
    ):
        return True
    return (
        request.method in {"POST", "PUT", "PATCH", "DELETE"}
        and url_name in OWNER_CATALOG_MUTATION_URL_NAMES
    )


class ActiveRoleTokenAuthentication(TokenAuthentication):
    def authenticate(self, request):
        result = super().authenticate(request)
        if result is None:
            return None
        user, token = result
        closure_status_read = (
            user.role == User.Role.SHOP_OWNER
            and request.method == "GET"
            and request.path == "/api/shops/owners/closure-request/"
        )
        if _is_transaction_request(request):
            sync_denial = shop_sync_denial(user)
            if sync_denial:
                raise SyncDeferredShopClosed(sync_denial)
        if not closure_status_read:
            denial = shop_access_denial(user)
            if denial:
                raise AuthenticationFailed(denial)
        return user, token

    def authenticate_credentials(self, key):
        user, token = super().authenticate_credentials(key)
        if user.role == User.Role.BRANCH_MANAGER:
            raise AuthenticationFailed(
                "Branch Manager access has been retired. Contact your Shop Owner."
            )
        return user, token
