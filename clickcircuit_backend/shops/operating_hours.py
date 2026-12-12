from datetime import datetime, time, timedelta
from zoneinfo import ZoneInfo

from django.db.models import Case, CharField, Count, DateTimeField, F, Value, When
from django.db.models.functions import Coalesce
from django.utils import timezone
from rest_framework import status
from rest_framework.exceptions import PermissionDenied

from accounts.models import User
from shops.models import BranchStaffAssignment, Shop


class SyncDeferredShopClosed(PermissionDenied):
    status_code = status.HTTP_423_LOCKED
    default_code = "sync_deferred_shop_closed"

    def __init__(self, detail):
        super().__init__(
            {
                "code": self.default_code,
                "detail": detail,
            },
            code=self.default_code,
        )


def get_shop_for_user(user):
    if user.role == User.Role.SHOP_OWNER:
        return user.owned_shops.order_by("created_at").first()
    if user.role in (User.Role.BRANCH_MANAGER, User.Role.TELLER):
        assignment = (
            BranchStaffAssignment.objects.select_related("branch__shop")
            .filter(
                user=user,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status="active",
            )
            .first()
        )
        return assignment.branch.shop if assignment else None
    return None


def next_opening_time(shop, now=None):
    local_zone = ZoneInfo(shop.business_timezone)
    local_now = timezone.localtime(now or timezone.now(), local_zone)
    enabled_days = set(shop.operating_days)
    today = local_now.date()

    for offset in range(8):
        candidate_date = today + timedelta(days=offset)
        if candidate_date.weekday() not in enabled_days:
            continue
        candidate = datetime.combine(
            candidate_date,
            shop.opening_time,
            tzinfo=local_zone,
        )
        if candidate > local_now:
            return candidate

    return None


def shop_access_denial(user, now=None):
    if user.role == User.Role.PLATFORM_ADMIN:
        return None

    shop = get_shop_for_user(user)
    if shop is None:
        if user.role in (User.Role.BRANCH_MANAGER, User.Role.TELLER):
            return "You do not have an active branch assignment."
        return None
    if shop.status != Shop.Status.ACTIVE:
        return "This shop is closed."
    if user.role == User.Role.SHOP_OWNER or not shop.operating_hours_enabled:
        return None

    return operating_hours_denial(shop, now=now)


def operating_hours_denial(shop, now=None):
    if not shop.operating_hours_enabled:
        return None
    local_zone = ZoneInfo(shop.business_timezone)
    local_now = timezone.localtime(now or timezone.now(), local_zone)
    current_time = local_now.timetz().replace(tzinfo=None)
    enabled_days = set(shop.operating_days)
    weekday = local_now.weekday()

    if shop.opening_time < shop.closing_time:
        is_open = (
            weekday in enabled_days
            and shop.opening_time <= current_time < shop.closing_time
        )
    else:
        previous_weekday = (weekday - 1) % 7
        is_open = (
            weekday in enabled_days and current_time >= shop.opening_time
        ) or (
            previous_weekday in enabled_days
            and current_time < shop.closing_time
        )

    if is_open:
        return None

    next_open = next_opening_time(shop, now=now)
    opening_label = next_open.strftime("%H:%M") if next_open else "the next operating day"
    return (
        "This shop is currently closed. You can access it again at "
        f"{opening_label}."
    )


def transaction_occurred_at(user, client_created_at=None, now=None):
    return transaction_timestamps(
        user,
        client_created_at=client_created_at,
        now=now,
    )["occurred_at"]


def transaction_timestamps(user, client_created_at=None, now=None, branch=None):
    server_time = now or timezone.now()
    if branch is not None:
        from sales.cash_book_models import CashCount
        from shops.models import Branch

        Branch.objects.select_for_update().get(pk=branch.pk)
        latest_count_at = (
            CashCount.objects.filter(
                branch=branch,
                server_accepted_at__isnull=False,
            )
            .order_by("-server_accepted_at")
            .values_list("server_accepted_at", flat=True)
            .first()
        )
        if latest_count_at is not None and server_time <= latest_count_at:
            server_time = latest_count_at + timedelta(microseconds=1)

    denial = shop_sync_denial(user, now=server_time)
    if denial:
        raise SyncDeferredShopClosed(denial)

    return {
        "occurred_at": client_created_at or server_time,
        "client_created_at": client_created_at,
        "server_accepted_at": server_time,
    }


