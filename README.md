# DewlitePOS

**Inventory, Sales & Business Management**

DewlitePOS is the existing multi-shop Django REST Framework backend and Flutter
mobile application, updated without changing its Android application ID or
replacing its current API architecture.

## Features

- Shop-wide business valuation using current stock at cost plus signed net
  customer balances. Cash, expenses, drawings, and projected profit are not
  included. The valuation is marked incomplete when positive stock has missing
  or invalid cost prices.
- Owner daily summaries and business reports use the same shop-wide valuation.
  An owner's branch filter scopes daily/report activity, not the valuation.
  Branch staff do not receive shop-wide valuation fields.
- Live, case-insensitive product-name search in product and teller stock
  management screens.
- Paginated, newest-first product stock movement history based on recorded
  movement rows and quantity-before/after data. Missing opening records are
  identified rather than fabricated.
- Audited full or partial creditor payment reversals. Original payments are
  retained; a cash refund is offset by a cash-out adjustment.
- Owner-configurable shop-wide operating hours, business timezone, and days.
  Existing staff tokens and API transactions are rejected outside those hours.
- Shop closure requests, owner cancellation while pending, and platform-admin
  approval or rejection. Approval closes the shop, disables operational access,
  and starts a 30-day hold before a backend-managed permanent deletion.
- Password-confirmed, owner-only shop reset. It removes operational data and
  other shop users while preserving the shop registration, branch records,
  owner   account, audit log, and an immutable reset audit entry. It resets sync and
  operating-hours settings and removes custom receipt presentation settings;
  branch status and licensing are retained.
- Android and Flutter visible branding uses DewlitePOS. The Android package
  name/application ID is unchanged.
- Sale and creditor payment receipt printing is optional and happens after the
  transaction, without connecting a printer during checkout. Up to five
  Bluetooth printers are saved locally, can be managed in printer settings,
  and are tried in last-successful order after login without delaying
  navigation.

### Bluetooth connection implementation approach

The mobile app retains `unified_esc_pos_printer`'s current receipt and device
APIs through a small, BSD-licensed in-repository fork. Version 3.4.0 passed a
timeout to Android Classic without enforcing it and completed iOS BLE
cancellation before CoreBluetooth confirmed teardown. The local fork closes
the active Android Classic socket and waits for its connection worker to exit.
Android BLE and iOS BLE hold timeout/cancellation results until native teardown
callbacks arrive, so the Dart reconnection loop does not start the next attempt
while the prior attempt is still active. The app supplies a five-second native
attempt timeout; operating-system scheduling and teardown callbacks can extend
wall-clock time beyond five seconds.

The alternative `flutter_esc_pos_bluetooth_universal` 1.0.0 package was
evaluated, but it is a recent, breaking API replacement and its published
documentation does not establish the timeout-cancellation guarantees required
for this retry policy. This app therefore keeps its tested receipt formatting
and printer APIs rather than migrating printing. Bluetooth Classic printers
are not supported on iOS by Apple's public APIs; iOS reconnection is limited
to BLE printers. OS permission prompts and scheduling can take additional
time. If the OS does not confirm cancellation, the app waits rather than
starting an overlapping attempt. Background reconnection while the app is
terminated is not assumed; reconnection runs after login and when the app
resumes.

## API changes

Existing API response fields and routes are preserved. New fields on the
existing shop sync-settings response are additive:

- `GET/PATCH /api/shops/owners/sync-settings/` includes
  `operating_hours_enabled`, `opening_time`, `closing_time`, `operating_days`
  (Monday is `0`, Sunday is `6`), and `business_timezone` (IANA timezone).
  PATCH remains shopowner-only. Hours apply to every branch in that shop.
- `GET/POST/PATCH /api/shops/owners/closure-request/` lets an owner view,
  submit, or cancel a pending closure request. POST requires a reason; PATCH
  uses `{"action":"cancel"}`.
- `GET /api/shops/admin/closure-requests/` and
  `POST /api/shops/admin/closure-requests/<request-id>/decision/` provide
  platform-admin review. A decision is `approved` or `rejected`, with an
  optional reason.
- `POST /api/shops/admin/closure-requests/<request-id>/permanent-delete/`
  is an authorized, server-checked deletion operation after the verified hold.
  It and the scheduled command share the same transactional deletion process.
- `POST /api/shops/owners/reset/` requires the current password, a unique
  `request_id`, and confirmation text `RESET <shop-code>`.
