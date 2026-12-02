from datetime import date
from decimal import Decimal

from django.db.models import Sum
from django.utils import timezone
from rest_framework import serializers
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import User
from creditors.models import CreditorPayment
from shops.models import Branch, BranchStaffAssignment, Shop

from .cash_book_models import CashAdjustment
from .models import CashOutEntry, Sale
from .sales_reversal_models import SaleReversal


ZERO = Decimal("0.00")
CENT = Decimal("0.01")


def money(value):
    return str((value or ZERO).quantize(CENT))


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
            })

        tellers = (
            User.objects.filter(
                role=User.Role.TELLER,
                is_active=True,
                branch_assignments__status=BranchStaffAssignment.Status.ACTIVE,
                branch_assignments__branch_id__in=branch_ids,
            )
            .distinct()
            .select_related()
            .order_by("first_name", "last_name", "username")
        )

        teller_ids = list(tellers.values_list("id", flat=True))
        sales = Sale.objects.filter(
            shop=shop,
            branch_id__in=branch_ids,
            occurred_at__date=selected,
        ).select_related("cashier", "reversal")

        rows = []
        total_cashbox = ZERO
        total_credit = ZERO

        for teller in tellers:
            cash_sale_rows = sales.filter(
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
                cashier=teller,
                payment_method=Sale.PaymentMethod.CREDIT,
                status=Sale.Status.COMPLETED,
                reversal__isnull=True,
            ).aggregate(total=Sum("total"))["total"] or ZERO

            cash_repayments = (
                CreditorPayment.objects.filter(
                    creditor__shop=shop,
                    branch_id__in=branch_ids,
                    received_by=teller,
                    payment_method=CreditorPayment.PaymentMethod.CASH,
                    occurred_at__date=selected,
                ).aggregate(total=Sum("amount"))["total"] or ZERO
            )

            cash_ins = (
                CashAdjustment.objects.filter(
                    branch_id__in=branch_ids,
                    recorded_by=teller,
                    direction=CashAdjustment.Direction.IN,
                    occurred_at__date=selected,
                ).aggregate(total=Sum("amount"))["total"] or ZERO
            )
            cash_out_entries = (
                CashOutEntry.objects.filter(
                    shop=shop,
                    branch_id__in=branch_ids,
                    recorded_by=teller,
                    occurred_at__date=selected,
                ).aggregate(total=Sum("amount"))["total"] or ZERO
            )
            cash_adjustments_out = (
                CashAdjustment.objects.filter(
                    branch_id__in=branch_ids,
                    recorded_by=teller,
                    direction=CashAdjustment.Direction.OUT,
                    occurred_at__date=selected,
                ).aggregate(total=Sum("amount"))["total"] or ZERO
            )
            cash_refunds = (
                SaleReversal.objects.filter(
                    sale__shop=shop,
                    sale__branch_id__in=branch_ids,
                    sale__cashier=teller,
                    reversed_at__date=selected,
                    cash_refund__gt=ZERO,
                ).aggregate(total=Sum("cash_refund"))["total"] or ZERO
            )

            cash_received = cash_sales + cash_repayments + cash_ins
            cash_paid_out = cash_out_entries + cash_adjustments_out + cash_refunds
            cashbox = cash_received - cash_paid_out

            assignment = teller.branch_assignments.filter(
                status=BranchStaffAssignment.Status.ACTIVE,
                branch_id__in=branch_ids,
            ).select_related("branch").first()
            branch_name = assignment.branch.name if assignment else ""

            total_cashbox += cashbox
            total_credit += credit_sales
            rows.append({
                "teller_id": str(teller.id),
                "name": (
                    f"{teller.first_name} {teller.last_name}".strip()
                    or teller.username
                ),
                "username": teller.username,
                "branch_id": str(assignment.branch_id) if assignment else None,
                "branch_name": branch_name,
                "cashbox": money(cashbox),
                "credit_sales": money(credit_sales),
            })

        branch_rows = [
            {"id": str(branch.id), "name": branch.name}
            for branch in branches
        ]
        return Response({
            "date": selected.isoformat(),
            "timezone": timezone.get_current_timezone_name(),
            "branches": branch_rows,
            "tellers": rows,
            "totals": {
                "cashbox": money(total_cashbox),
                "credit_sales": money(total_credit),
            },
        })


class TellerCashAccountDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, teller_id):
        selected = parse_period(request)
        shop, branches = scoped_management(request)
        branch_ids = list(branches.values_list("id", flat=True))

        teller = (
            User.objects.filter(
                id=teller_id,
                role=User.Role.TELLER,
                is_active=True,
                branch_assignments__status=BranchStaffAssignment.Status.ACTIVE,
                branch_assignments__branch_id__in=branch_ids,
            )
            .distinct()
            .first()
        )
        if teller is None:
            raise PermissionDenied("Teller not found within your authorized scope.")

        assignment = teller.branch_assignments.filter(
            status=BranchStaffAssignment.Status.ACTIVE,
            branch_id__in=branch_ids,
        ).select_related("branch").first()

        sales = Sale.objects.filter(
            shop=shop,
            branch_id__in=branch_ids,
            cashier=teller,
            occurred_at__date=selected,
        )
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
        repayments = (
            CreditorPayment.objects.filter(
                creditor__shop=shop,
                branch_id__in=branch_ids,
                received_by=teller,
                payment_method=CreditorPayment.PaymentMethod.CASH,
                occurred_at__date=selected,
            ).aggregate(total=Sum("amount"))["total"] or ZERO
        )
        adjustment_ins = (
            CashAdjustment.objects.filter(
                branch_id__in=branch_ids,
                recorded_by=teller,
                direction=CashAdjustment.Direction.IN,
                occurred_at__date=selected,
            ).aggregate(total=Sum("amount"))["total"] or ZERO
        )

        expenses = ZERO
        drawings = ZERO
        breakdown = []
        categories = (
            CashOutEntry.objects.filter(
                shop=shop,
                branch_id__in=branch_ids,
                recorded_by=teller,
                occurred_at__date=selected,
            )
            .select_related("category")
            .order_by("occurred_at")
        )
        for entry in categories:
            amount = entry.amount
            if entry.kind == "expense":
                expenses += amount
            elif entry.kind == "drawing":
                drawings += amount
            breakdown.append({
                "time": timezone.localtime(entry.occurred_at).strftime("%H:%M"),
                "category": entry.category.kind.title(),
                "reason": entry.category.name,
                "description": entry.notes,
                "amount": money(amount),
            })

        adjustment_out_entries = (
            CashAdjustment.objects.filter(
                branch_id__in=branch_ids,
                recorded_by=teller,
                direction=CashAdjustment.Direction.OUT,
                occurred_at__date=selected,
            ).select_related("branch")
            .order_by("occurred_at")
        )
        for entry in adjustment_out_entries:
            breakdown.append({
                "time": timezone.localtime(entry.occurred_at).strftime("%H:%M"),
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
                "branch_id": str(assignment.branch_id) if assignment else None,
                "branch_name": assignment.branch.name if assignment else "",
            },
            "summary": {
                "cash_received": money(cash_received),
                "cash_sales": money(cash_sales),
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
            "cash_out_breakdown": breakdown,
        })
