
from django.contrib import admin

from .models import (
    Creditor,
    CreditorPayment,
    CreditorPaymentReversal,
    CreditTransaction,
)


@admin.register(Creditor)
class CreditorAdmin(admin.ModelAdmin):
    list_display = (
        "name",
        "shop",
        "phone",
        "credit_limit",
        "show_outstanding_balance",
        "show_available_credit",
        "active",
    )
    list_filter = ("shop", "active")
    search_fields = ("name", "phone", "email", "shop__name")
    readonly_fields = ("id", "created_by", "created_at", "updated_at")

    @admin.display(description="Outstanding balance")
    def show_outstanding_balance(self, obj):
        return obj.outstanding_balance

    @admin.display(description="Available credit")
    def show_available_credit(self, obj):
        return obj.available_credit


@admin.register(CreditTransaction)
class CreditTransactionAdmin(admin.ModelAdmin):
    list_display = (
        "creditor",
        "branch",
        "transaction_type",
        "amount",
        "recorded_by",
        "created_at",
    )
    list_filter = ("transaction_type", "branch", "created_at")
    search_fields = (
        "creditor__name",
        "reference",
        "description",
        "branch__name",
        "recorded_by__username",
    )
    readonly_fields = (
        "id",
        "creditor",
        "branch",
        "transaction_type",
        "amount",
        "reference",
        "description",
        "recorded_by",
        "created_at",
    )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(CreditorPayment)
class CreditorPaymentAdmin(admin.ModelAdmin):
    list_display = (
        "creditor",
        "branch",
        "amount",
        "payment_method",
        "receipt_reference",
        "received_by",
        "created_at",
    )
    list_filter = ("payment_method", "branch", "created_at")
    search_fields = (
        "creditor__name",
        "receipt_reference",
        "branch__name",
        "received_by__username",
    )
    readonly_fields = (
        "id",
        "creditor",
        "branch",
        "amount",
        "payment_method",
        "receipt_reference",
        "notes",
        "received_by",
        "created_at",
    )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(CreditorPaymentReversal)
class CreditorPaymentReversalAdmin(admin.ModelAdmin):
    list_display = (
        "reference",
        "payment",
        "amount",
        "reversed_by",
        "occurred_at",
    )
    list_filter = ("occurred_at",)
    search_fields = (
        "reference",
        "original_payment_reference",
        "payment__creditor__name",
        "reason",
        "reversed_by__username",
    )
    readonly_fields = (
        "id",
        "payment",
        "original_payment_reference",
        "reference",
        "client_event_id",
        "amount",
        "reason",
        "reversed_by",
        "occurred_at",
        "created_at",
    )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
