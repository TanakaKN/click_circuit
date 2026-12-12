
from decimal import Decimal

from django.db.models import Count, F, Q, Sum
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from creditors.models import CreditorPayment, CreditorPaymentReversal
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import (
    transaction_time_integrity,
    with_trusted_transaction_time,
)
from .models import CashOutCategory

from .models import CashOutEntry, Sale, SaleItem
from .cash_book import get_cash_available_summary
from .cash_book_models import CashAdjustment
from .valuation import business_valuation


def _money_text(value):
    return str(value.quantize(Decimal("0.01")))


class DailySalesSummaryView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        role = str(getattr(user, "role", "")).lower()

        if role not in (
            "shopowner",
            "branchmanager",
            "teller",
        ):
            return Response(
                {"detail": "Access denied."},
                status=403,
            )

        branch = None
        branch_id = request.query_params.get("branch_id")

        if role in ("branchmanager", "teller"):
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
                return Response({"detail": "No active assigned branch found."}, status=403)
            branch = assignment.branch
            shop = branch.shop
            if branch_id and str(branch.id) != str(branch_id):
                return Response({"detail": "You cannot view another branch's finances."}, status=403)
            sales = Sale.objects.filter(branch=branch, status=Sale.Status.COMPLETED)
        else:
            shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
            if shops.count() != 1:
                return Response(
                    {"detail": "Your account must have exactly one active shop."},
                    status=403,
                )
            shop = shops.first()
            sales = Sale.objects.filter(shop=shop, status=Sale.Status.COMPLETED)
            if branch_id:
                if not Branch.objects.filter(shop=shop, id=branch_id).exists():
                    return Response({"detail": "The selected branch does not belong to your shop."}, status=400)
                sales = sales.filter(branch_id=branch_id)

        today = timezone.localdate()

        sales_history = with_trusted_transaction_time(sales)
        today_sales = sales_history.filter(
            _trusted_transaction_at__date=today,
        )

        summary = today_sales.aggregate(
            total_sales=Sum("total"),
            transaction_count=Count("id"),
        )

        total_sales = (
            summary["total_sales"] or Decimal("0.00")
        )

        cash_out_history = with_trusted_transaction_time(
            CashOutEntry.objects.filter(shop=shop)
        )
        if role in ("branchmanager", "teller"):
            cash_out_history = cash_out_history.filter(branch=branch)
        elif branch_id:
            cash_out_history = cash_out_history.filter(branch_id=branch_id)
        cash_outs = cash_out_history.filter(_trusted_transaction_at__date=today)
        expense_total = cash_outs.filter(
            kind=CashOutCategory.Kind.EXPENSE,
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        drawing_total = cash_outs.filter(
            kind=CashOutCategory.Kind.DRAWING,
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        cash_sales = today_sales.filter(
            payment_method=Sale.PaymentMethod.CASH,
        ).aggregate(total=Sum("total"))["total"] or Decimal("0.00")
        repayment_history = with_trusted_transaction_time(
            CreditorPayment.objects.filter(creditor__shop=shop)
        )
        if role in ("branchmanager", "teller"):
            repayment_history = repayment_history.filter(branch=branch)
        elif branch_id:
            repayment_history = repayment_history.filter(branch_id=branch_id)
        repayments = repayment_history.filter(_trusted_transaction_at__date=today)
        repayment_total = repayments.aggregate(
            total=Sum("amount"),
        )["total"] or Decimal("0.00")

        cash_repayment_total = repayments.filter(payment_method="cash").aggregate(
            total=Sum("amount"),
        )["total"] or Decimal("0.00")
        repayment_reversals = CreditorPaymentReversal.objects.filter(
            payment__creditor__shop=shop,
            occurred_at__date=today,
        )
        if role in ("branchmanager", "teller"):
            repayment_reversals = repayment_reversals.filter(
                payment__branch=branch,
            )
        elif branch_id:
            repayment_reversals = repayment_reversals.filter(
                payment__branch_id=branch_id,
            )
        reversal_total = repayment_reversals.aggregate(
            total=Sum("amount"),
            count=Count("id"),
        )
        cash_reversal_total = repayment_reversals.filter(
            payment__payment_method="cash",
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        reversal_total_amount = reversal_total["total"] or Decimal("0.00")
        manual_cash_history = with_trusted_transaction_time(
            CashAdjustment.objects.filter(branch__shop=shop),
            legacy_server_time_field="occurred_at",
        )
        if role in ("branchmanager", "teller"):
            manual_cash_history = manual_cash_history.filter(branch=branch)
        elif branch_id:
            manual_cash_history = manual_cash_history.filter(
                branch_id=branch_id
            )
        manual_cash_movements = manual_cash_history.filter(
            _trusted_transaction_at__date=today
        )
        manual_cash_in = manual_cash_movements.filter(
            direction=CashAdjustment.Direction.IN
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        manual_cash_out = manual_cash_movements.filter(
            direction=CashAdjustment.Direction.OUT
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")

        cash_position = get_cash_available_summary(
            shop,
            branch=branch if role in ("branchmanager", "teller") else None,
            branch_id=branch_id if role == "shopowner" else None,
        )

        items = SaleItem.objects.filter(sale__in=today_sales)
        item_totals = items.aggregate(
            item_count=Count("id"),
            missing_cost_count=Count("id", filter=Q(cost_price__isnull=True)),
            cost_total=Sum(F("cost_price") * F("quantity")),
        )
        # No sales means no cost of goods sold. Missing cost snapshots,
        # however, must never be treated as zero.
        costs_complete = item_totals["missing_cost_count"] == 0
        cost_total = item_totals["cost_total"] or Decimal("0.00")
        gross_profit = (
            (total_sales - cost_total).quantize(Decimal("0.01"))
            if costs_complete
            else None
        )
        net_profit = (
            (total_sales - cost_total - expense_total).quantize(Decimal("0.01"))
            if costs_complete
            else None
        )

        result = {
                "date": today.isoformat(),
                "total_sales": str(total_sales),
                "transaction_count": summary["transaction_count"],
                "expense_total": str(expense_total),
                "drawing_total": str(drawing_total),
                "cash_sales_total": str(cash_sales.quantize(Decimal("0.01"))),
                "creditor_repayments": str(repayment_total),
                "creditor_payment_reversals": _money_text(reversal_total_amount),
                "creditor_repayments_net": _money_text(
                    repayment_total - reversal_total_amount
                ),
                "creditor_payment_reversal_count": reversal_total["count"],
                "cash_repayments_total": str(cash_repayment_total),
                "cash_payment_reversals": _money_text(cash_reversal_total),
                "cash_repayments_net": _money_text(
                    cash_repayment_total - cash_reversal_total
                ),
                "cash_adjustments_in": str(manual_cash_in),
                "cash_adjustments_out": str(manual_cash_out),
                "cash_balance_change": str(
                    cash_sales + cash_repayment_total - expense_total
                    - drawing_total + manual_cash_in - manual_cash_out
                ),
                # Null until each requested active branch has an owner cash count.
                "cash_available_now": cash_position["cash_available_now"],
                "cash_available_status": cash_position["cash_available_status"],
                "cash_available_as_of": cash_position["cash_available_as_of"],
                "cash_uncounted_branch_ids": cash_position["cash_uncounted_branch_ids"],
                "gross_profit": str(gross_profit) if gross_profit is not None else None,
                "net_profit": str(net_profit) if net_profit is not None else None,
                "profit_data_complete": costs_complete,
                "transaction_time_integrity": transaction_time_integrity(
                    sales_history,
                    cash_out_history,
                    repayment_history,
                    manual_cash_history,
                ),
                "currency": "USD",
        }
        # A branch filter scopes daily activity, not the owner's shop-wide
        # valuation. Branch staff never receive these valuation fields.
        if role == "shopowner":
            result.update(business_valuation(shop))
        return Response(result)