import uuid
from decimal import Decimal
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.db.models import Sum
from django.test import TestCase
from rest_framework.test import APIClient

from creditors.models import Creditor, CreditorPayment, CreditTransaction
from inventory.models import (
    BranchStock,
    Product,
    StockMovement,
    StockTransfer,
    StockTransferItem,
)
from sales.models import Sale
from shops.models import Branch, Shop


class StockTransferApiTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        User = get_user_model()
        cls.owner = User.objects.create_user(
            username="transfer_owner",
            password="test-password-123",
            role="shopowner",
        )
        cls.teller = User.objects.create_user(
            username="transfer_teller",
            password="test-password-123",
            role="teller",
        )
        cls.shop = Shop.objects.create(
            code="transfer-shop",
            name="Transfer Shop",
            owner=cls.owner,
        )
        cls.branch_a = Branch.objects.create(
            shop=cls.shop, code="a", name="Branch A"
        )
        cls.branch_b = Branch.objects.create(
            shop=cls.shop, code="b", name="Branch B"
        )
        cls.product_a = Product.objects.create(
            shop=cls.shop,
            sku="TRANSFER-A",
            name="Cooking Oil",
            cost_price=Decimal("2.50"),
            standard_price=Decimal("5.00"),
        )
        cls.product_b = Product.objects.create(
            shop=cls.shop,
            sku="TRANSFER-B",
            name="Sugar",
            cost_price=Decimal("1.20"),
            standard_price=Decimal("2.00"),
        )
        cls.stock_a = BranchStock.objects.create(
            branch=cls.branch_a,
            product=cls.product_a,
            quantity=Decimal("100.000"),
        )
        cls.stock_b = BranchStock.objects.create(
            branch=cls.branch_a,
            product=cls.product_b,
            quantity=Decimal("20.000"),
        )
        cls.creditor = Creditor.objects.create(
            shop=cls.shop,
            name="Transfer Creditor",
            credit_limit=Decimal("1000.00"),
            created_by=cls.owner,
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def _payload(self, **overrides):
        payload = {
            "client_event_id": str(uuid.uuid4()),
            "transfer_type": "branch_to_branch",
            "source_branch_id": str(self.branch_a.id),
            "destination_branch_id": str(self.branch_b.id),
            "items": [
                {"product_id": str(self.product_a.id), "quantity": "20.000"},
                {"product_id": str(self.product_b.id), "quantity": "10.000"},
            ],
            "reason": "Rebalance branch stock",
        }
        payload.update(overrides)
        return payload

    def _create(self, payload):
        return self.client.post(
            "/api/inventory/stock-transfers/",
            payload,
            format="json",
        )

    def test_branch_transfer_moves_all_items_and_records_both_movements(self):
        response = self._create(self._payload())
        self.assertEqual(response.status_code, 201, response.data)
        transfer = response.data["transfer"]
        self.assertEqual(transfer["total_cost"], "62.00")
        self.assertEqual(BranchStock.objects.get(
            branch=self.branch_a, product=self.product_a
        ).quantity, Decimal("80.000"))
        self.assertEqual(BranchStock.objects.get(
            branch=self.branch_b, product=self.product_a
        ).quantity, Decimal("20.000"))
        self.assertEqual(BranchStock.objects.get(
            branch=self.branch_b, product=self.product_b
        ).quantity, Decimal("10.000"))
        total_stock = BranchStock.objects.filter(
            product__in=[self.product_a, self.product_b]
        ).aggregate(total=Sum("quantity"))["total"]
        self.assertEqual(total_stock, Decimal("120.000"))
        movements = StockMovement.objects.filter(transfer_id=transfer["id"])
        self.assertEqual(movements.count(), 4)
        self.assertEqual(
            movements.filter(
                movement_type=StockMovement.MovementType.TRANSFER_OUT
            ).count(),
            2,
        )
        self.assertEqual(
            movements.filter(
                movement_type=StockMovement.MovementType.TRANSFER_IN
            ).count(),
            2,
        )
        self.assertFalse(CreditTransaction.objects.exists())
        for branch, movement_type in (
            (self.branch_a, StockMovement.MovementType.TRANSFER_OUT),
            (self.branch_b, StockMovement.MovementType.TRANSFER_IN),
        ):
            history = self.client.get(
                "/api/inventory/stock/adjustment-history/",
                {"branch_id": str(branch.id)},
            )
            self.assertEqual(history.status_code, 200, history.data)
            self.assertEqual(history.data["count"], 2)
            self.assertTrue(all(
                row["movement_type"] == movement_type
                for row in history.data["results"]
            ))

    def test_repeated_request_id_returns_existing_transfer_without_second_deduction(self):
        payload = self._payload()
        first = self._create(payload)
        second = self._create(payload)
        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(second.status_code, 200, second.data)
        self.assertEqual(StockTransfer.objects.count(), 1)
        self.assertEqual(StockTransferItem.objects.count(), 2)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("80.000"),
        )
        changed_payload = self._payload(
            client_event_id=payload["client_event_id"],
            items=[{
                "product_id": str(self.product_a.id),
                "quantity": "10.000",
            }],
        )
        self.assertEqual(self._create(changed_payload).status_code, 400)

    def test_creditor_transfer_posts_cost_value_to_authoritative_ledger(self):
        cash_count = self.client.post(
            "/api/sales/cash-book/",
            {
                "action": "count",
                "branch_id": str(self.branch_a.id),
                "amount": "75.00",
            },
            format="json",
        )
        self.assertEqual(cash_count.status_code, 201, cash_count.data)
        cash_before = self.client.get(
            "/api/sales/cash-book/",
            {"branch_id": str(self.branch_a.id)},
        )
        self.assertEqual(cash_before.status_code, 200, cash_before.data)
        CreditTransaction.objects.create(
            creditor=self.creditor,
            branch=self.branch_a,
            transaction_type=CreditTransaction.TransactionType.DEBIT_ADJUSTMENT,
            amount=Decimal("150.00"),
            description="Existing creditor debt",
            recorded_by=self.owner,
        )
        payload = self._payload(
            transfer_type="branch_to_creditor",
            destination_branch_id=None,
            creditor_id=str(self.creditor.id),
        )
        response = self._create(payload)
        self.assertEqual(response.status_code, 201, response.data)
        transfer = response.data["transfer"]
        self.assertEqual(transfer["total_cost"], "62.00")
        self.assertEqual(transfer["creditor_balance_before"], "150.00")
        self.assertEqual(transfer["creditor_balance_after"], "212.00")
        self.assertEqual(self.creditor.transactions.count(), 2)
        ledger_entry = self.creditor.transactions.get(
            transaction_type=CreditTransaction.TransactionType.STOCK_TRANSFER
        )
        self.assertEqual(
            ledger_entry.transaction_type,
            CreditTransaction.TransactionType.STOCK_TRANSFER,
        )
        self.assertEqual(ledger_entry.amount, Decimal("62.00"))
        self.assertEqual(self.creditor.outstanding_balance, Decimal("212.00"))
        self.assertEqual(StockMovement.objects.filter(transfer_id=transfer["id"]).count(), 2)
        self.assertEqual(Sale.objects.count(), 0)
        self.assertEqual(CreditorPayment.objects.count(), 0)
        cash_after_transfer = self.client.get(
            "/api/sales/cash-book/",
            {"branch_id": str(self.branch_a.id)},
        )
        self.assertEqual(cash_after_transfer.status_code, 200, cash_after_transfer.data)
        self.assertEqual(
            cash_after_transfer.data["cash_available_now"],
            cash_before.data["cash_available_now"],
        )

        self.product_a.cost_price = Decimal("99.00")
        self.product_a.save(update_fields=["cost_price"])
        detail = self.client.get(
            f"/api/creditors/accounts/{self.creditor.id}/"
        )
        self.assertEqual(detail.status_code, 200)
        transfer_transaction = next(
            row
            for row in detail.data["transactions"]
            if row["type"] == CreditTransaction.TransactionType.STOCK_TRANSFER
        )
        transfer_history = transfer_transaction["stock_transfer"]
        self.assertIsNotNone(transfer_history)
        oil = next(row for row in transfer_history["items"]
                   if row["product_name"] == "Cooking Oil")
        self.assertEqual(oil["unit_cost_price"], "2.50")
        self.assertEqual(oil["total_cost"], "50.00")
        payment = self.client.post(
            "/api/creditors/payments/",
            {
                "creditor_id": str(self.creditor.id),
                "branch_id": str(self.branch_a.id),
                "amount": "5.00",
                "payment_method": "cash",
            },
            format="json",
        )
        self.assertEqual(payment.status_code, 201, payment.data)
        self.assertEqual(self.creditor.outstanding_balance, Decimal("207.00"))
        cash_after_payment = self.client.get(
            "/api/sales/cash-book/",
            {"branch_id": str(self.branch_a.id)},
        )
        self.assertEqual(cash_after_payment.status_code, 200, cash_after_payment.data)
        self.assertEqual(
            Decimal(cash_after_payment.data["cash_available_now"]),
            Decimal(cash_before.data["cash_available_now"]) + Decimal("5.00"),
        )

    def test_stock_adjustment_history_includes_transfer_movements(self):
        response = self._create(self._payload(
            transfer_type="branch_to_creditor",
            destination_branch_id=None,
            creditor_id=str(self.creditor.id),
        ))
        self.assertEqual(response.status_code, 201, response.data)
        history = self.client.get(
            "/api/inventory/stock/adjustment-history/",
            {"branch_id": str(self.branch_a.id)},
        )
        self.assertEqual(history.status_code, 200, history.data)
        self.assertEqual(history.data["count"], 2)
        self.assertEqual(history.data["results"][0]["adjustment_type"], "Transfer Out — Creditor")
        self.assertEqual(history.data["results"][0]["creditor_name"], self.creditor.name)

    def test_rejects_insufficient_stock_same_branch_and_non_owner(self):
        insufficient = self._create(self._payload(items=[{
            "product_id": str(self.product_a.id),
            "quantity": "1000.000",
        }]))
        self.assertEqual(insufficient.status_code, 400)
        zero = self._create(self._payload(items=[{
            "product_id": str(self.product_a.id),
            "quantity": "0.000",
        }]))
        self.assertEqual(zero.status_code, 400)
        same_branch = self._create(self._payload(
            destination_branch_id=str(self.branch_a.id)
        ))
        self.assertEqual(same_branch.status_code, 400)
        self.client.force_authenticate(self.teller)
        unauthorized = self._create(self._payload())
        self.assertEqual(unauthorized.status_code, 403)
        User = get_user_model()
        manager = User.objects.create_user(
            username="transfer_manager",
            password="test-password-123",
            role="branchmanager",
        )
        self.client.force_authenticate(manager)
        unauthorized_manager = self._create(self._payload())
        self.assertEqual(unauthorized_manager.status_code, 403)
        self.assertEqual(StockTransfer.objects.count(), 0)

    def test_rejects_cross_shop_destination_and_foreign_products(self):
        User = get_user_model()
        foreign_owner = User.objects.create_user(
            username="foreign_transfer_owner",
            password="test-password-123",
            role="shopowner",
        )
        foreign_shop = Shop.objects.create(
            code="foreign-transfer",
            name="Foreign Transfer Shop",
            owner=foreign_owner,
        )
        foreign_branch = Branch.objects.create(
            shop=foreign_shop,
            code="foreign",
            name="Foreign Branch",
        )
        foreign_product = Product.objects.create(
            shop=foreign_shop,
            sku="FOREIGN-TRANSFER",
            name="Foreign Product",
            cost_price=Decimal("3.00"),
            standard_price=Decimal("4.00"),
        )
        foreign_destination = self._create(self._payload(
            destination_branch_id=str(foreign_branch.id)
        ))
        self.assertEqual(foreign_destination.status_code, 404)
        foreign_item = self._create(self._payload(items=[{
            "product_id": str(foreign_product.id),
            "quantity": "1.000",
        }]))
        self.assertEqual(foreign_item.status_code, 400)
        self.assertEqual(StockTransfer.objects.count(), 0)

    def test_failed_movement_rolls_back_inventory_and_transfer_rows(self):
        payload = self._payload()
        with patch(
            "inventory.stock_transfers.StockMovement.objects.create",
            side_effect=RuntimeError("simulated movement failure"),
        ):
            response = self._create(payload)
            self.assertEqual(response.status_code, 500)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("100.000"),
        )
        self.assertEqual(BranchStock.objects.filter(branch=self.branch_b).count(), 0)
        self.assertEqual(StockTransfer.objects.count(), 0)
        self.assertEqual(StockTransferItem.objects.count(), 0)

    def test_creditor_ledger_failure_rolls_back_transfer_and_stock(self):
        payload = self._payload(
            transfer_type="branch_to_creditor",
            destination_branch_id=None,
            creditor_id=str(self.creditor.id),
        )
        with patch(
            "inventory.stock_transfers.CreditTransaction.objects.create",
            side_effect=RuntimeError("simulated ledger failure"),
        ):
            response = self._create(payload)
            self.assertEqual(response.status_code, 500)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("100.000"),
        )
        self.assertEqual(StockTransfer.objects.count(), 0)
        self.assertEqual(StockMovement.objects.count(), 0)
        self.assertEqual(self.creditor.outstanding_balance, Decimal("0.00"))

    def test_stock_receipt_replay_uses_the_same_idempotency_key(self):
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "branch_id": str(self.branch_a.id),
            "product_id": str(self.product_a.id),
            "quantity": "4.000",
            "reference": "Invoice 100",
            "notes": "Supplier delivery",
        }
        first = self.client.post(
            "/api/inventory/stock/receive/", payload, format="json"
        )
        replay = self.client.post(
            "/api/inventory/stock/receive/", payload, format="json"
        )
        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(replay.status_code, 200, replay.data)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("104.000"),
        )
        self.assertEqual(
            StockMovement.objects.filter(client_event_id=event_id).count(), 1
        )

        payload["quantity"] = "5.000"
        conflict = self.client.post(
            "/api/inventory/stock/receive/", payload, format="json"
        )
        self.assertEqual(conflict.status_code, 400)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("104.000"),
        )

    def test_stock_adjustment_replay_does_not_duplicate_movement(self):
        event_id = str(uuid.uuid4())
        payload = {
            "client_event_id": event_id,
            "branch_id": str(self.branch_a.id),
            "product_id": str(self.product_a.id),
            "quantity": "50.000",
            "reference": "Physical count",
            "notes": "Counted stock",
        }
        first = self.client.post(
            "/api/inventory/stock/adjust/", payload, format="json"
        )
        replay = self.client.post(
            "/api/inventory/stock/adjust/", payload, format="json"
        )
        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(replay.status_code, 200, replay.data)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("50.000"),
        )
        self.assertEqual(
            StockMovement.objects.filter(client_event_id=event_id).count(), 1
        )

        payload["quantity"] = "40.000"
        conflict = self.client.post(
            "/api/inventory/stock/adjust/", payload, format="json"
        )
        self.assertEqual(conflict.status_code, 400)
        self.assertEqual(
            BranchStock.objects.get(pk=self.stock_a.pk).quantity,
            Decimal("50.000"),
        )
