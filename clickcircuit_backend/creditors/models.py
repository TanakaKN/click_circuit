
import uuid
from decimal import Decimal

from django.conf import settings
from django.core.validators import MinValueValidator
from django.db import models
from django.db.models import DecimalField, F, OuterRef, Subquery, Sum, Value
from django.db.models.functions import Coalesce
from django.utils import timezone


class Creditor(models.Model):
    """One customer account shared across every branch in a shop."""

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    shop = models.ForeignKey(
        "shops.Shop",
        on_delete=models.PROTECT,
        related_name="creditors",
    )
    name = models.CharField(max_length=200)
    phone = models.CharField(max_length=30, blank=True)
    email = models.EmailField(blank=True)
    address = models.TextField(blank=True)
    credit_limit = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        default=Decimal("0.00"),
        validators=[MinValueValidator(Decimal("0.00"))],
    )
    active = models.BooleanField(default=True)
    created_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="created_creditor_accounts",
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["name"]
        indexes = [
            models.Index(
                fields=["shop", "active", "name"],
                name="creditor_shop_active_name",
            ),
        ]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(credit_limit__gte=0),
                name="creditor_limit_nonnegative",
            ),
        ]

    def __str__(self):
        return f"{self.name} ({self.shop.name})"

    @property
    def outstanding_balance(self):
        """Calculate debt using the same signed ledger math as shop valuation."""
        return net_outstanding_balance(
            self.transactions.all(),
            self.payments.all(),
        )

    @property
    def available_credit(self):
        return self.credit_limit - self.outstanding_balance


class CreditTransaction(models.Model):
    """A recorded charge or credit adjustment on a creditor account."""

    class TransactionType(models.TextChoices):
        CREDIT_SALE = "credit_sale", "Credit sale"
        DEBIT_ADJUSTMENT = "debit_adjustment", "Debt increase adjustment"
        CREDIT_ADJUSTMENT = "credit_adjustment", "Debt reduction adjustment"
        SALE_RETURN = "sale_return", "Sale return"
        STOCK_TRANSFER = "stock_transfer", "Stock transfer"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    creditor = models.ForeignKey(
        Creditor,
        on_delete=models.PROTECT,
        related_name="transactions",
    )
    branch = models.ForeignKey(
        "shops.Branch",
        on_delete=models.PROTECT,
        related_name="creditor_transactions",
    )
    transaction_type = models.CharField(
        max_length=30,
        choices=TransactionType.choices,
    )
    amount = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        validators=[MinValueValidator(Decimal("0.01"))],
    )
    reference = models.CharField(max_length=150, blank=True)
    description = models.TextField(blank=True)
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="recorded_creditor_transactions",
    )
    stock_transfer = models.OneToOneField(
        "inventory.StockTransfer",
        on_delete=models.PROTECT,
        related_name="creditor_transaction",
        null=True,
        blank=True,
    )
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(
                fields=["creditor", "created_at"],
                name="credit_tx_creditor_date",
            ),
            models.Index(
                fields=["branch", "created_at"],
                name="credit_tx_branch_date",
            ),
        ]

    def __str__(self):
        return (
            f"{self.get_transaction_type_display()} "
            f"- {self.creditor.name}: {self.amount}"
        )


class CreditorPayment(models.Model):
    """A payment received against a shop-wide creditor account."""

    class PaymentMethod(models.TextChoices):
        CASH = "cash", "Cash"
        BANK_TRANSFER = "bank_transfer", "Bank transfer"
        MOBILE_MONEY = "mobile_money", "Mobile money"
        CARD = "card", "Card"
        OTHER = "other", "Other"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    client_event_id = models.UUIDField(unique=True, null=True, blank=True)
    creditor = models.ForeignKey(
        Creditor,
        on_delete=models.PROTECT,
        related_name="payments",
    )
    branch = models.ForeignKey(
        "shops.Branch",
        on_delete=models.PROTECT,
        related_name="creditor_payments",
    )
    amount = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        validators=[MinValueValidator(Decimal("0.01"))],
    )
    payment_method = models.CharField(
        max_length=20,
        choices=PaymentMethod.choices,
        default=PaymentMethod.CASH,
    )
    receipt_reference = models.CharField(max_length=150, blank=True)
    notes = models.TextField(blank=True)
    received_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="received_creditor_payments",
    )
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(
                fields=["creditor", "created_at"],
                name="credit_payment_creditor_date",
            ),
            models.Index(
                fields=["branch", "created_at"],
                name="credit_payment_branch_date",
            ),
        ]

    def __str__(self):
        return (
            f"Payment - {self.creditor.name}: "
            f"{self.amount} ({self.payment_method})"
        )


class CreditorPaymentReversal(models.Model):
    """Immutable ledger entry reversing all or part of a creditor payment."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    payment = models.ForeignKey(
        CreditorPayment,
        on_delete=models.PROTECT,
        related_name="reversals",
    )
    original_payment_reference = models.CharField(max_length=150)
    reference = models.CharField(max_length=40, unique=True)
    client_event_id = models.UUIDField(unique=True)
    amount = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        validators=[MinValueValidator(Decimal("0.01"))],
    )
    reason = models.TextField()
    reversed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="creditor_payment_reversals",
    )
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-occurred_at", "-id"]
        indexes = [
            models.Index(fields=["payment", "occurred_at"]),
        ]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(amount__gt=0),
                name="creditor_payment_reversal_positive",
            ),
        ]


def net_payment_total(payments):
    """Sum payments after subtracting their recorded partial reversals."""
    decimal_field = DecimalField(max_digits=12, decimal_places=2)
    reversal_totals = (
        CreditorPaymentReversal.objects.filter(payment_id=OuterRef("pk"))
        .values("payment_id")
        .annotate(total=Sum("amount"))
        .values("total")[:1]
    )
    reversed_amount = Coalesce(
        Subquery(reversal_totals, output_field=decimal_field),
        Value(Decimal("0.00"), output_field=decimal_field),
        output_field=decimal_field,
    )
    return (
        payments.annotate(_reversed_amount=reversed_amount)
        .aggregate(total=Sum(F("amount") - F("_reversed_amount")))["total"]
        or Decimal("0.00")
    )


def net_outstanding_balance(transactions, payments):
    charges = transactions.filter(
        transaction_type__in=[
            CreditTransaction.TransactionType.CREDIT_SALE,
            CreditTransaction.TransactionType.DEBIT_ADJUSTMENT,
            CreditTransaction.TransactionType.STOCK_TRANSFER,
        ]
    ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
    credits = transactions.filter(
        transaction_type__in=[
            CreditTransaction.TransactionType.CREDIT_ADJUSTMENT,
            CreditTransaction.TransactionType.SALE_RETURN,
        ]
    ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
    return charges - credits - net_payment_total(payments)
