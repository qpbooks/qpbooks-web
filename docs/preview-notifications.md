# Preview trade notification inbox

- The bell is available in the common PC/mobile header and My Page. The five mobile bottom-navigation items are unchanged.
- Notifications are generated atomically with test match, workflow, finance, and exception audit records. Failed or retried actions cannot independently insert alerts. Exception refund messages are produced by the finance event only.
- Buyer and seller receive transaction-appropriate text. Seller-only warnings, returns and settlements are not visible to buyers. Generic holds may accompany a more specific exception notice; they represent separate state changes.
- RLS protects a private table. Only authenticated, email-confirmed, registered members can use the list/read RPCs; verified identity and current preview trade participation are required. The API does not return other participant IDs, operator notes, tracking, postal data, payment amounts, or account-wide sanctions.
- List limit 20, descending ID keyset paging. IDs are strings to avoid JavaScript precision loss. Read-one is idempotent. Read-all uses the most recent loaded ID boundary; refresh after new events. Badge refreshes on focus, visibility and once per minute while the page is visible. The inbox only updates its list when opened, refreshed, filtered or marked read. No email, SMS, mobile push, billing or external transaction activity.
- Preview mode (?preview=1) uses synthetic examples in memory only.
- Migration applied: `20270101084408_preview_member_trade_notifications.sql`. No historical preview trades existed at migration time; no history backfill was necessary.
- Validation: server transaction-only lifecycle (full test photo metadata, inspection, shipping, finance, identity isolation, count, read idempotence, cursor and read boundary) and exception notifications (dispatch, warning reversal, refund, rejection and return) passed; fixtures rolled back. Existing member UI tests and notification VM DOM tests passed.
- Optional Chromium test `node tests/trade-notifications.ui.cjs` requires an installed Chromium. Local environment lacked a working executable; verify deployed preview in browser. Production live multi-account visual flow remains a launch verification task.
- Existing auth security advisor warning: leaked-password protection disabled. No new warning reported in post-migration checks. Review separately before launch.
