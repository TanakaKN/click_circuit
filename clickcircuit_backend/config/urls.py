"""
URL configuration for config project.
"""

from django.contrib import admin
from django.urls import include, path

urlpatterns = [
    path("admin/", admin.site.urls),
    path("api/auth/", include("accounts.api.urls")),
    path("api/shops/", include("shops.api.urls")),
    path("api/inventory/", include("inventory.api.urls")),
    path("api/creditors/", include("creditors.urls")),
    path("api/sales/", include("sales.urls")),
]