def with_trusted_transaction_time(
    queryset,
    alias="_trusted_transaction_at",
    legacy_server_time_field=None,
):
    """Use acceptance time or server-created time, never a client claim."""
    model_fields = {field.name for field in queryset.model._meta.concrete_fields}
    if (
        legacy_server_time_field is not None
        and legacy_server_time_field not in model_fields
    ):
        raise ValueError(
            f"{queryset.model.__name__} has no "
            f"{legacy_server_time_field!r} field."
        )

    time_fields = []
    source_cases = []
    if "server_accepted_at" in model_fields:
        time_fields.append(F("server_accepted_at"))
        source_cases.append(
            When(
                server_accepted_at__isnull=False,
                then=Value("server_acceptance"),
            )
        )
    if "created_at" in model_fields:
        time_fields.append(F("created_at"))
        source_cases.append(
            When(
                created_at__isnull=False,
                then=Value("server_recorded_fallback"),
            )
        )
    if legacy_server_time_field is not None:
        source_cases.append(
            When(
                **{f"{legacy_server_time_field}__isnull": False},
                then=Value("unverified"),
            )
        )
    if not time_fields:
        if legacy_server_time_field is None:
            raise ValueError(
                f"{queryset.model.__name__} needs a server-verified timestamp."
            )
        trusted_time = Value(None, output_field=DateTimeField())
    elif len(time_fields) == 1:
        trusted_time = time_fields[0]
    else:
        trusted_time = Coalesce(*time_fields)

    return queryset.annotate(
        **{
            alias: trusted_time,
            "_trusted_transaction_source": Case(
                *source_cases,
                default=Value("unverified"),
                output_field=CharField(),
            ),
        }
    )


def transaction_time_source(
    client_created_at,
    server_accepted_at,
    server_recorded_at=None,
    legacy_server_recorded=False,
):
    if server_accepted_at is not None:
        return "server_acceptance"
    if server_recorded_at is not None:
        return "server_recorded_fallback"
    if legacy_server_recorded:
        return "legacy_server_recorded"
    if client_created_at is not None:
        return "client_claimed"
    return "legacy_unknown"


def transaction_time_integrity(*querysets):
    counts = {
        "server_acceptance_count": 0,
        "server_recorded_fallback_count": 0,
        "legacy_server_recorded_count": 0,
        "unverified_count": 0,
    }
    for queryset in querysets:
        source_counts = queryset.values(
            "_trusted_transaction_source"
        ).annotate(record_count=Count("pk", distinct=True))
        for row in source_counts:
            source = row["_trusted_transaction_source"]
            if source == "server_acceptance":
                counts["server_acceptance_count"] += row["record_count"]
            elif source == "server_recorded_fallback":
                counts["server_recorded_fallback_count"] += row["record_count"]
            elif source == "legacy_server_recorded":
                counts["legacy_server_recorded_count"] += row["record_count"]
            else:
                counts["unverified_count"] += row["record_count"]
    counts["status"] = (
        "complete"
        if counts["server_recorded_fallback_count"] == 0
        and counts["legacy_server_recorded_count"] == 0
        and counts["unverified_count"] == 0
        else "incomplete"
    )
    return counts


def shop_sync_denial(user, now=None):
    if user.role == User.Role.PLATFORM_ADMIN:
        return None
    shop = get_shop_for_user(user)
    if shop is None:
        return None
    if shop.status != Shop.Status.ACTIVE:
        return "This shop is closed."
    if not shop.operating_hours_enabled:
        return None
    return operating_hours_denial(shop, now=now)


def valid_operating_hours(
    opening_time: time,
    closing_time: time,
    operating_days: list[int],
) -> bool:
    return (
        opening_time != closing_time
        and bool(operating_days)
        and all(
            isinstance(day, int) and not isinstance(day, bool) and 0 <= day <= 6
            for day in operating_days
        )
        and len(operating_days) == len(set(operating_days))
    )
