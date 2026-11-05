
from django.contrib.auth.models import AbstractUser
from django.db import models


class User(AbstractUser):
    class Role(models.TextChoices):
        PLATFORM_ADMIN = "platformadmin", "Platform Admin"
        SHOP_OWNER = "shopowner", "Shop Owner"
        BRANCH_MANAGER = "branchmanager", "Branch Manager"
        TELLER = "teller", "Teller"

    role = models.CharField(
        max_length=20,
        choices=Role.choices,
        default=Role.TELLER,
    )
    must_change_password = models.BooleanField(default=False)

    def __str__(self):
        return f"{self.username} ({self.role})"


class AuditLog(models.Model):
    actor = models.ForeignKey(
        "accounts.User",
        on_delete=models.SET_NULL,
        related_name="audit_actions",
        null=True,
        blank=True,
    )
    actor_username_snapshot = models.CharField(
        max_length=150,
        blank=True,
        default="",
        help_text=(
            "Historical username of the actor, retained if the "
            "account is permanently deleted."
        ),
    )
    action = models.CharField(max_length=100)
    target_type = models.CharField(max_length=100)
    target_id = models.CharField(max_length=100)
    details = models.JSONField(default=dict, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self):
        actor_name = (
            self.actor.username
            if self.actor_id
            else self.actor_username_snapshot or "Deleted account"
        )
        return f"{actor_name}: {self.action}"
