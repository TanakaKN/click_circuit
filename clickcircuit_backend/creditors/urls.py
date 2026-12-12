
from django.urls import path
from .daily_repayments import DailyCreditorRepaymentsView

from creditors.views import (
    CreditorAccountListCreateView,
    CreditorAccountDetailView,
    CreditSaleCreateView,
    CreditorPaymentCreateView,
    CreditorPaymentReverseView,
    CreditorBalanceAdjustmentView,
)

urlpatterns = [
    path(
        "accounts/",
        CreditorAccountListCreateView.as_view(),
        name="creditor-account-list-create",
    ),
    path(
        "accounts/<uuid:creditor_id>/",
        CreditorAccountDetailView.as_view(),
        name="creditor-account-detail",
    ),
    path(
        "accounts/<uuid:creditor_id>/adjust-balance/",
        CreditorBalanceAdjustmentView.as_view(),
        name="creditor-balance-adjustment",
    ),
    path(
        "sales/",
        CreditSaleCreateView.as_view(),
        name="credit-sale-create",
    ),
    path(
        "payments/",
        CreditorPaymentCreateView.as_view(),
        name="creditor-payment-create",
    ),
    path(
        "payments/<uuid:payment_id>/reverse/",
        CreditorPaymentReverseView.as_view(),
        name="creditor-payment-reverse",
    ),

    path(
    "daily-repayments/",
    DailyCreditorRepaymentsView.as_view(),
    name="creditors-daily-repayments",
    ),
]

