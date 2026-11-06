from datetime import date, timedelta
from decimal import Decimal

from django.db.models import Count, F, Q, Sum
from django.db.models.functions import TruncDate
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from shops.models import Shop
from creditors.models import CreditorPayment
from inventory.models import BranchStock

from .models import CashOutCategory, CashOutEntry, Sale, SaleItem
from .cash_book_models import CashAdjustment


def _money_text(value):
    return str((value or Decimal("0.00")).quantize(Decimal("0.01")))


class BusinessSalesReportView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        if user.role != "shopowner":
            return Response({"detail": "Access denied."}, status=403)

        shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)
        if shops.count() != 1:
            return Response(
                {"detail": "Your account must have exactly one active shop."},
                status=403,
            )
        shop = shops.first()

        today = timezone.localdate()
        start_date, error = self._date_param(
            request.query_params.get("start_date"),
            date(today.year, today.month, 1),
            "start_date",
        )
        if error:
            return Response({"detail": error}, status=400)
        end_date, error = self._date_param(
            request.query_params.get("end_date"), today, "end_date"
        )
        if error:
            return Response({"detail": error}, status=400)
        if start_date > end_date:
            return Response(
                {"detail": "start_date cannot be after end_date."},
                status=400,
            )
        if end_date - start_date > timedelta(days=366):
            return Response(
                {"detail": "Report periods cannot exceed 367 days."},
                status=400,
            )

        sales = Sale.objects.filter(
            shop=shop,
            status=Sale.Status.COMPLETED,
            occurred_at__date__range=(start_date, end_date),
        )
        branch_id = request.query_params.get("branch_id")
        if branch_id:
            if not shop.branches.filter(id=branch_id).exists():
                return Response(
                    {"detail": "The selected branch does not belong to this shop."},
                    status=400,
                )
            sales = sales.filter(branch_id=branch_id)

        cash_outs = CashOutEntry.objects.filter(
            shop=shop,
            occurred_at__date__range=(start_date, end_date),
        )
        payments = CreditorPayment.objects.filter(
            creditor__shop=shop,
            occurred_at__date__range=(start_date, end_date),
        )
        if branch_id:
            cash_outs = cash_outs.filter(branch_id=branch_id)
            payments = payments.filter(branch_id=branch_id)

        branch_rows = sales.values(
            "branch_id", "branch__name"
        ).annotate(
            total_sales=Sum("total"),
            transaction_count=Count("id"),
        ).order_by("branch__name")

        teller_rows = sales.values(
            "cashier_id", "cashier__username"
        ).annotate(
            total_sales=Sum("total"),
            transaction_count=Count("id"),
        ).order_by("-total_sales", "cashier__username")

        sale_items = SaleItem.objects.filter(sale__in=sales)
        product_rows = sale_items.values(
            "product_id", "product_name"
        ).annotate(
            quantity_sold=Sum("quantity"),
            sales_total=Sum("line_total"),
            missing_cost_count=Count("id", filter=Q(cost_price__isnull=True)),
            cost_total=Sum(F("cost_price") * F("quantity")),
        )

        products = []
        for row in product_rows:
            cost_complete = row["missing_cost_count"] == 0
            cost_total = row["cost_total"] if cost_complete else None
            products.append({
                "product_id": str(row["product_id"]),
                "product_name": row["product_name"],
                "quantity_sold": str(row["quantity_sold"] or Decimal("0")),
                "sales_total": _money_text(row["sales_total"]),
                "cost_total": _money_text(cost_total) if cost_total is not None else None,
                "gross_profit": (
                    _money_text((row["sales_total"] or Decimal("0")) - cost_total)
                    if cost_total is not None
                    else None
                ),
                "cost_data_complete": cost_complete,
            })

        complete_products = [
            row for row in products if row["cost_data_complete"]
        ]
        complete_products.sort(
            key=lambda row: Decimal(row["gross_profit"]), reverse=True
        )
        products.sort(
            key=lambda row: Decimal(row["quantity_sold"]), reverse=True
        )

        totals = sales.aggregate(
            total_sales=Sum("total"),
            transaction_count=Count("id"),
        )
        item_totals = sale_items.aggregate(
            item_count=Count("id"),
            missing_cost_count=Count("id", filter=Q(cost_price__isnull=True)),
            cost_total=Sum(F("cost_price") * F("quantity")),
        )
        profit_complete = (
            item_totals["item_count"] > 0
            and item_totals["missing_cost_count"] == 0
        )
        cost_total = item_totals["cost_total"] if profit_complete else None
        sales_total = totals["total_sales"] or Decimal("0")
        expense_total = cash_outs.filter(kind=CashOutCategory.Kind.EXPENSE).aggregate(
            total=Sum("amount")
        )["total"] or Decimal("0.00")
        drawing_total = cash_outs.filter(kind=CashOutCategory.Kind.DRAWING).aggregate(
            total=Sum("amount")
        )["total"] or Decimal("0.00")
        repayment_total = payments.aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        cash_sales_total = sales.filter(payment_method=Sale.PaymentMethod.CASH).aggregate(
            total=Sum("total")
        )["total"] or Decimal("0.00")

        # Only cash repayments affect the till. All payment methods remain
        # included in the creditor_repayments report metric below.
        cash_repayments = payments.filter(payment_method="cash").aggregate(
            total=Sum("amount")
        )["total"] or Decimal("0.00")

        # Manual movements also include recorded cash refunds for reversed
        # sales where the original sale preceded a later physical cash count.
        manual_movements = CashAdjustment.objects.filter(
            branch__shop=shop,
            occurred_at__date__range=(start_date, end_date),
        )
        if branch_id:
            manual_movements = manual_movements.filter(branch_id=branch_id)
        manual_cash_in = manual_movements.filter(
            direction=CashAdjustment.Direction.IN
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        manual_cash_out = manual_movements.filter(
            direction=CashAdjustment.Direction.OUT
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")

        category_rows = cash_outs.values(
            "kind", "category_id", "category__name"
        ).annotate(total=Sum("amount"), entry_count=Count("id")).order_by("-total")

        def category_payload(kind):
            return [
                {
                    "category_id": str(row["category_id"]),
                    "category_name": row["category__name"],
                    "total": _money_text(row["total"]),
                    "entry_count": row["entry_count"],
                }
                for row in category_rows
                if row["kind"] == kind
            ]

        sales_trend_rows = list(
            sales.annotate(day=TruncDate("occurred_at"))
            .values("day")
            .annotate(total=Sum("total"), transactions=Count("id"))
            .order_by("day")
        )
        cashout_trend = list(
            cash_outs.annotate(day=TruncDate("occurred_at"))
            .values("day", "kind")
            .annotate(total=Sum("amount"))
            .order_by("day", "kind")
        )
        cashout_by_day = {}
        for row in cashout_trend:
            key = row["day"].isoformat()
            cashout_by_day.setdefault(key, {"expenses": Decimal("0"), "drawings": Decimal("0")})
            cashout_by_day[key]["expenses" if row["kind"] == CashOutCategory.Kind.EXPENSE else "drawings"] = row["total"]
        sales_by_day = {row["day"].isoformat(): row for row in sales_trend_rows}
        sales_trend = []
        current_day = start_date
        while current_day <= end_date:
            key = current_day.isoformat()
            sale_row = sales_by_day.get(key, {})
            cashout_row = cashout_by_day.get(key, {})
            sales_trend.append({
                "date": key,
                "sales": _money_text(sale_row.get("total")),
                "transactions": sale_row.get("transactions", 0),
                "expenses": _money_text(cashout_row.get("expenses")),
                "drawings": _money_text(cashout_row.get("drawings")),
            })
            current_day += timedelta(days=1)

        # Current inventory snapshot, deliberately independent of the report dates.
        # Each BranchStock row is one product at one branch; no movements are summed.
        stock_cost = Decimal("0")
        stock_retail = Decimal("0")
        priced_cost = Decimal("0")
        priced_retail = Decimal("0")
        missing_cost_items = 0
        missing_cost_units = Decimal("0")
        stock_rows = 0
        stock_units = Decimal("0")
        negative_price_items = 0
        stock_query = BranchStock.objects.filter(branch__shop=shop).select_related("product")
        for stock in stock_query.iterator():
            quantity = stock.quantity
            if quantity <= 0:
                continue
            stock_rows += 1
            stock_units += quantity
            price = stock.product.standard_price
            cost = stock.product.cost_price
            if price is None or price < 0:
                negative_price_items += 1
            else:
                stock_retail += quantity * price
            if cost is None or cost < 0:
                missing_cost_items += 1
                missing_cost_units += quantity
            else:
                stock_cost += quantity * cost
                if price is not None and price >= 0:
                    priced_cost += quantity * cost
                    priced_retail += quantity * price
        valuation_complete = missing_cost_items == 0 and negative_price_items == 0
        projected_profit = stock_retail - stock_cost if valuation_complete else None
        gross_margin = (projected_profit / stock_retail * 100) if projected_profit is not None and stock_retail > 0 else None
        markup = (projected_profit / stock_cost * 100) if projected_profit is not None and stock_cost > 0 else None
        inventory_valuation = {
            "as_of": timezone.now().isoformat(),
            "scope": "all_branches",
            "stock_record_count": stock_rows,
            "units_on_hand": str(stock_units),
            "stock_cost_value": _money_text(stock_cost) if missing_cost_items == 0 else None,
            "stock_selling_value": _money_text(stock_retail) if negative_price_items == 0 else None,
            "projected_gross_profit": _money_text(projected_profit) if projected_profit is not None else None,
            "gross_margin_percent": str(gross_margin.quantize(Decimal("0.01"))) if gross_margin is not None else None,
            "markup_percent": str(markup.quantize(Decimal("0.01"))) if markup is not None else None,
            "complete": valuation_complete,
            "missing_cost_stock_records": missing_cost_items,
            "missing_cost_units": str(missing_cost_units),
            "invalid_selling_price_stock_records": negative_price_items,
            "known_cost_value": _money_text(stock_cost),
            "priced_stock_projected_profit": _money_text(priced_retail - priced_cost),
        }

        return Response({
            "start_date": start_date.isoformat(),
            "end_date": end_date.isoformat(),
            "inventory_valuation": inventory_valuation,
            "summary": {
                "total_sales": _money_text(sales_total),
                "transaction_count": totals["transaction_count"],
                "cost_total": _money_text(cost_total) if cost_total is not None else None,
                "gross_profit": (
                    _money_text(sales_total - cost_total)
                    if cost_total is not None
                    else None
                ),
                "expense_total": _money_text(expense_total),
                "net_profit": (
                    _money_text(sales_total - cost_total - expense_total)
                    if cost_total is not None
                    else None
                ),
                "drawing_total": _money_text(drawing_total),
                "cash_sales_total": _money_text(cash_sales_total),
                "creditor_repayments": _money_text(repayment_total),
                "cash_balance_change": _money_text(
                    cash_sales_total + cash_repayments - expense_total - drawing_total
                    + manual_cash_in - manual_cash_out
                ),
                "profit_data_complete": profit_complete,
            },
            "branches": [
                {
                    "branch_id": str(row["branch_id"]),
                    "branch_name": row["branch__name"],
                    "total_sales": _money_text(row["total_sales"]),
                    "transaction_count": row["transaction_count"],
                }
                for row in branch_rows
            ],
            "tellers": [
                {
                    "user_id": row["cashier_id"],
                    "username": row["cashier__username"],
                    "total_sales": _money_text(row["total_sales"]),
                    "transaction_count": row["transaction_count"],
                }
                for row in teller_rows
            ],
            "products": products,
            "most_profitable_products": complete_products,
            "expenses_by_category": category_payload(CashOutCategory.Kind.EXPENSE),
            "drawings_by_category": category_payload(CashOutCategory.Kind.DRAWING),
            "sales_trend": sales_trend,
        })

    @staticmethod
    def _date_param(value, default, field_name):
        if value is None:
            return default, None
        try:
            return date.fromisoformat(value), None
        except ValueError:
            return None, f"{field_name} must use YYYY-MM-DD format."