- `GET /api/inventory/products/<product-id>/stock-history/` returns
  branch-permission-scoped, paginated actual stock movements.
- `POST /api/creditors/payments/<payment-id>/reverse/` creates an audited
  partial or full reversal; it does not delete or rewrite the original payment.

## Financial and audit behavior

Creditor balances add credit sales, debt increases, and creditor stock
transfers; they subtract credit reductions, sale returns, and only the
unreversed portion of payments. Overpayments remain negative balances and
reduce the net customer-balance component of business value.

Stock is counted from current positive branch quantities for products owned by
the shop, not by summing movements. This prevents transfer double-counting.
History lists only actual movement records; when a starting balance cannot be
verified, the response and screen identify that limitation.

Reversal, closure-request, and reset actions retain audit metadata. Permanent
shop deletion removes identifying shop-scoped audit and archive records and
stores only a request-ID/deletion-time tombstone for idempotent retries.
Owner/staff accounts are deleted only when no remaining records reference
them; shared accounts and other shops' data are preserved. Reset is atomic.
If a shop user is still referenced by a protected record outside the reset
scope, the reset is rolled back and returns a conflict rather than touching
another shop's records. Applicable legal-retention requirements must be
reviewed before enabling permanent deletion; this workflow does not establish
legal compliance for a particular jurisdiction.

## Shop closure and operating hours

Pending closure requests do not block operations and can be cancelled by the
owner. Rejection leaves the shop active. Approval marks the shop closed,
revokes staff tokens, and rejects subsequent owner/staff operational requests.
The owner may still read the closure-request status using the existing token.
Approved requests may be restored before their scheduled deletion deadline.
Legacy approvals without a verified deadline are never eligible for automatic
deletion. The permanent-delete endpoint and the managed command reject those
requests and any request whose 30-day hold has not elapsed.

Permanent deletion is disabled by default with
`SHOP_PERMANENT_DELETION_ENABLED=false`. The legal retention policy has not
been approved, so leave this setting unset/false in production. Do not enable
the feature or schedule irreversible production deletion until the policy has
been reviewed and approved for the applicable jurisdiction.

The management command is the deletion worker; it is not a scheduler. It can
catch up any number of overdue requests over repeated runs, while processing
no more than its configured batch limit per invocation. Each request is
revalidated in the atomic permanent-deletion workflow. Failed requests retain
only operational retry metadata on the still-existing closure request and are
rotated behind requests with fewer prior failures. Successful deletion retains
only the opaque request-ID/time tombstone.

For local or isolated staging verification, run from `clickcircuit_backend`:

```powershell
python manage.py purge_due_shop_closures --dry-run
python manage.py purge_due_shop_closures --limit 100
```

The command selects only approved requests with a non-null
`scheduled_deletion_at` no later than Django server time. It excludes restored,
rejected, cancelled, and legacy requests without a verified deadline. A
failure rolls back that shop, is recorded with a safe category and attempt
time, and does not stop other selected requests from being attempted. The
command exits nonzero if any request needs review. Its summary reports
`Eligible` (the total matching the due filter), `selected` (the current
`--limit` batch), `processed`, `deleted`, `already_deleted`, `skipped`, and
`failed`. For example, `Eligible=235 selected=100` means 235 approved overdue
requests were found and 100 were selected in that run. `--dry-run` reports the
same eligible and selected counts, with `processed` and all outcome counts set
to zero. Logs contain opaque request IDs and failure categories, not exception
messages or shop/user details. Rerunning is safe: committed deletions are
recognized through the unique tombstone, and failed due requests remain
eligible for later attempts.
SQLite does not provide effective row-level `select_for_update` locking. The
deletion still uses an atomic transaction and a unique tombstone; SQLite lock
contention is retried up to three times. If contention persists, the manual
endpoint returns a temporary failure or the command records a failed attempt
and exits nonzero, leaving the request available for a later safe retry.

### PythonAnywhere scheduled task

PythonAnywhere Scheduled Tasks are configured outside this repository. The
following procedure is a deployment template only; no task has been created
or verified.

1. First validate the command on an isolated staging database. Keep
   `SHOP_PERMANENT_DELETION_ENABLED=false` in production until formal approval
   of the applicable data-retention policy.
2. In the PythonAnywhere Web tab, identify the web app's configured virtual
   environment, project settings module, environment variables, and deployed
   `clickcircuit_backend` directory. Use the same virtual environment and
   settings/database configuration for the scheduled task; do not copy a
   development database or secrets into the task command.
