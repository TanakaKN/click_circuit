from datetime import date
from decimal import Decimal

from django.db.models import Q, Sum
from django.utils import timezone
from rest_framework import serializers
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import User
from creditors.models import CreditorPayment
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import (
    transaction_time_integrity,
    transaction_time_source,
    with_trusted_transaction_time,
)

from .cash_book_models import CashAdjustment
from .models import CashOutEntry, Sale
from .sales_reversal_models import SaleReversal


ZERO = Decimal("0.00")
CENT = Decimal("0.01")


def money(value):
    return str((value or ZERO).quantize(CENT))


def _activity_on_date(queryset, selected):
    legacy_field = (
        "occurred_at" if queryset.model is CashAdjustment else None
    )
    return with_trusted_transaction_time(
        queryset,
        legacy_server_time_field=legacy_field,
    ).filter(
        _trusted_transaction_at__date=selected,
    )


def parse_period(request):
    today = timezone.localdate()
    raw_date = (request.query_params.get("date") or "").strip()
    try:
        selected = date.fromisoformat(raw_date) if raw_date else today
    except ValueError:
        raise serializers.ValidationError({"date": "Date must be YYYY-MM-DD."})
    if selected > today:
        raise serializers.ValidationError({"date": "Future dates are not allowed."})
    return selected


def scoped_management(request):
    user = request.user
    role = str(getattr(user, "role", "")).lower()

    if role == "shopowner":
        shop = Shop.objects.filter(
            owner=user,
            status=Shop.Status.ACTIVE,
        ).first()
        if shop is None:
            raise PermissionDenied("No active shop is assigned to this account.")
        branches = Branch.objects.filter(
            shop=shop,
            status=Branch.Status.ACTIVE,
        )
        branch_id = (request.query_params.get("branch_id") or "").strip()
        if branch_id:
            branches = branches.filter(pk=branch_id)
            if not branches.exists():
                raise PermissionDenied("This branch does not belong to your shop.")
        return shop, branches.order_by("name", "id")

    if role == "branchmanager":
        assignment = (
            BranchStaffAssignment.objects
            .select_related("branch", "branch__shop")
            .filter(
                user=user,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
            )
            .first()
        )
        if assignment is None:
            raise PermissionDenied("No active branch assignment found.")
        branch_id = (request.query_params.get("branch_id") or "").strip()
        if branch_id and str(branch_id) != str(assignment.branch_id):
            raise PermissionDenied("You cannot view another branch.")
        return assignment.branch.shop, Branch.objects.filter(pk=assignment.branch_id)

    if role == "platformadmin":
        shop_id = (request.query_params.get("shop_id") or "").strip()
        branch_id = (request.query_params.get("branch_id") or "").strip()
        if shop_id:
            shop = Shop.objects.filter(pk=shop_id, status=Shop.Status.ACTIVE).first()
        else:
            shop = None
        if shop is None:
            raise PermissionDenied("Select an active shop.")
        branches = Branch.objects.filter(shop=shop, status=Branch.Status.ACTIVE)
        if branch_id:
            branches = branches.filter(pk=branch_id)
        if branch_id and not branches.exists():
            raise PermissionDenied("This branch does not belong to the selected shop.")
        return shop, branches.order_by("name", "id")

    raise PermissionDenied("Only management users can view Daily Cash Accounts.")


def tellers_for_branch(branch_id, selected):
    activity = Q(pk__in=_activity_on_date(Sale.objects.filter(
        branch_id=branch_id,
    ), selected).values("cashier_id")) | Q(pk__in=_activity_on_date(
        CashOutEntry.objects.filter(branch_id=branch_id), selected,
    ).values("recorded_by_id")) | Q(pk__in=_activity_on_date(
        CreditorPayment.objects.filter(branch_id=branch_id), selected,
    ).values("received_by_id")) | Q(pk__in=_activity_on_date(
        CashAdjustment.objects.filter(branch_id=branch_id), selected,
    ).values("recorded_by_id")) | Q(pk__in=SaleReversal.objects.filter(
        sale__branch_id=branch_id, reversed_at__date=selected,
    ).values("sale__cashier_id"))
    assigned = Q(
        branch_assignments__branch_id=branch_id,
        branch_assignments__status=BranchStaffAssignment.Status.ACTIVE,
        is_active=True,
    )
    return User.objects.filter(
        role=User.Role.TELLER,
        is_active=True,
    ).filter(assigned | activity).distinct().order_by(
        "first_name", "last_name", "username",
    )


