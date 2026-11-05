
from getpass import getpass

from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError


class Command(BaseCommand):
    help = "Create the initial ClickCircuit platform administrator."

    def handle(self, *args, **options):
        User = get_user_model()
        username = "platformadmin"

        if User.objects.filter(username=username).exists():
            raise CommandError(
                "The platformadmin account already exists. "
                "No changes were made."
            )

        password = getpass("Enter the initial administrator password: ")
        confirm_password = getpass("Confirm the password: ")

        if not password:
            raise CommandError("Password cannot be empty.")

        if password != confirm_password:
            raise CommandError("The passwords do not match.")

        user = User(
            username=username,
            role=User.Role.PLATFORM_ADMIN,
            must_change_password=True,
            is_staff=True,
            is_superuser=True,
            is_active=True,
        )
        user.set_password(password)
        user.save()

        self.stdout.write(
            self.style.SUCCESS(
                "Platform administrator created successfully. "
                "The account must change its password at first login."
            )
        )
