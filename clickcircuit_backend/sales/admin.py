from django.contrib import admin

from .models import Sale, SaleItem


class SaleItemInline(admin.TabularInline):
    model = SaleItem
    extra = 0
    can_delete = False
    readonly_fields = (
        "product", "product_name", "sku", "quantity", "unit_price", "line_total"
    )


@admin.register(Sale)
class SaleAdmin(admin.ModelAdmin):
    list_display = (
        "receipt_number", "shop", "branch", "cashier", "payment_method",
        "total", "status", "created_at",
    )
    list_filter = ("payment_method", "status", "branch", "created_at")
    search_fields = ("receipt_number", "cashier__username", "creditor__name")
    readonly_fields = (
        "id", "receipt_number", "shop", "branch", "cashier", "payment_method",
        "creditor", "subtotal", "total", "amount_paid", "change_given",
        "status", "created_at",
    )
    inlines = [SaleItemInline]

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(SaleItem)
class SaleItemAdmin(admin.ModelAdmin):
    list_display = ("sale", "product_name", "sku", "quantity", "unit_price", "line_total")
    readonly_fields = (
        "id", "sale", "product", "product_name", "sku",
        "quantity", "unit_price", "line_total",
    )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
