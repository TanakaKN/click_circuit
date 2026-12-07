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
