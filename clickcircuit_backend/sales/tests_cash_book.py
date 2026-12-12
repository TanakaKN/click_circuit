"""Integration checks for cash-on-hand accounting and access boundaries."""
import uuid
from datetime import timedelta
from decimal import Decimal

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from creditors.models import Creditor
from inventory.models import BranchStock, Product
from shops.models import Branch, BranchStaffAssignment, Shop
from .cash_book_models import CashAdjustment, CashCount
from .daily_cash_accounts import tellers_for_branch
from .models import CashOutCategory, Sale, SaleItem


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
        changed_replay = self.client.post(
            "/api/sales/cash-book/",
            {**payload, "amount": "8.00"},
            format="json",
        )
        self.assertEqual(changed_replay.status_code, 409, changed_replay.data)
        self.assertEqual(CashAdjustment.objects.count(), 1)
        position = self._cash_position()
        self.assertEqual(position["cash_available_now"], "93.00", position)
        self.assertEqual(self._count("50.00").status_code, 201)
        self.assertEqual(CashCount.objects.count(), 2)
        self.assertEqual(self._cash_position()["cash_available_now"], "50.00")

    def test_same_event_id_with_changed_cash_book_action_is_rejected(self):
        event_id = str(uuid.uuid4())
        count = self._count(event_id=event_id)
        self.assertEqual(count.status_code, 201, count.data)

        adjustment = self.client.post("/api/sales/cash-book/", {
            "action": "adjust", "branch_id": str(self.branch.id),
            "direction": "cash_out", "amount": "7.00",
            "reason": "Bank deposit", "client_event_id": event_id,
        }, format="json")
        self.assertEqual(adjustment.status_code, 409, adjustment.data)
        self.assertEqual(CashCount.objects.count(), 1)
        self.assertEqual(CashAdjustment.objects.count(), 0)

    def test_cash_position_uses_server_acceptance_for_offline_sale(self):
        self._count()
        claimed_time = timezone.now() - timedelta(days=2)
        response = self.client.post("/api/sales/checkout/", {
            "branch_id": str(self.branch.id),
            "payment_method": "cash",
            "amount_paid": "10.00",
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": claimed_time.isoformat(),
            "items": [{"product_id": str(self.product.id), "quantity": "1.000"}],
        }, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        position = self._cash_position()
        self.assertEqual(position["cash_available_now"], "110.00", position)

    def test_unverified_historical_cash_count_is_not_a_trusted_baseline(self):
        claimed_time = timezone.now() - timedelta(days=20)
        CashCount.objects.create(
            branch=self.branch,
            amount=Decimal("900.00"),
            recorded_by=self.owner,
            occurred_at=claimed_time,
            client_created_at=claimed_time,
            server_accepted_at=None,
        )

        position = self._cash_position()
        self.assertIsNone(position["cash_available_now"])
        self.assertEqual(
            position["cash_available_status"],
            "incomplete_unverified_time",
        )
        history = self.client.get(
            "/api/sales/cash-book/",
            {"branch_id": str(self.branch.id)},
        )
        self.assertEqual(history.status_code, 200, history.data)
        self.assertEqual(
            history.data["cash_available_branches"][0]["timestamp_integrity"][
                "unverified_count"
            ],
            1,
        )
        self.assertIsNone(history.data["recent_cash_counts"][0]["created_at"])
        self.assertEqual(
            history.data["recent_cash_counts"][0]["timestamp_source"],
            "client_claimed",
        )

    def test_unverified_cash_adjustment_cannot_change_current_position(self):
        self.assertEqual(self._count().status_code, 201)
        claimed_time = timezone.now() - timedelta(days=20)
        CashAdjustment.objects.create(
            branch=self.branch,
            direction=CashAdjustment.Direction.OUT,
            amount=Decimal("75.00"),
            recorded_by=self.owner,
            reason="Historical adjustment with unknown acceptance time",
            occurred_at=claimed_time,
            client_created_at=claimed_time,
            server_accepted_at=None,
        )

        position = self._cash_position()
        self.assertIsNone(position["cash_available_now"])
        self.assertEqual(
            position["cash_available_status"],
            "incomplete_unverified_time",
        )
        cash_book = self.client.get(
            "/api/sales/cash-book/",
            {"branch_id": str(self.branch.id)},
        )
        self.assertEqual(cash_book.status_code, 200, cash_book.data)
        self.assertEqual(
            cash_book.data["cash_available_branches"][0]["timestamp_integrity"][
                "unverified_count"
            ],
            1,
        )

    def test_legacy_client_date_uses_server_recorded_date_and_is_marked_incomplete(self):
        claimed_time = timezone.now() - timedelta(days=3)
        sale = Sale.objects.create(
            shop=self.shop,
            branch=self.branch,
            cashier=self.owner,
            payment_method=Sale.PaymentMethod.CASH,
            subtotal=Decimal("10.00"),
            total=Decimal("10.00"),
            amount_paid=Decimal("10.00"),
            occurred_at=claimed_time,
            client_created_at=claimed_time,
            server_accepted_at=None,
        )

        accepted_day = timezone.localdate(sale.created_at).isoformat()
        claimed_day = timezone.localdate(claimed_time).isoformat()
        report = self.client.get(
            "/api/sales/business-report/",
            {"start_date": accepted_day, "end_date": accepted_day},
        )
        self.assertEqual(report.status_code, 200, report.data)
        self.assertEqual(report.data["summary"]["total_sales"], "10.00")
        integrity = report.data["transaction_time_integrity"]
        self.assertEqual(integrity["status"], "incomplete")
        self.assertEqual(integrity["server_recorded_fallback_count"], 1)

        claimed_date_report = self.client.get(
            "/api/sales/business-report/",
            {"start_date": claimed_day, "end_date": claimed_day},
        )
        self.assertEqual(claimed_date_report.status_code, 200)
        self.assertEqual(
            claimed_date_report.data["summary"]["total_sales"],
            "0.00",
        )

        record = self.client.get(
            "/api/sales/records/",
            {"start_date": accepted_day, "end_date": accepted_day},
        )
        self.assertEqual(record.status_code, 200, record.data)
        self.assertEqual(
            record.data["results"][0]["created_at"],
            sale.created_at.isoformat(),
        )
        self.assertEqual(
            record.data["results"][0]["occurred_at"],
            claimed_time.isoformat(),
        )
        sale.refresh_from_db()
        self.assertIsNone(sale.server_accepted_at)
        self.assertEqual(sale.occurred_at, claimed_time)

    def test_legacy_backdated_sale_does_not_change_cash_position_or_reversal_date(self):
        self._count()
        count = CashCount.objects.get()
        claimed_time = count.server_accepted_at - timedelta(days=2)
        sale = Sale.objects.create(
            shop=self.shop,
            branch=self.branch,
            cashier=self.owner,
            payment_method=Sale.PaymentMethod.CASH,
            subtotal=Decimal("10.00"),
            total=Decimal("10.00"),
            amount_paid=Decimal("10.00"),
            occurred_at=claimed_time,
            client_created_at=claimed_time,
            server_accepted_at=None,
        )
        SaleItem.objects.create(
            sale=sale,
            product=self.product,
            product_name=self.product.name,
            sku=self.product.sku,
            quantity=Decimal("1.000"),
            cost_price=self.product.cost_price,
            unit_price=Decimal("10.00"),
            line_total=Decimal("10.00"),
        )

        self.assertEqual(self._cash_position()["cash_available_now"], "110.00")
        reversal = self.client.post(
            f"/api/sales/records/{sale.id}/reverse/",
            {
                "reason": "Reverse this historical test sale",
                "cash_refund_confirmed": True,
            },
            format="json",
        )
        self.assertEqual(reversal.status_code, 201, reversal.data)
        self.assertEqual(self._cash_position()["cash_available_now"], "100.00")
        self.assertEqual(CashAdjustment.objects.count(), 0)
        sale.refresh_from_db()
        self.assertEqual(sale.occurred_at, claimed_time)
        self.assertIsNone(sale.server_accepted_at)

    def test_cash_sale_reversal_uses_server_time_not_claimed_time_vs_count(self):
        self._count()
        claimed_time = timezone.now() - timedelta(days=2)
        checkout = self.client.post("/api/sales/checkout/", {
            "branch_id": str(self.branch.id),
            "payment_method": "cash",
            "amount_paid": "10.00",
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": claimed_time.isoformat(),
            "items": [{"product_id": str(self.product.id), "quantity": "1.000"}],
        }, format="json")
        self.assertEqual(checkout.status_code, 201, checkout.data)
        sale = Sale.objects.get()
        self.assertLess(sale.occurred_at, CashCount.objects.get().occurred_at)
        self.assertGreater(
            sale.server_accepted_at,
            CashCount.objects.get().server_accepted_at,
        )

        reversal = self.client.post(
            f"/api/sales/records/{sale.id}/reverse/",
            {
                "reason": "Refunding the incorrectly recorded sale",
                "cash_refund_confirmed": True,
            },
            format="json",
        )
        self.assertEqual(reversal.status_code, 201, reversal.data)
        self.assertEqual(self._cash_position()["cash_available_now"], "100.00")
        self.assertEqual(CashAdjustment.objects.count(), 0)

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

    def test_inactive_teller_is_excluded_from_operational_teller_list(self):
        User = get_user_model()
        inactive_teller = User.objects.create_user(
            username="inactive_cashbook_teller",
            password="test-password-123",
            role=User.Role.TELLER,
            is_active=False,
        )
        BranchStaffAssignment.objects.create(
            user=inactive_teller,
            branch=self.branch,
        )

        tellers = tellers_for_branch(self.branch.id, timezone.localdate())
        self.assertNotIn(inactive_teller, tellers)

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
