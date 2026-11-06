"""
URL configuration for config project.
"""

from django.contrib import admin
from django.urls import include, path

from sales.cash_book import CashBookView
from sales.sales_reversals import (
    SalesRecordsView,
    SaleReverseView,
    SalesReversalReportView,
)

urlpatterns = [
    path("admin/", admin.site.urls),
    path("api/auth/", include("accounts.api.urls")),
    path("api/shops/", include("shops.api.urls")),
    path("api/inventory/", include("inventory.api.urls")),
    path("api/creditors/", include("creditors.urls")),
    path("api/sales/cash-book/", CashBookView.as_view(), name="sales-cash-book-direct"),
    # Register before the sales app include, preserving existing endpoints.
    path("api/sales/records/", SalesRecordsView.as_view(), name="owner-sales-records"),
    path("api/sales/records/<uuid:sale_id>/reverse/", SaleReverseView.as_view(), name="owner-sale-reverse"),
    path("api/sales/reversals/", SalesReversalReportView.as_view(), name="owner-sales-reversal-report"),
    path("api/sales/", include("sales.urls")),
]
