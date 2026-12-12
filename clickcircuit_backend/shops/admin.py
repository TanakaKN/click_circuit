from django.contrib import admin

from shops.models import ShopResetAudit


@admin.register(ShopResetAudit)
class ShopResetAuditAdmin(admin.ModelAdmin):
    list_display = ("shop", "performed_by_username", "reset_at", "request_id")
    readonly_fields = (
        "shop",
        "performed_by",
        "performed_by_username",
        "request_id",
        "reset_at",
        "summary",
    )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
