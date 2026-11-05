"""Run from backend root: python apply_inventory_security_fix.py
Creates .bak files. Idempotent. No database reset.
"""
from pathlib import Path

views = Path('inventory/views.py')
models = Path('inventory/models.py')
for path in (views, models):
    if not path.is_file():
        raise SystemExit(f'Missing {path}; run from the Django backend directory.')
source = views.read_text(encoding='utf-8')
start = source.find('class BranchStockListView(')
end = source.find('\nclass StockReceiveView(', start)
if start < 0 or end < 0:
    raise SystemExit('Inventory views structure differs; no files changed.')
new_section = '''class BranchStockListView(
    ProductAccessMixin,
    generics.ListAPIView,
):
    """All branches in the same shop are visible; this endpoint is read-only."""
    serializer_class = BranchStockSerializer

    def get_queryset(self):
        user = self.request.user
        if user.role not in ('shopowner', 'branchmanager', 'teller'):
            raise PermissionDenied('Your role cannot access routine branch stock.')
        shop = self.get_user_shop()
        return (
            BranchStock.objects.filter(
                branch__shop=shop,
                branch__shop__status='active',
                branch__status='active',
                product__shop=shop,
                product__active=True,
            )
            .select_related('branch', 'branch__shop', 'product')
            .order_by('branch__name', 'product__name')
        )

'''
# Keep all-shop read access. Receiving is already restricted to assigned branch.
updated = source[:start] + new_section + source[end:]
if 'quantity_change=quantity_change,' not in updated:
    raise SystemExit('Expected stock adjustment implementation not found; no files changed.')
model_source = models.read_text(encoding='utf-8')
marker = 'class StockMovement(models.Model):'
pos = model_source.find(marker)
if pos < 0:
    raise SystemExit('StockMovement model missing; no files changed.')
part = model_source[pos:]
old = '''        validators=[MinValueValidator(0)],
    )'''
if old not in part:
    raise SystemExit('StockMovement quantity_change validator differs; no files changed.')
part = part.replace(old, '''    )''', 1)
model_updated = model_source[:pos] + part
# Stock adjustments may be negative; received/sold validations remain at their endpoints.
for path, old_text, new_text in ((views, source, updated), (models, model_source, model_updated)):
    backup = path.with_suffix(path.suffix + '.bak')
    if not backup.exists():
        backup.write_text(old_text, encoding='utf-8')
    path.write_text(new_text, encoding='utf-8')
print('Inventory files updated. Run: python manage.py makemigrations inventory')
print('Then: python manage.py migrate && python manage.py check')
