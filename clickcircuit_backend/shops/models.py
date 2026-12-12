
import uuid
from datetime import time

from django.conf import settings
from django.db import models
from django.utils import timezone


class Shop(models.Model):
    class Status(models.TextChoices):
        ACTIVE = "active", "Active"
        SUSPENDED = "suspended", "Suspended"
        CLOSED = "closed", "Closed"

    class SyncInterval(models.TextChoices):
        INSTANT = "instant", "Instantly"
        SECONDS_30 = "30_seconds", "Every 30 seconds"
        MINUTES_2 = "2_minutes", "Every 2 minutes"
        MINUTES_5 = "5_minutes", "Every 5 minutes"
        MINUTES_15 = "15_minutes", "Every 15 minutes"
        MINUTES_30 = "30_minutes", "Every 30 minutes"
        HOUR_1 = "1_hour", "Every hour"
        DAY_1 = "1_day", "Every day"
        DAYS_7 = "7_days", "Every 7 days"
        DAYS_30 = "30_days", "Every 30 days"
        MANUAL = "manual", "Manual only"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    code = models.SlugField(max_length=50, unique=True)
    name = models.CharField(max_length=200)
    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="owned_shops",
        limit_choices_to={"role": "shopowner"},
    )
    phone = models.CharField(max_length=30, blank=True)
    email = models.EmailField(blank=True)
    address = models.TextField(blank=True)
    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.ACTIVE,
    )
    branch_limit = models.PositiveIntegerField(default=2, help_text="Maximum branches authorized by platform admin.")
    sync_interval = models.CharField(
        max_length=20,
        choices=SyncInterval.choices,
        default=SyncInterval.INSTANT,
    )
    operating_hours_enabled = models.BooleanField(default=False)
    opening_time = models.TimeField(default=time(8, 0))
    closing_time = models.TimeField(default=time(18, 0))
    operating_days = models.JSONField(default=list)
    business_timezone = models.CharField(
        max_length=64,
        default=settings.TIME_ZONE,
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["name"]

    def __str__(self):
        return f"{self.name} ({self.code})"


class ShopClosureRequest(models.Model):
    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"
        CANCELLED = "cancelled", "Cancelled"
        RESTORED = "restored", "Restored"
        DELETED = "deleted", "Deleted"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    shop = models.ForeignKey(
        Shop,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="closure_requests",
    )
    requested_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="shop_closure_requests",
    )
    shop_id_snapshot = models.CharField(max_length=36, blank=True)
    shop_name_snapshot = models.CharField(max_length=200, blank=True)
    shop_code_snapshot = models.CharField(max_length=50, blank=True)
    shop_owner_username_snapshot = models.CharField(max_length=150, blank=True)
    requested_by_username_snapshot = models.CharField(max_length=150, blank=True)
    reason = models.TextField()
    status = models.CharField(
        max_length=16,
        choices=Status.choices,
        default=Status.PENDING,
    )
    requested_at = models.DateTimeField(auto_now_add=True)
    decided_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="decided_shop_closures",
    )
    decided_at = models.DateTimeField(null=True, blank=True)
    decision_reason = models.TextField(blank=True)
    scheduled_deletion_at = models.DateTimeField(null=True, blank=True)
    restored_at = models.DateTimeField(null=True, blank=True)
    restored_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="restored_shop_closures",
    )
    restoration_reason = models.TextField(blank=True)
    deletion_completed_at = models.DateTimeField(null=True, blank=True)
    deletion_attempt_count = models.PositiveIntegerField(default=0)
    deletion_last_attempt_at = models.DateTimeField(null=True, blank=True)
    deletion_last_failure_category = models.CharField(max_length=32, blank=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-requested_at"]
        constraints = [
            models.UniqueConstraint(
                fields=["shop"],
                condition=models.Q(status="pending"),
                name="one_pending_closure_per_shop",
            ),
        ]

    def save(self, *args, **kwargs):
        if self.shop_id:
            if not self.shop_id_snapshot:
                self.shop_id_snapshot = str(self.shop_id)
            if not self.shop_name_snapshot:
                self.shop_name_snapshot = self.shop.name
            if not self.shop_code_snapshot:
                self.shop_code_snapshot = self.shop.code
            if not self.shop_owner_username_snapshot:
                self.shop_owner_username_snapshot = self.shop.owner.username
        if self.requested_by_id and not self.requested_by_username_snapshot:
            self.requested_by_username_snapshot = self.requested_by.username
        super().save(*args, **kwargs)


class ShopLifecycleEvent(models.Model):
    class EventType(models.TextChoices):
        REQUESTED = "requested", "Requested"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"
        CANCELLED = "cancelled", "Cancelled"
        RESTORED = "restored", "Restored"
        DELETED = "deleted", "Deleted"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    request_id = models.CharField(max_length=36, db_index=True)
    shop_id = models.CharField(max_length=36, db_index=True)
    shop_name = models.CharField(max_length=200)
    shop_code = models.CharField(max_length=50)
    event_type = models.CharField(max_length=16, choices=EventType.choices)
    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="shop_lifecycle_events",
    )
    actor_username_snapshot = models.CharField(max_length=150, blank=True)
    reason = models.TextField(blank=True)
    details = models.JSONField(default=dict, blank=True)
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)

    class Meta:
        ordering = ["occurred_at", "id"]
        constraints = [
            models.UniqueConstraint(
                fields=["request_id", "event_type"],
                name="unique_shop_lifecycle_event",
            ),
        ]


