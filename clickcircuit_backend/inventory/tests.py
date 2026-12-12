from datetime import timedelta
from decimal import Decimal

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from inventory.models import BranchStock, Product, StockMovement
from shops.models import Branch, BranchStaffAssignment, Shop


User = get_user_model()


class ProductStockHistoryTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.owner = User.objects.create_user(
            username="history-owner", password="test-password", role="shopowner",
        )
        cls.teller = User.objects.create_user(
            username="history-teller", password="test-password", role="teller",
        )
        cls.shop = Shop.objects.create(
            code="history-shop", name="History Shop", owner=cls.owner,
        )
        cls.branch = Branch.objects.create(
            shop=cls.shop, code="main", name="Main",
        )
        cls.other_branch = Branch.objects.create(
            shop=cls.shop, code="other", name="Other",
        )
        cls.assignment = BranchStaffAssignment.objects.create(
            user=cls.teller, branch=cls.branch,
        )
        cls.product = Product.objects.create(
            shop=cls.shop, sku="HISTORY-1", name="History Product",
            standard_price=Decimal("10.00"),
        )
        cls.stock = BranchStock.objects.create(
            branch=cls.branch, product=cls.product, quantity=Decimal("108.000"),
        )

    def setUp(self):
        self.client = APIClient()
        self.client.force_authenticate(self.owner)

    def _movement(self, movement_type, before, change, after, offset):
        movement = StockMovement.objects.create(
            branch_stock=self.stock,
            movement_type=movement_type,
            quantity_change=Decimal(change),
            quantity_before=Decimal(before),
            quantity_after=Decimal(after),
            performed_by=self.owner,
        )
        StockMovement.objects.filter(pk=movement.pk).update(
            created_at=timezone.now() - timedelta(minutes=offset),
        )
        return movement

    def test_history_orders_movements_and_reconciles_actual_quantity_delta(self):
        self._movement(StockMovement.MovementType.RECEIVED, "0", "10", "10", 30)
        self._movement(StockMovement.MovementType.SOLD, "10", "2", "8", 20)
        self._movement(StockMovement.MovementType.ADJUSTMENT, "8", "100", "108", 10)

        response = self.client.get(
            f"/api/inventory/products/{self.product.id}/stock-history/",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(response.data["history_complete"])
        self.assertTrue(response.data["balances_reconcile"])
        self.assertEqual(response.data["count"], 3)
        newest, sale, oldest = response.data["results"]
        self.assertEqual(newest["description"], "Stock increased by 100 items")
        self.assertEqual(newest["quantity_after"], "108.000")
        self.assertEqual(sale["description"], "Sold 2 items")
        self.assertEqual(sale["quantity_change"], "-2.000")
        self.assertEqual(oldest["description"], "Received 10 items")
        self.assertEqual(oldest["responsible_user"], self.owner.username)

    def test_history_flags_unrecorded_opening_stock_without_fabricating_entry(self):
        self._movement(StockMovement.MovementType.RECEIVED, "5", "2", "7", 10)
        self.stock.quantity = Decimal("7")
        self.stock.save(update_fields=["quantity"])

        response = self.client.get(
            f"/api/inventory/products/{self.product.id}/stock-history/",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertFalse(response.data["history_complete"])
        self.assertTrue(response.data["balances_reconcile"])
        self.assertFalse(response.data["opening_balance_recorded"])
        self.assertEqual(response.data["count"], 1)
        self.assertIn("cannot be verified", response.data["opening_balance_limitation"])

    def test_history_returns_newest_first_pages_without_losing_reconciliation(self):
        self._movement(StockMovement.MovementType.RECEIVED, "0", "10", "10", 30)
        self._movement(StockMovement.MovementType.SOLD, "10", "2", "8", 20)
        self._movement(StockMovement.MovementType.ADJUSTMENT, "8", "100", "108", 10)

        first_page = self.client.get(
            f"/api/inventory/products/{self.product.id}/stock-history/",
            {"limit": 1, "offset": 0},
        )
        second_page = self.client.get(
            f"/api/inventory/products/{self.product.id}/stock-history/",
            {"limit": 1, "offset": 1},
        )

        self.assertEqual(first_page.status_code, 200, first_page.data)
        self.assertEqual(second_page.status_code, 200, second_page.data)
        self.assertEqual(first_page.data["count"], 3)
        self.assertEqual(first_page.data["next_offset"], 1)
        self.assertEqual(len(first_page.data["results"]), 1)
        self.assertEqual(first_page.data["results"][0]["quantity_after"], "108.000")
        self.assertEqual(second_page.data["results"][0]["description"], "Sold 2 items")
        self.assertTrue(first_page.data["history_complete"])
        self.assertTrue(second_page.data["balances_reconcile"])

    def test_staff_stock_history_is_confined_to_assigned_branch(self):
        self.client.force_authenticate(self.teller)
        denied = self.client.get(
            f"/api/inventory/products/{self.product.id}/stock-history/",
            {"branch_id": str(self.other_branch.id)},
        )
        self.assertEqual(denied.status_code, 403)
        own_branch = self.client.get(
            f"/api/inventory/products/{self.product.id}/stock-history/",
        )
        self.assertEqual(own_branch.status_code, 200, own_branch.data)
        self.assertEqual(own_branch.data["scope"], "selected_branch")