3. After formal policy approval and an explicit deployment decision, add a
   PythonAnywhere Scheduled Task using the deployed virtualenv Python and
   project working directory. Use placeholders for the account-specific
   values:

    ```text
    cd /home/<user>/<repo>/clickcircuit_backend && /home/<user>/.virtualenvs/<venv>/bin/python manage.py purge_due_shop_closures --limit 100 >> /home/<user>/logs/purge_due_shop_closures.log 2>&1
    ```

   Ensure the log directory exists and is writable by the task user. The
   redirection captures both standard output and standard error; also inspect
   the task's own output and exit status in the PythonAnywhere interface.
4. Prefer an hourly schedule when the account offers it. If only daily
   execution is available, use the most frequent supported schedule. This
   process does not promise deletion at the exact deadline: a request is
   processed on the first successful scheduled run after its deadline.
5. To verify the task uses the web app's environment, run this read-only
   settings inspection with the task's exact interpreter and working
   directory, then compare the Python executable, project base directory,
   database engine/name, and deletion feature-gate value with the web app's
   configuration. Do not print or paste secrets:

    ```text
    /home/<user>/.virtualenvs/<venv>/bin/python manage.py shell -c "import sys; from pathlib import Path; from django.conf import settings; print('python:', sys.executable); print('base_dir:', settings.BASE_DIR); print('database_engine:', settings.DATABASES['default']['ENGINE']); print('database_name:', Path(settings.DATABASES['default']['NAME']).resolve()); print('permanent_deletion_enabled:', settings.SHOP_PERMANENT_DELETION_ENABLED)"
    ```

6. Inspect the captured log and task exit status after each run. A nonzero
   status indicates a gate/configuration error or one or more request
   failures; use the opaque request ID and category in the log to investigate
   the application/database issue. Rerun the same command after resolving
   transient failures. The batch limit is applied on every run, and overdue
   work is caught up over subsequent runs. `--dry-run` reports the total
   eligible count and the selected batch without deleting data.
7. To disable automatic execution, disable/remove the Scheduled Task in the
   PythonAnywhere Tasks interface and set the deployment feature gate to
   false. Verify both steps; setting the gate false makes the command refuse
   deletion even if a task is still enabled.