class ShopDeletionTombstone(models.Model):
    request_id = models.CharField(max_length=36, primary_key=True)
    deleted_at = models.DateTimeField(default=timezone.now)


class ShopResetAudit(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    shop = models.ForeignKey(
        Shop,
        on_delete=models.PROTECT,
        related_name="reset_audits",
    )
    performed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="shop_reset_audits",
    )
    performed_by_username = models.CharField(max_length=150)
    request_id = models.UUIDField(unique=True)
    reset_at = models.DateTimeField(auto_now_add=True)
    summary = models.JSONField(default=dict)

    def save(self, *args, **kwargs):
        if self.pk and ShopResetAudit.objects.filter(pk=self.pk).exists():
            raise ValueError("Shop reset audit records are immutable.")
        return super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise ValueError("Shop reset audit records are immutable.")

    def __str__(self):
        return f"Reset for {self.shop_id} by {self.performed_by_username}"


class Branch(models.Model):
    class Status(models.TextChoices):
        ACTIVE = "active", "Active"
        SUSPENDED = "suspended", "Suspended"
        CLOSED = "closed", "Closed"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    shop = models.ForeignKey(
        Shop,
        on_delete=models.PROTECT,
        related_name="branches",
    )
    code = models.SlugField(max_length=50)
    name = models.CharField(max_length=200)
    phone = models.CharField(max_length=30, blank=True)
    email = models.EmailField(blank=True)
    address = models.TextField(blank=True)
    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.ACTIVE,
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["name"]
        constraints = [
            models.UniqueConstraint(
                fields=["shop", "code"],
                name="unique_branch_code_per_shop",
            ),
        ]

    def __str__(self):
        return f"{self.name} ({self.shop.code}/{self.code})"


class BranchStaffAssignment(models.Model):
    class Status(models.TextChoices):
        ACTIVE = "active", "Active"
        INACTIVE = "inactive", "Inactive"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="branch_assignments",
    )
    branch = models.ForeignKey(
        Branch,
        on_delete=models.PROTECT,
        related_name="staff_assignments",
    )
    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.ACTIVE,
    )
    assigned_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["branch__name", "user__username"]
        constraints = [
            models.UniqueConstraint(
                fields=["user"],
                condition=models.Q(status="active"),
                name="unique_active_branch_assignment_per_user",
            ),
        ]

    def __str__(self):
        return (
            f"{self.user.username} - {self.branch.name} "
            f"({self.status})"
        )


class BranchTransferRequest(models.Model):
    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    employee = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="branch_transfer_requests",
    )
    current_branch = models.ForeignKey(
        Branch,
        on_delete=models.PROTECT,
        related_name="outgoing_transfer_requests",
    )
    destination_branch = models.ForeignKey(
        Branch,
        on_delete=models.PROTECT,
        related_name="incoming_transfer_requests",
    )
    requested_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="requested_branch_transfers",
    )
    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.PENDING,
    )
    reviewed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="reviewed_branch_transfers",
        null=True,
        blank=True,
    )
    reviewed_at = models.DateTimeField(null=True, blank=True)
    decision_notes = models.TextField(blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(
                fields=["status", "created_at"],
                name="branch_transfer_status_created",
            ),
            models.Index(
                fields=["employee", "status"],
                name="transfer_employee_status",
            ),
        ]
        constraints = [
            models.CheckConstraint(
                condition=~models.Q(
                    current_branch=models.F("destination_branch")
                ),
                name="transfer_branches_must_differ",
            ),
            models.UniqueConstraint(
                fields=["employee"],
                condition=models.Q(status="pending"),
                name="one_pending_transfer_per_employee",
            ),
        ]

    def __str__(self):
        return (
            f"{self.employee.username}: "
            f"{self.current_branch.name} to "
            f"{self.destination_branch.name} ({self.status})"
        )


