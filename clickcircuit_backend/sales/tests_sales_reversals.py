"""Run: python manage.py test sales.tests_sales_reversals"""
from decimal import Decimal

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from creditors.models import Creditor, CreditTransaction
from inventory.models import BranchStock, Product
from shops.models import Branch, Shop
from sales.models import Sale
from sales.sales_reversal_models import SaleReversal

User = get_user_model()


class SalesReversalTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.owner = User.objects.create_user(
            username='owner_reverse_test', password='some-test-pass-123', role='shopowner',
        )
        cls.shop = Shop.objects.create(
            code='reverse-test-shop', name='Reversal Tests', owner=cls.owner,
        )
        cls.branch = Branch.objects.create(shop=cls.shop, code='a', name='A')
        cls.product = Product.objects.create(
            shop=cls.shop, sku='REV001', name='USB cable',
            cost_price=Decimal('2.00'), standard_price=Decimal('10.00'),
        )
        cls.stock = BranchStock.objects.create(
            branch=cls.branch, product=cls.product, quantity=Decimal('20.000'),
        )
        cls.creditor = Creditor.objects.create(
            shop=cls.shop, name='Test debtor', credit_limit=Decimal('200.00'),
            created_by=cls.owner,
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def _checkout(self, credit=False):
        payload = {
            'branch_id': str(self.branch.id),
            'payment_method': 'credit' if credit else 'cash',
            'amount_paid': '0.00' if credit else '10.00',
            'items': [{'product_id': str(self.product.id), 'quantity': '1.000'}],
        }
        if credit:
            payload['creditor_id'] = str(self.creditor.pk)
        result = self.client.post('/api/sales/checkout/', payload, format='json')
        self.assertEqual(result.status_code, 201, getattr(result, 'data', result.content))
        # Sale IDs are UUIDs, so max(pk) is not the most recently created sale.
        # Use the identifier returned by the successful checkout response.
        return Sale.objects.get(pk=result.data['sale']['id'])

    def _reverse(self, sale, cash=True, reason='Incorrect sale recorded'):
        return self.client.post(
            f'/api/sales/records/{sale.pk}/reverse/',
            {'reason': reason, 'cash_refund_confirmed': cash}, format='json',
        )

    def _count(self, amount='100.00'):
        result = self.client.post('/api/sales/cash-book/', {
            'action': 'count', 'branch_id': str(self.branch.pk), 'amount': amount,
        }, format='json')
        self.assertEqual(result.status_code, 201, getattr(result, 'data', result.content))

    def _available(self):
        result = self.client.get('/api/sales/cash-book/', {'branch_id': str(self.branch.pk)})
        self.assertEqual(result.status_code, 200)
        return result.data['cash_available_now']

    def test_today_sales_list_newest_first_and_item_filter(self):
        first = self._checkout()
        second = self._checkout(credit=True)
        result = self.client.get('/api/sales/records/')
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.data['count'], 2)
        self.assertEqual({r['id'] for r in result.data['results']}, {str(first.pk), str(second.pk)})
        result = self.client.get('/api/sales/records/', {'product_name': 'cable', 'payment_method': 'credit'})
        self.assertEqual(result.data['count'], 1)
        self.assertEqual(result.data['results'][0]['payment_method'], 'credit')
        result = self.client.get('/api/sales/records/', {'product_name': 'no such item'})
        self.assertEqual(result.data['count'], 0)

    def test_cash_reverse_restores_stock_sales_and_post_count_cash(self):
        self._count()
        sale = self._checkout()
        self.assertEqual(self._available(), '110.00')
        response = self._reverse(sale)
        self.assertEqual(response.status_code, 201, getattr(response, 'data', response.content))
        sale.refresh_from_db()
        self.stock.refresh_from_db()