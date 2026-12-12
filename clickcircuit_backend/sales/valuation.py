from decimal import Decimal, ROUND_HALF_UP

from django.db.models import Sum
from django.utils import timezone

from creditors.models import (
    CreditorPayment,
    CreditTransaction,
    net_outstanding_balance,
)
from inventory.models import BranchStock


def _money(value):
    return str(value.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))


def business_valuation(shop):
    stock_cost = Decimal("0")
    stock_retail = Decimal("0")
    priced_cost = Decimal("0")
    priced_retail = Decimal("0")
    missing_cost_items = 0
    missing_cost_units = Decimal("0")
    stock_rows = 0
    stock_units = Decimal("0")
    invalid_prices = 0
    stocks = BranchStock.objects.filter(
        branch__shop=shop, product__shop=shop, quantity__gt=0,
    ).select_related("product")
    for stock in stocks.iterator():
        quantity = stock.quantity
        stock_rows += 1
        stock_units += quantity
        price = stock.product.standard_price
        cost = stock.product.cost_price
        if price is None or price < 0:
            invalid_prices += 1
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

    transactions = CreditTransaction.objects.filter(creditor__shop=shop)
    payments = CreditorPayment.objects.filter(creditor__shop=shop)
    net_creditors = net_outstanding_balance(transactions, payments)

    cost_complete = missing_cost_items == 0
    complete = cost_complete and invalid_prices == 0
    projected_profit = stock_retail - stock_cost if complete else None
    gross_margin = (
        projected_profit / stock_retail * 100
        if projected_profit is not None and stock_retail > 0 else None
    )
    markup = (
        projected_profit / stock_cost * 100
        if projected_profit is not None and stock_cost > 0 else None
    )
    return {
        "as_of": timezone.now().isoformat(),
        "scope": "all_branches",
        "stock_record_count": stock_rows,
        "units_on_hand": str(stock_units),
        "stock_cost_value": _money(stock_cost) if cost_complete else None,
        "stock_selling_value": _money(stock_retail) if invalid_prices == 0 else None,
        "stock_gross_profit": _money(projected_profit) if complete else None,
        "projected_gross_profit": _money(projected_profit) if complete else None,
        "gross_margin_percent": _money(gross_margin) if gross_margin is not None else None,
        "markup_percent": _money(markup) if markup is not None else None,
        "complete": complete,
        "stock_cost_complete": cost_complete,
        "missing_cost_stock_records": missing_cost_items,
        "missing_cost_units": str(missing_cost_units),
        "invalid_selling_price_stock_records": invalid_prices,
        "known_cost_value": _money(stock_cost),
        "priced_stock_projected_profit": _money(priced_retail - priced_cost),
        "creditor_net_balance": _money(net_creditors),
        "business_value": _money(stock_cost + net_creditors) if cost_complete else None,
    }
