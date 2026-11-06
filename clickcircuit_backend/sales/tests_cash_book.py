"""Integration checks for cash-on-hand accounting and access boundaries."""
import uuid
from decimal import Decimal

from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

from creditors.models import Creditor
from inventory.models import BranchStock, Product
from shops.models import Branch, Shop
from .cash_book_models import CashAdjustment, CashCount
from .models import CashOutCategory


class CashBookApiTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        User = get_user_model()
        cls.owner = User.objects.create_user(
            username="owner_cashbook_test", password="test-password-123", role="shopowner"
        )
        cls.shop = Shop.objects.create(
            code="cashbook-test", name="Cashbook Test", owner=cls.owner
        )
        cls.branch = Branch.objects.create(
            shop=cls.shop, code="main", name="Main Branch"
        )
        cls.product = Product.objects.create(
            shop=cls.shop, sku="CB-001", name="Test item",
            cost_price=Decimal("2.00"), standard_price=Decimal("10.00"),
        )
        cls.stock = BranchStock.objects.create(
            branch=cls.branch, product=cls.product, quantity=Decimal("20.000")
        )
        cls.creditor = Creditor.objects.create(
            shop=cls.shop, name="Cashbook Test Creditor",
            credit_limit=Decimal("500.00"), created_by=cls.owner,
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def _cash_position(self):
        response = self.client.get("/api/sales/daily-summary/")
        self.assertEqual(response.status_code, 200, response.data)
        return response.data

    def _count(self, amount="100.00", event_id=None):
        return self.client.post("/api/sales/cash-book/", {
            "action": "count", "branch_id": str(self.branch.id),
            "amount": amount,
            "client_event_id": event_id or str(uuid.uuid4()),
        }, format="json")

    def _checkout(self, method, paid="0.00"):
        payload = {
            "branch_id": str(self.branch.id),
            "payment_method": method,
            "amount_paid": paid,
            "items": [{"product_id": str(self.product.id), "quantity": "1.000"}],
        }
        if method == "credit":
            payload["creditor_id"] = str(self.creditor.id)
        response = self.client.post("/api/sales/checkout/", payload, format="json")
        self.assertEqual(response.status_code, 201, response.data)

    def test_requires_owner_count_and_cash_checkout_uses_net_of_change(self):
        self.assertIsNone(self._cash_position()["cash_available_now"])
        self.assertEqual(self._count().status_code, 201)
        self.assertEqual(self._cash_position()["cash_available_now"], "100.00")
        self._checkout("cash", paid="20.00")
        self.assertEqual(self._cash_position()["cash_available_now"], "110.00")
        self._checkout("credit")
        self.assertEqual(self._cash_position()["cash_available_now"], "110.00")

    def test_non_cash_credit_repayment_does_not_increase_till_balance(self):
        self.assertEqual(self._count().status_code, 201)
        self._checkout("credit")
        payment = self.client.post("/api/creditors/payments/", {
            "creditor_id": str(self.creditor.id),
            "branch_id": str(self.branch.id),
            "amount": "3.00", "payment_method": "bank_transfer",
        }, format="json")
        self.assertEqual(payment.status_code, 201, payment.data)
        self.assertEqual(self._cash_position()["cash_available_now"], "100.00")
        payment = self.client.post("/api/creditors/payments/", {
            "creditor_id": str(self.creditor.id),
            "branch_id": str(self.branch.id),
            "amount": "2.00", "payment_method": "cash",
        }, format="json")
        self.assertEqual(payment.status_code, 201, payment.data)
        self.assertEqual(self._cash_position()["cash_available_now"], "102.00")

    def test_adjustments_are_immutable_and_replayed_only_once(self):
        self._count()
        event_id = str(uuid.uuid4())
        payload = {
            "action": "adjust", "branch_id": str(self.branch.id),
            "direction": "cash_out", "amount": "7.00",
            "reason": "Bank deposit", "client_event_id": event_id,
        }
        a = self.client.post("/api/sales/cash-book/", payload, format="json")
        b = self.client.post("/api/sales/cash-book/", payload, format="json")
        self.assertEqual(a.status_code, 201, a.data)
        self.assertEqual(b.status_code, 200, b.data)
        self.assertEqual(CashAdjustment.objects.count(), 1)
        self.assertEqual(self._cash_position()["cash_available_now"], "93.00")
        self.assertEqual(self._count("50.00").status_code, 201)
        self.assertEqual(CashCount.objects.count(), 2)
        self.assertEqual(self._cash_position()["cash_available_now"], "50.00")

    def test_cash_expense_and_drawing_reduce_balance_without_reducing_sales(self):
        self._count()
        self._checkout("cash", paid="10.00")
        for category_name, kind, amount in (
            ("Utilities", "expense", "4.00"),
            ("Owner withdrawal", "drawing", "3.00"),
        ):
            category = CashOutCategory.objects.create(
                shop=self.shop, name=category_name, kind=kind
            )
            response = self.client.post("/api/sales/cash-outs/", {
                "branch_id": str(self.branch.id),
                "category_id": str(category.id),
                "amount": amount,
            }, format="json")
            self.assertEqual(response.status_code, 201, response.data)
        result = self._cash_position()
        self.assertEqual(result["cash_available_now"], "103.00")
        self.assertEqual(result["cash_sales_total"], "10.00")

    def test_shop_total_missing_if_an_active_branch_is_uncounted(self):
        self._count()
        second = Branch.objects.create(shop=self.shop, code="other", name="Other Branch")
        result = self._cash_position()
        self.assertIsNone(result["cash_available_now"])
        self.assertEqual(result["cash_available_status"], "partial")
        self.assertIn(str(second.pk), result["cash_uncounted_branch_ids"])

    def test_other_owner_cannot_access_or_write_cash(self):
        User = get_user_model()
        other = User.objects.create_user(
            username="other_cashbook_owner", password="test-password-123",
            role="shopowner",
        )
        Shop.objects.create(code="other-cashbook", name="Other Shop", owner=other)
        self.client.force_authenticate(other)
        response = self.client.get("/api/sales/cash-book/", {"branch_id": str(self.branch.id)})
        self.assertEqual(response.status_code, 400, response.data)
        response = self._count()
        self.assertEqual(response.status_code, 400, response.data)
