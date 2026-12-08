# click_circuit
A Functional Multi_Shop Application

## POS stock and receipts

The POS shows up to two available products ranked by all-time units sold at
the current branch (excluding reversed sales). Search finds other products.
The POS refreshes the ranking every 30 seconds while open.
Products without a branch stock record are not sellable. Checkout permits
stock to fall to -2, but not below it; owners can see negative quantities
in product stock. Stock and rankings used offline are based on the last cached
catalogue and locally queued sales, and the server rechecks stock when syncing.
Concurrent offline sales on different devices can therefore require
reconciliation if the server rejects an oversale.

Creditor repayments print the cashier, customer, amount and signed remaining
balance when a printer is configured. Offline balances are estimates based on
cached account data and may change after synchronization.

Deploy the backend migration before the updated mobile app:
`python manage.py migrate`.

## Daily cash and business value

Daily cash accounts show each branch's cash sales less that day's expenses and
drawings, including transactions by all staff. Teller drill-downs show the
same calculation for each teller and retain cashbox and credit-sale details.
Past teller activity remains attributed to the branch where it occurred.

The owner overview's Business Value is a daily indicator, not total net worth:
current active-branch stock at cost + today's cash sales + today's cash
creditor repayments + net customer account balances - today's expenses and
drawings. Positive customer balances add value; overpayments subtract it.
It excludes opening cash, non-cash repayments, unrecorded debts and unsynced
transactions. The figure refreshes while the dashboard is open.

Stock values use current prices and quantities across active branches and
products; negative quantities count as zero. Potential gross profit is selling
value minus cost value, not realized profit. Cost-based totals show Incomplete
if any positive stock has no cost price.
