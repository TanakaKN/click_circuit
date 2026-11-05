
from django.contrib import admin

from .models import BranchStock, Product, StockMovement


@admin.register(Product)
class ProductAdmin(admin.ModelAdmin):
    list_display = (
        "name",
        "sku",
        "barcode",
        "category",
        "standard_price",
        "active",
    )
    search_fields = ("name", "sku", "barcode")
    list_filter = ("active", "category")
    ordering = ("name",)


@admin.register(BranchStock)
class BranchStockAdmin(admin.ModelAdmin):
    list_display = (
        "product",
        "branch",
        "quantity",
        "updated_at",
    )
    search_fields = (
        "product__name",
        "product__sku",
        "branch__name",
    )
    list_filter = ("branch",)
    ordering = ("branch__name", "product__name")


@admin.register(StockMovement)
class StockMovementAdmin(admin.ModelAdmin):
    list_display = (
        "branch_stock",
        "movement_type",
        "quantity_change",
        "quantity_before",
        "quantity_after",
        "performed_by",
        "created_at",
    )
    search_fields = (
        "branch_stock__product__name",
        "branch_stock__product__sku",
        "reference",
        "performed_by__username",
    )
    list_filter = ("movement_type", "created_at")
    readonly_fields = (
        "branch_stock",
        "movement_type",
        "quantity_change",
        "quantity_before",
        "quantity_after",
        "reference",
        "notes",
        "performed_by",
        "created_at",
    )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