class DeletedBranchArchive(models.Model):
    """Summary only; deliberately independent of operational records."""

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    original_branch_id = models.CharField(max_length=36, db_index=True)
    branch_code = models.CharField(max_length=50)
    branch_name = models.CharField(max_length=200)

    original_shop_id = models.CharField(max_length=36, db_index=True)
    shop_code = models.CharField(max_length=50)
    shop_name = models.CharField(max_length=200)

    original_created_at = models.DateTimeField(null=True, blank=True)
    deleted_at = models.DateTimeField(auto_now_add=True)
    deleted_by_username = models.CharField(max_length=150)
    deletion_reason = models.TextField()

    employee_count = models.PositiveIntegerField(default=0)
    product_count = models.PositiveIntegerField(default=0)
    stock_quantity_total = models.DecimalField(
        max_digits=18,
        decimal_places=3,
        default=0,
    )
    sales_total = models.DecimalField(
        max_digits=18,
        decimal_places=2,
        null=True,
        blank=True,
        help_text="Unavailable until sales functionality is implemented.",
    )
    summary = models.JSONField(default=dict, blank=True)

    class Meta:
        ordering = ["-deleted_at"]

    def __str__(self):
        return f"Deleted branch: {self.branch_name} ({self.branch_code})"


class DeletedShopArchive(models.Model):
    """Summary only; deliberately independent of operational records."""

    id = models.UUIDField(
        primary_key=True,
        default=uuid.uuid4,
        editable=False,
    )
    original_shop_id = models.CharField(max_length=36, db_index=True)
    shop_code = models.CharField(max_length=50)
    shop_name = models.CharField(max_length=200)

    owner_username = models.CharField(max_length=150)
    owner_display_name = models.CharField(max_length=300, blank=True)

    original_created_at = models.DateTimeField(null=True, blank=True)
    deleted_at = models.DateTimeField(auto_now_add=True)
    closure_request_id = models.CharField(max_length=36, blank=True)
    deactivation_approved_at = models.DateTimeField(null=True, blank=True)
    scheduled_deletion_at = models.DateTimeField(null=True, blank=True)
    permanently_deleted_at = models.DateTimeField(null=True, blank=True)
    deleted_by_username = models.CharField(max_length=150)
    deletion_reason = models.TextField()

    branch_count = models.PositiveIntegerField(default=0)
    employee_count = models.PositiveIntegerField(default=0)
    product_count = models.PositiveIntegerField(default=0)
    stock_quantity_total = models.DecimalField(
        max_digits=18,
        decimal_places=3,
        default=0,
    )
    sales_total = models.DecimalField(
        max_digits=18,
        decimal_places=2,
        null=True,
        blank=True,
        help_text="Unavailable until sales functionality is implemented.",
    )
    summary = models.JSONField(default=dict, blank=True)

    class Meta:
        ordering = ["-deleted_at"]

    def __str__(self):
        return f"Deleted shop: {self.shop_name} ({self.shop_code})"


class BranchReceiptSettings(models.Model):
    """Display-only receipt identity; never modifies official shop/branch details."""
    branch = models.OneToOneField(Branch, on_delete=models.CASCADE, related_name='receipt_settings')
    business_name = models.CharField(max_length=200, blank=True)
    branch_name = models.CharField(max_length=200, blank=True)
    phone_numbers = models.CharField(max_length=200, blank=True)
    address = models.CharField(max_length=500, blank=True)
    footer_message = models.CharField(max_length=300, default='Thank you for shopping with us!')
    updated_at = models.DateTimeField(auto_now=True)

    def as_payload(self):
        return {
            'branch_id': str(self.branch_id),
            'business_name': self.business_name or self.branch.shop.name,
            'branch_name': self.branch_name or self.branch.name,
            'phone_numbers': self.phone_numbers or self.branch.phone,
            'address': self.address or self.branch.address,
            'footer_message': self.footer_message,
        }


class BranchExpansionRequest(models.Model):
    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    shop = models.ForeignKey(Shop, on_delete=models.PROTECT, related_name="branch_expansion_requests")
    requested_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="branch_expansion_requests")
    requested_limit = models.PositiveIntegerField()
    reason = models.TextField(blank=True)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.PENDING)
    reviewed_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.PROTECT, related_name="reviewed_branch_expansion_requests")
    reviewed_at = models.DateTimeField(null=True, blank=True)
    review_note = models.TextField(blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        constraints = [models.UniqueConstraint(fields=["shop"], condition=models.Q(status="pending"), name="one_pending_branch_expansion_per_shop")]
