from decimal import Decimal
from datetime import timedelta
import uuid

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from accounts.models import AuditLog
from creditors.models import Creditor, CreditorPayment, CreditTransaction
from inventory.models import BranchStock, Product, StockMovement
from shops.models import Branch, BranchStaffAssignment, Shop
from sales.models import CashOutCategory, CashOutEntry, Sale, SaleItem

User = get_user_model()


class CheckoutApiTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.owner = User.objects.create_user(
            username="owner_checkout_test",
            password="test-password-123",
            role="shopowner",
        )
        cls.shop = Shop.objects.create(
            code="checkout-test-shop",
            name="Checkout Test Shop",
            owner=cls.owner,
        )
        cls.branch = Branch.objects.create(
            shop=cls.shop,
            code="main",
            name="Main Branch",
        )
        cls.product = Product.objects.create(
            shop=cls.shop,
            sku="TEST-001",
            name="Test Charger",
            cost_price=Decimal("4.00"),
            standard_price=Decimal("10.00"),
        )
        cls.stock = BranchStock.objects.create(
            branch=cls.branch,
            product=cls.product,
            quantity=Decimal("5.000"),
        )
        cls.creditor = Creditor.objects.create(
            shop=cls.shop,
            name="Test Creditor",
            credit_limit=Decimal("100.00"),
            created_by=cls.owner,
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def checkout_payload(self, **overrides):
        payload = {
            "branch_id": str(self.branch.id),
            "payment_method": "cash",
            "amount_paid": "25.00",
            "items": [{"product_id": str(self.product.id), "quantity": "2.000"}],
        }
        payload.update(overrides)
        return payload

    def test_cash_checkout_records_sale_and_deducts_stock(self):
        response = self.client.post(
            "/api/sales/checkout/", self.checkout_payload(), format="json"
        )
        self.assertEqual(response.status_code, 201, response.data)
        sale = Sale.objects.get()
        self.stock.refresh_from_db()
        self.assertEqual(sale.total, Decimal("20.00"))
        self.assertEqual(sale.change_given, Decimal("5.00"))
        self.assertEqual(self.stock.quantity, Decimal("3.000"))
        self.assertEqual(SaleItem.objects.filter(sale=sale).count(), 1)
        self.assertEqual(
            SaleItem.objects.get(sale=sale).cost_price,
            Decimal("4.00"),
        )
        self.assertEqual(
            StockMovement.objects.filter(reference=sale.receipt_number).count(), 1
        )
        self.assertTrue(
            AuditLog.objects.filter(action="sale.completed", target_id=str(sale.id)).exists()
        )

    def test_owner_business_report_uses_sale_time_cost_snapshot(self):
        checkout = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(),
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)

        day = timezone.localdate().isoformat()
        response = self.client.get(
            "/api/sales/business-report/",
            {"start_date": day, "end_date": day},
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["summary"]["total_sales"], "20.00")
        self.assertEqual(response.data["summary"]["gross_profit"], "12.00")
        self.assertTrue(response.data["summary"]["profit_data_complete"])
        self.assertEqual(response.data["branches"][0]["branch_name"], "Main Branch")
        self.assertEqual(response.data["products"][0]["product_name"], "Test Charger")

    def test_replayed_checkout_event_does_not_create_a_second_sale(self):
        event_id = str(uuid.uuid4())
        payload = self.checkout_payload(client_event_id=event_id)

        first = self.client.post(
            "/api/sales/checkout/", payload, format="json"
        )
        second = self.client.post(
            "/api/sales/checkout/", payload, format="json"
        )

        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(second.status_code, 200, second.data)
        self.assertEqual(Sale.objects.count(), 1)
        self.stock.refresh_from_db()
        self.assertEqual(self.stock.quantity, Decimal("3.000"))

    def test_synced_offline_sale_keeps_original_business_date(self):
        occurred_at = timezone.now() - timedelta(days=1)
        response = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(
                client_event_id=str(uuid.uuid4()),
                client_created_at=occurred_at.isoformat(),
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)

        business_day = timezone.localdate(occurred_at).isoformat()
        report = self.client.get(
            "/api/sales/business-report/",
            {"start_date": business_day, "end_date": business_day},
        )
        self.assertEqual(report.status_code, 200, report.data)
        self.assertEqual(report.data["summary"]["transaction_count"], 1)
        self.assertEqual(report.data["summary"]["total_sales"], "20.00")

    def test_replayed_credit_payment_event_is_applied_once(self):
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "creditor_id": str(self.creditor.id),
            "branch_id": str(self.branch.id),
            "amount": "10.00",
            "payment_method": "cash",
        }

        first = self.client.post(
            "/api/creditors/payments/", payload, format="json"
        )
        second = self.client.post(
            "/api/creditors/payments/", payload, format="json"
        )

        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(second.status_code, 200, second.data)
        self.assertEqual(CreditorPayment.objects.count(), 1)

    def test_expense_entry_is_idempotent_and_reduces_net_not_gross_profit(self):
        checkout = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(),
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)
        category = CashOutCategory.objects.create(
            shop=self.shop,
            kind=CashOutCategory.Kind.EXPENSE,
            name="Utilities",
        )
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "branch_id": str(self.branch.id),
            "category_id": str(category.id),
            "amount": "3.00",
            "notes": "Electricity",
        }
        first = self.client.post("/api/sales/cash-outs/", payload, format="json")
        second = self.client.post("/api/sales/cash-outs/", payload, format="json")
        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(second.status_code, 200, second.data)
        self.assertEqual(CashOutEntry.objects.count(), 1)

        day = timezone.localdate().isoformat()
        report = self.client.get(
            "/api/sales/business-report/",
            {"start_date": day, "end_date": day},
        )
        summary = report.data["summary"]
        self.assertEqual(summary["gross_profit"], "12.00")
        self.assertEqual(summary["expense_total"], "3.00")
        self.assertEqual(summary["net_profit"], "9.00")
        self.assertEqual(summary["cash_balance_change"], "17.00")

    def test_insufficient_cash_does_not_create_sale_or_deduct_stock(self):
        response = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(amount_paid="19.99"),
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertEqual(Sale.objects.count(), 0)
        self.stock.refresh_from_db()
        self.assertEqual(self.stock.quantity, Decimal("5.000"))

    def test_insufficient_stock_does_not_create_sale(self):
        response = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(items=[{
                "product_id": str(self.product.id), "quantity": "7.001"
            }]),
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertEqual(Sale.objects.count(), 0)
        self.stock.refresh_from_db()
        self.assertEqual(self.stock.quantity, Decimal("5.000"))

    def test_sales_allow_shortfall_to_minus_two_but_not_beyond(self):
        self.stock.quantity = Decimal("0")
        self.stock.save(update_fields=["quantity"])
        for expected in (Decimal("-1"), Decimal("-2")):
            response = self.client.post(
                "/api/sales/checkout/",
                self.checkout_payload(items=[{
                    "product_id": str(self.product.id), "quantity": "1"
                }]),
                format="json",
            )
            self.assertEqual(response.status_code, 201, response.data)
            self.stock.refresh_from_db()
            self.assertEqual(self.stock.quantity, expected)
        response = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(items=[{
                "product_id": str(self.product.id), "quantity": "1"
            }]),
            format="json",
        )
        self.assertEqual(response.status_code, 400, response.data)
        self.stock.refresh_from_db()
        self.assertEqual(self.stock.quantity, Decimal("-2"))
        stock = self.client.get("/api/inventory/stock/")
        self.assertEqual(stock.status_code, 200, stock.data)
        rows = stock.data.get("results", stock.data) if isinstance(stock.data, dict) else stock.data
        self.assertEqual(Decimal(rows[0]["quantity"]), Decimal("-2"))

    def test_best_sellers_rank_units_and_exclude_reversed_sales(self):
        other = Product.objects.create(
            shop=self.shop, sku="OTHER", name="Other",
            standard_price=Decimal("1"),
        )
        BranchStock.objects.create(branch=self.branch, product=other, quantity=10)
        self.client.post("/api/sales/checkout/", self.checkout_payload(), format="json")
        sale = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(items=[{"product_id": str(other.id), "quantity": "3"}]),
            format="json",
        )
        response = self.client.get(
            "/api/sales/best-selling-products/", {"branch_id": str(self.branch.id)}
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(
            [row["product_id"] for row in response.data["products"]],
            [str(other.id), str(self.product.id)],
        )
        Sale.objects.filter(pk=sale.data["sale"]["id"]).update(status=Sale.Status.REVERSED)
        response = self.client.get(
            "/api/sales/best-selling-products/", {"branch_id": str(self.branch.id)}
        )
        self.assertEqual([row["product_id"] for row in response.data["products"]], [str(self.product.id)])

    def test_best_sellers_respects_teller_branch(self):
        teller = User.objects.create_user(username="ranking_teller", password="test-password-123", role="teller")
        BranchStaffAssignment.objects.create(user=teller, branch=self.branch)
        other_branch = Branch.objects.create(shop=self.shop, code="other", name="Other")
        self.client.force_authenticate(teller)
        response = self.client.get("/api/sales/best-selling-products/", {"branch_id": str(other_branch.id)})
        self.assertEqual(response.status_code, 403)
        response = self.client.get("/api/sales/best-selling-products/", {"branch_id": "invalid"})
        self.assertEqual(response.status_code, 400)

    def test_credit_checkout_records_debt_once_and_deducts_stock(self):
        response = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(
                payment_method="credit",
                amount_paid="0.00",
                creditor_id=str(self.creditor.id),
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        sale = Sale.objects.get()
        self.stock.refresh_from_db()
        self.assertEqual(sale.payment_method, "credit")
        self.assertEqual(self.stock.quantity, Decimal("3.000"))
        self.assertEqual(
            CreditTransaction.objects.filter(
                creditor=self.creditor,
                transaction_type=CreditTransaction.TransactionType.CREDIT_SALE,
            ).count(),
            1,
        )
        self.assertEqual(self.creditor.outstanding_balance, Decimal("20.00"))

    def test_credit_limit_is_enforced_without_sale(self):
        self.creditor.credit_limit = Decimal("10.00")
        self.creditor.save(update_fields=["credit_limit"])
        response = self.client.post(
            "/api/sales/checkout/",
            self.checkout_payload(
                payment_method="credit",
                amount_paid="0.00",
                creditor_id=str(self.creditor.id),
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertEqual(Sale.objects.count(), 0)
        self.assertEqual(CreditTransaction.objects.count(), 0)
        self.stock.refresh_from_db()
        self.assertEqual(self.stock.quantity, Decimal("5.000"))