Review the
[PythonAnywhere Scheduled Tasks documentation](https://help.pythonanywhere.com/pages/ScheduledTasks)
for account-specific schedule options. **The management command does not
automatically create or activate a PythonAnywhere Scheduled Task.** No
scheduler is installed or running by this repository, and no production
environment or PythonAnywhere task was accessed or configured.

### Permanent-deletion backups and retention

The retained tombstone is only an idempotency marker; it cannot restore
permanently deleted shop data. Permanent deletion affects the live database
transactionally but does not erase operational backups. Older backups may
therefore still contain identifying shop data after it has been deleted from
the live database. Define and approve a backup retention and expiry policy for
the applicable requirements before enabling permanent deletion; no legal
retention period is prescribed here. Do not automatically purge backups as
part of shop deletion. Rehearse backup restoration only in a disposable,
isolated environment, and verify that the process does not overwrite the live
database. Keep the production deletion feature gate disabled until the
retention policy and recovery implications have been formally approved.

Operating hours are shop-wide because settings and shop ownership are currently
stored at the `Shop` level, not per branch. The backend evaluates local time
using the configured business timezone, supports overnight schedules, and
checks staff access. Shopowners retain access to permitted settings and
administrative functions, but queued transactions still require the shop to be
open. For hours-restricted shops, the server checks its own current time before
processing a queued transaction. Closed-shop sync attempts return a deferred
response; the mobile client retains the event and retries it later. The
device's claimed creation time and the server's acceptance time are stored
separately. The claimed time is not used to authorize synchronization and is
not represented as a verified transaction time. Previously recorded
transactions are not backfilled with invented acceptance times; those fields
remain unknown for historical rows. Daily summaries, business reports, and
cash-position calculations use verified server acceptance time; where a
server-created `created_at` fallback is available it is explicitly marked as
incomplete. Client-claimed `occurred_at` values are never used as trusted
report ordering. Historical cash counts or cash adjustments without verified
acceptance times are excluded from cash-position math and cause the affected
position to be reported as incomplete/unavailable. APIs preserve legacy
`created_at`/`occurred_at` fields and expose the claimed time, acceptance time,
and timestamp source separately where history is shown. Mobile retry work is
persisted where the platform scheduler is available; operating systems may
delay background execution, but queued events remain stored until a successful
response.

Repayment reports preserve the legacy gross `creditor_repayments` value and
also expose reversal totals and net repayments. Cash repayment reversals are
reported separately and remain reflected in cash-balance changes.

## Migrations

The current upgrade adds:

- `creditors.0006_creditorpaymentreversal`
- `creditors.0007_creditorpayment_client_created_at_and_more`
- `creditors.0008_credittransaction_client_created_at_and_more`
- `inventory.0008_stockmovement_client_created_at_and_more`
- `sales.0008_cashadjustment_client_created_at_and_more`
- `shops.0009_shop_business_timezone_shop_closing_time_and_more`
- `shops.0010_deletedshoparchive_closure_request_id_and_more`
- `shops.0011_shopclosure_deletion_attempt_state`

These are schema additions for creditor reversals, transaction timestamp
metadata, shop operating-hour/timezone configuration, and closure lifecycle
metadata. The timestamp additions are nullable and do not fabricate verified
acceptance times for historical rows. The lifecycle migration preserves prior
records and derives legacy lifecycle events only from existing audit data; it
does not invent a 30-day deadline for legacy approvals. No migration is needed
for the managed deletion command or the stricter reporting policy.

The stock-history endpoint does not require a schema migration.

## Development checks

From `clickcircuit_backend`:

```powershell
python manage.py check
python manage.py makemigrations --check --dry-run
python manage.py test --settings=config.test_sqlite_file_settings
```

From `clickcircuit_mobile`:

```powershell
flutter analyze
flutter test
```

## Safe PythonAnywhere deployment

Deployment target supplied for this release (not independently verified):
project directory `/home/clickcircuit/click_circuit/clickcircuit_backend`,
public URL `https://clickcircuit.pythonanywhere.com/`. Use the Web app's
existing virtual environment; its path was not supplied, so replace
`<existing-venv>` below with the configured path. Do not copy local settings,
databases, signing files, or secrets to the server.

1. Deploy the reviewed code to the intended release branch. In the PythonAnywhere
   Bash console, activate the existing Web app virtual environment and enter
   the project directory:

   ```text
   source /home/clickcircuit/.virtualenvs/<existing-venv>/bin/activate
   cd /home/clickcircuit/click_circuit/clickcircuit_backend
   ```

   Preserve the production `config/settings.py` customizations, including
   `ActiveRoleTokenAuthentication`, the custom API exception handler, and
   `STATIC_ROOT`; do not replace that file with local development settings.
2. Before schema changes, ensure a private backup directory exists outside the
   repository. Replace `<private-backup-dir>` below with that directory's
   absolute path, then create and verify a timestamped SQLite backup using the
   database path from the active Django settings:

   ```text
   python manage.py shell -c "from datetime import datetime; import sqlite3; from django.conf import settings; src=sqlite3.connect(settings.DATABASES['default']['NAME']); path='/home/clickcircuit/<private-backup-dir>/clickcircuit-'+datetime.now().strftime('%Y%m%d-%H%M%S')+'.sqlite3'; dst=sqlite3.connect(path); src.backup(dst); result=dst.execute('PRAGMA integrity_check').fetchone()[0]; dst.close(); src.close(); assert result == 'ok', result; print('Verified backup:', path)"
   ```

   Retain the backup under the approved retention policy. Never point
   development tests at production.
3. Confirm production environment variables are set safely (`DJANGO_SECRET_KEY`
   is non-empty, `DJANGO_DEBUG` is false, and `DJANGO_ALLOWED_HOSTS` includes
   the production hostname). Check the migration plan before applying it:

   ```text
   python manage.py check
   python manage.py migrate --plan
   ```

   Confirm the plan contains only reviewed migrations.
4. During an approved maintenance window, apply migrations:

   ```text
   python manage.py migrate
   ```

5. Verify the existing production `STATIC_ROOT` is configured, then collect
   static files:

   ```text
   python manage.py collectstatic --noinput
   ```

6. Reload the web app from the PythonAnywhere Web tab. Smoke-test login and
   authenticated shop settings, reports, and stock history at
   `https://clickcircuit.pythonanywhere.com/`; review application and server
   logs. Do not create real sales or perform destructive tests in production.
   Keep the database backup until the release is confirmed healthy.
7. The Android debug build is a compilation check only. Before distributing an
   Android production release, choose the permanent application ID and
   configure release signing using externally managed signing material. Do
   not ship the current debug-signed release configuration or commit keystore
   credentials.

Do not invoke the shop-reset API as part of deployment or testing against
production data.
