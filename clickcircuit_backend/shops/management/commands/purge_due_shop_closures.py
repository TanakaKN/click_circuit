import logging
import traceback

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import DatabaseError
from django.db.models import F
from django.utils import timezone
from rest_framework.exceptions import APIException

from accounts.sqlite_transactions import (
    RetryableDatabaseBusy,
    retry_sqlite_transaction,
)
from shops.api.deletion_views import PlatformAdminShopPermanentDeleteView
from shops.models import ShopClosureRequest


logger = logging.getLogger(__name__)


class Command(BaseCommand):
    help = (
        "Permanently delete approved shop closures after their verified "
        "30-day hold, when the legal-retention feature gate is enabled."
    )

    def add_arguments(self, parser):
        parser.add_argument(
            "--limit",
            type=int,
            default=100,
            help="Maximum number of due requests to process (1-1000).",
        )
        parser.add_argument(
            "--dry-run",
            action="store_true",
            help="Report the number of eligible requests without deleting data.",
        )

    @staticmethod
    def _failure_category(error):
        if isinstance(error, RetryableDatabaseBusy):
            return "database_busy"
        if isinstance(error, DatabaseError):
            return "database_error"
        if isinstance(error, APIException):
            return "api_exception"
        return "unexpected_error"

    @staticmethod
    def _request_is_still_due(request_id):
        now = timezone.now()
        return ShopClosureRequest.objects.filter(
            pk=request_id,
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at__isnull=False,
            scheduled_deletion_at__lte=now,
        ).exists()

    @staticmethod
    def _record_failure(request_id, category):
        attempted_at = timezone.now()

        def update_attempt():
            return ShopClosureRequest.objects.filter(
                pk=request_id,
                status=ShopClosureRequest.Status.APPROVED,
                scheduled_deletion_at__isnull=False,
                scheduled_deletion_at__lte=attempted_at,
            ).update(
                deletion_attempt_count=F("deletion_attempt_count") + 1,
                deletion_last_attempt_at=attempted_at,
                deletion_last_failure_category=category,
            )

        try:
            retry_sqlite_transaction(update_attempt)()
        except Exception as error:
            logger.error(
                "Could not record deletion failure for opaque request ID %s "
                "(category=%s, error_type=%s).",
                request_id,
                category,
                type(error).__name__,
            )

    def handle(self, *args, **options):
        if (
            not settings.SHOP_PERMANENT_DELETION_ENABLED
            and not options["dry_run"]
        ):
            raise CommandError(
                "Permanent shop deletion is disabled pending legal "
                "retention-policy approval."
            )

        limit = options["limit"]
        if limit < 1 or limit > 1000:
            raise CommandError("--limit must be between 1 and 1000.")

        selection_time = timezone.now()
        due_requests = ShopClosureRequest.objects.filter(
            status=ShopClosureRequest.Status.APPROVED,
            scheduled_deletion_at__isnull=False,
            scheduled_deletion_at__lte=selection_time,
        )
        eligible_count = due_requests.count()
        request_ids = list(
            due_requests.order_by(
                "deletion_attempt_count",
                F("deletion_last_attempt_at").asc(nulls_first=True),
                "scheduled_deletion_at",
                "pk",
            )
            .values_list("pk", flat=True)[:limit]
        )
        if options["dry_run"]:
            self.stdout.write(
                f"Dry run: eligible={eligible_count} "
                f"selected={len(request_ids)} processed=0 deleted=0 "
                "already_deleted=0 skipped=0 failed=0."
            )
            return

        deleted = 0
        already_deleted = 0
        skipped = 0
        failed = 0
        processed = 0
        for request_id in request_ids:
            processed += 1
            try:
                process = retry_sqlite_transaction(
                    lambda: PlatformAdminShopPermanentDeleteView.process_request(
                        request_id
                    )
                )
                response = process()
                if response.status_code == 200:
                    if response.data.get("already_deleted"):
                        already_deleted += 1
                    else:
                        deleted += 1
                    continue
                if response.status_code == 404:
                    skipped += 1
                    logger.warning(
                        "Due shop deletion request %s no longer exists.",
                        request_id,
                    )
                    continue
                if (
                    response.status_code == 409
                    and not self._request_is_still_due(request_id)
                ):
                    skipped += 1
                    logger.info(
                        "Shop deletion request %s is no longer eligible.",
                        request_id,
                    )
                    continue

                failed += 1
                category = (
                    "state_conflict"
                    if response.status_code == 409
                    else f"http_{response.status_code}"
                )
                self._record_failure(request_id, category)
                logger.error(
                    "Shop deletion failed for opaque request ID %s "
                    "(category=%s, http_status=%s).",
                    request_id,
                    category,
                    response.status_code,
                )
            except Exception as error:
                failed += 1
                category = self._failure_category(error)
                self._record_failure(request_id, category)
                frames = traceback.extract_tb(error.__traceback__)
                location = (
                    f"{frames[-1].name}:{frames[-1].lineno}"
                    if frames
                    else "unknown"
                )
                logger.error(
                    "Shop deletion failed for opaque request ID %s "
                    "(category=%s, error_type=%s, location=%s).",
                    request_id,
                    category,
                    type(error).__name__,
                    location,
                )

        summary = (
            f"Eligible={eligible_count} selected={len(request_ids)} "
            f"processed={processed} deleted={deleted} "
            f"already_deleted={already_deleted} skipped={skipped} "
            f"failed={failed}."
        )
        if failed:
            self.stderr.write(self.style.ERROR(summary))
            raise CommandError(
                f"{failed} due shop deletion request(s) need review."
            )
        self.stdout.write(self.style.SUCCESS(summary))