class DailyCashAccountsView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        selected = parse_period(request)
        shop, branches = scoped_management(request)
        branch_ids = list(branches.values_list("id", flat=True))

        if not branch_ids:
            return Response({
                "date": selected.isoformat(),
                "timezone": timezone.get_current_timezone_name(),
                "branches": [],
                "tellers": [],
                "totals": {"cashbox": "0.00", "credit_sales": "0.00"},
                "transaction_time_integrity": transaction_time_integrity(),
            })

        transaction_history = (
            with_trusted_transaction_time(
                Sale.objects.filter(shop=shop, branch_id__in=branch_ids)
            ),
            with_trusted_transaction_time(
                CashOutEntry.objects.filter(shop=shop, branch_id__in=branch_ids)
            ),
            with_trusted_transaction_time(
                CreditorPayment.objects.filter(
                    creditor__shop=shop,
                    branch_id__in=branch_ids,
                )
            ),
            with_trusted_transaction_time(
                CashAdjustment.objects.filter(branch_id__in=branch_ids),
                legacy_server_time_field="occurred_at",
            ),
        )
        sales = _activity_on_date(Sale.objects.filter(
            shop=shop,
            branch_id__in=branch_ids,
        ), selected)

        rows = []
        total_cashbox = ZERO
        total_credit = ZERO

        for branch, teller in (
            (branch, teller)
            for branch in branches
            for teller in tellers_for_branch(branch.id, selected)
        ):
            cash_sale_rows = sales.filter(
                branch=branch,
                cashier=teller,
                payment_method=Sale.PaymentMethod.CASH,
                status=Sale.Status.COMPLETED,
                reversal__isnull=True,
            ).only("amount_paid", "change_given")
            cash_sales = sum(
                (
                    (sale.amount_paid - sale.change_given)
                    for sale in cash_sale_rows
                ),
                ZERO,
            )

            credit_sales = sales.filter(
                branch=branch,
                cashier=teller,
                payment_method=Sale.PaymentMethod.CREDIT,
                status=Sale.Status.COMPLETED,
                reversal__isnull=True,
            ).aggregate(total=Sum("total"))["total"] or ZERO

            cash_repayments = (
                _activity_on_date(CreditorPayment.objects.filter(
                    creditor__shop=shop,
                    branch=branch,
                    received_by=teller,
                    payment_method=CreditorPayment.PaymentMethod.CASH,
                ), selected).aggregate(total=Sum("amount"))["total"] or ZERO
            )

            cash_ins = (
                _activity_on_date(CashAdjustment.objects.filter(
                    branch=branch,
                    recorded_by=teller,
                    direction=CashAdjustment.Direction.IN,
                ), selected).aggregate(total=Sum("amount"))["total"] or ZERO
            )
            cash_out_entries = (
                _activity_on_date(CashOutEntry.objects.filter(
                    shop=shop,
                    branch=branch,
                    recorded_by=teller,
                ), selected).aggregate(total=Sum("amount"))["total"] or ZERO
            )
            cash_adjustments_out = (
                _activity_on_date(CashAdjustment.objects.filter(
                    branch=branch,
                    recorded_by=teller,
                    direction=CashAdjustment.Direction.OUT,
                ), selected).aggregate(total=Sum("amount"))["total"] or ZERO
            )
            cash_refunds = (
                SaleReversal.objects.filter(
                    sale__shop=shop,
                    sale__branch=branch,
                    sale__cashier=teller,
                    reversed_at__date=selected,
                    cash_refund__gt=ZERO,
                ).aggregate(total=Sum("cash_refund"))["total"] or ZERO
            )

            cash_received = cash_sales + cash_repayments + cash_ins
            cash_paid_out = cash_out_entries + cash_adjustments_out + cash_refunds
            cashbox = cash_received - cash_paid_out

            total_cashbox += cashbox
            total_credit += credit_sales
            rows.append({
                "teller_id": str(teller.id),
                "name": (
                    f"{teller.first_name} {teller.last_name}".strip()
                    or teller.username
                ),
                "username": teller.username,
                "branch_id": str(branch.id),
                "branch_name": branch.name,
                "cashbox": money(cashbox),
                "net_cash_sales": money(cash_sales - cash_out_entries),
                "cash_sales": money(cash_sales),
                "credit_sales": money(credit_sales),
            })

        branch_rows = []
        for branch in branches:
            branch_cash_sales = sales.filter(
                branch=branch,
                payment_method=Sale.PaymentMethod.CASH,
                status=Sale.Status.COMPLETED,
                reversal__isnull=True,
            ).aggregate(total=Sum("total"))["total"] or ZERO
            branch_outs = _activity_on_date(
                CashOutEntry.objects.filter(shop=shop, branch=branch),
                selected,
            )
            expenses = branch_outs.filter(kind="expense").aggregate(total=Sum("amount"))["total"] or ZERO
            drawings = branch_outs.filter(kind="drawing").aggregate(total=Sum("amount"))["total"] or ZERO
            branch_rows.append({
                "id": str(branch.id),
                "name": branch.name,
                "cash_sales": money(branch_cash_sales),
                "expenses": money(expenses),
                "drawings": money(drawings),
                "net_cash_sales": money(branch_cash_sales - expenses - drawings),
            })
        return Response({
            "date": selected.isoformat(),
            "timezone": timezone.get_current_timezone_name(),
            "branches": branch_rows,
            "tellers": rows,
            "totals": {
                "cashbox": money(total_cashbox),
                "credit_sales": money(total_credit),
            },
            "transaction_time_integrity": transaction_time_integrity(
                *transaction_history
            ),
        })


class TellerCashAccountDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, teller_id):
        selected = parse_period(request)
        shop, branches = scoped_management(request)
        branch_ids = list(branches.values_list("id", flat=True))

        teller = None
        teller_branch = None
        for branch in branches:
            teller = tellers_for_branch(branch.id, selected).filter(id=teller_id).first()
            if teller:
                teller_branch = branch
                break
        if teller is None:
            raise PermissionDenied("Teller not found within your authorized scope.")

        branch_ids = [teller_branch.id]

        transaction_history = (
            with_trusted_transaction_time(
                Sale.objects.filter(
                    shop=shop,
                    branch_id__in=branch_ids,
                    cashier=teller,
                )
            ),
            with_trusted_transaction_time(
                CashOutEntry.objects.filter(
                    shop=shop,
                    branch_id__in=branch_ids,
                    recorded_by=teller,
                )
            ),
            with_trusted_transaction_time(
                CreditorPayment.objects.filter(
                    creditor__shop=shop,
                    branch_id__in=branch_ids,
                    received_by=teller,
                )
            ),
            with_trusted_transaction_time(
                CashAdjustment.objects.filter(
                    branch_id__in=branch_ids,
                    recorded_by=teller,
                ),
                legacy_server_time_field="occurred_at",
            ),
        )
        sales = _activity_on_date(Sale.objects.filter(
            shop=shop,
            branch_id__in=branch_ids,
            cashier=teller,
        ), selected)
        cash_sale_rows = sales.filter(
            payment_method=Sale.PaymentMethod.CASH,
            status=Sale.Status.COMPLETED,
            reversal__isnull=True,
        ).only("amount_paid", "change_given")
        cash_sales = sum(
            ((sale.amount_paid - sale.change_given) for sale in cash_sale_rows),
            ZERO,
        )
        credit_sales = sales.filter(
            payment_method=Sale.PaymentMethod.CREDIT,
            status=Sale.Status.COMPLETED,
            reversal__isnull=True,
        ).aggregate(total=Sum("total"))["total"] or ZERO
        repayment_rows = _activity_on_date(CreditorPayment.objects.filter(
                creditor__shop=shop,
                branch_id__in=branch_ids,
                received_by=teller,
                payment_method=CreditorPayment.PaymentMethod.CASH,
            ), selected)
        repayments = (
            repayment_rows.aggregate(total=Sum("amount"))["total"] or ZERO
        )
        adjustment_in_rows = _activity_on_date(CashAdjustment.objects.filter(
                branch_id__in=branch_ids,
                recorded_by=teller,
                direction=CashAdjustment.Direction.IN,
            ), selected)
        adjustment_ins = (
            adjustment_in_rows.aggregate(total=Sum("amount"))["total"] or ZERO
        )

        expenses = ZERO
        drawings = ZERO
        breakdown = []
        categories = (
            _activity_on_date(CashOutEntry.objects.filter(
                shop=shop,
                branch_id__in=branch_ids,
                recorded_by=teller,
            ), selected)
            .select_related("category")
            .order_by("_trusted_transaction_at")
        )
        for entry in categories:
            amount = entry.amount
            if entry.kind == "expense":
                expenses += amount
            elif entry.kind == "drawing":
                drawings += amount
            breakdown.append({
                "time": timezone.localtime(
                    entry._trusted_transaction_at
                ).strftime("%H:%M"),
                "created_at": entry._trusted_transaction_at.isoformat(),
                "occurred_at": entry.occurred_at.isoformat(),
                "client_created_at": (
                    entry.client_created_at.isoformat()
                    if entry.client_created_at else None
                ),
                "server_accepted_at": (
                    entry.server_accepted_at.isoformat()
                    if entry.server_accepted_at else None
                ),
                "timestamp_source": transaction_time_source(
                    entry.client_created_at,
                    entry.server_accepted_at,
                    entry._trusted_transaction_at
                    if entry.server_accepted_at is None
                    and entry._trusted_transaction_source
                    == "server_recorded_fallback"
                    else None,
                    legacy_server_recorded=(
                        entry._trusted_transaction_source
                        == "legacy_server_recorded"
                    ),
                ),
                "category": entry.kind.title(),
                "reason": entry.category.name,
                "description": entry.notes,
                "amount": money(amount),
            })

        adjustment_out_entries = (
            _activity_on_date(CashAdjustment.objects.filter(
                branch_id__in=branch_ids,
                recorded_by=teller,
                direction=CashAdjustment.Direction.OUT,
            ), selected).select_related("branch")
            .order_by("_trusted_transaction_at")
        )
        for entry in adjustment_out_entries:
            breakdown.append({
                "time": timezone.localtime(
                    entry._trusted_transaction_at
                ).strftime("%H:%M"),
                "created_at": entry._trusted_transaction_at.isoformat(),
                "occurred_at": entry.occurred_at.isoformat(),
                "client_created_at": (
                    entry.client_created_at.isoformat()
                    if entry.client_created_at else None
                ),
                "server_accepted_at": (
                    entry.server_accepted_at.isoformat()
                    if entry.server_accepted_at else None
                ),
                "timestamp_source": transaction_time_source(
                    entry.client_created_at,
                    entry.server_accepted_at,
                    entry._trusted_transaction_at
                    if entry.server_accepted_at is None
                    and entry._trusted_transaction_source
                    == "server_recorded_fallback"
                    else None,
                    legacy_server_recorded=(
                        entry._trusted_transaction_source
                        == "legacy_server_recorded"
                    ),
                ),
                "category": "Other cash out",
                "reason": entry.reason,
                "description": entry.reason,
                "amount": money(entry.amount),
            })

        reversals = (
            SaleReversal.objects.filter(
                sale__shop=shop,
                sale__branch_id__in=branch_ids,
            sale__cashier=teller,
                reversed_at__date=selected,
                cash_refund__gt=ZERO,
            )
            .select_related("sale")
            .order_by("reversed_at")
        )
        for reversal in reversals:
            breakdown.append({
                "time": timezone.localtime(reversal.reversed_at).strftime("%H:%M"),
                "category": "Refund",
                "reason": "Cash sale reversal",
                "description": reversal.reason,
                "amount": money(reversal.cash_refund),
            })

        breakdown.sort(key=lambda row: row["time"])
        cash_paid_out = sum(
            (Decimal(row["amount"]) for row in breakdown),
            ZERO,
        )
        cash_received = cash_sales + repayments + adjustment_ins
        cashbox = cash_received - cash_paid_out

        return Response({
            "date": selected.isoformat(),
            "timezone": timezone.get_current_timezone_name(),
            "teller": {
                "id": str(teller.id),
                "name": f"{teller.first_name} {teller.last_name}".strip() or teller.username,
                "username": teller.username,
                "branch_id": str(teller_branch.id),
                "branch_name": teller_branch.name,
            },
            "summary": {
                "cash_received": money(cash_received),
                "cash_sales": money(cash_sales),
                "net_cash_sales": money(cash_sales - expenses - drawings),
                "cash_repayments": money(repayments),
                "other_cash_received": money(adjustment_ins),
                "expenses": money(expenses),
                "drawings": money(drawings),
                "other_cash_out": money(
                    sum((Decimal(row["amount"]) for row in breakdown
                         if row["category"] not in ("Expense", "Drawing")), ZERO)
                ),
                "total_cash_paid_out": money(cash_paid_out),
                "expected_cashbox": money(cashbox),
                "credit_sales": money(credit_sales),
            },
            "transaction_time_integrity": transaction_time_integrity(
                *transaction_history
            ),
            "cash_out_breakdown": breakdown,
            "transaction_time_integrity": transaction_time_integrity(
                sales,
                repayment_rows,
                adjustment_in_rows,
                categories,
                adjustment_out_entries,
            ),
        })
