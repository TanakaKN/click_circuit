import uuid
from datetime import timedelta
from decimal import Decimal
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.db.models import Sum
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from creditors.models import (
    Creditor,
    CreditorPayment,
    CreditorPaymentReversal,
    CreditTransaction,
)
from sales.cash_book_models import CashAdjustment
from sales.valuation import business_valuation
from shops.models import Branch, Shop


User = get_user_model()


class CreditorBalanceLedgerTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.owner = User.objects.create_user(
            username="ledger-owner", password="test-password-123", role="shopowner",
        )
        cls.staff = User.objects.create_user(
            username="ledger-staff", password="test-password-123", role="teller",
        )
        cls.shop = Shop.objects.create(
            code="ledger-shop", name="Ledger Shop", owner=cls.owner,
        )
        cls.branch = Branch.objects.create(
            shop=cls.shop, code="main", name="Main",
        )
        cls.creditor = Creditor.objects.create(
            shop=cls.shop, name="Customer", credit_limit=Decimal("1000"),
            created_by=cls.owner,
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def _transaction(self, transaction_type, amount):
        return CreditTransaction.objects.create(
            creditor=self.creditor,
            branch=self.branch,
            transaction_type=transaction_type,
            amount=Decimal(amount),
            recorded_by=self.owner,
        )

    def _payment(self, amount="80.00", method="cash"):
        return CreditorPayment.objects.create(
            creditor=self.creditor,
            branch=self.branch,
            amount=Decimal(amount),
            payment_method=method,
            receipt_reference="PAY-001",
            received_by=self.owner,
        )

    def _reverse(self, payment, amount, event_id=None):
        return self.client.post(
            f"/api/creditors/payments/{payment.id}/reverse/",
            {
                "client_event_id": str(event_id or uuid.uuid4()),
                "amount": amount,
                "reason": "Incorrect payment entry",
            },
            format="json",
        )

    def test_payment_event_id_reuse_with_changed_details_is_rejected(self):
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "creditor_id": str(self.creditor.id),
            "branch_id": str(self.branch.id),
            "amount": "10.00",
            "payment_method": "cash",
            "receipt_reference": "PAY-REPLAY",
            "notes": "Original payment",
        }
        first = self.client.post(
            "/api/creditors/payments/",
            payload,
            format="json",
        )
        changed = self.client.post(
            "/api/creditors/payments/",
            {**payload, "amount": "11.00"},
            format="json",
        )

        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(changed.status_code, 409, changed.data)
        self.assertIn("different payment details", changed.data["detail"])
        self.assertEqual(
            CreditorPayment.objects.filter(client_event_id=event_id).count(),
            1,
        )
        self.creditor.refresh_from_db()
        self.assertEqual(self.creditor.outstanding_balance, Decimal("-10.00"))

    def test_signed_balance_matches_all_credit_ledger_transaction_types(self):
        for transaction_type, amount in (
            (CreditTransaction.TransactionType.CREDIT_SALE, "100.00"),
            (CreditTransaction.TransactionType.DEBIT_ADJUSTMENT, "20.00"),
            (CreditTransaction.TransactionType.STOCK_TRANSFER, "10.00"),
            (CreditTransaction.TransactionType.CREDIT_ADJUSTMENT, "15.00"),
            (CreditTransaction.TransactionType.SALE_RETURN, "5.00"),
        ):
            self._transaction(transaction_type, amount)
        self._payment(amount="130.00", method="bank_transfer")

        self.assertEqual(self.creditor.outstanding_balance, Decimal("-20.00"))
        valuation = business_valuation(self.shop)
        self.assertEqual(valuation["creditor_net_balance"], "-20.00")
        self.assertEqual(valuation["business_value"], "-20.00")

    def test_partial_and_full_payment_reversals_restore_balance_and_cash(self):
        self._transaction(CreditTransaction.TransactionType.CREDIT_SALE, "100.00")
        payment = self._payment()
        first = self._reverse(payment, "30.00")
        self.assertEqual(first.status_code, 201, first.data)
        self.creditor.refresh_from_db()
        self.assertEqual(self.creditor.outstanding_balance, Decimal("50.00"))

        second = self._reverse(payment, "50.00")
        self.assertEqual(second.status_code, 201, second.data)
        self.creditor.refresh_from_db()
        payment.refresh_from_db()
        self.assertEqual(self.creditor.outstanding_balance, Decimal("100.00"))
        self.assertEqual(CreditorPayment.objects.get(pk=payment.pk).amount, Decimal("80.00"))
        self.assertEqual(payment.reversals.count(), 2)
        self.assertEqual(
            CashAdjustment.objects.filter(
                branch=self.branch, direction=CashAdjustment.Direction.OUT,
            ).aggregate(total=Sum("amount"))["total"],
            Decimal("80.00"),
        )
        valuation = business_valuation(self.shop)
        self.assertEqual(valuation["creditor_net_balance"], "100.00")

    def test_reversal_replay_does_not_apply_the_same_payment_twice(self):
        self._transaction(CreditTransaction.TransactionType.CREDIT_SALE, "100.00")
        payment = self._payment()
        event_id = uuid.uuid4()
        first = self._reverse(payment, "30.00", event_id)
        replay = self._reverse(payment, "30.00", event_id)
        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(replay.status_code, 200, replay.data)
        self.assertEqual(payment.reversals.count(), 1)
        self.creditor.refresh_from_db()
        self.assertEqual(self.creditor.outstanding_balance, Decimal("50.00"))

    def test_reversal_event_id_reuse_with_changed_details_is_rejected(self):
        self._transaction(CreditTransaction.TransactionType.CREDIT_SALE, "100.00")
        payment = self._payment()
        event_id = uuid.uuid4()
        first = self._reverse(payment, "30.00", event_id)
        changed = self.client.post(
            f"/api/creditors/payments/{payment.id}/reverse/",
            {
                "client_event_id": str(event_id),
                "amount": "30.00",
                "reason": "Different reversal reason",
            },
            format="json",
        )

        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(changed.status_code, 409, changed.data)
        self.assertEqual(payment.reversals.count(), 1)
        self.creditor.refresh_from_db()
        self.assertEqual(self.creditor.outstanding_balance, Decimal("50.00"))

    def test_reversal_cannot_exceed_remaining_amount_and_requires_owner(self):
        payment = self._payment()
        response = self._reverse(payment, "80.01")
        self.assertEqual(response.status_code, 400, response.data)
        self.assertFalse(CreditorPaymentReversal.objects.exists())

        self.client.force_authenticate(self.staff)
        response = self._reverse(payment, "10.00")
        self.assertEqual(response.status_code, 403, response.data)
        self.assertFalse(CreditorPaymentReversal.objects.exists())

    def test_cash_movement_failure_rolls_back_reversal_and_balance(self):
        self._transaction(CreditTransaction.TransactionType.CREDIT_SALE, "100.00")
        payment = self._payment()
        with patch(
            "creditors.views.CashAdjustment.objects.create",
            side_effect=RuntimeError("cash ledger unavailable"),
        ):
            response = self._reverse(payment, "20.00")
        self.assertEqual(response.status_code, 500, response.data)

        self.assertFalse(CreditorPaymentReversal.objects.exists())
        self.assertFalse(CashAdjustment.objects.exists())
        self.creditor.refresh_from_db()
        self.assertEqual(self.creditor.outstanding_balance, Decimal("20.00"))

    def test_daily_reports_separate_gross_repayments_from_reversals(self):
        cash_payment = self._payment(amount="80.00", method="cash")
        bank_payment = self._payment(amount="40.00", method="bank_transfer")
        bank_payment.occurred_at = timezone.now() - timedelta(days=1)
        bank_payment.save(update_fields=["occurred_at"])
        CreditorPayment.objects.filter(pk=bank_payment.pk).update(
            created_at=bank_payment.occurred_at
        )
        self.assertEqual(self._reverse(cash_payment, "25.00").status_code, 201)
        self.assertEqual(self._reverse(bank_payment, "10.00").status_code, 201)

        summary = self.client.get("/api/sales/daily-summary/")
        self.assertEqual(summary.status_code, 200, summary.data)
        self.assertEqual(summary.data["creditor_repayments"], "80")
        self.assertEqual(summary.data["creditor_payment_reversals"], "35.00")
        self.assertEqual(summary.data["creditor_repayments_net"], "45.00")
        self.assertEqual(summary.data["cash_repayments_total"], "80")
        self.assertEqual(summary.data["cash_payment_reversals"], "25.00")
        self.assertEqual(summary.data["cash_repayments_net"], "55.00")
        self.assertEqual(summary.data["cash_balance_change"], "55.00")

        today = timezone.localdate().isoformat()
        report = self.client.get(
            "/api/sales/business-report/",
            {"start_date": today, "end_date": today},
        )
        self.assertEqual(report.status_code, 200, report.data)
        report_summary = report.data["summary"]
        self.assertEqual(report_summary["creditor_repayments"], "80.00")
        self.assertEqual(report_summary["creditor_payment_reversals"], "35.00")
        self.assertEqual(report_summary["creditor_repayments_net"], "45.00")
        self.assertEqual(report_summary["cash_payment_reversals"], "25.00")
        self.assertEqual(report_summary["cash_repayments_net"], "55.00")
        self.assertEqual(report_summary["cash_balance_change"], "55.00")

        daily = self.client.get("/api/creditors/daily-repayments/")
        self.assertEqual(daily.status_code, 200, daily.data)
        self.assertEqual(daily.data["total_repayments"], "80")
        self.assertEqual(daily.data["total_reversals"], "35.00")
        self.assertEqual(daily.data["net_repayments"], "45.00")
        self.assertEqual(daily.data["cash_reversals_total"], "25.00")
        self.assertEqual(daily.data["cash_net_repayments"], "55.00")
        self.assertEqual(daily.data["payment_count"], 1)
        self.assertEqual(daily.data["reversal_count"], 2)
        self.assertEqual(daily.data["by_branch"][0]["net_repayments"], "45.00")
        self.assertEqual(daily.data["by_branch"][0]["payment_count"], 1)

    def test_historical_claimed_payment_date_is_not_used_as_trusted_report_date(self):
        claimed_time = timezone.now() - timedelta(days=4)
        payment = CreditorPayment.objects.create(
            creditor=self.creditor,
            branch=self.branch,
            amount=Decimal("25.00"),
            payment_method="cash",
            receipt_reference="LEGACY-CLAIMED-DATE",
            received_by=self.owner,
            occurred_at=claimed_time,
            client_created_at=claimed_time,
            server_accepted_at=None,
        )

        report = self.client.get("/api/creditors/daily-repayments/")
        self.assertEqual(report.status_code, 200, report.data)
        self.assertEqual(report.data["total_repayments"], "25")
        self.assertEqual(
            report.data["transaction_time_integrity"]["status"],
            "incomplete",
        )
        self.assertEqual(
            report.data["transaction_time_integrity"][
                "server_recorded_fallback_count"
            ],
            1,
        )
        payment.refresh_from_db()
        self.assertEqual(payment.occurred_at, claimed_time)
        self.assertIsNone(payment.server_accepted_at)
