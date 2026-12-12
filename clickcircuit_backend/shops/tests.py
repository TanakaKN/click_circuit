
from datetime import datetime, time, timedelta, timezone as datetime_timezone
from unittest.mock import patch
import uuid
from decimal import Decimal
from io import StringIO

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.core.management.base import CommandError
from django.test import TestCase, override_settings
from rest_framework.test import APIClient
from rest_framework.authtoken.models import Token

from accounts.models import AuditLog
from creditors.models import (
    Creditor,
    CreditorPayment,
    CreditorPaymentReversal,
    CreditTransaction,
)
from inventory.models import BranchStock, Product, StockMovement
from sales.models import (
    CashAdjustment,
    CashCount,
    CashOutCategory,
    CashOutEntry,
    Sale,
    SaleItem,
    SaleReversal,
)
from shops.models import (
    Branch,
    BranchExpansionRequest,
    BranchReceiptSettings,
    BranchStaffAssignment,
    BranchTransferRequest,
    DeletedBranchArchive,
    DeletedShopArchive,
    Shop,
    ShopClosureRequest,
    ShopDeletionTombstone,
    ShopLifecycleEvent,
    ShopResetAudit,
)

User = get_user_model()


class BranchTransferAPITests(TestCase):
    def setUp(self):
        self.client = APIClient()

        self.owner = User.objects.create_user(
            username="transfer_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )

        self.manager = User.objects.create_user(
            username="transfer_manager",
            password="TestPassword123!",
            role=User.Role.BRANCH_MANAGER,
        )

        self.teller = User.objects.create_user(
            username="transfer_teller",
            password="TestPassword123!",
            role=User.Role.TELLER,
        )

        self.other_manager = User.objects.create_user(
            username="other_manager",
            password="TestPassword123!",
            role=User.Role.BRANCH_MANAGER,
        )

        self.other_owner = User.objects.create_user(
            username="other_transfer_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )

        self.shop = Shop.objects.create(
            code="transfer-test-shop",
            name="Transfer Test Shop",
            owner=self.owner,
        )

        self.other_shop = Shop.objects.create(
            code="other-transfer-shop",
            name="Other Transfer Shop",
            owner=self.other_owner,
        )

        self.source_branch = Branch.objects.create(
            shop=self.shop,
            code="transfer-source",
            name="Source Branch",
        )

        self.destination_branch = Branch.objects.create(
            shop=self.shop,
            code="transfer-destination",
            name="Destination Branch",
        )

        self.other_shop_branch = Branch.objects.create(
            shop=self.other_shop,
            code="other-branch",
            name="Other Shop Branch",
        )

        self.manager_assignment = BranchStaffAssignment.objects.create(
            user=self.manager,
            branch=self.source_branch,
        )

        self.teller_assignment = BranchStaffAssignment.objects.create(
            user=self.teller,
            branch=self.source_branch,
        )

        self.other_manager_assignment = BranchStaffAssignment.objects.create(
            user=self.other_manager,
            branch=self.destination_branch,
        )

        self.transfers_url = "/api/shops/transfers/"

    def authenticate(self, user):
        self.client.force_authenticate(user=user)

    def request_transfer(self, employee, destination=None):
        destination = destination or self.destination_branch

        return self.client.post(
            self.transfers_url,
            {
                "employee_id": employee.pk,
                "destination_branch_id": str(destination.pk),
            },
            format="json",
        )

    def review_transfer(self, transfer, decision, notes=""):
        return self.client.post(
            f"{self.transfers_url}{transfer.pk}/review/",
            {
                "decision": decision,
                "decision_notes": notes,
            },
            format="json",
        )

    def assert_transfer_created(self, response):
        if response.status_code != 201:
            print("\nTRANSFER DEBUG STATUS:", response.status_code)
            print("TRANSFER DEBUG BODY:", response.data)

        self.assertEqual(response.status_code, 201)

    def test_manager_can_request_teller_transfer(self):
        self.authenticate(self.manager)

        response = self.request_transfer(self.teller)
        self.assert_transfer_created(response)

        transfer = BranchTransferRequest.objects.get()

        self.assertEqual(
            transfer.status,
            BranchTransferRequest.Status.PENDING,
        )
        self.assertEqual(transfer.employee, self.teller)
        self.assertEqual(transfer.requested_by, self.manager)

        self.teller_assignment.refresh_from_db()
        self.assertEqual(
            self.teller_assignment.status,
            BranchStaffAssignment.Status.ACTIVE,
        )

        self.assertTrue(
            AuditLog.objects.filter(
                action="branch_transfer_requested",
                target_id=str(transfer.pk),
            ).exists()
        )

    def test_manager_can_request_own_transfer(self):
        self.authenticate(self.manager)

        response = self.request_transfer(self.manager)
        self.assert_transfer_created(response)

        transfer = BranchTransferRequest.objects.get()

        self.assertEqual(transfer.employee, self.manager)
        self.assertEqual(transfer.requested_by, self.manager)

    def test_owner_approval_moves_employee_and_preserves_history(self):
        self.authenticate(self.manager)

        request_response = self.request_transfer(self.teller)
        self.assert_transfer_created(request_response)

        transfer = BranchTransferRequest.objects.get()

        self.assertTrue(
            BranchStaffAssignment.objects.filter(
                user=self.teller,
                branch=self.source_branch,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).exists()
        )

        self.authenticate(self.owner)

        response = self.review_transfer(
            transfer,
            "approved",
            "Approved for permanent transfer.",
        )

        self.assertEqual(response.status_code, 200)

        transfer.refresh_from_db()
        self.assertEqual(
            transfer.status,
            BranchTransferRequest.Status.APPROVED,
        )
        self.assertEqual(transfer.reviewed_by, self.owner)
        self.assertIsNotNone(transfer.reviewed_at)

        assignments = BranchStaffAssignment.objects.filter(
            user=self.teller,
        )

        self.assertEqual(assignments.count(), 2)

        self.assertTrue(
            assignments.filter(
                branch=self.source_branch,
                status=BranchStaffAssignment.Status.INACTIVE,
            ).exists()
        )

        self.assertTrue(
            assignments.filter(
                branch=self.destination_branch,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).exists()
        )

        self.assertTrue(
            AuditLog.objects.filter(
                action="branch_transfer_approved",
                target_id=str(transfer.pk),
            ).exists()
        )

    def test_owner_rejection_preserves_original_assignment(self):
        self.authenticate(self.manager)

        request_response = self.request_transfer(self.teller)
        self.assert_transfer_created(request_response)

        transfer = BranchTransferRequest.objects.get()

        self.authenticate(self.owner)

        response = self.review_transfer(
            transfer,
            "rejected",
            "Transfer not approved.",
        )

        self.assertEqual(response.status_code, 200)

        transfer.refresh_from_db()

        self.assertEqual(
            transfer.status,
            BranchTransferRequest.Status.REJECTED,
        )
        self.assertEqual(
            transfer.decision_notes,
            "Transfer not approved.",
        )

        self.assertTrue(
            BranchStaffAssignment.objects.filter(
                user=self.teller,
                branch=self.source_branch,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).exists()
        )

        self.assertFalse(
            BranchStaffAssignment.objects.filter(
                user=self.teller,
                branch=self.destination_branch,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).exists()
        )

        self.assertTrue(
            AuditLog.objects.filter(
                action="branch_transfer_rejected",
                target_id=str(transfer.pk),
            ).exists()
        )

    def test_manager_cannot_transfer_employee_from_another_branch(self):
        self.authenticate(self.manager)

        response = self.request_transfer(self.other_manager)

        self.assertEqual(response.status_code, 403)
        self.assertEqual(BranchTransferRequest.objects.count(), 0)

    def test_manager_cannot_transfer_employee_to_another_shop(self):
        self.authenticate(self.manager)

        response = self.request_transfer(
            self.teller,
            self.other_shop_branch,
        )

        self.assertEqual(response.status_code, 400)
        self.assertEqual(BranchTransferRequest.objects.count(), 0)

    def test_branch_manager_cannot_review_transfer(self):
        self.authenticate(self.manager)

        request_response = self.request_transfer(self.teller)
        self.assert_transfer_created(request_response)

        transfer = BranchTransferRequest.objects.get()

        response = self.review_transfer(transfer, "approved")

        self.assertEqual(response.status_code, 403)

        transfer.refresh_from_db()
        self.assertEqual(
            transfer.status,
            BranchTransferRequest.Status.PENDING,
        )

    def test_owner_cannot_review_another_shops_transfer(self):
        self.authenticate(self.other_owner)

        transfer = BranchTransferRequest.objects.create(
            employee=self.teller,
            current_branch=self.source_branch,
            destination_branch=self.destination_branch,
            requested_by=self.manager,
        )

        response = self.review_transfer(transfer, "approved")

        self.assertEqual(response.status_code, 403)

        transfer.refresh_from_db()
        self.assertEqual(
            transfer.status,
            BranchTransferRequest.Status.PENDING,
        )

    def test_duplicate_pending_transfer_is_rejected(self):
        self.authenticate(self.manager)

        first_response = self.request_transfer(self.teller)
        self.assert_transfer_created(first_response)

        second_response = self.request_transfer(self.teller)

        self.assertEqual(second_response.status_code, 409)
        self.assertEqual(BranchTransferRequest.objects.count(), 1)

    def test_reviewing_already_reviewed_transfer_is_rejected(self):
        self.authenticate(self.manager)

        request_response = self.request_transfer(self.teller)
        self.assert_transfer_created(request_response)

        transfer = BranchTransferRequest.objects.get()

        self.authenticate(self.owner)

        first_review = self.review_transfer(transfer, "rejected")
        self.assertEqual(first_review.status_code, 200)

        second_review = self.review_transfer(transfer, "approved")
        self.assertEqual(second_review.status_code, 409)

        transfer.refresh_from_db()
        self.assertEqual(
            transfer.status,
            BranchTransferRequest.Status.REJECTED,
        )


class ShopSyncSettingsAPITests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = User.objects.create_user(
            username="sync_settings_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.manager = User.objects.create_user(
            username="sync_settings_manager",
            password="TestPassword123!",
            role=User.Role.BRANCH_MANAGER,
        )
        self.shop = Shop.objects.create(
            code="sync-settings-shop",
            name="Sync Settings Shop",
            owner=self.owner,
        )
        self.branch = Branch.objects.create(
            shop=self.shop,
            code="sync-settings-branch",
            name="Sync Settings Branch",
        )
        BranchStaffAssignment.objects.create(
            user=self.manager,
            branch=self.branch,
        )
        self.url = "/api/shops/owners/sync-settings/"

    def test_owner_controls_interval_and_staff_can_read_it(self):
        self.client.force_authenticate(user=self.owner)
        response = self.client.patch(
            self.url,
            {"sync_interval": Shop.SyncInterval.MINUTES_15},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["sync_interval"], "15_minutes")

        self.client.force_authenticate(user=self.manager)
        response = self.client.get(self.url)
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["sync_interval"], "15_minutes")

    def test_branch_staff_cannot_change_interval(self):
        self.client.force_authenticate(user=self.manager)
        response = self.client.patch(
            self.url,
            {"sync_interval": Shop.SyncInterval.MANUAL},
            format="json",
        )
        self.assertEqual(response.status_code, 403)

    def test_owner_can_configure_operating_hours_with_shop_wide_timezone(self):
        self.client.force_authenticate(user=self.owner)
        response = self.client.patch(
            self.url,
            {
                "operating_hours_enabled": True,
                "opening_time": "09:00",
                "closing_time": "17:00",
                "operating_days": [0, 1, 2, 3, 4],
                "business_timezone": "Africa/Nairobi",
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(response.data["operating_hours_enabled"])
        self.assertEqual(response.data["business_timezone"], "Africa/Nairobi")
        self.assertEqual(response.data["operating_days"], [0, 1, 2, 3, 4])

    def test_invalid_operating_hours_are_rejected_without_partial_update(self):
        self.client.force_authenticate(user=self.owner)
        response = self.client.patch(
            self.url,
            {
                "sync_interval": Shop.SyncInterval.MANUAL,
                "operating_hours_enabled": True,
                "opening_time": "09:00",
                "closing_time": "09:00",
                "operating_days": [0, 0],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 400, response.data)
        self.shop.refresh_from_db()
        self.assertEqual(self.shop.sync_interval, Shop.SyncInterval.INSTANT)


class ShopOperatingHoursEnforcementTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = User.objects.create_user(
            username="hours_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.teller = User.objects.create_user(
            username="hours_teller",
            password="TestPassword123!",
            role=User.Role.TELLER,
        )
        self.shop = Shop.objects.create(
            code="hours-shop",
            name="Hours Shop",
            owner=self.owner,
            operating_hours_enabled=True,
            opening_time=time(9, 0),
            closing_time=time(17, 0),
            operating_days=[0, 1, 2, 3, 4],
            business_timezone="UTC",
        )
        self.branch = Branch.objects.create(
            shop=self.shop,
            code="hours-branch",
            name="Hours Branch",
        )
        BranchStaffAssignment.objects.create(
            user=self.teller,
            branch=self.branch,
        )

    def _as_token_user(self, user):
        token = Token.objects.create(user=user)
        self.client.credentials(HTTP_AUTHORIZATION=f"Token {token.key}")

    def test_login_and_old_token_are_denied_before_opening(self):
        before_open = datetime(2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc)
        with patch("shops.operating_hours.timezone.now", return_value=before_open):
            login = self.client.post(
                "/api/auth/login/",
                {"username": self.teller.username, "password": "TestPassword123!"},
                format="json",
            )
            self.assertEqual(login.status_code, 400)
            self.assertEqual(
                str(login.data.get("non_field_errors", [""])[0]),
                "This shop is currently closed. You can access it again at 09:00.",
            )

            self._as_token_user(self.teller)
            response = self.client.get("/api/shops/owners/sync-settings/")
            self.assertEqual(response.status_code, 401)
            self.assertIn("09:00", str(response.data))

    def test_queued_sale_defers_closed_then_syncs_once_with_distinct_timestamps(self):
        from uuid import uuid4

        before_open = datetime(
            2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc,
        )
        during_open_hours = datetime(
            2026, 1, 5, 10, 0, tzinfo=datetime_timezone.utc,
        )
        claimed_time = "2026-01-05T08:30:00+00:00"
        event_id = str(uuid4())
        product = Product.objects.create(
            shop=self.shop,
            sku="hours-product",
            name="Hours Product",
            cost_price=Decimal("3.00"),
            standard_price=Decimal("10.00"),
        )
        BranchStock.objects.create(
            branch=self.branch,
            product=product,
            quantity=Decimal("2.000"),
        )
        self._as_token_user(self.teller)
        payload = {
            "client_event_id": event_id,
            "client_created_at": "2026-01-05T10:00:00+00:00",
            "branch_id": str(self.branch.id),
            "payment_method": "cash",
            "items": [{"product_id": str(product.id), "quantity": "1"}],
            "amount_paid": "10.00",
        }
        with patch(
            "shops.operating_hours.timezone.now",
            return_value=before_open,
        ):
            deferred = self.client.post(
                "/api/sales/checkout/", payload, format="json"
            )
        self.assertEqual(deferred.status_code, 423, deferred.data)
        self.assertEqual(
            deferred.data["code"],
            "sync_deferred_shop_closed",
        )
        self.assertEqual(Sale.objects.count(), 0)

        payload["client_created_at"] = claimed_time
        with patch(
            "shops.operating_hours.timezone.now",
            return_value=during_open_hours,
        ):
            response = self.client.post(
                "/api/sales/checkout/", payload, format="json"
            )
        self.assertEqual(response.status_code, 201, response.data)
        sale = Sale.objects.get(pk=response.data["sale"]["id"])
        self.assertEqual(sale.occurred_at, datetime.fromisoformat(claimed_time))
        self.assertEqual(sale.client_created_at, datetime.fromisoformat(claimed_time))
        self.assertEqual(sale.server_accepted_at, during_open_hours)
        self.assertEqual(
            response.data["sale"]["server_accepted_at"],
            during_open_hours.isoformat().replace("+00:00", "Z"),
        )

        payload["client_created_at"] = "2027-01-05T10:00:00+00:00"
        with patch(
            "shops.operating_hours.timezone.now",
            return_value=during_open_hours,
        ):
            replay = self.client.post(
                "/api/sales/checkout/", payload, format="json"
            )
        self.assertEqual(replay.status_code, 200, replay.data)
        self.assertEqual(Sale.objects.count(), 1)
        sale.refresh_from_db()
        self.assertEqual(sale.client_created_at, datetime.fromisoformat(claimed_time))
        self.assertEqual(sale.server_accepted_at, during_open_hours)

    def test_staff_without_an_active_assignment_cannot_use_an_old_token(self):
        BranchStaffAssignment.objects.filter(user=self.teller).delete()
        self._as_token_user(self.teller)
        during_open_hours = datetime(
            2026, 1, 5, 10, 0, tzinfo=datetime_timezone.utc,
        )
        with patch(
            "shops.operating_hours.timezone.now",
            return_value=during_open_hours,
        ):
            response = self.client.get("/api/shops/owners/sync-settings/")
        self.assertEqual(response.status_code, 401)
        self.assertIn("active branch assignment", str(response.data))

    def test_transaction_timestamp_rechecks_hours_at_persistence_time(self):
        from rest_framework.exceptions import PermissionDenied

        from shops.operating_hours import transaction_occurred_at

        after_close = datetime(
            2026, 1, 5, 17, 1, tzinfo=datetime_timezone.utc,
        )
        with patch(
            "shops.operating_hours.timezone.now",
            return_value=after_close,
        ):
            with self.assertRaises(PermissionDenied):
                transaction_occurred_at(
                    self.teller,
                    datetime(2026, 1, 5, 10, 0, tzinfo=datetime_timezone.utc),
                )

    def test_owner_is_not_restricted_and_closed_shop_blocks_tokens(self):
        self._as_token_user(self.owner)
        before_open = datetime(2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc)
        product = Product.objects.create(
            shop=self.shop,
            sku="owner-closed-hours",
            name="Owner Closed Hours",
            cost_price=Decimal("3.00"),
            standard_price=Decimal("10.00"),
        )
        BranchStock.objects.create(
            branch=self.branch,
            product=product,
            quantity=Decimal("2.000"),
        )
        with patch("shops.operating_hours.timezone.now", return_value=before_open):
            owner_response = self.client.get("/api/shops/owners/dashboard/")
            self.assertEqual(owner_response.status_code, 200, owner_response.data)
            transaction_response = self.client.post(
                "/api/sales/checkout/",
                {
                    "client_event_id": str(uuid.uuid4()),
                    "client_created_at": "2026-01-05T10:00:00+00:00",
                    "branch_id": str(self.branch.id),
                    "payment_method": "cash",
                    "amount_paid": "10.00",
                    "items": [
                        {"product_id": str(product.id), "quantity": "1"}
                    ],
                },
                format="json",
            )
            self.assertEqual(transaction_response.status_code, 423)
            self.assertEqual(
                transaction_response.data["code"],
                "sync_deferred_shop_closed",
            )
            settings_response = self.client.patch(
                "/api/shops/owners/sync-settings/",
                {"sync_interval": "manual"},
                format="json",
            )
            self.assertEqual(settings_response.status_code, 200)
            self.client.credentials()
            login = self.client.post(
                "/api/auth/login/",
                {"username": self.owner.username, "password": "TestPassword123!"},
                format="json",
            )
            self.assertEqual(login.status_code, 200, login.data)
            self.client.credentials(
                HTTP_AUTHORIZATION=f"Token {login.data['token']}",
            )
            settings_response = self.client.patch(
                "/api/shops/owners/sync-settings/",
                {"opening_time": "10:00"},
                format="json",
            )
            self.assertEqual(settings_response.status_code, 200)
            settings_response = self.client.patch(
                "/api/shops/owners/sync-settings/",
                {"operating_hours_enabled": False},
                format="json",
            )
            self.assertEqual(settings_response.status_code, 403)
            self.shop.refresh_from_db()
            self.assertTrue(self.shop.operating_hours_enabled)
            self.assertEqual(self.shop.opening_time, time(10, 0))

        self.shop.status = Shop.Status.CLOSED
        self.shop.save(update_fields=["status"])
        self._as_token_user(self.teller)
        closed_response = self.client.get("/api/shops/owners/sync-settings/")
        self.assertEqual(closed_response.status_code, 401)
        self.assertIn("closed", str(closed_response.data).lower())

    def test_owner_transaction_endpoints_are_blocked_while_shop_is_closed(self):
        from uuid import uuid4

        self._as_token_user(self.owner)
        before_open = datetime(2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc)
        paths = (
            "/api/creditors/sales/",
            f"/api/creditors/accounts/{uuid4()}/adjust-balance/",
            f"/api/creditors/payments/{uuid4()}/reverse/",
            "/api/inventory/stock-transfers/",
            f"/api/sales/records/{uuid4()}/reverse/",
            "/api/inventory/products/",
        )
        with patch("shops.operating_hours.timezone.now", return_value=before_open):
            for path in paths:
                with self.subTest(path=path):
                    response = self.client.post(path, {}, format="json")
                    self.assertEqual(response.status_code, 423, response.data)
                    self.assertEqual(
                        response.data["code"],
                        "sync_deferred_shop_closed",
                    )
            reset_response = self.client.post(
                "/api/shops/owners/reset/",
                {},
                format="json",
            )
            self.assertEqual(reset_response.status_code, 423)
            self.assertEqual(
                reset_response.data["code"],
                "sync_deferred_shop_closed",
            )
            branch_delete_response = self.client.delete(
                f"/api/shops/owners/branches/{self.branch.id}/permanent-delete/",
                {"reason": "Closed-hours test"},
                format="json",
            )
            self.assertEqual(branch_delete_response.status_code, 423)
            self.assertEqual(
                branch_delete_response.data["code"],
                "sync_deferred_shop_closed",
            )

    def test_owner_can_disable_schedule_while_shop_is_open(self):
        self._as_token_user(self.owner)
        open_time = datetime(2026, 1, 5, 10, 0, tzinfo=datetime_timezone.utc)
        with patch("shops.operating_hours.timezone.now", return_value=open_time):
            response = self.client.patch(
                "/api/shops/owners/sync-settings/",
                {"operating_hours_enabled": False},
                format="json",
            )
        self.assertEqual(response.status_code, 200, response.data)
        self.shop.refresh_from_db()
        self.assertFalse(self.shop.operating_hours_enabled)

    def test_owner_cannot_reopen_closed_period_by_widening_schedule(self):
        self._as_token_user(self.owner)
        before_open = datetime(2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc)
        with patch("shops.operating_hours.timezone.now", return_value=before_open):
            response = self.client.patch(
                "/api/shops/owners/sync-settings/",
                {
                    "opening_time": "00:00",
                    "closing_time": "23:59",
                    "operating_days": [0, 1, 2, 3, 4, 5, 6],
                },
                format="json",
            )
        self.assertEqual(response.status_code, 403, response.data)
        self.shop.refresh_from_db()
        self.assertEqual(self.shop.opening_time, time(9, 0))
        self.assertEqual(self.shop.closing_time, time(17, 0))
        self.assertEqual(self.shop.operating_days, [0, 1, 2, 3, 4])

    def test_staff_cannot_change_settings_while_shop_is_closed(self):
        self._as_token_user(self.teller)
        before_open = datetime(2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc)
        with patch("shops.operating_hours.timezone.now", return_value=before_open):
            response = self.client.patch(
                "/api/shops/owners/sync-settings/",
                {"opening_time": "10:00"},
                format="json",
            )
        self.assertEqual(response.status_code, 401, response.data)

    def test_product_create_edit_and_deactivate_are_blocked_while_closed(self):
        self._as_token_user(self.owner)
        product = Product.objects.create(
            shop=self.shop,
            sku="CLOSED-PRODUCT",
            name="Closed Product",
            cost_price=Decimal("3.00"),
            standard_price=Decimal("10.00"),
        )
        before_open = datetime(2026, 1, 5, 8, 30, tzinfo=datetime_timezone.utc)
        with patch("shops.operating_hours.timezone.now", return_value=before_open):
            create = self.client.post(
                "/api/inventory/products/",
                {
                    "sku": "CLOSED-NEW",
                    "name": "New Product",
                    "cost_price": "4.00",
                    "standard_price": "12.00",
                },
                format="json",
            )
            update = self.client.patch(
                f"/api/inventory/products/{product.id}/",
                {"cost_price": "5.00"},
                format="json",
            )
            deactivate = self.client.post(
                f"/api/inventory/products/{product.id}/deactivate/",
                {},
                format="json",
            )

        for response in (create, update, deactivate):
            self.assertEqual(response.status_code, 423, response.data)
            self.assertEqual(
                response.data["code"],
                "sync_deferred_shop_closed",
            )
        self.assertEqual(Product.objects.filter(sku="CLOSED-NEW").count(), 0)
        product.refresh_from_db()
        self.assertEqual(product.cost_price, Decimal("3.00"))
        self.assertTrue(product.active)

    def test_stock_receipt_and_adjustment_recheck_time_after_stock_lock(self):
        self._as_token_user(self.owner)
        product = Product.objects.create(
            shop=self.shop,
            sku="CLOSING-STOCK",
            name="Closing Stock",
            cost_price=Decimal("2.00"),
            standard_price=Decimal("5.00"),
        )
        stock = BranchStock.objects.create(
            branch=self.branch,
            product=product,
            quantity=Decimal("5.000"),
        )
        before_close = datetime(2026, 1, 5, 16, 59, 59, tzinfo=datetime_timezone.utc)
        after_close = datetime(2026, 1, 5, 17, 0, tzinfo=datetime_timezone.utc)
        common = {
            "branch_id": str(self.branch.id),
            "product_id": str(product.id),
        }

        with patch(
            "shops.operating_hours.timezone.now",
            return_value=before_close,
        ):
            receipt_before_close = self.client.post(
                "/api/inventory/stock/receive/",
                {**common, "quantity": "2.000"},
                format="json",
            )
        self.assertEqual(
            receipt_before_close.status_code,
            201,
            receipt_before_close.data,
        )
        stock.refresh_from_db()
        self.assertEqual(stock.quantity, Decimal("7.000"))

        checks = {"count": 0}

        def cross_receipt_close():
            checks["count"] += 1
            return before_close if checks["count"] == 1 else after_close

        with patch(
            "shops.operating_hours.timezone.now",
            side_effect=cross_receipt_close,
        ):
            receipt_crossing_close = self.client.post(
                "/api/inventory/stock/receive/",
                {**common, "quantity": "2.000"},
                format="json",
            )
        self.assertEqual(receipt_crossing_close.status_code, 423)
        self.assertGreaterEqual(checks["count"], 2)
        stock.refresh_from_db()
        self.assertEqual(stock.quantity, Decimal("7.000"))

        with patch(
            "shops.operating_hours.timezone.now",
            return_value=before_close,
        ):
            adjustment_before_close = self.client.post(
                "/api/inventory/stock/adjust/",
                {**common, "quantity": "8.000"},
                format="json",
            )
        self.assertEqual(
            adjustment_before_close.status_code,
            201,
            adjustment_before_close.data,
        )
        stock.refresh_from_db()
        self.assertEqual(stock.quantity, Decimal("8.000"))

        checks = {"count": 0}

        def cross_adjustment_close():
            checks["count"] += 1
            return before_close if checks["count"] == 1 else after_close

        with patch(
            "shops.operating_hours.timezone.now",
            side_effect=cross_adjustment_close,
        ):
            adjustment_crossing_close = self.client.post(
                "/api/inventory/stock/adjust/",
                {**common, "quantity": "10.000"},
                format="json",
            )
        self.assertEqual(adjustment_crossing_close.status_code, 423)
        self.assertGreaterEqual(checks["count"], 2)
        stock.refresh_from_db()
        self.assertEqual(stock.quantity, Decimal("8.000"))

    def test_overnight_window_uses_previous_enabled_day(self):
        from shops.operating_hours import shop_access_denial

        self.shop.opening_time = time(20, 0)
        self.shop.closing_time = time(2, 0)
        self.shop.operating_days = [6]
        self.shop.save(update_fields=["opening_time", "closing_time", "operating_days"])
        monday_early = datetime(2026, 1, 5, 1, 0, tzinfo=datetime_timezone.utc)
        self.assertIsNone(shop_access_denial(self.teller, now=monday_early))
        after_close = datetime(2026, 1, 5, 3, 0, tzinfo=datetime_timezone.utc)
        denial = shop_access_denial(self.teller, now=after_close)
        self.assertIn("20:00", denial)

    def test_timezone_and_disabled_weekend_days_use_shop_clock(self):
        from shops.operating_hours import shop_access_denial

        self.shop.business_timezone = "Africa/Nairobi"
        self.shop.save(update_fields=["business_timezone"])
        monday_open = datetime(2026, 1, 5, 6, 30, tzinfo=datetime_timezone.utc)
        self.assertIsNone(shop_access_denial(self.teller, now=monday_open))
        monday_before_open = datetime(
            2026, 1, 5, 5, 30, tzinfo=datetime_timezone.utc,
        )
        self.assertIn(
            "09:00",
            shop_access_denial(self.teller, now=monday_before_open),
        )
        saturday = datetime(2026, 1, 10, 10, 0, tzinfo=datetime_timezone.utc)
        self.assertIn("09:00", shop_access_denial(self.teller, now=saturday))


class PlatformAdminDashboardSummaryTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="summary_admin",
            password="TestPassword123!",
            role=User.Role.PLATFORM_ADMIN,
            is_staff=True,
            is_superuser=True,
        )
        self.owner = User.objects.create_user(
            username="summary_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.inactive_user = User.objects.create_user(
            username="summary_inactive",
            password="TestPassword123!",
            role=User.Role.TELLER,
            is_active=False,
        )

    def test_summary_returns_authoritative_platform_counts(self):
        active_shop = Shop.objects.create(
            code="summary-active",
            name="Active Shop",
            owner=self.owner,
        )
        Shop.objects.create(
            code="summary-suspended",
            name="Suspended Shop",
            owner=self.owner,
            status=Shop.Status.SUSPENDED,
        )
        Shop.objects.create(
            code="summary-closed",
            name="Closed Shop",
            owner=self.owner,
            status=Shop.Status.CLOSED,
        )
        ShopClosureRequest.objects.create(
            shop=active_shop,
            requested_by=self.owner,
            reason="Closing",
        )
        self.client.force_authenticate(self.admin)

        response = self.client.get("/api/shops/admin/dashboard-summary/")

        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(
            response.data["shops"],
            {"total": 3, "active": 1, "suspended": 1, "closed": 1},
        )
        self.assertEqual(
            response.data["users"],
            {"total": 3, "active": 2, "inactive": 1},
        )
        self.assertEqual(response.data["deactivation_requests"]["pending"], 1)
        self.assertFalse(response.data["pending_shop_registrations_supported"])

    def test_summary_requires_platform_admin_permissions(self):
        self.client.force_authenticate(self.owner)

        response = self.client.get("/api/shops/admin/dashboard-summary/")

        self.assertEqual(response.status_code, 403)


class ShopClosureWorkflowTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = User.objects.create_user(
            username="closure_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.teller = User.objects.create_user(
            username="closure_teller",
            password="TestPassword123!",
            role=User.Role.TELLER,
        )
        self.admin = User.objects.create_user(
            username="closure_admin",
            password="TestPassword123!",
            role=User.Role.PLATFORM_ADMIN,
            is_staff=True,
            is_superuser=True,
        )
        self.shop = Shop.objects.create(
            code="closure-shop",
            name="Closure Shop",
            owner=self.owner,
        )
        self.branch = Branch.objects.create(
            shop=self.shop,
            code="closure-branch",
            name="Closure Branch",
        )
        BranchStaffAssignment.objects.create(user=self.teller, branch=self.branch)
        self.url = "/api/shops/owners/closure-request/"

    def _approve_closure_request(self):
        self.client.force_authenticate(self.owner)
        created = self.client.post(
            self.url,
            {"reason": "Permanent closure"},
            format="json",
        )
        self.assertEqual(created.status_code, 201, created.data)
        self.client.force_authenticate(self.admin)
        approved = self.client.post(
            f"/api/shops/admin/closure-requests/{created.data['id']}/decision/",
            {"decision": "approved", "reason": "Approved for closure"},
            format="json",
        )
        self.assertEqual(approved.status_code, 200, approved.data)
        return ShopClosureRequest.objects.get(pk=created.data["id"])

    def _set_lifecycle_event_id(self, closure, event_type, value):
        event = ShopLifecycleEvent.objects.get(
            request_id=str(closure.pk),
            event_type=event_type,
        )
        self.assertEqual(
            ShopLifecycleEvent.objects.filter(pk=event.pk).update(
                id=uuid.UUID(int=value),
            ),
            1,
        )

    def test_pending_request_can_be_cancelled_without_blocking_operations(self):
        self.client.force_authenticate(self.owner)
        created = self.client.post(self.url, {"reason": "Closing soon"}, format="json")
        self.assertEqual(created.status_code, 201, created.data)
        self.assertEqual(created.data["status"], ShopClosureRequest.Status.PENDING)
        self.assertEqual(
            self.client.get("/api/shops/owners/dashboard/").status_code,
            200,
        )
        cancelled = self.client.patch(self.url, {"action": "cancel"}, format="json")
        self.assertEqual(cancelled.status_code, 200, cancelled.data)
        self.assertEqual(cancelled.data["status"], ShopClosureRequest.Status.CANCELLED)
        self.shop.refresh_from_db()
        self.assertEqual(self.shop.status, Shop.Status.ACTIVE)

    def test_only_platform_admin_can_approve_and_approval_revokes_tokens(self):
        self.client.force_authenticate(self.owner)
        created = self.client.post(
            self.url,
            {"reason": "Permanent closure"},
            format="json",
        )
        request_id = created.data["id"]
        response = self.client.post(
            f"/api/shops/admin/closure-requests/{request_id}/decision/",
            {"decision": "approved", "reason": "Approved"},
            format="json",
        )
        self.assertEqual(response.status_code, 403)

        owner_token = Token.objects.create(user=self.owner)
        teller_token = Token.objects.create(user=self.teller)
        self.client.force_authenticate(self.admin)
        approved = self.client.post(
            f"/api/shops/admin/closure-requests/{request_id}/decision/",
            {"decision": "approved", "reason": "Verified"},
            format="json",
        )
        self.assertEqual(approved.status_code, 200, approved.data)
        self.assertEqual(approved.data["shop_status"], Shop.Status.CLOSED)
        self.assertTrue(Token.objects.filter(pk=owner_token.pk).exists())
        self.assertFalse(Token.objects.filter(pk=teller_token.pk).exists())
        self.client.force_authenticate(user=None)
        self.client.credentials(HTTP_AUTHORIZATION=f"Token {owner_token.key}")
        closure_status = self.client.get(self.url)
        self.assertEqual(closure_status.status_code, 200, closure_status.data)
        blocked_operations = self.client.get("/api/shops/owners/dashboard/")
        self.assertEqual(blocked_operations.status_code, 401)

    def test_approval_starts_exact_30_day_hold_and_records_lifecycle(self):
        closure = self._approve_closure_request()

        self.assertEqual(closure.status, ShopClosureRequest.Status.APPROVED)
        self.assertEqual(
            closure.scheduled_deletion_at - closure.decided_at,
            timedelta(days=30),
        )
        lifecycle_events = {
            event.event_type: event
            for event in ShopLifecycleEvent.objects.filter(
                request_id=str(closure.pk),
            )
        }
        self.assertEqual(
            set(lifecycle_events),
            {
                ShopLifecycleEvent.EventType.REQUESTED,
                ShopLifecycleEvent.EventType.APPROVED,
            },
        )
        self.assertEqual(
            lifecycle_events[ShopLifecycleEvent.EventType.REQUESTED].occurred_at,
            closure.requested_at,
        )
        self.assertEqual(
            lifecycle_events[ShopLifecycleEvent.EventType.APPROVED].occurred_at,
            closure.decided_at,
        )
        self.client.force_authenticate(self.owner)
        self.assertEqual(
            self.client.get(self.url).data["scheduled_deletion_at"],
            closure.scheduled_deletion_at.isoformat(),
        )
        self.client.force_authenticate(self.admin)
        history_response = self.client.get(
            "/api/shops/admin/closure-requests/?status=all",
        )
        self.assertEqual(history_response.status_code, 200, history_response.data)
        closure_history = next(
            item["history"]
            for item in history_response.data["requests"]
            if item["id"] == str(closure.pk)
        )
        self.assertEqual(
            [event["event_type"] for event in closure_history],
            ["requested", "approved"],
        )

    def test_client_timestamps_cannot_change_approval_or_deletion_deadline(self):
        self.client.force_authenticate(self.owner)
        created = self.client.post(
            self.url,
            {"reason": "Permanent closure"},
            format="json",
        )
        self.assertEqual(created.status_code, 201, created.data)

        self.client.force_authenticate(self.admin)
        approval_time = datetime.now(datetime_timezone.utc)
        client_time = approval_time - timedelta(days=365)
        with patch(
            "shops.api.lifecycle_views.timezone.now",
            return_value=approval_time,
        ):
            approved = self.client.post(
                f"/api/shops/admin/closure-requests/{created.data['id']}/decision/",
                {
                    "decision": "approved",
                    "reason": "Approved",
                    "decided_at": client_time.isoformat(),
                    "scheduled_deletion_at": client_time.isoformat(),
                },
                format="json",
            )

        self.assertEqual(approved.status_code, 200, approved.data)
        closure = ShopClosureRequest.objects.get(pk=created.data["id"])
        self.assertEqual(closure.decided_at, approval_time)
        self.assertEqual(
            closure.scheduled_deletion_at,
            approval_time + timedelta(days=30),
        )
        output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--dry-run",
            stdout=output,
        )
        self.assertIn(
            "Dry run: eligible=0 selected=0 processed=0 deleted=0 "
            "already_deleted=0 skipped=0 failed=0",
            output.getvalue(),
        )

    def test_platform_admin_history_orders_equal_timestamp_events_by_lifecycle(self):
        same_time = datetime.now(datetime_timezone.utc).replace(microsecond=0)
        with patch("django.utils.timezone.now", return_value=same_time):
            approved = self._approve_closure_request()
            self.client.force_authenticate(self.admin)
            restored_response = self.client.post(
                f"/api/shops/admin/closure-requests/{approved.pk}/decision/",
                {"decision": "restored", "reason": "Owner reconsidered"},
                format="json",
            )
            self.assertEqual(restored_response.status_code, 200, restored_response.data)

            self.client.force_authenticate(self.owner)
            rejected_response = self.client.post(
                self.url,
                {"reason": "Request to reject"},
                format="json",
            )
            self.assertEqual(rejected_response.status_code, 201, rejected_response.data)
            rejected = ShopClosureRequest.objects.get(pk=rejected_response.data["id"])
            self.client.force_authenticate(self.admin)
            decision_response = self.client.post(
                f"/api/shops/admin/closure-requests/{rejected.pk}/decision/",
                {"decision": "rejected", "reason": "Continue operating"},
                format="json",
            )
            self.assertEqual(decision_response.status_code, 200, decision_response.data)

            self.client.force_authenticate(self.owner)
            cancelled_response = self.client.post(
                self.url,
                {"reason": "Request to cancel"},
                format="json",
            )
            self.assertEqual(
                cancelled_response.status_code,
                201,
                cancelled_response.data,
            )
            cancelled = ShopClosureRequest.objects.get(
                pk=cancelled_response.data["id"],
            )
            cancellation_response = self.client.patch(
                self.url,
                {"action": "cancel"},
                format="json",
            )
            self.assertEqual(
                cancellation_response.status_code,
                200,
                cancellation_response.data,
            )

            other_owner = User.objects.create_user(
                username="other_closure_owner",
                password="TestPassword123!",
                role=User.Role.SHOP_OWNER,
            )
            Shop.objects.create(
                code="other-closure-shop",
                name="Other Closure Shop",
                owner=other_owner,
            )
            self.client.force_authenticate(other_owner)
            other_request_response = self.client.post(
                self.url,
                {"reason": "Other shop only"},
                format="json",
            )
            self.assertEqual(
                other_request_response.status_code,
                201,
                other_request_response.data,
            )
            other_request_id = other_request_response.data["id"]

        self._set_lifecycle_event_id(
            approved,
            ShopLifecycleEvent.EventType.REQUESTED,
            100,
        )
        self._set_lifecycle_event_id(
            approved,
            ShopLifecycleEvent.EventType.APPROVED,
            1,
        )
        self._set_lifecycle_event_id(
            approved,
            ShopLifecycleEvent.EventType.RESTORED,
            50,
        )
        self._set_lifecycle_event_id(
            rejected,
            ShopLifecycleEvent.EventType.REQUESTED,
            200,
        )
        self._set_lifecycle_event_id(
            rejected,
            ShopLifecycleEvent.EventType.REJECTED,
            2,
        )
        self._set_lifecycle_event_id(
            cancelled,
            ShopLifecycleEvent.EventType.REQUESTED,
            300,
        )
        self._set_lifecycle_event_id(
            cancelled,
            ShopLifecycleEvent.EventType.CANCELLED,
            3,
        )

        self.client.force_authenticate(self.admin)
        history_response = self.client.get(
            "/api/shops/admin/closure-requests/?status=all",
        )
        self.assertEqual(history_response.status_code, 200, history_response.data)
        returned = {
            item["id"]: item
            for item in history_response.data["requests"]
        }

        approved_history = returned[str(approved.pk)]["history"]
        self.assertEqual(
            [event["event_type"] for event in approved_history],
            ["requested", "approved", "restored"],
        )
        self.assertEqual(
            [event["reason"] for event in approved_history],
            ["Permanent closure", "Approved for closure", "Owner reconsidered"],
        )
        self.assertTrue(
            all(
                event["occurred_at"] == same_time.isoformat()
                for event in approved_history
            )
        )
        self.assertEqual(
            set(approved_history[0]),
            {"event_type", "actor_username", "reason", "occurred_at", "details"},
        )

        rejected_history = returned[str(rejected.pk)]["history"]
        self.assertEqual(
            [event["event_type"] for event in rejected_history],
            ["requested", "rejected"],
        )
        self.assertEqual(
            [event["reason"] for event in rejected_history],
            ["Request to reject", "Continue operating"],
        )
        self.assertTrue(
            all(
                event["occurred_at"] == same_time.isoformat()
                for event in rejected_history
            )
        )
        cancelled_history = returned[str(cancelled.pk)]["history"]
        self.assertEqual(
            [event["event_type"] for event in cancelled_history],
            ["requested", "cancelled"],
        )
        self.assertEqual(
            [event["reason"] for event in cancelled_history],
            ["Request to cancel", "Cancelled by the shop owner."],
        )
        self.assertTrue(
            all(
                event["occurred_at"] == same_time.isoformat()
                for event in cancelled_history
            )
        )
        self.assertEqual(
            [event["event_type"] for event in returned[other_request_id]["history"]],
            ["requested"],
        )
        self.assertEqual(
            returned[other_request_id]["history"][0]["reason"],
            "Other shop only",
        )

        self.client.force_authenticate(self.owner)
        forbidden = self.client.get(
            "/api/shops/admin/closure-requests/?status=all",
        )
        self.assertEqual(forbidden.status_code, 403)

    def test_shop_can_be_restored_only_before_the_deadline_with_reason(self):
        closure = self._approve_closure_request()
        original_decision_time = closure.decided_at
        url = (
            f"/api/shops/admin/closure-requests/{closure.pk}/decision/"
        )

        missing_reason = self.client.post(
            url,
            {"decision": "restored", "reason": " "},
            format="json",
        )
        self.assertEqual(missing_reason.status_code, 400)

        restored = self.client.post(
            url,
            {"decision": "restored", "reason": "Owner reconsidered"},
            format="json",
        )

        self.assertEqual(restored.status_code, 200, restored.data)
        self.shop.refresh_from_db()
        closure.refresh_from_db()
        self.assertEqual(self.shop.status, Shop.Status.ACTIVE)
        self.assertEqual(closure.status, ShopClosureRequest.Status.RESTORED)
        self.assertEqual(closure.decided_at, original_decision_time)
        self.assertEqual(closure.restored_by, self.admin)
        self.assertEqual(
            closure.restoration_reason,
            "Owner reconsidered",
        )
        self.assertTrue(
            ShopLifecycleEvent.objects.filter(
                request_id=str(closure.pk),
                event_type=ShopLifecycleEvent.EventType.RESTORED,
            ).exists()
        )

    def test_early_deletion_is_rejected_by_the_backend(self):
        closure = self._approve_closure_request()
        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 409, response.data)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertEqual(
            ShopClosureRequest.objects.get(pk=closure.pk).status,
            ShopClosureRequest.Status.APPROVED,
        )

    def test_deletion_deadline_is_inclusive_only_at_server_deadline(self):
        closure = self._approve_closure_request()
        deadline = datetime(
            2026, 12, 12, 10, 0, tzinfo=datetime_timezone.utc
        )
        closure.scheduled_deletion_at = deadline
        closure.save(update_fields=["scheduled_deletion_at"])
        url = (
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/"
        )

        with patch(
            "shops.api.deletion_views.timezone.now",
            return_value=deadline - timedelta(microseconds=1),
        ):
            early = self.client.post(url, {}, format="json")
        self.assertEqual(early.status_code, 409, early.data)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())

        with patch(
            "shops.api.deletion_views.timezone.now",
            return_value=deadline,
        ):
            due = self.client.post(url, {}, format="json")
        self.assertEqual(due.status_code, 200, due.data)
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=False)
    def test_irreversible_deletion_is_disabled_until_retention_is_approved(self):
        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=1)
        )
        closure.save(update_fields=["scheduled_deletion_at"])
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 503, response.data)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        with self.assertRaises(CommandError):
            call_command("purge_due_shop_closures")

    def test_managed_deletion_processes_only_due_approved_requests(self):
        due = self._approve_closure_request()
        due.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=45)
        )
        due.save(update_fields=["scheduled_deletion_at"])

        other_owner = User.objects.create_user(
            username="future_closure_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="future-closure-shop",
            name="Future Closure Shop",
            owner=other_owner,
            status=Shop.Status.CLOSED,
        )
        future = ShopClosureRequest.objects.create(
            shop=other_shop,
            requested_by=other_owner,
            reason="Future approved closure",
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at=(
                datetime.now(datetime_timezone.utc) + timedelta(days=1)
            ),
        )
        legacy = ShopClosureRequest.objects.create(
            shop=other_shop,
            requested_by=other_owner,
            reason="Legacy approval",
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at=None,
        )
        cancelled = ShopClosureRequest.objects.create(
            shop=other_shop,
            requested_by=other_owner,
            reason="Cancelled request",
            status=ShopClosureRequest.Status.CANCELLED,
            scheduled_deletion_at=(
                datetime.now(datetime_timezone.utc) - timedelta(days=1)
            ),
        )
        rejected = ShopClosureRequest.objects.create(
            shop=other_shop,
            requested_by=other_owner,
            reason="Rejected request",
            status=ShopClosureRequest.Status.REJECTED,
            scheduled_deletion_at=(
                datetime.now(datetime_timezone.utc) - timedelta(days=1)
            ),
        )
        restored = ShopClosureRequest.objects.create(
            shop=other_shop,
            requested_by=other_owner,
            reason="Restored request",
            status=ShopClosureRequest.Status.RESTORED,
            scheduled_deletion_at=(
                datetime.now(datetime_timezone.utc) - timedelta(days=1)
            ),
        )
        output = StringIO()
        call_command("purge_due_shop_closures", stdout=output)

        self.assertIn(
            "Eligible=1 selected=1 processed=1 deleted=1",
            output.getvalue(),
        )
        self.assertTrue(
            ShopDeletionTombstone.objects.filter(
                request_id=str(due.pk)
            ).exists()
        )
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertTrue(Shop.objects.filter(pk=other_shop.pk).exists())
        self.assertTrue(ShopClosureRequest.objects.filter(pk=future.pk).exists())
        self.assertTrue(ShopClosureRequest.objects.filter(pk=legacy.pk).exists())
        self.assertTrue(ShopClosureRequest.objects.filter(pk=cancelled.pk).exists())
        self.assertTrue(ShopClosureRequest.objects.filter(pk=rejected.pk).exists())
        self.assertTrue(ShopClosureRequest.objects.filter(pk=restored.pk).exists())

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_managed_deletion_respects_batch_limit_and_catches_up(self):
        now = datetime.now(datetime_timezone.utc)
        due_requests = [self._approve_closure_request()]
        for index in range(2):
            owner = User.objects.create_user(
                username=f"catchup_owner_{index}",
                password="TestPassword123!",
                role=User.Role.SHOP_OWNER,
            )
            shop = Shop.objects.create(
                code=f"catchup-shop-{index}",
                name=f"Catch-up Shop {index}",
                owner=owner,
                status=Shop.Status.CLOSED,
            )
            due_requests.append(
                ShopClosureRequest.objects.create(
                    shop=shop,
                    requested_by=owner,
                    reason="Missed scheduled run",
                    status=ShopClosureRequest.Status.APPROVED,
                    scheduled_deletion_at=now - timedelta(days=45),
                )
            )
        for closure in due_requests:
            closure.scheduled_deletion_at = now - timedelta(days=45)
            closure.save(update_fields=["scheduled_deletion_at"])

        first_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "2",
            stdout=first_output,
        )
        self.assertIn(
            "Eligible=3 selected=2 processed=2 deleted=2",
            first_output.getvalue(),
        )
        self.assertEqual(ShopDeletionTombstone.objects.count(), 2)
        self.assertEqual(ShopClosureRequest.objects.filter(
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at__lte=now,
        ).count(), 1)

        second_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "2",
            stdout=second_output,
        )
        self.assertIn(
            "Eligible=1 selected=1 processed=1 deleted=1",
            second_output.getvalue(),
        )
        self.assertEqual(ShopDeletionTombstone.objects.count(), 3)

        repeated_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "2",
            stdout=repeated_output,
        )
        self.assertIn(
            "Eligible=0 selected=0 processed=0",
            repeated_output.getvalue(),
        )
        self.assertEqual(ShopDeletionTombstone.objects.count(), 3)

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_over_100_due_requests_progress_across_limited_batches(self):
        now = datetime.now(datetime_timezone.utc)
        normal_deadline = now - timedelta(days=45)
        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = normal_deadline
        closure.save(update_fields=["scheduled_deletion_at"])
        request_ids = [str(closure.pk)]
        blocked_shop = None
        blocked_request = None

        for index in range(100):
            is_blocked = index == 0
            shop = Shop.objects.create(
                code=f"large-backlog-shop-{index:03d}",
                name=f"Large Backlog Shop {index}",
                owner=self.owner,
                status=(
                    Shop.Status.ACTIVE if is_blocked else Shop.Status.CLOSED
                ),
            )
            request = ShopClosureRequest.objects.create(
                shop=shop,
                requested_by=self.owner,
                reason="Large backlog regression",
                status=ShopClosureRequest.Status.APPROVED,
                scheduled_deletion_at=(
                    now - timedelta(days=60)
                    if is_blocked
                    else normal_deadline
                ),
            )
            request_ids.append(str(request.pk))
            if is_blocked:
                blocked_shop = shop
                blocked_request = request

        if blocked_shop is None or blocked_request is None:
            raise AssertionError("The failing backlog request was not created.")

        dry_run_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "100",
            "--dry-run",
            stdout=dry_run_output,
        )
        self.assertIn(
            "Dry run: eligible=101 selected=100 processed=0 deleted=0 "
            "already_deleted=0 skipped=0 failed=0",
            dry_run_output.getvalue(),
        )
        self.assertEqual(
            ShopClosureRequest.objects.filter(pk__in=request_ids).count(),
            101,
        )
        self.assertEqual(ShopDeletionTombstone.objects.count(), 0)
        blocked_request.refresh_from_db()
        self.assertEqual(blocked_request.deletion_attempt_count, 0)

        first_output = StringIO()
        with self.assertRaises(CommandError):
            call_command(
                "purge_due_shop_closures",
                "--limit",
                "100",
                stdout=first_output,
                stderr=first_output,
            )

        self.assertIn(
            "Eligible=101 selected=100 processed=100 deleted=99 "
            "already_deleted=0 skipped=0 failed=1",
            first_output.getvalue(),
        )
        self.assertEqual(
            ShopDeletionTombstone.objects.filter(
                request_id__in=request_ids
            ).count(),
            99,
        )
        remaining = ShopClosureRequest.objects.filter(
            pk__in=request_ids,
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at__lte=datetime.now(datetime_timezone.utc),
        )
        self.assertEqual(remaining.count(), 2)
        self.assertEqual(
            remaining.exclude(pk=blocked_request.pk).get().deletion_attempt_count,
            0,
        )
        blocked_request.refresh_from_db()
        self.assertEqual(blocked_request.deletion_attempt_count, 1)

        blocked_shop.status = Shop.Status.CLOSED
        blocked_shop.save(update_fields=["status", "updated_at"])
        second_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "100",
            stdout=second_output,
        )
        self.assertIn(
            "Eligible=2 selected=2 processed=2 deleted=2 "
            "already_deleted=0 skipped=0 failed=0",
            second_output.getvalue(),
        )
        self.assertEqual(
            ShopDeletionTombstone.objects.filter(
                request_id__in=request_ids
            ).count(),
            101,
        )
        self.assertFalse(
            ShopClosureRequest.objects.filter(pk__in=request_ids).exists()
        )
        self.assertFalse(
            Shop.objects.filter(
                code__startswith="large-backlog-shop-"
            ).exists()
        )

        repeated_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "100",
            stdout=repeated_output,
        )
        self.assertIn(
            "Eligible=0 selected=0 processed=0 deleted=0 "
            "already_deleted=0 skipped=0 failed=0",
            repeated_output.getvalue(),
        )
        self.assertEqual(
            ShopDeletionTombstone.objects.filter(
                request_id__in=request_ids
            ).count(),
            101,
        )

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_repeated_failure_does_not_starve_other_due_requests(self):
        now = datetime.now(datetime_timezone.utc)
        blocked_owner = User.objects.create_user(
            username="starved_closure_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        blocked_shop = Shop.objects.create(
            code="starved-closure-shop",
            name="Starved Closure Shop",
            owner=blocked_owner,
        )
        blocked = ShopClosureRequest.objects.create(
            shop=blocked_shop,
            requested_by=blocked_owner,
            reason="Shop not closed",
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at=now - timedelta(days=60),
        )
        eligible = self._approve_closure_request()
        eligible.scheduled_deletion_at = now - timedelta(days=45)
        eligible.save(update_fields=["scheduled_deletion_at"])

        with self.assertRaises(CommandError):
            call_command(
                "purge_due_shop_closures",
                "--limit",
                "1",
                stdout=StringIO(),
                stderr=StringIO(),
            )
        blocked.refresh_from_db()
        self.assertEqual(blocked.deletion_attempt_count, 1)
        self.assertEqual(
            blocked.deletion_last_failure_category,
            "state_conflict",
        )

        next_output = StringIO()
        call_command(
            "purge_due_shop_closures",
            "--limit",
            "1",
            stdout=next_output,
        )
        self.assertIn(
            "deleted=1 already_deleted=0 skipped=0 failed=0",
            next_output.getvalue(),
        )
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertTrue(Shop.objects.filter(pk=blocked_shop.pk).exists())

        with self.assertRaises(CommandError):
            call_command(
                "purge_due_shop_closures",
                "--limit",
                "1",
                stdout=StringIO(),
                stderr=StringIO(),
            )
        blocked.refresh_from_db()
        self.assertEqual(blocked.deletion_attempt_count, 2)

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_unexpected_command_failure_is_logged_and_other_request_is_processed(self):
        from shops.api.deletion_views import (
            PlatformAdminShopPermanentDeleteView,
        )

        failing = self._approve_closure_request()
        failing.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=50)
        )
        failing.save(update_fields=["scheduled_deletion_at"])

        other_owner = User.objects.create_user(
            username="unexpected_error_other_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="unexpected-error-other-shop",
            name="Unexpected Error Other Shop",
            owner=other_owner,
            status=Shop.Status.CLOSED,
        )
        successful = ShopClosureRequest.objects.create(
            shop=other_shop,
            requested_by=other_owner,
            reason="Due closure",
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at=(
                datetime.now(datetime_timezone.utc) - timedelta(days=40)
            ),
        )
        original_process = (
            PlatformAdminShopPermanentDeleteView.process_request
        )

        def fail_one_request(request_id):
            if request_id == failing.pk:
                raise RuntimeError("sensitive-token-must-not-be-logged")
            return original_process(request_id)

        with patch.object(
            PlatformAdminShopPermanentDeleteView,
            "process_request",
            side_effect=fail_one_request,
        ):
            with self.assertLogs(
                "shops.management.commands.purge_due_shop_closures",
                level="ERROR",
            ) as captured_logs:
                with self.assertRaises(CommandError):
                    call_command(
                        "purge_due_shop_closures",
                        stdout=StringIO(),
                        stderr=StringIO(),
                    )

        self.assertTrue(
            ShopDeletionTombstone.objects.filter(
                request_id=str(successful.pk)
            ).exists()
        )
        failing.refresh_from_db()
        self.assertEqual(failing.deletion_last_failure_category, "unexpected_error")
        self.assertIn("unexpected_error", "\n".join(captured_logs.output))
        self.assertNotIn(
            "sensitive-token-must-not-be-logged",
            "\n".join(captured_logs.output),
        )

    def test_managed_deletion_continues_after_one_shop_is_blocked(self):
        blocked_owner = User.objects.create_user(
            username="blocked_closure_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        blocked_shop = Shop.objects.create(
            code="blocked-closure-shop",
            name="Blocked Closure Shop",
            owner=blocked_owner,
        )
        blocked = ShopClosureRequest.objects.create(
            shop=blocked_shop,
            requested_by=blocked_owner,
            reason="Approved but shop is not closed",
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at=(
                datetime.now(datetime_timezone.utc) - timedelta(days=2)
            ),
        )
        due = self._approve_closure_request()
        due.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=1)
        )
        due.save(update_fields=["scheduled_deletion_at"])
        output = StringIO()

        with self.assertRaises(CommandError):
            call_command(
                "purge_due_shop_closures",
                stdout=output,
                stderr=output,
            )

        self.assertIn("deleted=1", output.getvalue())
        self.assertIn("failed=1", output.getvalue())
        self.assertTrue(Shop.objects.filter(pk=blocked_shop.pk).exists())
        self.assertTrue(ShopClosureRequest.objects.filter(pk=blocked.pk).exists())
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())

    def test_legacy_approval_without_a_deadline_cannot_be_deleted(self):
        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = None
        closure.save(update_fields=["scheduled_deletion_at"])

        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 409, response.data)
        self.assertIn("legacy approval", response.data["detail"])
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertIsNone(
            ShopClosureRequest.objects.get(pk=closure.pk).scheduled_deletion_at
        )

    def test_non_admin_cannot_permanently_delete_a_shop(self):
        closure = self._approve_closure_request()
        due_at = datetime.now(datetime_timezone.utc) - timedelta(days=1)
        closure.scheduled_deletion_at = due_at
        closure.save(update_fields=["scheduled_deletion_at"])
        self.client.force_authenticate(self.owner)

        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 403, response.data)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertEqual(
            ShopClosureRequest.objects.get(pk=closure.pk).status,
            ShopClosureRequest.Status.APPROVED,
        )

    def test_legacy_deleted_request_scrubs_retained_identifying_records(self):
        closure = self._approve_closure_request()
        shop_id = str(self.shop.pk)
        closure.status = ShopClosureRequest.Status.DELETED
        closure.shop = None
        closure.save(update_fields=["status", "shop"])
        BranchStaffAssignment.objects.filter(branch=self.branch).delete()
        self.branch.delete()
        self.shop.delete()
        DeletedShopArchive.objects.create(
            original_shop_id=shop_id,
            shop_code="legacy-code",
            shop_name="Legacy Shop",
            owner_username=self.owner.username,
            deleted_by_username=self.admin.username,
            deletion_reason="Legacy deletion",
            closure_request_id=str(closure.pk),
        )
        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(response.data["already_deleted"])
        self.assertFalse(ShopClosureRequest.objects.filter(pk=closure.pk).exists())
        self.assertFalse(
            DeletedShopArchive.objects.filter(original_shop_id=shop_id).exists()
        )
        self.assertFalse(
            ShopLifecycleEvent.objects.filter(shop_id=shop_id).exists()
        )
        self.assertFalse(User.objects.filter(pk=self.owner.pk).exists())
        self.assertTrue(
            ShopDeletionTombstone.objects.filter(
                request_id=str(closure.pk)
            ).exists()
        )

    def test_due_deletion_removes_only_shop_records_and_is_idempotent(self):
        closure = self._approve_closure_request()
        due_at = datetime.now(datetime_timezone.utc) - timedelta(days=1)
        closure.scheduled_deletion_at = due_at
        closure.decided_at = due_at - timedelta(days=30)
        closure.save(update_fields=["scheduled_deletion_at", "decided_at"])

        product = Product.objects.create(
            shop=self.shop,
            sku="DELETE-ME",
            name="Delete Me Product",
            standard_price="12.00",
        )
        DeletedShopArchive.objects.create(
            original_shop_id=str(self.shop.pk),
            shop_code=self.shop.code,
            shop_name=self.shop.name,
            owner_username=self.owner.username,
            deleted_by_username=self.admin.username,
            deletion_reason="Previous archive record",
        )
        AuditLog.objects.create(
            actor=self.teller,
            action="product.created",
            target_type="Product",
            target_id=str(product.pk),
            details={"shop_id": str(self.shop.pk)},
        )
        stock = BranchStock.objects.create(
            branch=self.branch,
            product=product,
            quantity="5.000",
        )
        movement = StockMovement.objects.create(
            branch_stock=stock,
            movement_type=StockMovement.MovementType.RECEIVED,
            quantity_change="5.000",
            quantity_before="0.000",
            quantity_after="5.000",
            performed_by=self.teller,
        )
        sale = Sale.objects.create(
            shop=self.shop,
            branch=self.branch,
            cashier=self.teller,
            payment_method=Sale.PaymentMethod.CASH,
            subtotal="12.00",
            total="12.00",
            amount_paid="12.00",
        )
        sale_item = SaleItem.objects.create(
            sale=sale,
            product=product,
            product_name=product.name,
            quantity="1.000",
            unit_price="12.00",
            line_total="12.00",
        )
        reversal = SaleReversal.objects.create(
            sale=sale,
            reason="Duplicate entry",
            reversed_by=self.admin,
        )
        creditor = Creditor.objects.create(
            shop=self.shop,
            name="Delete Me Creditor",
            created_by=self.owner,
        )
        credit_transaction = CreditTransaction.objects.create(
            creditor=creditor,
            branch=self.branch,
            transaction_type=CreditTransaction.TransactionType.CREDIT_SALE,
            amount="5.00",
            recorded_by=self.teller,
        )
        payment = CreditorPayment.objects.create(
            creditor=creditor,
            branch=self.branch,
            amount="5.00",
            received_by=self.teller,
        )
        payment_reversal = CreditorPaymentReversal.objects.create(
            payment=payment,
            original_payment_reference="PAY-1",
            reference="REV-DELETE-1",
            client_event_id=uuid.uuid4(),
            amount="1.00",
            reason="Duplicate payment",
            reversed_by=self.admin,
        )
        category = CashOutCategory.objects.create(
            shop=self.shop,
            kind=CashOutCategory.Kind.EXPENSE,
            name="Delete expense",
        )
        cash_out = CashOutEntry.objects.create(
            shop=self.shop,
            branch=self.branch,
            category=category,
            kind=CashOutCategory.Kind.EXPENSE,
            amount="1.00",
            recorded_by=self.teller,
        )
        cash_count = CashCount.objects.create(
            branch=self.branch,
            amount="10.00",
            recorded_by=self.teller,
        )
        cash_adjustment = CashAdjustment.objects.create(
            branch=self.branch,
            direction=CashAdjustment.Direction.IN,
            amount="1.00",
            recorded_by=self.teller,
            reason="Delete test",
        )
        reset_audit = ShopResetAudit.objects.create(
            shop=self.shop,
            performed_by=self.admin,
            performed_by_username=self.admin.username,
            request_id=uuid.uuid4(),
            summary={},
        )
        expansion_request = BranchExpansionRequest.objects.create(
            shop=self.shop,
            requested_by=self.owner,
            requested_limit=3,
            reason="Delete test",
        )

        other_owner = User.objects.create_user(
            username="other_shop_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="other-delete-shop",
            name="Other Shop",
            owner=other_owner,
        )
        other_branch = Branch.objects.create(
            shop=other_shop,
            code="other-delete-branch",
            name="Other Branch",
        )
        BranchStaffAssignment.objects.filter(
            user=self.teller,
            branch=self.branch,
        ).update(branch=other_branch)
        other_product = Product.objects.create(
            shop=other_shop,
            sku="KEEP-ME",
            name="Keep Me Product",
            standard_price="20.00",
        )
        other_stock = BranchStock.objects.create(
            branch=other_branch,
            product=other_product,
            quantity="9.000",
        )

        delete_url = (
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/"
        )
        deleted = self.client.post(delete_url, {}, format="json")

        self.assertEqual(deleted.status_code, 200, deleted.data)
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertFalse(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertFalse(Product.objects.filter(pk=product.pk).exists())
        self.assertFalse(BranchStock.objects.filter(pk=stock.pk).exists())
        self.assertFalse(StockMovement.objects.filter(pk=movement.pk).exists())
        self.assertFalse(Sale.objects.filter(pk=sale.pk).exists())
        self.assertFalse(SaleItem.objects.filter(pk=sale_item.pk).exists())
        self.assertFalse(SaleReversal.objects.filter(pk=reversal.pk).exists())
        self.assertFalse(Creditor.objects.filter(pk=creditor.pk).exists())
        self.assertFalse(
            CreditTransaction.objects.filter(pk=credit_transaction.pk).exists()
        )
        self.assertFalse(CreditorPayment.objects.filter(pk=payment.pk).exists())
        self.assertFalse(
            CreditorPaymentReversal.objects.filter(
                pk=payment_reversal.pk
            ).exists()
        )
        self.assertFalse(CashOutEntry.objects.filter(pk=cash_out.pk).exists())
        self.assertFalse(CashCount.objects.filter(pk=cash_count.pk).exists())
        self.assertFalse(
            CashAdjustment.objects.filter(pk=cash_adjustment.pk).exists()
        )
        self.assertFalse(ShopResetAudit.objects.filter(pk=reset_audit.pk).exists())
        self.assertFalse(
            BranchExpansionRequest.objects.filter(pk=expansion_request.pk).exists()
        )
        self.assertTrue(Shop.objects.filter(pk=other_shop.pk).exists())
        self.assertTrue(Product.objects.filter(pk=other_product.pk).exists())
        self.assertTrue(BranchStock.objects.filter(pk=other_stock.pk).exists())
        self.assertTrue(User.objects.filter(pk=self.teller.pk).exists())
        self.assertFalse(User.objects.filter(pk=self.owner.pk).exists())

        self.assertFalse(
            ShopClosureRequest.objects.filter(pk=closure.pk).exists()
        )
        self.assertFalse(
            DeletedShopArchive.objects.filter(
                original_shop_id=str(self.shop.pk)
            ).exists()
        )
        self.assertFalse(
            ShopLifecycleEvent.objects.filter(
                shop_id=str(self.shop.pk)
            ).exists()
        )
        self.assertFalse(
            AuditLog.objects.filter(
                target_type="Shop",
                target_id=str(self.shop.pk),
            ).exists()
        )
        self.assertFalse(
            AuditLog.objects.filter(
                target_type="ShopClosureRequest",
                target_id=str(closure.pk),
            ).exists()
        )
        self.assertFalse(
            AuditLog.objects.filter(
                target_type="Product",
                target_id=str(product.pk),
            ).exists()
        )
        self.assertTrue(
            ShopDeletionTombstone.objects.filter(
                request_id=str(closure.pk)
            ).exists()
        )
        duplicate = self.client.post(delete_url, {}, format="json")
        self.assertEqual(duplicate.status_code, 200, duplicate.data)
        self.assertTrue(duplicate.data["already_deleted"])

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_cross_shop_transfer_blocks_deletion_without_removing_either_shop(self):
        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=1)
        )
        closure.save(update_fields=["scheduled_deletion_at"])
        other_owner = User.objects.create_user(
            username="cross_shop_transfer_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="cross-shop-transfer-shop",
            name="Cross-Shop Transfer Shop",
            owner=other_owner,
        )
        other_branch = Branch.objects.create(
            shop=other_shop,
            code="cross-shop-transfer-branch",
            name="Cross-Shop Transfer Branch",
        )
        transfer = BranchTransferRequest.objects.create(
            employee=self.teller,
            current_branch=self.branch,
            destination_branch=other_branch,
            requested_by=self.owner,
        )

        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 409, response.data)
        self.assertIn("another shop", response.data["detail"])
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertTrue(Shop.objects.filter(pk=other_shop.pk).exists())
        self.assertTrue(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertTrue(Branch.objects.filter(pk=other_branch.pk).exists())
        self.assertTrue(
            BranchTransferRequest.objects.filter(pk=transfer.pk).exists()
        )
        self.assertFalse(
            ShopDeletionTombstone.objects.filter(
                request_id=str(closure.pk)
            ).exists()
        )

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_deleting_shop_preserves_other_shops_transfer_history(self):
        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=1)
        )
        closure.save(update_fields=["scheduled_deletion_at"])
        other_owner = User.objects.create_user(
            username="unrelated_transfer_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_employee = User.objects.create_user(
            username="unrelated_transfer_employee",
            password="TestPassword123!",
            role=User.Role.TELLER,
        )
        other_shop = Shop.objects.create(
            code="unrelated-transfer-shop",
            name="Unrelated Transfer Shop",
            owner=other_owner,
        )
        source = Branch.objects.create(
            shop=other_shop,
            code="unrelated-transfer-source",
            name="Unrelated Transfer Source",
        )
        destination = Branch.objects.create(
            shop=other_shop,
            code="unrelated-transfer-destination",
            name="Unrelated Transfer Destination",
        )
        BranchStaffAssignment.objects.create(
            user=other_employee,
            branch=source,
        )
        transfer = BranchTransferRequest.objects.create(
            employee=other_employee,
            current_branch=source,
            destination_branch=destination,
            requested_by=other_owner,
        )

        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(
            BranchTransferRequest.objects.filter(pk=transfer.pk).exists()
        )
        self.assertTrue(Shop.objects.filter(pk=other_shop.pk).exists())

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_mid_deletion_failure_rolls_back_and_retry_succeeds(self):
        from shops.api.deletion_views import (
            PlatformAdminShopPermanentDeleteView,
        )

        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=1)
        )
        closure.save(update_fields=["scheduled_deletion_at"])
        product = Product.objects.create(
            shop=self.shop,
            sku="ROLLBACK-ME",
            name="Rollback Product",
            standard_price="3.00",
        )
        delete_url = (
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/"
        )
        self.client.raise_request_exception = False

        with patch.object(
            PlatformAdminShopPermanentDeleteView,
            "_delete_exclusive_user_accounts",
            side_effect=RuntimeError("injected deletion failure"),
        ):
            failed = self.client.post(delete_url, {}, format="json")

        self.assertEqual(failed.status_code, 500)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertTrue(Product.objects.filter(pk=product.pk).exists())
        self.assertEqual(
            ShopClosureRequest.objects.get(pk=closure.pk).status,
            ShopClosureRequest.Status.APPROVED,
        )
        self.assertFalse(
            ShopDeletionTombstone.objects.filter(
                request_id=str(closure.pk)
            ).exists()
        )

        retried = self.client.post(delete_url, {}, format="json")
        self.assertEqual(retried.status_code, 200, retried.data)
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertFalse(Product.objects.filter(pk=product.pk).exists())
        self.assertTrue(
            ShopDeletionTombstone.objects.filter(
                request_id=str(closure.pk)
            ).exists()
        )

    @override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
    def test_shared_owner_account_is_retained_when_another_shop_references_it(self):
        closure = self._approve_closure_request()
        closure.scheduled_deletion_at = (
            datetime.now(datetime_timezone.utc) - timedelta(days=1)
        )
        closure.save(update_fields=["scheduled_deletion_at"])
        other_shop = Shop.objects.create(
            code="shared-owner-shop",
            name="Shared Owner Shop",
            owner=self.owner,
        )

        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/permanent-delete/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(User.objects.filter(pk=self.owner.pk).exists())
        self.assertTrue(Shop.objects.filter(pk=other_shop.pk).exists())

    def test_rejection_keeps_shop_active(self):
        self.client.force_authenticate(self.owner)
        created = self.client.post(
            self.url,
            {"reason": "Review"},
            format="json",
        )
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            f"/api/shops/admin/closure-requests/{created.data['id']}/decision/",
            {"decision": "rejected", "reason": "Continue operating"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.shop.refresh_from_db()
        self.assertEqual(self.shop.status, Shop.Status.ACTIVE)

    def test_rejection_requires_a_reason_and_leaves_request_pending(self):
        closure = ShopClosureRequest.objects.create(
            shop=self.shop,
            requested_by=self.owner,
            reason="Please close the shop.",
        )
        self.client.force_authenticate(self.admin)

        response = self.client.post(
            f"/api/shops/admin/closure-requests/{closure.pk}/decision/",
            {"decision": "rejected", "reason": "   "},
            format="json",
        )

        self.assertEqual(response.status_code, 400, response.data)
        closure.refresh_from_db()
        self.assertEqual(closure.status, ShopClosureRequest.Status.PENDING)
        self.shop.refresh_from_db()
        self.assertEqual(self.shop.status, Shop.Status.ACTIVE)

    def test_admin_can_filter_all_closure_requests_and_search_shop_details(self):
        pending = ShopClosureRequest.objects.create(
            shop=self.shop,
            requested_by=self.owner,
            reason="Please close the shop.",
        )
        ShopClosureRequest.objects.create(
            shop=self.shop,
            requested_by=self.owner,
            reason="Earlier request",
            status=ShopClosureRequest.Status.REJECTED,
            decided_by=self.admin,
            decision_reason="Continue operating.",
        )
        self.client.force_authenticate(self.admin)

        response = self.client.get(
            "/api/shops/admin/closure-requests/?status=all&search=Closure"
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["count"], 2)
        returned = {item["id"]: item for item in response.data["requests"]}
        self.assertIn(str(pending.pk), returned)
        self.assertEqual(
            returned[str(pending.pk)]["shop_owner_username"],
            self.owner.username,
        )
        self.assertEqual(
            returned[str(pending.pk)]["shop_status"],
            Shop.Status.ACTIVE,
        )


class ShopResetWorkflowTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = User.objects.create_user(
            username="reset_owner",
            password="ResetPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.teller = User.objects.create_user(
            username="reset_teller",
            password="ResetPassword123!",
            role=User.Role.TELLER,
        )
        self.shop = Shop.objects.create(
            code="reset-shop",
            name="Reset Shop",
            owner=self.owner,
            sync_interval=Shop.SyncInterval.MINUTES_15,
            operating_hours_enabled=True,
            operating_days=[0, 1, 2, 3, 4],
            business_timezone="Africa/Nairobi",
        )
        self.branch = Branch.objects.create(
            shop=self.shop,
            code="reset-branch",
            name="Reset Branch",
        )
        BranchStaffAssignment.objects.create(
            user=self.teller,
            branch=self.branch,
        )
        self.product = Product.objects.create(
            shop=self.shop,
            sku="RESET-1",
            name="Reset product",
            cost_price=Decimal("3.00"),
            standard_price=Decimal("5.00"),
        )
        self.stock = BranchStock.objects.create(
            branch=self.branch,
            product=self.product,
            quantity=Decimal("4.000"),
        )
        self.url = "/api/shops/owners/reset/"
        self.client.force_authenticate(self.owner)

    def _make_operational_records(self):
        creditor = Creditor.objects.create(
            shop=self.shop,
            name="Reset customer",
            created_by=self.teller,
        )
        sale = Sale.objects.create(
            shop=self.shop,
            branch=self.branch,
            cashier=self.teller,
            payment_method=Sale.PaymentMethod.CASH,
            subtotal=Decimal("5.00"),
            total=Decimal("5.00"),
        )
        SaleItem.objects.create(
            sale=sale,
            product=self.product,
            product_name=self.product.name,
            sku=self.product.sku,
            quantity=Decimal("1.000"),
            cost_price=Decimal("3.00"),
            unit_price=Decimal("5.00"),
            line_total=Decimal("5.00"),
        )
        CreditTransaction.objects.create(
            creditor=creditor,
            branch=self.branch,
            transaction_type=CreditTransaction.TransactionType.CREDIT_SALE,
            amount=Decimal("5.00"),
            recorded_by=self.teller,
        )
        payment = CreditorPayment.objects.create(
            creditor=creditor,
            branch=self.branch,
            amount=Decimal("2.00"),
            received_by=self.teller,
        )
        CreditorPaymentReversal.objects.create(
            payment=payment,
            original_payment_reference="PAY-1",
            reference="REV-RESET-1",
            client_event_id=uuid.uuid4(),
            amount=Decimal("1.00"),
            reason="Correction",
            reversed_by=self.teller,
        )
        category = CashOutCategory.objects.create(
            shop=self.shop,
            kind=CashOutCategory.Kind.EXPENSE,
            name="Supplies",
        )
        CashOutEntry.objects.create(
            shop=self.shop,
            branch=self.branch,
            category=category,
            kind=CashOutCategory.Kind.EXPENSE,
            amount=Decimal("1.00"),
            recorded_by=self.teller,
        )
        CashCount.objects.create(
            branch=self.branch,
            amount=Decimal("10.00"),
            recorded_by=self.teller,
        )
        CashAdjustment.objects.create(
            branch=self.branch,
            direction=CashAdjustment.Direction.OUT,
            amount=Decimal("1.00"),
            recorded_by=self.teller,
            reason="Reset test",
        )
        StockMovement.objects.create(
            branch_stock=self.stock,
            movement_type=StockMovement.MovementType.RECEIVED,
            quantity_change=Decimal("4.000"),
            quantity_before=Decimal("0.000"),
            quantity_after=Decimal("4.000"),
            performed_by=self.teller,
        )

    def test_reset_preserves_owner_shop_and_branch_and_is_idempotent(self):
        self._make_operational_records()
        BranchReceiptSettings.objects.create(
            branch=self.branch,
            business_name="Custom receipt name",
        )
        owner_token = Token.objects.create(user=self.owner)
        teller_token = Token.objects.create(user=self.teller)
        request_id = str(uuid.uuid4())
        payload = {
            "current_password": "ResetPassword123!",
            "confirmation": "RESET reset-shop",
            "request_id": request_id,
        }

        response = self.client.post(self.url, payload, format="json")
        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk, owner=self.owner).exists())
        self.assertTrue(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertTrue(User.objects.filter(pk=self.owner.pk).exists())
        self.assertFalse(User.objects.filter(pk=self.teller.pk).exists())
        self.assertFalse(Token.objects.filter(pk=teller_token.pk).exists())
        self.assertTrue(Token.objects.filter(pk=owner_token.pk).exists())
        self.assertFalse(Product.objects.filter(pk=self.product.pk).exists())
        self.assertFalse(Sale.objects.filter(shop=self.shop).exists())
        self.assertFalse(Creditor.objects.filter(shop=self.shop).exists())
        self.assertFalse(CashOutEntry.objects.filter(shop=self.shop).exists())
        self.assertFalse(
            BranchReceiptSettings.objects.filter(branch=self.branch).exists()
        )
        self.assertEqual(ShopResetAudit.objects.filter(shop=self.shop).count(), 1)

        self.shop.refresh_from_db()
        self.assertEqual(self.shop.sync_interval, Shop.SyncInterval.INSTANT)
        self.assertFalse(self.shop.operating_hours_enabled)
        self.assertEqual(self.shop.operating_days, [])
        replay = self.client.post(self.url, payload, format="json")
        self.assertEqual(replay.status_code, 200, replay.data)
        self.assertEqual(ShopResetAudit.objects.filter(shop=self.shop).count(), 1)

    def test_reset_does_not_delete_other_shops_or_users(self):
        other_owner = User.objects.create_user(
            username="reset_other_owner",
            password="ResetPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_staff = User.objects.create_user(
            username="reset_other_teller",
            password="ResetPassword123!",
            role=User.Role.TELLER,
        )
        other_shop = Shop.objects.create(
            code="reset-other-shop",
            name="Other Reset Shop",
            owner=other_owner,
        )
        other_branch = Branch.objects.create(
            shop=other_shop,
            code="other",
            name="Other",
        )
        BranchStaffAssignment.objects.create(
            user=other_staff,
            branch=other_branch,
        )
        other_product = Product.objects.create(
            shop=other_shop,
            sku="OTHER-RESET-1",
            name="Other product",
            standard_price=Decimal("9.00"),
        )
        other_stock = BranchStock.objects.create(
            branch=other_branch,
            product=other_product,
            quantity=Decimal("9.000"),
        )

        self._make_operational_records()
        response = self.client.post(
            self.url,
            {
                "current_password": "ResetPassword123!",
                "confirmation": "RESET reset-shop",
                "request_id": str(uuid.uuid4()),
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(User.objects.filter(pk=other_staff.pk).exists())
        self.assertTrue(Shop.objects.filter(pk=other_shop.pk).exists())
        self.assertTrue(Product.objects.filter(pk=other_product.pk).exists())
        self.assertTrue(BranchStock.objects.filter(pk=other_stock.pk).exists())

    def test_reset_preserves_staff_with_inactive_assignment_in_other_shop(self):
        other_owner = User.objects.create_user(
            username="reset_shared_owner",
            password="ResetPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="reset-shared-shop",
            name="Shared Staff Shop",
            owner=other_owner,
        )
        other_branch = Branch.objects.create(
            shop=other_shop,
            code="shared",
            name="Shared",
        )
        other_assignment = BranchStaffAssignment.objects.create(
            user=self.teller,
            branch=other_branch,
            status=BranchStaffAssignment.Status.INACTIVE,
        )
        teller_token = Token.objects.create(user=self.teller)
        self._make_operational_records()

        response = self.client.post(
            self.url,
            {
                "current_password": "ResetPassword123!",
                "confirmation": "RESET reset-shop",
                "request_id": str(uuid.uuid4()),
            },
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(User.objects.filter(pk=self.teller.pk).exists())
        self.assertTrue(Token.objects.filter(pk=teller_token.pk).exists())
        self.assertTrue(
            BranchStaffAssignment.objects.filter(pk=other_assignment.pk).exists()
        )
        self.assertFalse(
            BranchStaffAssignment.objects.filter(branch=self.branch).exists()
        )
        self.assertFalse(Product.objects.filter(pk=self.product.pk).exists())
        self.assertFalse(Sale.objects.filter(shop=self.shop).exists())
        self.assertFalse(BranchStock.objects.filter(pk=self.stock.pk).exists())
        self.assertTrue(ShopResetAudit.objects.filter(shop=self.shop).exists())
        self.shop.refresh_from_db()
        self.assertEqual(self.shop.sync_interval, Shop.SyncInterval.INSTANT)
        self.assertFalse(self.shop.operating_hours_enabled)

    def test_reset_rolls_back_if_shop_user_is_protected_by_other_shop(self):
        other_owner = User.objects.create_user(
            username="reset_protected_owner",
            password="ResetPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="reset-protected-shop",
            name="Protected Shop",
            owner=other_owner,
        )
        other_branch = Branch.objects.create(
            shop=other_shop,
            code="protected",
            name="Protected",
        )
        other_product = Product.objects.create(
            shop=other_shop,
            sku="PROTECTED-1",
            name="Protected product",
            standard_price=Decimal("9.00"),
        )
        Sale.objects.create(
            shop=other_shop,
            branch=other_branch,
            cashier=self.teller,
            payment_method=Sale.PaymentMethod.CASH,
            subtotal=Decimal("9.00"),
            total=Decimal("9.00"),
        )
        self._make_operational_records()

        response = self.client.post(
            self.url,
            {
                "current_password": "ResetPassword123!",
                "confirmation": "RESET reset-shop",
                "request_id": str(uuid.uuid4()),
            },
            format="json",
        )
        self.assertEqual(response.status_code, 409, response.data)
        self.assertTrue(User.objects.filter(pk=self.teller.pk).exists())
        self.assertTrue(Product.objects.filter(pk=self.product.pk).exists())
        self.assertTrue(Sale.objects.filter(shop=self.shop).exists())
        self.assertTrue(Product.objects.filter(pk=other_product.pk).exists())
        self.assertFalse(ShopResetAudit.objects.filter(shop=self.shop).exists())

    def test_reset_requires_owner_password_and_exact_confirmation(self):
        self._make_operational_records()
        payload = {
            "current_password": "wrong-password",
            "confirmation": "RESET reset-shop",
            "request_id": str(uuid.uuid4()),
        }
        response = self.client.post(self.url, payload, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertTrue(Product.objects.filter(pk=self.product.pk).exists())

        payload["current_password"] = "ResetPassword123!"
        payload["confirmation"] = "RESET wrong-shop"
        response = self.client.post(self.url, payload, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertTrue(Product.objects.filter(pk=self.product.pk).exists())

        self.client.force_authenticate(self.teller)
        response = self.client.post(
            self.url,
            {
                "current_password": "ResetPassword123!",
                "confirmation": "RESET reset-shop",
                "request_id": str(uuid.uuid4()),
            },
            format="json",
        )
        self.assertEqual(response.status_code, 403)
        self.assertTrue(Product.objects.filter(pk=self.product.pk).exists())


class BranchPermanentDeleteAPITests(TestCase):
    def setUp(self):
        self.client = APIClient()

        self.owner = User.objects.create_user(
            username="delete_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.other_owner = User.objects.create_user(
            username="delete_other_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.teller = User.objects.create_user(
            username="delete_teller",
            password="TestPassword123!",
            role=User.Role.TELLER,
        )

        self.shop = Shop.objects.create(
            code="delete-test-shop",
            name="Delete Test Shop",
            owner=self.owner,
        )
        self.other_shop = Shop.objects.create(
            code="delete-other-shop",
            name="Other Shop",
            owner=self.other_owner,
        )

        self.branch = Branch.objects.create(
            shop=self.shop,
            code="delete-branch",
            name="Branch To Delete",
        )
        self.surviving_branch = Branch.objects.create(
            shop=self.shop,
            code="keep-branch",
            name="Branch To Keep",
        )
        self.other_shop_branch = Branch.objects.create(
            shop=self.other_shop,
            code="other-delete-branch",
            name="Other Owner Branch",
        )

        self.product = Product.objects.create(
            shop=self.shop,
            sku="DELETE-TEST-SKU",
            barcode="DELETE-TEST-BARCODE",
            name="Catalogue Product",
            standard_price="12.50",
        )

        self.branch_stock = BranchStock.objects.create(
            branch=self.branch,
            product=self.product,
            quantity="8.000",
        )
        self.surviving_stock = BranchStock.objects.create(
            branch=self.surviving_branch,
            product=self.product,
            quantity="3.000",
        )

        StockMovement.objects.create(
            branch_stock=self.branch_stock,
            movement_type=StockMovement.MovementType.RECEIVED,
            quantity_change="8.000",
            quantity_before="0.000",
            quantity_after="8.000",
            reference="INITIAL-DELETE-TEST",
            performed_by=self.owner,
        )

        self.delete_url = (
            f"/api/shops/owners/branches/{self.branch.pk}/permanent-delete/"
        )

    def authenticate(self, user):
        self.client.force_authenticate(user=user)

    def test_owner_can_delete_branch_and_archive_summary(self):
        self.authenticate(self.owner)

        response = self.client.delete(
            self.delete_url,
            {"reason": "Branch permanently closed."},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertFalse(Branch.objects.filter(pk=self.branch.pk).exists())

        archive = DeletedBranchArchive.objects.get(
            original_branch_id=str(self.branch.pk)
        )
        self.assertEqual(archive.branch_code, "delete-branch")
        self.assertEqual(archive.branch_name, "Branch To Delete")
        self.assertEqual(archive.shop_code, "delete-test-shop")
        self.assertEqual(archive.deleted_by_username, self.owner.username)
        self.assertEqual(
            archive.deletion_reason,
            "Branch permanently closed.",
        )
        self.assertEqual(archive.employee_count, 0)
        self.assertEqual(archive.product_count, 1)
        self.assertEqual(str(archive.stock_quantity_total), "8.000")
        self.assertIsNone(archive.sales_total)
        self.assertEqual(
            archive.summary["stock_movements"]["movement_count"],
            1,
        )

        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertTrue(Product.objects.filter(pk=self.product.pk).exists())

        self.assertTrue(
            Branch.objects.filter(pk=self.surviving_branch.pk).exists()
        )
        self.surviving_stock.refresh_from_db()
        self.assertEqual(str(self.surviving_stock.quantity), "3.000")

        self.assertFalse(
            BranchStock.objects.filter(pk=self.branch_stock.pk).exists()
        )
        self.assertFalse(
            StockMovement.objects.filter(
                reference="INITIAL-DELETE-TEST"
            ).exists()
        )

        self.assertTrue(
            AuditLog.objects.filter(
                action="branch.permanently_deleted",
                target_id=str(self.branch.pk),
                actor=self.owner,
            ).exists()
        )

    def test_branch_with_assigned_staff_cannot_be_deleted(self):
        assignment = BranchStaffAssignment.objects.create(
            user=self.teller,
            branch=self.branch,
        )
        token = Token.objects.create(user=self.teller)
        self.authenticate(self.owner)

        response = self.client.delete(
            self.delete_url,
            {"reason": "Branch permanently closed."},
            format="json",
        )

        self.assertEqual(response.status_code, 409, response.data)
        self.assertIn("Reassign", response.data["error"])
        self.assertTrue(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertTrue(BranchStaffAssignment.objects.filter(pk=assignment.pk).exists())
        self.assertTrue(User.objects.filter(pk=self.teller.pk, is_active=True).exists())
        self.assertTrue(Token.objects.filter(pk=token.pk).exists())
        self.assertFalse(
            DeletedBranchArchive.objects.filter(
                original_branch_id=str(self.branch.pk)
            ).exists()
        )

    def test_other_owner_cannot_delete_branch(self):
        self.authenticate(self.other_owner)

        response = self.client.delete(
            self.delete_url,
            {"reason": "Unauthorised deletion attempt."},
            format="json",
        )

        self.assertEqual(response.status_code, 404)
        self.assertTrue(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertFalse(
            DeletedBranchArchive.objects.filter(
                original_branch_id=str(self.branch.pk)
            ).exists()
        )

    def test_deletion_requires_reason(self):
        self.authenticate(self.owner)

        response = self.client.delete(self.delete_url, {}, format="json")

        self.assertEqual(response.status_code, 400)
        self.assertTrue(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertFalse(
            DeletedBranchArchive.objects.filter(
                original_branch_id=str(self.branch.pk)
            ).exists()
        )


class PlatformAdminShopArchiveAPITests(TestCase):
    def setUp(self):
        self.client = APIClient()

        # The permission class requires the platform-admin role and
        # both Django administrator flags.
        self.admin = User.objects.create_user(
            username="archive_platform_admin",
            password="TestPassword123!",
            role=User.Role.PLATFORM_ADMIN,
            is_staff=True,
            is_superuser=True,
        )

        self.owner = User.objects.create_user(
            username="archive_test_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )

        self.teller = User.objects.create_user(
            username="archive_test_teller",
            password="TestPassword123!",
            role=User.Role.TELLER,
        )

        self.shop = Shop.objects.create(
            code="archive-test-shop",
            name="Archive Test Shop",
            owner=self.owner,
        )

        self.branch = Branch.objects.create(
            shop=self.shop,
            code="archive-test-branch",
            name="Archive Test Branch",
        )

        self.product = Product.objects.create(
            shop=self.shop,
            sku="ARCHIVE-TEST-SKU",
            barcode="ARCHIVE-TEST-BARCODE",
            name="Preserved Product",
            standard_price="12.50",
        )

        self.stock = BranchStock.objects.create(
            branch=self.branch,
            product=self.product,
            quantity="8.000",
        )

        self.archive_url = f"/api/shops/{self.shop.pk}/archive/"

    def test_platform_admin_can_archive_shop(self):
        self.client.force_authenticate(user=self.admin)

        response = self.client.post(
            self.archive_url,
            {"reason": "Shop closed for testing."},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)

        self.shop.refresh_from_db()
        self.assertEqual(self.shop.status, Shop.Status.CLOSED)

        archive = DeletedShopArchive.objects.get(
            original_shop_id=str(self.shop.pk)
        )
        self.assertEqual(
            archive.deletion_reason,
            "Shop closed for testing.",
        )
        self.assertEqual(archive.shop_name, self.shop.name)

        self.assertTrue(
            AuditLog.objects.filter(
                actor=self.admin,
                action="shop.archived",
                target_id=str(self.shop.pk),
            ).exists()
        )

    def test_archiving_preserves_operational_records(self):
        self.client.force_authenticate(user=self.admin)

        response = self.client.post(
            self.archive_url,
            {"reason": "Preservation test."},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)

        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertTrue(Branch.objects.filter(pk=self.branch.pk).exists())
        self.assertTrue(Product.objects.filter(pk=self.product.pk).exists())
        self.assertTrue(
            BranchStock.objects.filter(pk=self.stock.pk).exists()
        )

    def test_archiving_without_reason_is_rejected(self):
        self.client.force_authenticate(user=self.admin)

        response = self.client.post(
            self.archive_url,
            {"reason": "   "},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
        self.assertFalse(
            DeletedShopArchive.objects.filter(
                original_shop_id=str(self.shop.pk)
            ).exists()
        )

    def test_non_admin_cannot_archive_shop(self):
        self.client.force_authenticate(user=self.teller)

        response = self.client.post(
            self.archive_url,
            {"reason": "Unauthorized test."},
            format="json",
        )

        self.assertEqual(response.status_code, 403)

        self.shop.refresh_from_db()
        self.assertEqual(self.shop.status, Shop.Status.ACTIVE)

        self.assertFalse(
            DeletedShopArchive.objects.filter(
                original_shop_id=str(self.shop.pk)
            ).exists()
        )
