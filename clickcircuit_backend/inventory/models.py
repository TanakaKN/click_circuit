
import uuid

from django.conf import settings
from django.core.validators import MinValueValidator
from django.db import models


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
        validators=[MinValueValidator(0)],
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
                condition=models.Q(quantity__gte=0),
                name="branch_stock_quantity_nonnegative",
            ),
        ]

    def __str__(self):
        return (
            f"{self.product.name} - {self.branch.name}: "
            f"{self.quantity}"
        )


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
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self):
        return (
            f"{self.get_movement_type_display()} - "
            f"{self.branch_stock.product.name} "
            f"({self.quantity_change})"
        )
