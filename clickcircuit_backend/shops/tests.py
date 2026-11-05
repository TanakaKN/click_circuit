
from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

from accounts.models import AuditLog
from inventory.models import BranchStock, Product, StockMovement
from shops.models import (
    Branch,
    BranchStaffAssignment,
    BranchTransferRequest,
    DeletedBranchArchive,
    DeletedShopArchive,
    Shop,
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
