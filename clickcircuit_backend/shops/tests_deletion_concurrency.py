import threading
from io import StringIO
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.core.management.base import CommandError
from django.db import close_old_connections, connection
from django.test import TransactionTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient

from shops.api.deletion_views import PlatformAdminShopPermanentDeleteView
from shops.models import Shop, ShopClosureRequest, ShopDeletionTombstone


User = get_user_model()


@override_settings(SHOP_PERMANENT_DELETION_ENABLED=True)
class ShopDeletionConcurrencyTests(TransactionTestCase):
    reset_sequences = True

    def setUp(self):
        self.admin = User.objects.create_user(
            username="concurrent_deletion_admin",
            password="TestPassword123!",
            role=User.Role.PLATFORM_ADMIN,
            is_staff=True,
            is_superuser=True,
        )
        self.owner = User.objects.create_user(
            username="concurrent_deletion_owner",
            password="TestPassword123!",
            role=User.Role.SHOP_OWNER,
        )
        self.shop = Shop.objects.create(
            code="concurrent-deletion-shop",
            name="Concurrent Deletion Shop",
            owner=self.owner,
            status=Shop.Status.CLOSED,
        )
        self.closure = ShopClosureRequest.objects.create(
            shop=self.shop,
            requested_by=self.owner,
            reason="Concurrent deletion test",
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at=timezone.now(),
        )
        ShopClosureRequest.objects.filter(pk=self.closure.pk).update(
            scheduled_deletion_at=timezone.now()
        )

    def _manual_delete(self):
        client = APIClient()
        client.force_authenticate(User.objects.get(pk=self.admin.pk))
        return client.post(
            f"/api/shops/admin/closure-requests/{self.closure.pk}/permanent-delete/",
            {},
            format="json",
        ).status_code

    def _scheduled_delete(self):
        output = StringIO()
        try:
            call_command(
                "purge_due_shop_closures",
                "--limit",
                "1",
                stdout=output,
                stderr=output,
            )
            return "completed", output.getvalue()
        except CommandError as error:
            return "command_error", str(error), output.getvalue()

    def _run_competing(self, workers):
        barrier = threading.Barrier(len(workers))
        thread_state = threading.local()
        original_process = (
            PlatformAdminShopPermanentDeleteView.process_request
        )

        def wait_then_process(request_id):
            if not getattr(thread_state, "waited", False):
                thread_state.waited = True
                barrier.wait(timeout=10)
            return original_process(request_id)

        results = {}
        errors = []

        def run_worker(name, worker):
            close_old_connections()
            try:
                results[name] = worker()
            except Exception as error:
                errors.append((name, error))
            finally:
                close_old_connections()

        self.assertEqual(connection.vendor, "sqlite")
        with patch.object(
            PlatformAdminShopPermanentDeleteView,
            "process_request",
            side_effect=wait_then_process,
        ) as process_mock:
            threads = [
                threading.Thread(
                    target=run_worker,
                    args=(name, worker),
                )
                for name, worker in workers
            ]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(timeout=20)

            self.assertTrue(all(not thread.is_alive() for thread in threads))
            self.assertGreaterEqual(process_mock.call_count, len(workers))

        self.assertEqual(errors, [], errors)
        tombstone_count = ShopDeletionTombstone.objects.filter(
            request_id=str(self.closure.pk)
        ).count()
        self.assertLessEqual(tombstone_count, 1)

        if tombstone_count:
            self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())
            self.assertFalse(
                ShopClosureRequest.objects.filter(pk=self.closure.pk).exists()
            )
        else:
            self.assertTrue(Shop.objects.filter(pk=self.shop.pk).exists())
            self.assertTrue(
                ShopClosureRequest.objects.filter(pk=self.closure.pk).exists()
            )
            self._scheduled_delete()

        self.assertEqual(
            ShopDeletionTombstone.objects.filter(
                request_id=str(self.closure.pk)
            ).count(),
            1,
        )
        self.assertFalse(Shop.objects.filter(pk=self.shop.pk).exists())

        return results

    def test_manual_and_scheduled_deletion_race_is_atomic(self):
        results = self._run_competing(
            [
                ("manual", self._manual_delete),
                ("scheduled", self._scheduled_delete),
            ]
        )
        self.assertIn(results["manual"], (200, 503))
        self.assertIn(results["scheduled"][0], ("completed", "command_error"))

    def test_two_scheduled_commands_race_is_idempotent(self):
        results = self._run_competing(
            [
                ("scheduled_one", self._scheduled_delete),
                ("scheduled_two", self._scheduled_delete),
            ]
        )
        self.assertIn(results["scheduled_one"][0], ("completed", "command_error"))
        self.assertIn(results["scheduled_two"][0], ("completed", "command_error"))
