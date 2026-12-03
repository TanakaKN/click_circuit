import os
import threading
import uuid
from decimal import Decimal
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.db import OperationalError, close_old_connections, connection, connections
from django.test import TransactionTestCase
from django.utils import timezone
from rest_framework.exceptions import APIException
from rest_framework.test import APIClient

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from creditors.models import Creditor, CreditorPayment, CreditTransaction
from inventory.models import (
    BranchStock,
    Product,
    StockMovement,
    StockTransfer,
    StockTransferItem,
)
from sales.cash_book_models import CashCount
from sales.models import CashOutCategory, CashOutEntry, Sale
from shops.models import Branch, Shop


User = get_user_model()
MAX_STOCK = Decimal("999999999.999")


class SQLiteReleaseConcurrencyAuditTests(TransactionTestCase):
    reset_sequences = True

    def setUp(self):
        if connection.vendor != "sqlite":
            self.skipTest("This audit specifically verifies SQLite behavior.")

        database_name = str(connection.settings_dict["NAME"])
        if database_name.startswith("file:") or database_name == ":memory:":
            self.skipTest(
                "Run this test with a disposable file-backed SQLite test database."
            )
        self.assertTrue(os.path.isfile(database_name), database_name)

        self.owner = User.objects.create_user(
            username="sqlite_audit_owner",
            password="audit-test-password-123",
            role="shopowner",
        )
        self.shop = Shop.objects.create(
            code=f"sqlite-audit-{uuid.uuid4().hex[:8]}",
            name="SQLite Audit Shop",
            owner=self.owner,
        )
        self.source = Branch.objects.create(
            shop=self.shop, code="source", name="Source"
        )
        self.destination = Branch.objects.create(
            shop=self.shop, code="destination", name="Destination"
        )
        self.product = Product.objects.create(
            shop=self.shop,
            sku="SQLITE-AUDIT-001",
            name="Concurrency Product",
            cost_price=Decimal("2.00"),
            standard_price=Decimal("5.00"),
        )
        self.source_stock = BranchStock.objects.create(
            branch=self.source,
            product=self.product,
            quantity=Decimal("10.000"),
        )
        self.destination_stock = BranchStock.objects.create(
            branch=self.destination,
            product=self.product,
            quantity=Decimal("0.000"),
        )

    def _sale_payload(self, event_id=None):
        return {
            "client_event_id": event_id or str(uuid.uuid4()),
            "branch_id": str(self.source.pk),
            "payment_method": "cash",
            "items": [
                {"product_id": str(self.product.pk), "quantity": "7.000"}
            ],
            "amount_paid": "35.00",
            "notes": "SQLite concurrency audit",
        }

    def _transfer_payload(self, event_id=None, quantity="7.000"):
        return {
            "client_event_id": event_id or str(uuid.uuid4()),
            "transfer_type": "branch_to_branch",
            "source_branch_id": str(self.source.pk),
            "destination_branch_id": str(self.destination.pk),
            "items": [
                {"product_id": str(self.product.pk), "quantity": quantity}
            ],
            "reason": "SQLite concurrency audit",
        }

    def _run_concurrently(self, requests, synchronize_transactions=False):
        results = []
        failures = []
        raw_connections = []
        result_lock = threading.Lock()
        barrier = threading.Barrier(len(requests))
        thread_state = threading.local()
        original_now = timezone.now

        def synchronized_now():
            if (
                synchronize_transactions
                and threading.current_thread().name.startswith("sqlite-audit-")
                and not getattr(thread_state, "waited", False)
            ):
                thread_state.waited = True
                barrier.wait(timeout=10)
            return original_now()

        def run_request(index, path, payload):
            close_old_connections()
            client = APIClient()
            client.raise_request_exception = False
            client.force_authenticate(self.owner)
            try:
                response = client.post(path, payload, format="json")
                with result_lock:
                    results.append((index, response.status_code, response.data))
            except BaseException as exc:
                with result_lock:
                    failures.append(exc)
            finally:
                raw = connections["default"].connection
                if raw is not None:
                    with result_lock:
                        raw_connections.append(raw)
                close_old_connections()

        threads = [
            threading.Thread(
                target=run_request,
                args=(index, path, payload),
                name=f"sqlite-audit-{index}",
            )
            for index, (path, payload) in enumerate(requests)
        ]
        with patch("django.utils.timezone.now", side_effect=synchronized_now):
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(timeout=20)

        self.assertFalse(any(thread.is_alive() for thread in threads))
        self.assertEqual(failures, [])
        self.assertEqual(len(raw_connections), len(requests))
        self.assertEqual(len({id(raw) for raw in raw_connections}), len(requests))
        return sorted(results)

    def _assert_safe_server_errors(self, results):
        for _, status_code, data in results:
            if status_code == 503:
                self.assertEqual(
                    data,
                    {
                        "detail": (
                            "The service is temporarily busy processing this "
                            "request. Retry the same request."
                        )
                    },
                )
                self.assertNotIn("OperationalError", str(data))
                self.assertNotIn("database is locked", str(data).lower())
            elif status_code >= 500:
                self.fail(f"Unexpected server error {status_code}: {data}")

    def test_simultaneous_sale_and_transfer_preserve_stock_and_atomicity(self):
        results = self._run_concurrently(
            [
                ("/api/sales/checkout/", self._sale_payload()),
                (
                    "/api/inventory/stock-transfers/",
                    self._transfer_payload(),
                ),
            ],
            synchronize_transactions=True,
        )

        self.source_stock.refresh_from_db()
        self.destination_stock.refresh_from_db()
        completed_sale = Sale.objects.filter(status=Sale.Status.COMPLETED).count()
        completed_transfer = StockTransfer.objects.count()

        self.assertGreaterEqual(self.source_stock.quantity, Decimal("0.000"))
        self.assertLessEqual(completed_sale + completed_transfer, 1)
        self.assertEqual(
            StockTransferItem.objects.count(),
            completed_transfer,
        )
        self.assertEqual(
            StockMovement.objects.filter(
                movement_type__in=(
                    StockMovement.MovementType.TRANSFER_IN,
                    StockMovement.MovementType.TRANSFER_OUT,
                )
            ).count(),
            completed_transfer * 2,
        )
        if completed_sale:
            self.assertEqual(self.source_stock.quantity, Decimal("3.000"))
            self.assertEqual(self.destination_stock.quantity, Decimal("0.000"))
            self.assertEqual(
                StockMovement.objects.filter(
                    movement_type=StockMovement.MovementType.SOLD
                ).count(),
                1,
            )
        elif completed_transfer:
            self.assertEqual(self.source_stock.quantity, Decimal("3.000"))
            self.assertEqual(self.destination_stock.quantity, Decimal("7.000"))
        else:
            self.assertEqual(self.source_stock.quantity, Decimal("10.000"))
            self.assertEqual(self.destination_stock.quantity, Decimal("0.000"))

        self.assertEqual(len(results), 2)
        self.assertTrue(
            {status_code for _, status_code, _ in results}
            <= {201, 400, 409, 503},
            results,
        )
        self._assert_safe_server_errors(results)

    def test_concurrent_duplicate_sale_event_is_unique_and_retry_resolves_status(self):
        event_id = str(uuid.uuid4())
        payload = self._sale_payload(event_id=event_id)
        results = self._run_concurrently(
            [
                ("/api/sales/checkout/", payload),
                ("/api/sales/checkout/", payload),
            ],
            synchronize_transactions=True,
        )
        self._assert_safe_server_errors(results)

        retry = APIClient()
        retry.force_authenticate(self.owner)
        retry_response = retry.post(
            "/api/sales/checkout/", payload, format="json"
        )

        self.assertIn(retry_response.status_code, (200, 201), retry_response.data)
        self.assertEqual(Sale.objects.filter(client_event_id=event_id).count(), 1)
        self.assertEqual(
            StockMovement.objects.filter(
                movement_type=StockMovement.MovementType.SOLD
            ).count(),
            1,
        )
        self.assertEqual(
            BranchStock.objects.get(branch=self.source, product=self.product).quantity,
            Decimal("3.000"),
        )

    def test_concurrent_duplicate_transfer_event_is_applied_once(self):
        event_id = str(uuid.uuid4())
        payload = self._transfer_payload(event_id=event_id, quantity="3.000")
        results = self._run_concurrently(
            [
                ("/api/inventory/stock-transfers/", payload),
                ("/api/inventory/stock-transfers/", payload),
            ],
            synchronize_transactions=True,
        )
        self._assert_safe_server_errors(results)

        retry = APIClient()
        retry.force_authenticate(self.owner)
        retry_response = retry.post(
            "/api/inventory/stock-transfers/", payload, format="json"
        )
        self.assertIn(retry_response.status_code, (200, 201), retry_response.data)
        self.assertEqual(
            StockTransfer.objects.filter(client_event_id=event_id).count(), 1
        )
        self.assertEqual(
            StockMovement.objects.filter(transfer__client_event_id=event_id).count(),
            2,
        )
        self.assertEqual(
            BranchStock.objects.get(branch=self.source, product=self.product).quantity,
            Decimal("7.000"),
        )
        self.assertEqual(
            BranchStock.objects.get(
                branch=self.destination, product=self.product
            ).quantity,
            Decimal("3.000"),
        )

    def test_concurrent_duplicate_cashout_event_is_applied_once(self):
        category = CashOutCategory.objects.create(
            shop=self.shop,
            kind=CashOutCategory.Kind.EXPENSE,
            name="Concurrent Audit Expense",
        )
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "branch_id": str(self.source.pk),
            "category_id": str(category.pk),
            "amount": "5.00",
            "notes": "Concurrent cash-out audit",
        }

        results = self._run_concurrently(
            [
                ("/api/sales/cash-outs/", payload),
                ("/api/sales/cash-outs/", payload),
            ],
            synchronize_transactions=True,
        )
        self._assert_safe_server_errors(results)

        entries = CashOutEntry.objects.filter(client_event_id=event_id)
        self.assertEqual(entries.count(), 1)
        self.assertEqual(entries.get().amount, Decimal("5.00"))
        self.assertEqual(
            AuditLog.objects.filter(
                action="cash_out.expense.recorded",
                target_id=str(entries.get().pk),
            ).count(),
            1,
        )

    def test_concurrent_duplicate_credit_payment_is_applied_once(self):
        creditor = Creditor.objects.create(
            shop=self.shop,
            name="Concurrent Audit Creditor",
            credit_limit=Decimal("500.00"),
            created_by=self.owner,
        )
        CreditTransaction.objects.create(
            creditor=creditor,
            branch=self.source,
            transaction_type=CreditTransaction.TransactionType.CREDIT_SALE,
            amount=Decimal("100.00"),
            reference="Audit opening invoice",
            recorded_by=self.owner,
        )
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "creditor_id": str(creditor.pk),
            "branch_id": str(self.source.pk),
            "amount": "15.00",
            "payment_method": "cash",
            "receipt_reference": "Audit repayment",
        }

        results = self._run_concurrently(
            [
                ("/api/creditors/payments/", payload),
                ("/api/creditors/payments/", payload),
            ],
            synchronize_transactions=True,
        )
        self._assert_safe_server_errors(results)

        payments = CreditorPayment.objects.filter(client_event_id=event_id)
        self.assertEqual(payments.count(), 1)
        self.assertEqual(payments.get().amount, Decimal("15.00"))
        creditor.refresh_from_db()
        self.assertEqual(
            creditor.outstanding_balance,
            Decimal("85.00"),
        )

    def test_transient_lock_retries_complete_rolled_back_operation(self):
        event_id = uuid.uuid4()
        attempts = 0

        @retry_sqlite_transaction
        def write_count():
            nonlocal attempts
            attempts += 1
            CashCount.objects.create(
                branch=self.source,
                amount=Decimal("25.00"),
                recorded_by=self.owner,
                client_event_id=event_id,
            )
            if attempts == 1:
                raise OperationalError("database is locked")
            return "recorded"

        with patch("accounts.sqlite_transactions.time.sleep"):
            result = write_count()

        self.assertEqual(result, "recorded")
        self.assertEqual(attempts, 2)
        self.assertEqual(
            CashCount.objects.filter(client_event_id=event_id).count(), 1
        )

    def test_lock_retry_exhaustion_rolls_back_and_returns_sanitized_503(self):
        event_id = uuid.uuid4()
        attempts = 0

        @retry_sqlite_transaction
        def always_locked():
            nonlocal attempts
            attempts += 1
            CashCount.objects.create(
                branch=self.source,
                amount=Decimal("25.00"),
                recorded_by=self.owner,
                client_event_id=event_id,
            )
            raise OperationalError("database is locked")

        with patch("accounts.sqlite_transactions.time.sleep"):
            with self.assertRaises(APIException) as raised:
                always_locked()

        self.assertEqual(attempts, 3)
        self.assertEqual(raised.exception.status_code, 503)
        self.assertEqual(
            str(raised.exception.detail),
            "The service is temporarily busy processing this request. "
            "Retry the same request.",
        )
        self.assertEqual(CashCount.objects.filter(client_event_id=event_id).count(), 0)

    def test_non_lock_operational_error_is_not_retried(self):
        attempts = 0

        @retry_sqlite_transaction
        def fails_for_another_reason():
            nonlocal attempts
            attempts += 1
            raise OperationalError("disk I/O error")

        with self.assertRaises(OperationalError):
            fails_for_another_reason()

        self.assertEqual(attempts, 1)

    def test_transfer_failure_after_source_update_rolls_back_every_side_effect(self):
        self.destination_stock.quantity = MAX_STOCK
        self.destination_stock.save(update_fields=["quantity"])

        client = APIClient()
        client.force_authenticate(self.owner)
        response = client.post(
            "/api/inventory/stock-transfers/",
            self._transfer_payload(quantity="1.000"),
            format="json",
        )

        self.assertEqual(response.status_code, 400, response.data)
        self.source_stock.refresh_from_db()
        self.destination_stock.refresh_from_db()
        self.assertEqual(self.source_stock.quantity, Decimal("10.000"))
        self.assertEqual(self.destination_stock.quantity, MAX_STOCK)
        self.assertEqual(StockTransfer.objects.count(), 0)
        self.assertEqual(StockTransferItem.objects.count(), 0)
        self.assertEqual(StockMovement.objects.count(), 0)
