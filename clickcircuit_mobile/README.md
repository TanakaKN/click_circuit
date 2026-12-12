# DewlitePOS mobile app

**Inventory, Sales & Business Management**

The Flutter client stores offline transactions in a local Isar database. Events
remain queued after network failures or a `sync_deferred_shop_closed` response
and are removed only after the server confirms success. Retrying an event reuses
its original event ID and payload; the device's `client_created_at` is a claim,
not proof of when the transaction occurred.

Automatic synchronization uses foreground timers and, where supported, the
platform background-task scheduler. Mobile operating systems may delay or stop
background work because of battery, network, app-standby, or scheduling
policies. Configured intervals are therefore best-effort, not delivery
deadlines. Manual synchronization is available when the selected policy is
manual; users can also reopen the app to resume pending events.

For general Flutter setup and development guidance, see the
[Flutter documentation](https://docs.flutter.dev/).
