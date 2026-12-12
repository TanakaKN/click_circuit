
import uuid

from django.conf import settings
from django.core.validators import MinValueValidator
from django.db import models
from django.utils import timezone


class Product(models.Model):
    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    shop = models.ForeignKey(
        "shops.Shop",
        on_delete=models.PROTECT,
        related_name="products",
    )
    sku = models.CharField(max_length=100)
    barcode = models.CharField(
        max_length=100,
        blank=True,
        default="",
    )
    name = models.CharField(max_length=200)
    category = models.CharField(max_length=100, blank=True)
    description = models.TextField(blank=True)
    cost_price = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        validators=[MinValueValidator(0)],
        null=True,
        blank=True,
    )
    standard_price = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        validators=[MinValueValidator(0)],
    )
    active = models.BooleanField(default=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["name"]
        constraints = [
            models.UniqueConstraint(
                fields=["shop", "sku"],
                name="unique_product_sku_per_shop",
            ),
            models.UniqueConstraint(
                fields=["shop", "barcode"],
                condition=~models.Q(barcode=""),
                name="unique_product_barcode_per_shop",
            ),
        ]

    def __str__(self):
        return f"{self.name} ({self.sku})"


class BranchStock(models.Model):
    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    branch = models.ForeignKey(
        "shops.Branch",
        on_delete=models.PROTECT,
        related_name="stock_records",
    )
    product = models.ForeignKey(
        Product,
        on_delete=models.PROTECT,
        related_name="branch_stock",
    )
    quantity = models.DecimalField(
        max_digits=12,
        decimal_places=3,
        default=0,
        validators=[MinValueValidator(-2)],
    )
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["branch__name", "product__name"]
        constraints = [
            models.UniqueConstraint(
                fields=["branch", "product"],
                name="unique_product_stock_per_branch",
            ),
            models.CheckConstraint(
                condition=models.Q(quantity__gte=-2),
                name="branch_stock_quantity_minimum",
            ),
        ]

    def __str__(self):
        return (
            f"{self.product.name} - {self.branch.name}: "
            f"{self.quantity}"
        )


class StockTransfer(models.Model):
    class TransferType(models.TextChoices):
        BRANCH_TO_BRANCH = "branch_to_branch", "Branch to Branch"
        BRANCH_TO_CREDITOR = "branch_to_creditor", "Branch to Creditor"

    class Status(models.TextChoices):
        COMPLETED = "completed", "Completed"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    shop = models.ForeignKey(
        "shops.Shop", on_delete=models.PROTECT, related_name="stock_transfers"
    )
    reference = models.CharField(max_length=40, unique=True, editable=False)
    client_event_id = models.UUIDField(null=True, blank=True)
    request_hash = models.CharField(max_length=64)
    transfer_type = models.CharField(max_length=24, choices=TransferType.choices)
    status = models.CharField(
        max_length=12, choices=Status.choices, default=Status.COMPLETED
    )
    source_branch = models.ForeignKey(
        "shops.Branch", on_delete=models.PROTECT, related_name="stock_transfers_out"
    )
    destination_branch = models.ForeignKey(
        "shops.Branch",
        on_delete=models.PROTECT,
        related_name="stock_transfers_in",
        null=True,
        blank=True,
    )
    creditor = models.ForeignKey(
        "creditors.Creditor",
        on_delete=models.PROTECT,
        related_name="stock_transfers",
        null=True,
        blank=True,
    )
    source_branch_name = models.CharField(max_length=200)
    destination_branch_name = models.CharField(max_length=200, blank=True)
    creditor_name = models.CharField(max_length=200, blank=True)
    performed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="stock_transfers_performed",
    )
    performed_by_username = models.CharField(max_length=150)
    total_cost = models.DecimalField(max_digits=14, decimal_places=2)
    creditor_balance_before = models.DecimalField(
        max_digits=14, decimal_places=2, null=True, blank=True
    )
    creditor_balance_after = models.DecimalField(
        max_digits=14, decimal_places=2, null=True, blank=True
    )
    reason = models.TextField(blank=True)
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)

    class Meta:
        ordering = ["-occurred_at", "-id"]
        constraints = [
            models.UniqueConstraint(
                fields=["shop", "client_event_id"],
                condition=models.Q(client_event_id__isnull=False),
                name="unique_stock_transfer_client_event",
            ),
        ]
        indexes = [
            models.Index(fields=["shop", "occurred_at"], name="transfer_shop_date"),
            models.Index(
                fields=["source_branch", "occurred_at"],
                name="transfer_source_date",
            ),
        ]


class StockTransferItem(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    transfer = models.ForeignKey(
        StockTransfer, on_delete=models.PROTECT, related_name="items"
    )
    product = models.ForeignKey(
        "inventory.Product", on_delete=models.PROTECT, related_name="transfer_items"
    )
    product_name = models.CharField(max_length=200)
    product_sku = models.CharField(max_length=100)
    quantity = models.DecimalField(max_digits=12, decimal_places=3)
    unit_cost_price = models.DecimalField(max_digits=12, decimal_places=2)
    total_cost = models.DecimalField(max_digits=14, decimal_places=2)

    class Meta:
        ordering = ["product_name", "id"]


class StockMovement(models.Model):
    class MovementType(models.TextChoices):
        RECEIVED = "received", "Stock Received"
        SOLD = "sold", "Sale"
        TRANSFER_IN = "transfer_in", "Transfer In"
        TRANSFER_OUT = "transfer_out", "Transfer Out"
        RETURNED = "returned", "Return"
        ADJUSTMENT = "adjustment", "Stock Adjustment"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    branch_stock = models.ForeignKey(
        BranchStock,
        on_delete=models.PROTECT,
        related_name="movements",
    )
    transfer = models.ForeignKey(
        StockTransfer,
        on_delete=models.PROTECT,
        related_name="stock_movements",
        null=True,
        blank=True,
    )
    client_event_id = models.UUIDField(null=True, blank=True, unique=True)
    movement_type = models.CharField(
        max_length=20,
        choices=MovementType.choices,
    )
    quantity_change = models.DecimalField(
        max_digits=12,
        decimal_places=3,
    )
    quantity_before = models.DecimalField(
        max_digits=12,
        decimal_places=3,
    )
    quantity_after = models.DecimalField(
        max_digits=12,
        decimal_places=3,
    )
    reference = models.CharField(max_length=150, blank=True)
    notes = models.TextField(blank=True)
    performed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="stock_movements",
    )
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self):
        return (
            f"{self.get_movement_type_display()} - "
            f"{self.branch_stock.product.name} "
            f"({self.quantity_change})"
        )
