"""Immutable branch cash counts and manual cash movements.

Imported at the bottom of sales/models.py, so Django discovers these models.
Do not use these models for sales, credit payments or cash-outs: those already
have their own authoritative source records.
"""
import uuid

from django.conf import settings
from django.db import models
from django.utils import timezone


class CashCount(models.Model):
    """Physical cash counted at a particular instant; resets the cash baseline."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    branch = models.ForeignKey(
        "shops.Branch", on_delete=models.PROTECT, related_name="cash_counts"
    )
    amount = models.DecimalField(max_digits=14, decimal_places=2)
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT,
        related_name="recorded_cash_counts",
    )
    notes = models.TextField(blank=True)
    client_event_id = models.UUIDField(null=True, blank=True, unique=True)
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)

    class Meta:
        ordering = ("-occurred_at", "-id")
        indexes = [models.Index(fields=("branch", "occurred_at"))]
        constraints = [models.CheckConstraint(
            condition=models.Q(amount__gte=0), name="cash_count_nonnegative"
        )]


class CashAdjustment(models.Model):
    """Cash added/removed outside sales, creditor repayments or cash-outs."""

    class Direction(models.TextChoices):
        IN = "cash_in", "Cash in"
        OUT = "cash_out", "Cash out"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    branch = models.ForeignKey(
        "shops.Branch", on_delete=models.PROTECT, related_name="cash_adjustments"
    )
    direction = models.CharField(max_length=12, choices=Direction.choices)
    amount = models.DecimalField(max_digits=14, decimal_places=2)
    occurred_at = models.DateTimeField(default=timezone.now, db_index=True)
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT,
        related_name="recorded_cash_adjustments",
    )
    reason = models.CharField(max_length=300)
    client_event_id = models.UUIDField(null=True, blank=True, unique=True)
    client_created_at = models.DateTimeField(null=True, blank=True)
    server_accepted_at = models.DateTimeField(null=True, blank=True, db_index=True)

    class Meta:
        ordering = ("-occurred_at", "-id")
        indexes = [models.Index(fields=("branch", "occurred_at"))]
        constraints = [models.CheckConstraint(
            condition=models.Q(amount__gt=0), name="cash_adjustment_positive"
        )]
