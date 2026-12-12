import uuid
from decimal import Decimal

from django.conf import settings
from django.core.validators import MinValueValidator
from django.db import models
from django.utils import timezone


def generate_receipt_number():
    return f"CC-{uuid.uuid4().hex[:12].upper()}"


class Sale(models.Model):
    class PaymentMethod(models.TextChoices):
        CASH = "cash", "Cash"
        CREDIT = "credit", "Credit"

    class Status(models.TextChoices):
        COMPLETED = "completed", "Completed"
        REVERSED = "reversed", "Reversed"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    receipt_number = models.CharField(
        max_length=40, unique=True, default=generate_receipt_number, editable=False
    )
    client_event_id = models.UUIDField(unique=True, null=True, blank=True)
    shop = models.ForeignKey(
        "shops.Shop", on_delete=models.PROTECT, related_name="sales"
    )
    branch = models.ForeignKey(
        "shops.Branch", on_delete=models.PROTECT, related_name="sales"
    )
    cashier = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="sales_recorded"
    )
    payment_method = models.CharField(max_length=10, choices=PaymentMethod.choices)
    creditor = models.ForeignKey(
        "creditors.Creditor",
        on_delete=models.PROTECT,
        related_name="sales",
        null=True,
        blank=True,
    )
    subtotal = models.DecimalField(max_digits=12, decimal_places=2)
    total = models.DecimalField(max_digits=12, decimal_places=2)
    amount_paid = models.DecimalField(
        max_digits=12, decimal_places=2, default=Decimal("0.00")
    )
    change_given = models.DecimalField(
        max_digits=12, decimal_places=2, default=Decimal("0.00")
    )
    status = models.CharField(
        max_length=20, choices=Status.choices, default=Status.COMPLETED
    )
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(fields=["branch", "created_at"], name="sale_branch_created"),
            models.Index(fields=["shop", "created_at"], name="sale_shop_created"),
            models.Index(fields=["payment_method", "created_at"], name="sale_method_created"),
        ]

    def __str__(self):
        return f"{self.receipt_number} - {self.total}"


class SaleItem(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    sale = models.ForeignKey(Sale, on_delete=models.PROTECT, related_name="items")
    product = models.ForeignKey(
        "inventory.Product", on_delete=models.PROTECT, related_name="sale_items"
    )
    product_name = models.CharField(max_length=200)
    sku = models.CharField(max_length=100, blank=True)
    quantity = models.DecimalField(
        max_digits=12,
        decimal_places=3,
        validators=[MinValueValidator(Decimal("0.001"))],
    )
    cost_price = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        null=True,
        blank=True,
    )
    unit_price = models.DecimalField(max_digits=12, decimal_places=2)
    line_total = models.DecimalField(max_digits=12, decimal_places=2)

    class Meta:
        ordering = ["id"]

    def __str__(self):
        return f"{self.product_name} x {self.quantity}"


class CashOutCategory(models.Model):
    class Kind(models.TextChoices):
        EXPENSE = "expense", "Expense"
        DRAWING = "drawing", "Drawing"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    shop = models.ForeignKey(
        "shops.Shop",
        on_delete=models.PROTECT,
        related_name="cash_out_categories",
    )
    kind = models.CharField(max_length=10, choices=Kind.choices)
    name = models.CharField(max_length=100)
    active = models.BooleanField(default=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["kind", "name"]
        constraints = [
            models.UniqueConstraint(
                fields=["shop", "kind", "name"],
                name="unique_cash_out_category",
            ),
        ]

    def __str__(self):
        return f"{self.get_kind_display()}: {self.name}"


class CashOutEntry(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    client_event_id = models.UUIDField(unique=True, null=True, blank=True)
    shop = models.ForeignKey(
        "shops.Shop",
        on_delete=models.PROTECT,
        related_name="cash_out_entries",
    )
    branch = models.ForeignKey(
        "shops.Branch",
        on_delete=models.PROTECT,
        related_name="cash_out_entries",
    )
    category = models.ForeignKey(
        CashOutCategory,
        on_delete=models.PROTECT,
        related_name="entries",
    )
    kind = models.CharField(max_length=10, choices=CashOutCategory.Kind.choices)
    amount = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        validators=[MinValueValidator(Decimal("0.01"))],
    )
    notes = models.TextField(blank=True)
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="recorded_cash_out_entries",
    )
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(fields=["shop", "kind", "created_at"], name="cashout_shop_kind_date"),
            models.Index(fields=["branch", "created_at"], name="cashout_branch_date"),
        ]

    def __str__(self):
        return f"{self.get_kind_display()} - {self.amount}"

# Explicit model registration for cash-book and sale-reversal migrations.
from .cash_book_models import CashCount, CashAdjustment
from .sales_reversal_models import SaleReversal
