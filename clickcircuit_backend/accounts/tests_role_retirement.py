from io import StringIO

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import TestCase, override_settings
from rest_framework.authtoken.models import Token
from rest_framework.test import APIClient

from accounts.models import AuditLog
from accounts.api.exception_handler import api_exception_handler
from shops.models import Branch, BranchStaffAssignment, Shop


User = get_user_model()


class RoleRetirementApiTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = User.objects.create_user(
            username="role_owner",
            password="SecurePassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.manager = User.objects.create_user(
            username="legacy_manager",
            password="SecurePassword123!",
            role=User.Role.BRANCH_MANAGER,
        )
        self.teller = User.objects.create_user(
            username="existing_teller",
            password="SecurePassword123!",
            role=User.Role.TELLER,
        )
        self.shop = Shop.objects.create(
            code="role-retirement",
            name="Role Retirement Shop",
            owner=self.owner,
        )
        self.branch = Branch.objects.create(
            shop=self.shop,
            code="branch-one",
            name="Branch One",
        )
        self.other_branch = Branch.objects.create(
            shop=self.shop,
            code="branch-two",
            name="Branch Two",
        )
        BranchStaffAssignment.objects.create(
            user=self.manager,
            branch=self.branch,
        )
        BranchStaffAssignment.objects.create(
            user=self.teller,
            branch=self.branch,
        )

    def test_owner_can_create_tellers_but_not_branch_managers(self):
        self.client.force_authenticate(self.owner)
        teller_response = self.client.post(
            "/api/auth/staff/",
            {
                "username": "new_teller",
                "role": "teller",
                "branch_id": str(self.branch.pk),
            },
            format="json",
        )
        self.assertEqual(teller_response.status_code, 201, teller_response.data)
        self.assertEqual(teller_response.data["staff"]["role"], "teller")

        manager_response = self.client.post(
            "/api/auth/staff/",
            {
                "username": "new_manager",
                "role": "branchmanager",
                "branch_id": str(self.branch.pk),
            },
            format="json",
        )
        self.assertEqual(manager_response.status_code, 400)
        self.assertFalse(User.objects.filter(username="new_manager").exists())

        staff_response = self.client.get("/api/auth/staff/")
        self.assertEqual(staff_response.status_code, 200)
        self.assertTrue(
            all(item["role"] == User.Role.TELLER for item in staff_response.data)
        )

    def test_legacy_manager_tokens_and_login_are_rejected(self):
        token = Token.objects.create(user=self.manager)
        self.client.credentials(HTTP_AUTHORIZATION=f"Token {token.key}")
        response = self.client.get("/api/auth/me/")
        self.assertEqual(response.status_code, 401)

        self.client.credentials()
        login = self.client.post(
            "/api/auth/login/",
            {"username": "legacy_manager", "password": "SecurePassword123!"},
            format="json",
        )
        self.assertEqual(login.status_code, 400)
        self.assertNotIn("token", login.data)

    def test_retirement_command_preserves_identity_and_audits_changes(self):
        token = Token.objects.create(user=self.manager)
        preview = StringIO()
        call_command("retire_branch_managers", stdout=preview)
        self.manager.refresh_from_db()
        self.assertTrue(self.manager.is_active)
        self.assertTrue(Token.objects.filter(pk=token.pk).exists())
        self.assertTrue(
            BranchStaffAssignment.objects.filter(
                user=self.manager,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).exists()
        )

        call_command("retire_branch_managers", apply=True, stdout=StringIO())
        self.manager.refresh_from_db()
        self.assertFalse(self.manager.is_active)
        self.assertTrue(User.objects.filter(pk=self.manager.pk).exists())
        self.assertFalse(Token.objects.filter(user=self.manager).exists())
        assignment = BranchStaffAssignment.objects.get(user=self.manager)
        self.assertEqual(assignment.status, BranchStaffAssignment.Status.INACTIVE)
        self.assertTrue(
            AuditLog.objects.filter(
                target_id=str(self.manager.pk),
                action="staff.branch_manager_retired",
            ).exists()
        )

    def test_owner_can_reassign_teller_only_within_their_business(self):
        self.client.force_authenticate(self.owner)
        response = self.client.patch(
            f"/api/auth/staff/{self.teller.pk}/branch/",
            {"branch_id": str(self.other_branch.pk)},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(
            BranchStaffAssignment.objects.get(
                user=self.teller,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).branch_id,
            self.other_branch.pk,
        )

        other_owner = User.objects.create_user(
            username="other_role_owner",
            password="SecurePassword123!",
            role=User.Role.SHOP_OWNER,
        )
        other_shop = Shop.objects.create(
            code="other-role-shop",
            name="Other Role Shop",
            owner=other_owner,
        )
        foreign_branch = Branch.objects.create(
            shop=other_shop,
            code="foreign",
            name="Foreign Branch",
        )
        denied = self.client.patch(
            f"/api/auth/staff/{self.teller.pk}/branch/",
            {"branch_id": str(foreign_branch.pk)},
            format="json",
        )
        self.assertEqual(denied.status_code, 404)

        self.client.force_authenticate(self.teller)
        teller_denied = self.client.patch(
            f"/api/auth/staff/{self.teller.pk}/branch/",
            {"branch_id": str(self.branch.pk)},
            format="json",
        )
        self.assertEqual(teller_denied.status_code, 403)

    def test_owner_cannot_reassign_inactive_teller(self):
        self.teller.is_active = False
        self.teller.save(update_fields=["is_active"])
        self.client.force_authenticate(self.owner)
        response = self.client.patch(
            f"/api/auth/staff/{self.teller.pk}/branch/",
            {"branch_id": str(self.other_branch.pk)},
            format="json",
        )
        self.assertEqual(response.status_code, 404)
        self.assertTrue(
            BranchStaffAssignment.objects.filter(
                user=self.teller,
                branch=self.branch,
                status=BranchStaffAssignment.Status.ACTIVE,
            ).exists()
        )


class ShopOwnerBranchDetailsPermissionTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.owner = User.objects.create_user(
            username="branch_details_owner",
            password="SecurePassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.other_owner = User.objects.create_user(
            username="branch_details_other_owner",
            password="SecurePassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.teller = User.objects.create_user(
            username="branch_details_teller",
            password="SecurePassword123!",
            role=User.Role.TELLER,
        )
        shop = Shop.objects.create(
            code="branch-details-shop",
            name="Branch Details Shop",
            owner=self.owner,
        )
        other_shop = Shop.objects.create(
            code="branch-details-other",
            name="Other Branch Details Shop",
            owner=self.other_owner,
        )
        self.branch = Branch.objects.create(
            shop=shop,
            code="my-branch",
            name="My Branch",
        )
        self.foreign_branch = Branch.objects.create(
            shop=other_shop,
            code="foreign-branch",
            name="Foreign Branch",
        )
        self.url = f"/api/shops/owners/branches/{self.branch.pk}/"

    def test_shop_owner_can_edit_own_branch_details(self):
        self.client.force_authenticate(self.owner)
        response = self.client.patch(
            self.url,
            {"name": "Updated Branch", "phone": "+123456"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.branch.refresh_from_db()
        self.assertEqual(self.branch.name, "Updated Branch")
        self.assertEqual(self.branch.phone, "+123456")

    def test_shop_owner_cannot_edit_another_business_branch(self):
        self.client.force_authenticate(self.owner)
        response = self.client.patch(
            f"/api/shops/owners/branches/{self.foreign_branch.pk}/",
            {"name": "Unauthorized"},
            format="json",
        )
        self.assertEqual(response.status_code, 404)
        self.foreign_branch.refresh_from_db()
        self.assertEqual(self.foreign_branch.name, "Foreign Branch")

    def test_teller_and_legacy_manager_cannot_edit_branch_details(self):
        self.client.force_authenticate(self.teller)
        teller_response = self.client.patch(
            self.url,
            {"name": "Unauthorized"},
            format="json",
        )
        self.assertEqual(teller_response.status_code, 403)

        manager = User.objects.create_user(
            username="branch_details_manager",
            password="SecurePassword123!",
            role=User.Role.BRANCH_MANAGER,
        )
        BranchStaffAssignment.objects.create(user=manager, branch=self.branch)
        self.client.force_authenticate(manager)
        manager_response = self.client.patch(
            self.url,
            {"name": "Unauthorized"},
            format="json",
        )
        self.assertEqual(manager_response.status_code, 403)


class SanitizedApiErrorTests(TestCase):
    @override_settings(DEBUG=False)
    def test_unhandled_exception_response_and_log_exclude_exception_details(self):
        error = RuntimeError("database password=do-not-log")
        with self.assertLogs("clickcircuit.api", level="ERROR") as captured:
            response = api_exception_handler(error, {"view": None})

        self.assertEqual(response.status_code, 500)
        self.assertEqual(
            response.data["detail"],
            "Something went wrong. Please try again or contact support.",
        )
        self.assertNotIn("do-not-log", str(response.data))
        self.assertNotIn("do-not-log", "\n".join(captured.output))
