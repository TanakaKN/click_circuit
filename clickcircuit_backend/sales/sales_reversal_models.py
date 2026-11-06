"""Immutable sale-reversal audit records. Imported from sales.models."""
import uuid
from django.conf import settings
from django.db import models


class SaleReversal(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    sale = models.OneToOneField(
        'sales.Sale', on_delete=models.PROTECT, related_name='reversal',
    )
    reason = models.TextField(max_length=500)
    reversed_at = models.DateTimeField(auto_now_add=True, db_index=True)
    reversed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT,
        related_name='sale_reversals_performed',
    )
    cash_refund = models.DecimalField(max_digits=14, decimal_places=2, default=0)
    creditor_debit_reversed = models.DecimalField(max_digits=14, decimal_places=2, default=0)

    class Meta:
        ordering = ['-reversed_at', '-pk']

    def __str__(self):
        return f'Reversal of {self.sale.receipt_number}'
