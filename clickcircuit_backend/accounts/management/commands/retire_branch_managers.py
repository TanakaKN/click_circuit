from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand
from django.db import transaction
from rest_framework.authtoken.models import Token

from accounts.models import AuditLog
from shops.models import BranchStaffAssignment


User = get_user_model()


class Command(BaseCommand):
    help = (
        "Deactivate legacy Branch Manager accounts, revoke their tokens, "
        "and end active branch assignments."
    )

    def add_arguments(self, parser):
        parser.add_argument(
            "--apply",
            action="store_true",
            help="Apply the audited retirement; without this flag, only preview.",
        )

    def handle(self, *args, **options):
        managers = list(
            User.objects.filter(role=User.Role.BRANCH_MANAGER)
            .order_by("pk")
            .values("pk", "username", "is_active")
        )
        if not options["apply"]:
            self.stdout.write("Dry run: no Branch Manager records were changed.")
            for manager in managers:
                self.stdout.write(
                    f"Would retire user {manager['pk']} ({manager['username']})."
                )
            return

        retired_count = 0
        with transaction.atomic():
            for row in managers:
                manager = User.objects.select_for_update().get(pk=row["pk"])
                active_assignments = BranchStaffAssignment.objects.filter(
                    user=manager,
                    status=BranchStaffAssignment.Status.ACTIVE,
                )
                assignment_count = active_assignments.count()
                token_count = Token.objects.filter(user=manager).count()
                changed = (
                    manager.is_active or assignment_count > 0 or token_count > 0
                )
                active_assignments.update(
                    status=BranchStaffAssignment.Status.INACTIVE
                )
                Token.objects.filter(user=manager).delete()
                manager.is_active = False
                manager.save(update_fields=["is_active"])

                if changed:
                    AuditLog.objects.create(
                        actor=None,
                        actor_username_snapshot="system",
                        action="staff.branch_manager_retired",
                        target_type="User",
                        target_id=str(manager.pk),
                        details={
                            "username": manager.username,
                            "previous_is_active": row["is_active"],
                            "ended_assignment_count": assignment_count,
                            "revoked_token_count": token_count,
                        },
                    )
                    retired_count += 1

        self.stdout.write(
            self.style.SUCCESS(
                f"Retired {retired_count} legacy Branch Manager account(s). "
                "Accounts and transaction history were retained."
            )
        )
