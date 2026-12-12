import uuid
from datetime import timedelta
from decimal import Decimal
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.db import OperationalError
from django.test import TestCase
from django.utils import timezone
from rest_framework.authtoken.models import Token
from rest_framework.test import APIClient

from accounts.models import AuditLog
from accounts.sqlite_transactions import RetryableDatabaseBusy

from creditors.models import Creditor, CreditorPayment, CreditTransaction
from inventory.models import BranchStock, Product, StockMovement
from sales.cash_book_models import CashAdjustment, CashCount
from sales.models import CashOutCategory, CashOutEntry, Sale
from shops.models import Branch, BranchStaffAssignment, Shop


User = get_user_model()


class LegacyClientCompatibilityTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.owner = User.objects.create_user(
            username="legacy_compat_owner",
            password="Legacy-password-123!",
            role="shopowner",
        )
        cls.shop = Shop.objects.create(
            code="legacy-compat",
            name="Legacy Compatibility Shop",
            owner=cls.owner,
        )
        cls.branch = Branch.objects.create(
            shop=cls.shop,
            code="main",
            name="Main Branch",
        )
        cls.other_branch = Branch.objects.create(
            shop=cls.shop,
            code="other",
            name="Other Branch",
        )
        cls.product = Product.objects.create(
            shop=cls.shop,
            sku="LEGACY-001",
            name="Legacy Product",
            cost_price=Decimal("3.00"),
            standard_price=Decimal("10.00"),
        )
        cls.stock = BranchStock.objects.create(
            branch=cls.branch,
            product=cls.product,
            quantity=Decimal("20.000"),
        )
        cls.other_stock = BranchStock.objects.create(
            branch=cls.other_branch,
            product=cls.product,
            quantity=Decimal("40.000"),
        )
        cls.creditor = Creditor.objects.create(
            shop=cls.shop,
            name="Legacy Creditor",
            credit_limit=Decimal("500.00"),
            created_by=cls.owner,
        )
        cls.expense_category = CashOutCategory.objects.create(
            shop=cls.shop,
            kind=CashOutCategory.Kind.EXPENSE,
            name="Utilities",
        )
        cls.teller = User.objects.create_user(
            username="legacy_compat_teller",
            password="Legacy-password-123!",
            role="teller",
        )
        BranchStaffAssignment.objects.create(
            user=cls.teller,
            branch=cls.branch,
        )
        cls.manager = User.objects.create_user(
            username="legacy_compat_manager",
            password="Legacy-password-123!",
            role="branchmanager",
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def _legacy_sale_payload(self, payment_method="cash"):
        payload = {
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": timezone.now().isoformat(),
            "branch_id": str(self.branch.pk),
            "payment_method": payment_method,
            "items": [
                {"product_id": str(self.product.pk), "quantity": "2.000"}
            ],
            "amount_paid": "25.00" if payment_method == "cash" else "0.00",
            "notes": "Legacy POS request",
        }
        if payment_method == "credit":
            payload["creditor_id"] = str(self.creditor.pk)
        return payload

    def test_daily_cash_accounts_loads_teller_cash_sales(self):
        self.client.force_authenticate(self.teller)
        sale = self.client.post(
            "/api/sales/checkout/", self._legacy_sale_payload(), format="json"
        )
        self.assertEqual(sale.status_code, 201, sale.data)
        self.client.force_authenticate(self.owner)
        response = self.client.get("/api/sales/daily-cash-accounts/")
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["tellers"][0]["cashbox"], "20.00")

    def test_daily_accounts_group_branch_and_teller_sales_less_cash_outs(self):
        drawing = CashOutCategory.objects.create(
            shop=self.shop, kind=CashOutCategory.Kind.DRAWING, name="Owner draw",
        )
        self.client.force_authenticate(self.teller)
        sale = self.client.post("/api/sales/checkout/", self._legacy_sale_payload(), format="json")
        self.assertEqual(sale.status_code, 201, sale.data)
        for category, amount in ((self.expense_category, "3"), (drawing, "2")):
            CashOutEntry.objects.create(
                shop=self.shop, branch=self.branch, category=category,
                kind=category.kind, amount=Decimal(amount), recorded_by=self.teller,
            )
        self.client.force_authenticate(self.owner)
        owner_sale = self.client.post("/api/sales/checkout/", self._legacy_sale_payload(), format="json")
        self.assertEqual(owner_sale.status_code, 201, owner_sale.data)
        CashOutEntry.objects.create(
            shop=self.shop, branch=self.branch, category=self.expense_category,
            kind=self.expense_category.kind, amount=Decimal("4"), recorded_by=self.owner,
        )
        BranchStaffAssignment.objects.filter(user=self.teller).update(branch=self.other_branch)
        response = self.client.get("/api/sales/daily-cash-accounts/")
        self.assertEqual(response.status_code, 200, response.data)
        branch = next(row for row in response.data["branches"] if row["id"] == str(self.branch.id))
        teller = next(row for row in response.data["tellers"] if row["branch_id"] == str(self.branch.id))
        self.assertEqual(branch["net_cash_sales"], "31.00")
        self.assertEqual(teller["net_cash_sales"], "15.00")
        detail = self.client.get(
            f"/api/sales/daily-cash-accounts/{self.teller.id}/",
            {"branch_id": str(self.branch.id)},
        )
        self.assertEqual(detail.status_code, 200, detail.data)
        self.assertEqual(detail.data["summary"]["net_cash_sales"], "15.00")
        self.assertEqual(detail.data["summary"]["expenses"], "3.00")
        self.assertEqual(detail.data["summary"]["drawings"], "2.00")
        self.assertEqual(
            {item["category"] for item in detail.data["cash_out_breakdown"]},
            {"Expense", "Drawing"},
        )

    def test_owner_business_value_uses_stock_and_signed_customer_balances(self):
        self.other_stock.quantity = Decimal("-2")
        self.other_stock.save(update_fields=["quantity"])
        self.client.force_authenticate(self.teller)
        sale = self.client.post("/api/sales/checkout/", self._legacy_sale_payload(), format="json")
        self.assertEqual(sale.status_code, 201, sale.data)
        CreditTransaction.objects.create(
            creditor=self.creditor, branch=self.branch,
            transaction_type=CreditTransaction.TransactionType.DEBIT_ADJUSTMENT,
            amount=Decimal("15"), recorded_by=self.owner,
        )
        overpaid = Creditor.objects.create(
            shop=self.shop, name="Overpaid", credit_limit=0, created_by=self.owner,
        )
        for creditor in (self.creditor, overpaid):
            CreditorPayment.objects.create(
                creditor=creditor, branch=self.branch, amount=Decimal("3"),
                payment_method="cash", received_by=self.teller,
            )
        drawing = CashOutCategory.objects.create(
            shop=self.shop, kind=CashOutCategory.Kind.DRAWING, name="Draw",
        )
        for category, amount in ((self.expense_category, "3"), (drawing, "2")):
            CashOutEntry.objects.create(
                shop=self.shop, branch=self.branch, category=category,
                kind=category.kind, amount=Decimal(amount), recorded_by=self.teller,
            )
        self.client.force_authenticate(self.owner)
        response = self.client.get("/api/sales/daily-summary/")
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["stock_cost_value"], "54.00")
        self.assertEqual(response.data["stock_selling_value"], "180.00")
        self.assertEqual(response.data["stock_gross_profit"], "126.00")
        self.assertEqual(response.data["creditor_net_balance"], "9.00")
        self.assertEqual(response.data["business_value"], "63.00")
        report = self.client.get("/api/sales/business-report/")
        self.assertEqual(report.status_code, 200, report.data)
        valuation = report.data["inventory_valuation"]
        for field in ("stock_cost_value", "creditor_net_balance", "business_value"):
            self.assertEqual(valuation[field], response.data[field])
        branch_summary = self.client.get(
            "/api/sales/daily-summary/", {"branch_id": str(self.branch.id)},
        )
        self.assertEqual(branch_summary.status_code, 200, branch_summary.data)
        self.assertEqual(
            branch_summary.data["business_value"], response.data["business_value"],
        )
        self.assertEqual(branch_summary.data["stock_cost_value"], "54.00")
        self.stock.quantity = Decimal("1")
        self.stock.save(update_fields=["quantity"])
        self.assertEqual(self.client.get("/api/sales/daily-summary/").data["business_value"], "12.00")
        self.product.cost_price = None
        self.product.save(update_fields=["cost_price"])
        incomplete = self.client.get("/api/sales/daily-summary/").data
        self.assertIsNone(incomplete["stock_cost_value"])
        self.assertIsNone(incomplete["business_value"])
        self.assertEqual(incomplete["stock_selling_value"], "10.00")
        self.assertIsNone(self.client.get("/api/sales/business-report/").data["inventory_valuation"]["business_value"])

    def test_valuation_includes_owned_inactive_stock_and_excludes_other_shops(self):
        self.product.active = False
        self.product.save(update_fields=["active"])
        self.other_branch.status = Branch.Status.SUSPENDED
        self.other_branch.save(update_fields=["status"])
        other_owner = User.objects.create_user(
            username="valuation_other_owner", password="test-password", role="shopowner",
        )
        other_shop = Shop.objects.create(
            code="valuation-other", name="Other", owner=other_owner,
        )
        other_branch = Branch.objects.create(shop=other_shop, code="main", name="Main")
        other_product = Product.objects.create(
            shop=other_shop, sku="OTHER", name="Other", cost_price=Decimal("100"),
            standard_price=Decimal("120"),
        )
        BranchStock.objects.create(branch=other_branch, product=other_product, quantity=10)
        summary = self.client.get("/api/sales/daily-summary/")
        branch_summary = self.client.get(
            "/api/sales/daily-summary/", {"branch_id": str(self.branch.id)},
        )
        report = self.client.get("/api/sales/business-report/")
        self.assertEqual(summary.data["stock_cost_value"], "180.00")
        self.assertEqual(summary.data["business_value"], "180.00")
        self.assertEqual(branch_summary.data["business_value"], "180.00")
        self.assertEqual(report.data["inventory_valuation"]["stock_cost_value"], "180.00")

    def test_manager_cash_accounts_are_branch_scoped_and_do_not_expose_cost_values(self):
        BranchStaffAssignment.objects.create(user=self.manager, branch=self.branch)
        self.client.force_authenticate(self.manager)
        accounts = self.client.get("/api/sales/daily-cash-accounts/")
        self.assertEqual(accounts.status_code, 200, accounts.data)
        self.assertEqual([row["id"] for row in accounts.data["branches"]], [str(self.branch.id)])
        denied = self.client.get(
            "/api/sales/daily-cash-accounts/", {"branch_id": str(self.other_branch.id)},
        )
        self.assertEqual(denied.status_code, 403)
        summary = self.client.get("/api/sales/daily-summary/")
        self.assertEqual(summary.status_code, 200, summary.data)
        self.assertNotIn("business_value", summary.data)
        self.assertNotIn("stock_cost_value", summary.data)

    def test_legacy_pos_cash_and_credit_payloads_keep_response_contract(self):
        cash = self.client.post(
            "/api/sales/checkout/",
            self._legacy_sale_payload(),
            format="json",
        )
        self.assertEqual(cash.status_code, 201, cash.data)
        self.assertTrue({"message", "sale", "creditor_outstanding_balance"} <= set(cash.data))
        self.assertTrue({
            "id", "receipt_number", "branch_id", "payment_method", "total",
            "amount_paid", "change_given", "items",
        } <= set(cash.data["sale"]))
        self.assertEqual(cash.data["sale"]["payment_method"], "cash")

        credit = self.client.post(
            "/api/sales/checkout/",
            self._legacy_sale_payload("credit"),
            format="json",
        )
        self.assertEqual(credit.status_code, 201, credit.data)
        self.assertEqual(credit.data["sale"]["payment_method"], "credit")
        self.assertEqual(credit.data["sale"]["amount_paid"], "0.00")
        self.assertEqual(credit.data["creditor_outstanding_balance"], "20.00")
        self.assertEqual(Sale.objects.count(), 2)

    def test_legacy_checkout_helper_payload_without_event_id_is_still_accepted(self):
        payload = self._legacy_sale_payload()
        payload.pop("client_event_id")
        payload.pop("client_created_at")

        first = self.client.post(
            "/api/sales/checkout/", payload, format="json"
        )
        replay = self.client.post(
            "/api/sales/checkout/", payload, format="json"
        )

        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(replay.status_code, 201, replay.data)
        self.assertIsNone(
            Sale.objects.get(pk=first.data["sale"]["id"]).client_event_id
        )
        self.assertEqual(Sale.objects.count(), 2)

    def test_legacy_credit_payment_payload_replays_once(self):
        CreditTransaction.objects.create(
            creditor=self.creditor,
            branch=self.branch,
            transaction_type=CreditTransaction.TransactionType.CREDIT_SALE,
            amount=Decimal("50.00"),
            reference="Legacy invoice",
            recorded_by=self.owner,
        )
        payload = {
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": (timezone.now() - timedelta(minutes=2)).isoformat(),
            "creditor_id": str(self.creditor.pk),
            "branch_id": str(self.branch.pk),
            "amount": "10.00",
            "payment_method": "cash",
            "receipt_reference": "legacy receipt",
            "notes": "Legacy repayment",
        }

        first = self.client.post(
            "/api/creditors/payments/", payload, format="json"
        )
        replay = self.client.post(
            "/api/creditors/payments/", payload, format="json"
        )

        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(replay.status_code, 200, replay.data)
        self.assertEqual(first.data["payment_id"], replay.data["payment_id"])
        self.assertEqual(CreditorPayment.objects.count(), 1)
        self.assertEqual(self.creditor.outstanding_balance, Decimal("40.00"))

    def test_legacy_cashout_and_credit_payment_accept_requests_without_event_ids(self):
        payment = self.client.post(
            "/api/creditors/payments/",
            {
                "creditor_id": str(self.creditor.pk),
                "branch_id": str(self.branch.pk),
                "amount": "2.00",
                "payment_method": "cash",
                "receipt_reference": "Legacy payment without ID",
            },
            format="json",
        )
        self.assertEqual(payment.status_code, 201, payment.data)
        self.assertIsNone(CreditorPayment.objects.get(pk=payment.data["payment_id"]).client_event_id)

        cashout = self.client.post(
            "/api/sales/cash-outs/",
            {
                "branch_id": str(self.branch.pk),
                "category_id": str(self.expense_category.pk),
                "amount": "3.00",
                "notes": "Legacy expense without ID",
            },
            format="json",
        )
        self.assertEqual(cashout.status_code, 201, cashout.data)
        self.assertIsNone(CashOutEntry.objects.get(pk=cashout.data["entry_id"]).client_event_id)

    def test_legacy_stock_receive_and_adjust_payloads_are_accepted_but_not_idempotent(self):
        receive_payload = {
            "branch_id": str(self.branch.pk),
            "product_id": str(self.product.pk),
            "quantity": "2.000",
            "reference": "Invoice 100",
            "notes": "Supplier: Legacy Supplier",
        }
        first_receive = self.client.post(
            "/api/inventory/stock/receive/",
            receive_payload,
            format="json",
        )
        repeated_receive = self.client.post(
            "/api/inventory/stock/receive/",
            receive_payload,
            format="json",
        )
        self.assertEqual(first_receive.status_code, 201, first_receive.data)
        self.assertEqual(repeated_receive.status_code, 201, repeated_receive.data)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock.pk).quantity,
            Decimal("24.000"),
        )
        self.assertEqual(
            StockMovement.objects.filter(
                branch_stock=self.stock,
                movement_type=StockMovement.MovementType.RECEIVED,
            ).count(),
            2,
        )

        adjustment_payload = {
            "branch_id": str(self.branch.pk),
            "product_id": str(self.product.pk),
            "quantity": "7.000",
            "reference": "Physical count",
            "notes": "Legacy adjustment",
        }
        first_adjustment = self.client.post(
            "/api/inventory/stock/adjust/",
            adjustment_payload,
            format="json",
        )
        repeated_adjustment = self.client.post(
            "/api/inventory/stock/adjust/",
            adjustment_payload,
            format="json",
        )
        self.assertEqual(first_adjustment.status_code, 201, first_adjustment.data)
        self.assertEqual(repeated_adjustment.status_code, 201, repeated_adjustment.data)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock.pk).quantity,
            Decimal("7.000"),
        )
        self.assertEqual(
            StockMovement.objects.filter(
                branch_stock=self.stock,
                movement_type=StockMovement.MovementType.ADJUSTMENT,
            ).count(),
            2,
        )

    def test_legacy_cashbook_and_cashout_event_ids_are_idempotent(self):
        count_payload = {
            "action": "count",
            "branch_id": str(self.branch.pk),
            "amount": "100.00",
            "notes": "Legacy count",
            "client_event_id": str(uuid.uuid4()),
        }
        count = self.client.post(
            "/api/sales/cash-book/", count_payload, format="json"
        )
        repeated_count = self.client.post(
            "/api/sales/cash-book/", count_payload, format="json"
        )
        self.assertEqual(count.status_code, 201, count.data)
        self.assertEqual(repeated_count.status_code, 200, repeated_count.data)
        self.assertIn("cash_book", count.data)
        self.assertEqual(CashCount.objects.count(), 1)

        adjustment_payload = {
            "action": "adjust",
            "branch_id": str(self.branch.pk),
            "amount": "5.00",
            "direction": "cash_out",
            "reason": "Legacy cash correction",
            "client_event_id": str(uuid.uuid4()),
        }
        adjustment = self.client.post(
            "/api/sales/cash-book/", adjustment_payload, format="json"
        )
        repeated_adjustment = self.client.post(
            "/api/sales/cash-book/", adjustment_payload, format="json"
        )
        self.assertEqual(adjustment.status_code, 201, adjustment.data)
        self.assertEqual(repeated_adjustment.status_code, 200, repeated_adjustment.data)
        self.assertEqual(CashAdjustment.objects.count(), 1)

        cashout_payload = {
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": timezone.now().isoformat(),
            "branch_id": str(self.branch.pk),
            "category_id": str(self.expense_category.pk),
            "amount": "3.00",
            "notes": "Legacy expense",
        }
        cashout = self.client.post(
            "/api/sales/cash-outs/", cashout_payload, format="json"
        )
        repeated_cashout = self.client.post(
            "/api/sales/cash-outs/", cashout_payload, format="json"
        )
        self.assertEqual(cashout.status_code, 201, cashout.data)
        self.assertEqual(repeated_cashout.status_code, 200, repeated_cashout.data)
        self.assertEqual(cashout.data["entry_id"], repeated_cashout.data["entry_id"])
        self.assertEqual(CashOutEntry.objects.count(), 1)

    def test_cashout_and_audit_log_failure_roll_back_together(self):
        payload = {
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": timezone.now().isoformat(),
            "branch_id": str(self.branch.pk),
            "category_id": str(self.expense_category.pk),
            "amount": "3.00",
            "notes": "Rollback audit case",
        }
        self.client.raise_request_exception = False

        with patch(
            "sales.cash_out.AuditLog.objects.create",
            side_effect=RuntimeError("simulated audit write failure"),
        ):
            response = self.client.post(
                "/api/sales/cash-outs/", payload, format="json"
            )

        self.assertEqual(response.status_code, 500)
        self.assertEqual(CashOutEntry.objects.count(), 0)
        self.assertEqual(
            AuditLog.objects.filter(action="cash_out.expense.recorded").count(),
            0,
        )

    def test_cashout_lock_retries_exhaust_with_sanitized_retryable_response(self):
        payload = {
            "client_event_id": str(uuid.uuid4()),
            "client_created_at": timezone.now().isoformat(),
            "branch_id": str(self.branch.pk),
            "category_id": str(self.expense_category.pk),
            "amount": "3.00",
            "notes": "Lock exhaustion case",
        }
        self.client.raise_request_exception = False

        with (
            patch(
                "sales.cash_out.CashOutEntry.objects.create",
                side_effect=OperationalError("database is locked"),
            ) as create_entry,
            patch("accounts.sqlite_transactions.time.sleep"),
        ):
            response = self.client.post(
                "/api/sales/cash-outs/", payload, format="json"
            )

        self.assertEqual(create_entry.call_count, 3)
        self.assertEqual(response.status_code, RetryableDatabaseBusy.status_code)
        self.assertEqual(
            response.data,
            {
                "detail": (
                    "The service is temporarily busy processing this request. "
                    "Retry the same request."
                )
            },
        )
        self.assertEqual(CashOutEntry.objects.count(), 0)

    def test_legacy_sales_summary_and_report_response_keys_remain_available(self):
        created = self.client.post(
            "/api/sales/checkout/",
            self._legacy_sale_payload(),
            format="json",
        )
        self.assertEqual(created.status_code, 201, created.data)

        history = self.client.get("/api/sales/history/")
        self.assertEqual(history.status_code, 200, history.data)
        self.assertTrue({"sales", "today"} <= set(history.data))
        self.assertTrue({"date", "total_sales", "transaction_count"} <= set(history.data["today"]))

        day = timezone.localdate().isoformat()
        summary = self.client.get("/api/sales/daily-summary/")
        self.assertEqual(summary.status_code, 200, summary.data)
        self.assertTrue({
            "date", "total_sales", "transaction_count", "expense_total",
            "drawing_total", "cash_sales_total",
        } <= set(summary.data))

        report = self.client.get(
            "/api/sales/business-report/",
            {"start_date": day, "end_date": day},
        )
        self.assertEqual(report.status_code, 200, report.data)
        self.assertTrue({"summary", "branches", "tellers", "products", "sales_trend"} <= set(report.data))
        self.assertTrue({
            "total_sales", "transaction_count", "expense_total", "drawing_total",
            "cash_sales_total", "creditor_repayments",
        } <= set(report.data["summary"]))

        records = self.client.get(
            "/api/sales/records/",
            {"start_date": day, "end_date": day},
        )
        self.assertEqual(records.status_code, 200, records.data)
        self.assertTrue({"count", "results"} <= set(records.data))

    def test_legacy_auth_payloads_and_teller_stock_scope(self):
        password_user = User.objects.create_user(
            username="legacy_first_login",
            password="Temporary-password-123!",
            role="shopowner",
            must_change_password=True,
        )
        existing_token = Token.objects.create(user=password_user)
        login = self.client.post(
            "/api/auth/login/",
            {
                "username": "legacy_first_login",
                "password": "Temporary-password-123!",
            },
            format="json",
        )
        self.assertEqual(login.status_code, 200, login.data)
        self.assertEqual(login.data["token"], existing_token.key)
        self.assertTrue({"token", "user", "message"} <= set(login.data))
        self.assertTrue({
            "id", "username", "first_name", "last_name", "role",
            "must_change_password",
        } <= set(login.data["user"]))

        existing_token_client = APIClient()
        existing_token_client.credentials(
            HTTP_AUTHORIZATION=f"Token {existing_token.key}"
        )
        existing_token_user = existing_token_client.get("/api/auth/me/")
        self.assertEqual(existing_token_user.status_code, 200, existing_token_user.data)
        self.assertEqual(existing_token_user.data["username"], password_user.username)

        password_change = self.client.post(
            "/api/auth/first-password-change/",
            {
                "username": "legacy_first_login",
                "current_password": "Temporary-password-123!",
                "new_password": "New-legacy-password-456!",
                "confirm_password": "New-legacy-password-456!",
            },
            format="json",
        )
        self.assertEqual(password_change.status_code, 200, password_change.data)
        password_user.refresh_from_db()
        self.assertFalse(password_user.must_change_password)
        self.assertFalse(Token.objects.filter(user=password_user).exists())
        relogin = self.client.post(
            "/api/auth/login/",
            {
                "username": "legacy_first_login",
                "password": "New-legacy-password-456!",
            },
            format="json",
        )
        self.assertEqual(relogin.status_code, 200, relogin.data)

        token_client = APIClient()
        token_client.credentials(
            HTTP_AUTHORIZATION=f"Token {existing_token.key}"
        )
        token_user = token_client.get("/api/auth/me/")
        self.assertEqual(token_user.status_code, 401)

        invalid_login = self.client.post(
            "/api/auth/login/",
            {"username": "legacy_first_login", "password": "wrong"},
            format="json",
        )
        self.assertEqual(invalid_login.status_code, 400)
        self.assertIn("Invalid username or password.", str(invalid_login.data))

        manager_login = self.client.post(
            "/api/auth/login/",
            {
                "username": self.manager.username,
                "password": "Legacy-password-123!",
            },
            format="json",
        )
        self.assertEqual(manager_login.status_code, 400)
        self.assertIn("Branch Manager access has been retired", str(manager_login.data))

        manager_token = Token.objects.create(user=self.manager)
        manager_client = APIClient()
        manager_client.credentials(
            HTTP_AUTHORIZATION=f"Token {manager_token.key}"
        )
        retired_manager_request = manager_client.get("/api/auth/me/")
        self.assertEqual(retired_manager_request.status_code, 401)

        owner_stock = self.client.get("/api/inventory/stock/")
        self.assertEqual(owner_stock.status_code, 200, owner_stock.data)
        self.assertEqual(len(owner_stock.data), 2)

        owner_client = APIClient()
        owner_client.force_authenticate(self.owner)
        sync_settings = owner_client.patch(
            "/api/shops/owners/sync-settings/",
            {"sync_interval": "manual"},
            format="json",
        )
        self.assertEqual(sync_settings.status_code, 200, sync_settings.data)
        self.assertEqual(sync_settings.data["sync_interval"], "manual")

        self.client.force_authenticate(self.teller)
        teller_stock = self.client.get("/api/inventory/stock/")
        self.assertEqual(teller_stock.status_code, 200, teller_stock.data)
        returned_branch_ids = {
            str(row["branch"]) for row in teller_stock.data
        }
        self.assertEqual(returned_branch_ids, {str(self.branch.pk)})
        other_branch_query = self.client.get(
            "/api/inventory/stock/",
            {"branch_id": str(self.other_branch.pk)},
        )
        self.assertEqual(other_branch_query.status_code, 200, other_branch_query.data)
        self.assertEqual(
            {
                str(row["branch"])
                for row in other_branch_query.data
            },
            {str(self.branch.pk)},
        )
        teller_sync_settings = self.client.patch(
            "/api/shops/owners/sync-settings/",
            {"sync_interval": "manual"},
            format="json",
        )
        self.assertEqual(teller_sync_settings.status_code, 403)
