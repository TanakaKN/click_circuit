
from django.urls import path

from .views import CheckoutView, SalesHistoryView
from .daily_summary import DailySalesSummaryView
from .business_reports import BusinessSalesReportView
from .cash_out import CashOutCategoryListCreateView, CashOutEntryCreateView


urlpatterns = [
    path(
        "checkout/",
        CheckoutView.as_view(),
        name="sales-checkout",
    ),
    path(
        "history/",
        SalesHistoryView.as_view(),
        name="sales-history",
    ),
    path(
        "daily-summary/",
        DailySalesSummaryView.as_view(),
        name="sales-daily-summary",
    ),
    path(
        "business-report/",
        BusinessSalesReportView.as_view(),
        name="sales-business-report",
    ),
    path(
        "cash-out-categories/",
        CashOutCategoryListCreateView.as_view(),
        name="cash-out-category-list-create",
    ),
    path(
        "cash-outs/",
        CashOutEntryCreateView.as_view(),
        name="cash-out-entry-create",
    ),
]
