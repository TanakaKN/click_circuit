
from django.urls import path

from .views import BestSellingProductsView, CheckoutView, SalesHistoryView
from .daily_summary import DailySalesSummaryView
from .business_reports import BusinessSalesReportView
from .cash_out import CashOutCategoryListCreateView, CashOutEntryCreateView
from .daily_cash_accounts import DailyCashAccountsView, TellerCashAccountDetailView


urlpatterns = [
    path(
        "daily-cash-accounts/",
        DailyCashAccountsView.as_view(),
        name="daily-cash-accounts",
    ),
    path(
        "daily-cash-accounts/<uuid:teller_id>/",
        TellerCashAccountDetailView.as_view(),
        name="daily-cash-account-detail",
    ),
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
        "best-selling-products/",
        BestSellingProductsView.as_view(),
        name="best-selling-products",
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
