# WackySmart change log

A record of every change made to the WackySmart app (Flutter), database (Supabase SQL)
and forecasting (Python), newest at the bottom. Add a new entry for every change.

Project: C:\Users\ACER\StudioProjects\Final1 (package `final1`)
Database: https://hsrsuuyqqtyqeutcvorp.supabase.co

## SQL files: run in this order, once each

| # | File | What it does | Status |
|---|------|--------------|--------|
| 1 | supabase/01_wackysmart_update.sql | Guards, server functions, payments, views, forecast tables | Run (2026-12-06) |
| 2 | supabase/02_walk_in_confirmation.sql | Walk-in: driver records, admin confirms, locked | Run (found in database 2026-12-08) |
| 3 | supabase/03_notifications_and_fixes.sql | Admin notifications + cancel-order fix | Run (found in database 2026-12-08) |
| 4 | supabase/04_forecast_history.sql | daily_gallons, daily_area_gallons, forecast_history, forecast_runs | Run (found in database 2026-12-08) |
| 5 | supabase/05_hotfix_profiles_and_cancel.sql | HOTFIX: profiles.updated_at + cancel-order status rule | Run now |
| 6 | supabase/06_fix_complete_delivery_total.sql | HOTFIX: driver Complete Delivery "non-DEFAULT value into total_amount" | Run (2026-12-07) |
| 7 | supabase/07_fix_complete_delivery_batch_status.sql | HOTFIX: Complete Delivery batch_status check | Run (2026-12-07) |
| 8 | supabase/08_lock_account_name.sql | Account name can no longer be changed after registration (phone still can) | Run (2026-12-07) |
| 9 | supabase/09_fix_complete_delivery_source_type.sql | HOTFIX: Complete Delivery source_type check | Run (2026-12-07) |
| 10 | supabase/10_qr_remittance.sql | QR cash remittance: remittance_requests + start/lookup/confirm_remittance (needs 02 first) | Run (found in database 2026-12-08) |
| 11 | supabase/11_driver_remittance_module.sql | Direct deliveries, offline-safe walk-ins (client_id), driver notifications, remittance totals by type (needs 10 first) | Run (found in database 2026-12-08) |
| 12 | supabase/12_sales_report_and_qr_only.sql | One sales report (view sales_report), sale type in daily_sales (source), cash received only by QR, damaged gallons for direct-order customers (needs 02, 10, 11 first) | Run (found in database 2026-12-09) |
| 13 | supabase/13_model_backtest_days.sql | Table model_backtest: every model's day-by-day test prediction from Nov 3, 2026 | Run (found in database 2026-12-09) |
| 14 | supabase/14_customer_unpaid_notifications.sql | Customer "Unpaid" notification when an order is delivered but not paid (table customer_notifications + triggers) | Not yet run |

Data only (not a migration): gallon_logs_dec04_dec06_SIMULATED.sql, 93 made-up rows for
Dec 4-6, 2026. Not real sales. Remove or label before using results in the thesis.

---

## 2026-12-06

### 1. Full app update (fixes + cleanup)
- Database: prices, order creation, delivery completion, payments and cancellations go through
  server functions (create_order, cancel_my_order, update_my_profile, complete_delivery,
  record_payment, submit_today_batch). Customers and drivers can no longer change roles or prices.
- One set of order statuses: pending, assigned, in_transit, delivered, cancelled.
- Delivery fee by town (per gallon): Tungawan ₱5, R.T. Lim ₱10, Ipil ₱15. Water ₱20/gal.
- Each delivery recorded as a sale only once; `daily_sales` view = one source for charts + model.
- Payments module wired in: driver Collections, admin Payments & Remittances, Transactions
  Ledger, Walk-in, Damaged Gallons, Customers.
- Delivery Schedule uses the Python rules (300-gal target; tier 1 = 3+ orders and 3+ days,
  tier 2 = 3+ days, tier 3 = rest; then 3-day forecast, then days waiting).
- Removed: duplicate en-route, driver self-assign, old manual-sale, extra logout and theme files.
- Files: most of lib/, supabase/01_wackysmart_update.sql, forecasting/wacky_forecast.py,
  pubspec.yaml, CHANGES.md.

### 2. Order assignment fix
- Delivery Requests now assigns orders with a direct update (admin-only rule added) instead of
  the missing `admin_assign_orders` function.
- Files: lib/screens/admin/delivery_requests_screen.dart, supabase/01 (admin policy).

### 3. Forecast server and nightly run
- forecasting/server.py (FastAPI, GET /forecast, API key + admin sign-in check),
  forecasting/requirements.txt, .github/workflows/nightly-forecast.yml (11 PM daily).
- Not yet deployed to Render.

### 4. Unit tests
- test/widget_test.dart: areas, town fees, phone validation, formatting.

### 5. Analyzer clean-up
- `flutter analyze`: 0 errors. 11 info items fixed (doc comments, library names,
  `anonKey` -> `publishableKey`, unused import). One left in the user's login_screen.dart line 5.

### 6. Station location
- 7.5995716, 122.4237811 set in the app maps (saved locations, driver route, admin map) and
  in wacky_forecast.py (weather).

### 7. "Water / Fresh" redesign
- New theme: brand blue kept, Plus Jakarta Sans (google_fonts), wave-edged top bars,
  rounded buttons and cards, status colors. Customer home rebuilt (live order card with progress).
- Files: lib/theme/app_colors.dart, app_theme.dart, lib/widgets/wave_header.dart,
  reminder_notification_card.dart, customer_home_screen.dart, order_history_screen.dart,
  transactions_ledger_screen.dart, delivery_schedule_screen.dart, pubspec.yaml.
- Mockup: https://claude.ai/artifact/4HNHtGNjKJwktPEFL5ZDP8

### 8. Weekly and 30-day forecast cards
- Forecast screen shows next 7 days, weeks 2-4 and next 30 days with low-high range.
- Files: lib/services/forecast_service.dart, lib/screens/admin/forecast_period_cards.dart.

### 9. Simulated gallon logs (data)
- 93 made-up rows for Dec 4-6, 2026 (309 / 248 / 180 gal) as CSV and SQL. "[SIM]" marker
  removed from names on request. Delete with:
  `delete from public.gallon_logs where log_date::date between date '2026-12-04' and date '2026-12-06';`

### 10. handoff.md
- Rewritten to match the real state of the project (for continuing in a new chat).

---

## 2026-12-07

### 11. Walk-in confirmation + "Pick a day" filter
- Walk-in sales: only drivers record them; server sets Expected (gallons × price); driver enters
  Collected. Admin can no longer add walk-ins: Admin › Walk-in Sales shows Expected / Collected /
  Remitted with a Confirm button (and "Confirm all that match"). Confirmed = locked; walk-ins
  can never be edited or deleted.
- Date filter gained "Pick a day" (full record of one day) on every records screen.
  Admin Sales Records "Today" tab became "By day" with ◀ date ▶.
- Files: supabase/02_walk_in_confirmation.sql, lib/screens/payments/walk_in_screen.dart,
  date_range_filter_bar.dart, admin_drawer.dart, daily_transactions_screen.dart,
  admin_emergency_reports_screen.dart, driver_history_tab.dart,
  driver_transaction_records_tab.dart, order_history_screen.dart.

### 12. Five forecasting models
- wacky_forecast.py trains LSTM, LightGBM, XGBoost, ARIMA and Linear Regression, plus a
  7-day-average baseline (scores only). `--primary` accepts any of the five. New: statsmodels.
- Admin › Forecast is one tab per model (★ = primary) with forecasts, chart (300 target line),
  delivery plan by barangay, accuracy vs baseline, live accuracy and history.
- Test on real history (hold-out Oct 1 - Nov 29, 2026, no weather), WAPE:
  Linear 37.2% · XGBoost 38.0% · LightGBM 38.1% · ARIMA 38.3% · baseline 40.8%. LSTM not tested yet.
- Files: forecasting/wacky_forecast.py, requirements.txt, server.py,
  lib/screens/admin/model_forecast_screen.dart, admin_home_screen.dart,
  lib/services/forecast_service.dart.

### 13. Admin notifications, barangay filter, two fixes
- FIX: cancelling an order failed ("delivery_requests_status_check"): old status rule removed.
- FIX: delivered orders showed ₱0.00 in the customer's Order History.
- Admin notifications for new orders, cancellations, deliveries, submitted driver records,
  walk-in sales, emergency reports and damaged gallons: Android notification, bell with unread
  count, menu item, list with Date / Barangay / Type filters. Needs Android setup (CHANGES.md).
- Barangay filter added next to the date filter on the main records screens.
- Files: supabase/03_notifications_and_fixes.sql, lib/services/admin_notification_service.dart,
  lib/screens/admin/admin_notifications_screen.dart, lib/screens/payments/barangay_filter.dart,
  admin_dashboard_tab.dart, admin_drawer.dart, admin_home_screen.dart, main.dart,
  daily_transactions_screen.dart, walk_in_screen.dart, driver_history_tab.dart,
  driver_transaction_records_tab.dart, order_history_screen.dart, pubspec.yaml, CHANGES.md.

### 14. This change log
- CHANGE_LOG.md created. Every future change gets an entry here.

### 15. CLAUDE.md for Claude Code
- CLAUDE.md added at the project root: project summary, rules (log every change, new numbered
  SQL files, run flutter analyze, never ship secret keys), business rules, schema, commands.

## 2026-12-07 (continued)

### 16. train_forecast.py: all 5 models in one script
- New forecasting/train_forecast.py trains LSTM, LightGBM, XGBoost, ARIMA and Linear Regression,
  plus the 7-day baseline, prints a ranking by WAPE (and whether each beats the baseline), and
  saves to forecast_history + forecast_runs (read by the 6-tab Demand Forecast screen) and to
  forecasts + model_metrics (read by the app's other screens). Model code shared with
  wacky_forecast.py, so both give the same numbers.
- New supabase/04_forecast_history.sql: views daily_gallons and daily_area_gallons (from
  daily_sales: deliveries, walk-ins and gallon logs), tables forecast_history and forecast_runs.
- Test on real history (no weather): Linear 37.2% · XGBoost 38.0% · LightGBM 38.1% ·
  ARIMA 38.3% · baseline 40.8% WAPE. LSTM skipped here (no TensorFlow).

### 17. Hotfix: driver phone, add driver, cancel order
- Errors seen on the phone: "record "new" has no field "updated_at"" (driver phone edit/delete,
  admin driver edit, likely Add driver) and "violates check constraint
  delivery_requests_status_check" (customer Cancel Order).
- New supabase/05_hotfix_profiles_and_cancel.sql: adds profiles.updated_at (and
  delivery_requests.updated_at) for the existing updated_at triggers; removes the old status rule.
- supabase/03 made independent of 02 (walk-in notification reads collected_amount safely).

### 18. Customer screens in English / Tagalog / Bisaya
- Every customer screen now follows the language picked in Settings: home, order water, order
  success, order history, saved locations, household info, next-order estimate, prediction,
  profile, settings (incl. Terms, Privacy and About texts), plus the shared refill reminder,
  announcement banner, logout dialog, status pills, form error messages, month names and
  "gallon/gallons". Switching language redraws every open screen at once.
- New lib/services/translations.dart: tr('English text', [args]) with 262 phrases in Tagalog and
  Bisaya. Text without a translation shows in English. Driver and admin screens stay English.
- Files: lib/services/translations.dart, lib/main.dart, all lib/screens/customer/*.dart,
  lib/widgets/announcement_banner.dart, reminder_notification_card.dart, logout_confirm.dart,
  wave_header.dart, lib/utils/validators.dart, lib/utils/format.dart, test/widget_test.dart.

### 19. Forecast screen: all 5 models equal (no primary)
- Admin › Forecast no longer marks or opens a "primary" model: LSTM, LightGBM, XGBoost, ARIMA and
  Linear Regression each show their own forecast, weekly totals (next 7 days, weeks 2-4) and
  30-day total, delivery plan by barangay (the model's own forecast × each barangay's share of
  the last 28 days of deliveries), accuracy vs baseline and history.
- wacky_forecast.py and train_forecast.py now forecast 30 days ahead for every model.
- `--primary` only chooses which model feeds the Dashboard numbers and the Delivery Schedule.
- Files: lib/screens/admin/model_forecast_screen.dart, forecasting/wacky_forecast.py,
  forecasting/train_forecast.py.

## 2026-12-07 (second laptop)

### 20. Hotfix: Complete Delivery and admin sale edit (total_amount)
- Error on the phone: "cannot insert a non-DEFAULT value into column total_amount" when a driver
  completes a delivery. In the live database customer_transactions.total_amount is a generated
  column. New supabase/06_fix_complete_delivery_total.sql: complete_delivery now skips generated
  columns when saving the sale. Admin › Sales Records edit no longer sends total_amount.
- Walk-in error "collected_amount does not exist" = supabase/02 not run yet (no code change).
- Files: supabase/06_fix_complete_delivery_total.sql, lib/screens/admin/daily_transactions_screen.dart.

### 21. Hotfix: Complete Delivery batch_status check
- After 06, Complete Delivery failed with "violates check constraint
  customer_transactions_batch_status_check": the live table does not allow 'ready_to_submit'.
  New supabase/07_fix_complete_delivery_batch_status.sql: complete_delivery no longer sets
  batch_status (table default used; app only checks for 'submitted').
### 22. Hotfix: remove customer_transactions_batch_status_check
- Same error after 07. New supabase/08_drop_batch_status_check.sql drops the check rule
  (app only checks batch_status = 'submitted'). Run 07 first if not run, then 08.

### 22. Hotfix: remove customer_transactions_batch_status_check
- Same error after 07. New supabase/08_drop_batch_status_check.sql drops the check rule
  (app only checks batch_status = 'submitted'). Run 07 first if not run, then 08.

### 22. Registration terms, simpler customer home/profile, admin fixes
- Registration: Terms and Conditions text (already in the ID step) kept; checkbox now reads
  "I have read and agree to the Terms and Conditions and the Data Privacy Notice."
  Registration still cannot finish until it is ticked.
- Customer Home: removed the Delivery Locations and Household Info cards (they are in Profile).
  The big "Order water" button and the refill reminder now open the Order tab instead of a
  second copy of the order page.
- Customer Profile: Contact Number tile removed (it is in Settings). Settings: Account Name is
  read-only; the edit dialog only changes the phone number.
- supabase/08_lock_account_name.sql: update_my_profile ignores the name, so it cannot be
  changed through the server either.
- Admin › Assign Deliveries: orders cancelled today now show in a red "Cancelled today" card
  with a CANCELLED tag and the reason, instead of silently disappearing.
- Admin › Sales / Reports: new Driver column in each day's table; each driver group header
  lists the barangays that driver delivered to.
- Admin Dashboard: removed the orange announcement icon in the top bar (the big Announcement
  banner on the dashboard and the drawer item remain).
- Files: lib/screens/auth/register_screen.dart, lib/screens/customer/customer_home_screen.dart,
  customer_profile_screen.dart, settings_screen.dart, lib/screens/admin/admin_dashboard_tab.dart,
  delivery_requests_screen.dart, daily_transactions_screen.dart, supabase/08_lock_account_name.sql.
- SQL to run: supabase/08_lock_account_name.sql.

### 23. Hotfix: remove old text-value rules on customer_transactions
- After 08: "violates check constraint customer_transactions_source_type_check".
  New supabase/09_drop_text_checks_customer_transactions.sql drops the "only these words" rules
  on source_type, payment_method, status, water_type, order_type, batch_status (number rules kept).

### 23. Hotfix: Complete Delivery source_type check
- After 07, Complete Delivery failed with "violates check constraint
  customer_transactions_source_type_check": the live table does not allow 'assigned_delivery'.
  New supabase/09_fix_complete_delivery_source_type.sql rebuilds that rule to allow
  'assigned_delivery', 'delivery', 'walk_in' and every value already in the table.
- SQL to run: supabase/09_fix_complete_delivery_source_type.sql (needs 07 run first).

## 2026-12-08

### 24. QR cash remittance (driver -> admin) + walk-in cashier checkout
- **QR remittance.** Driver taps *Remit cash (QR)* (driver menu, Collections, or Walk-in screen).
  The server adds up the cash the driver holds: delivery cash not yet remitted (payments minus
  remittances) + walk-in sales not yet confirmed, and makes a one-time 10-character code
  (valid 15 minutes) shown as a QR. Admin taps *Scan Remittance QR* (drawer, Payments, Walk-in
  Sales), scans it (or types the code), sees the driver, amounts and walk-in list, enters the cash
  counted and confirms. In one locked step the server confirms the walk-ins in the bundle (oldest
  first), records the rest as one `remittances` row (delivery cash) and marks the code as used.
  The driver's screen turns green by itself (checks every 3 seconds).
- Safety: a code works once and expires; only the admin can confirm; the code cannot be read
  from the table (column hidden), so the admin must scan the driver's phone; nothing is edited or
  deleted afterwards. Short cash: walk-ins are paid first, the missing part stays on the driver's
  "to hand over" balance; a reason is required when the amount differs.
  The old manual *Receive* button and per-sale *Confirm* in Walk-in Sales still work.
- **Walk-in cashier checkout** (driver): big gallons counter with − / + and quick 1-2-3-4-5-10
  buttons, live total, *Cash given* buttons (Exact, ₱50, ₱100, ₱200, ₱500, ₱1000, Other), change
  shown in green (or SHORT in orange), place remembered from the last sale, time = now unless
  changed, customer name optional. One big *Charge* button; the screen resets for the next customer
  and shows "GIVE CHANGE ₱..". A "Today" bar shows sales, gallons, cash and what is not yet
  remitted, with a Remit button. Paid-in-full sales let the server set the amount (its own price).
- New packages: qr_flutter (show QR), mobile_scanner (scan). iOS camera text added to Info.plist;
  Android CAMERA permission was already there.
- Files: supabase/10_qr_remittance.sql, lib/screens/payments/remittance_code.dart,
  remit_cash_screen.dart, scan_remittance_screen.dart, walk_in_screen.dart,
  driver_collections_screen.dart, admin_payments_screen.dart, lib/screens/admin/admin_drawer.dart,
  lib/screens/driver/driver_home_screen.dart, test/widget_test.dart, pubspec.yaml,
  ios/Runner/Info.plist.
- SQL to run: supabase/10_qr_remittance.sql (run 02 first if not yet run; the file stops with a
  message if 02 is missing).
- Checks: `flutter analyze` no new issues (8 older info notes in other files); `flutter test` 20/20.

### 25. Review fixes for QR remittance and walk-in checkout
- FIX (money): short cash no longer locks walk-ins with ₱0 remitted. confirm_remittance now
  confirms only walk-in sales the cash FULLY covers (oldest first); the others stay waiting for
  the next remittance, so the missing cash stays owed. The admin sees how many are still waiting.
- FIX: lookup_remittance shows the delivery cash the driver owes NOW (if the admin used the manual
  "Receive" button after the QR was made, it is no longer counted twice).
- FIX: the driver's 15-minute countdown uses the seconds left from the server, not the phone
  clock (a phone with the wrong time showed the code as expired, or too long).
- FIX: the admin can scan the same QR again after closing the sheet (scanner ignored repeats).
- FIX: pointing at a non-WackySmart QR no longer floods the screen with error messages.
- FIX: walk-in "Other" gallons accepts half gallons (0.5 was changed to 1).
- FIX: walk-in "not yet remitted" now counts unconfirmed sales from earlier days too, so the
  Remit button does not disappear when yesterday's cash was not handed over.
- Files: supabase/10_qr_remittance.sql (not yet run, so corrected in place; safe to run again),
  lib/screens/payments/remit_cash_screen.dart, scan_remittance_screen.dart, walk_in_screen.dart.
- SQL to run: supabase/10_qr_remittance.sql (same file as #24; if you already ran it, run it again).
- Checks: `flutter analyze` no new issues; `flutter test` 20/20.

### 26. Driver remittance module, direct deliveries, screen stays on, driver notification, offline walk-ins
- **My Remittance** (driver menu, new screen, separate from the delivery list): one place for all
  the driver's cash. Big "CASH TO REMIT" total split into App orders / Direct deliveries / Walk-in,
  and one "Remit ₱X with QR" button for the full total. List of every delivery and sale with its
  state (Unpaid, In hand, To remit, Not sent, Remitted), filter by type, "only not yet remitted"
  switch, "Payment received" button on unpaid app orders, and past QR remittances.
  App-order cash: the oldest payments count as remitted first (same totals as the admin's
  Payments screen). Replaces the old driver Collections screen (removed).
- **Direct deliveries** (delivered without an app order): new "Direct delivery" mode in the
  checkout (driver menu, My Remittance). Server price = gallons × (water ₱20 + the town's
  delivery fee). Saved in walk_in_sales with sale_type = 'direct_delivery', confirmed and remitted
  like walk-ins, shown as "Direct delivery" to the admin (Walk-in & Direct Sales, QR scan sheet,
  ledger, notifications).
  THESIS NOTE: daily_sales now counts direct deliveries as channel 'delivery' (they are delivery
  demand in a barangay), so they feed the forecast, the per-barangay plan and "last delivery".
- **Screen stays on** while the QR is shown (wakelock_plus); it may sleep again once confirmed,
  expired, or there is nothing to remit.
- **Driver notification instead of checking every 3 seconds**: when the admin confirms, the
  database writes driver_notifications; the app receives it instantly (Supabase Realtime), shows
  an Android notification "Remittance confirmed: the admin received ₱..", and the QR screen turns
  green. Also checks once when the app comes back to the front, plus a "Check now" button.
  Works while the app is open or in the background; when fully closed the driver sees it next
  time (true push needs Firebase Cloud Messaging, still optional).
- **Offline walk-ins / direct deliveries**: every sale is saved on the phone first, then sent.
  No signal: the driver sees "saved on phone, will send later" and an orange banner; sales are sent
  automatically every 30 s, when the app returns to the front, before making a QR code, or with
  "Send now". Each sale has a phone-made id (client_id), so a sale sent twice is stored once.
  Sales the server refuses are kept with the reason (Retry / Discard). Sales can now be sent up to
  7 days late (was 2). Unsent sales stay on the phone after logout for that same driver.
- Files: supabase/11_driver_remittance_module.sql, lib/services/walk_in_outbox.dart,
  driver_notification_service.dart, lib/widgets/outbox_banner.dart,
  lib/screens/payments/driver_remittance_screen.dart, walk_in_screen.dart, remit_cash_screen.dart,
  scan_remittance_screen.dart, lib/screens/driver/driver_home_screen.dart,
  lib/screens/admin/admin_drawer.dart, lib/main.dart, test/widget_test.dart, pubspec.yaml
  (wakelock_plus). Removed: lib/screens/payments/driver_collections_screen.dart.
- SQL to run: supabase/11_driver_remittance_module.sql (after 02 and 10).
- Checks: `flutter analyze` no new issues; `flutter test` 22/22.

### 27. One sales report, QR-only receiving, model ranking, equal compared days, direct customers in Damaged Gallons
- **Damaged Gallons:** the customer box lists app customers AND direct-order customers (names from
  the drivers' direct deliveries). A name not in the list is saved as a new direct-order customer.
  Each record shows "App customer" or "Direct order". Database: customer_id may now be empty for
  direct customers; new column customer_type (app / direct).
- **Cash received only by QR:** the admin's manual "Receive ₱.." button (Payments) and the per-sale
  "Confirm" / "Confirm all that match" buttons (Walk-in & Direct Sales) are removed. Scanning the
  driver's QR now records the cash as RECEIVED right away (no extra Confirm step) and shows
  "Received ₱.. from <driver> · payment received"; the driver gets the notification as before.
  If the cash counted is short, the admin taps "Cash short?" on the scanner BEFORE scanning and
  enters the amount and reason. Database: the admin can no longer insert remittances by hand, and
  confirm_walk_in can no longer be called from the app.
- **Sales Report = all sales (Transactions Ledger merged in):** Admin > Sales Report, tab
  "All sales by day", lists every sale of the day from the new view `sales_report`: app orders,
  direct orders and walk-ins (plus delivery payments that have no sale row), with Type, Expected,
  Collected and Money status (Paid / Unpaid / Remitted / Not yet remitted). Summary table per sale
  type, filter chips (All / App order / Direct order / Walk-in), barangay filter, grouped by driver.
  App-order rows can still be edited/deleted; walk-in and direct rows are locked. The separate
  Transactions Ledger screen and menu item were removed (everything in it is in the report).
- **Forecast uses every sale type, and can separate them:** daily_sales has a new `source` column
  (app_order, direct_order, walk_in, gallon_log). The models learn from the daily total of ALL of
  them (as before). wacky_forecast.py now prints each sale type's gallons and share. The Demand
  Forecast screen has a new "Forecast by sale type" card: the model's forecast for tomorrow and the
  next 7 days × each type's share of the last 28 days. THESIS NOTE: the models forecast the total;
  the split by type is a share calculation, not a separate model per type.
- **Dashboard shows the rank-1 model + a ranking table:** new "Model ranking" card with all 5 models'
  test scores (WAPE, MAE, RMSE, MAPE) from the latest training run, the 7-day baseline underneath,
  best value per column in green, a warning icon on models that do not beat the baseline, and
  "Rank by" buttons (WAPE default; ties go to WAPE, MAE, RMSE, MAPE). The forecast cards, chart and
  operation plan use the rank-1 model's forecast.
  Python: `--primary auto` (new default in wacky_forecast.py, train_forecast.py, server.py
  FORECAST_PRIMARY and the nightly workflow) marks the rank-1 model as primary, so the Delivery
  Schedule also follows the best model. The run prints the ranking and whether each beats the baseline.
- **Demand Forecast: same "Days compared" for every model:** live scores (WAPE, MAE, RMSE, MAPE)
  now use only the finished days on which EVERY model that has stored forecasts has one, so all
  tabs show the same number of days and can be compared (before: LSTM 4 days, others more). The
  Forecast History table shows the same days. A model with no stored forecasts at all (e.g. LSTM
  never ran) is left out of the shared days, otherwise nothing could be compared.
- Not changed: the screenshot's red message "Forecast server key not set" means the APK was built
  without `--dart-define=FORECAST_API_KEY=...`; rebuild with the key (see Commands in CLAUDE.md).
- Files: supabase/12_sales_report_and_qr_only.sql, lib/screens/payments/damaged_gallons_screen.dart,
  scan_remittance_screen.dart, admin_payments_screen.dart, walk_in_screen.dart,
  lib/screens/admin/daily_transactions_screen.dart, admin_drawer.dart, admin_dashboard_tab.dart,
  model_forecast_screen.dart, lib/services/forecast_service.dart, forecasting/wacky_forecast.py,
  train_forecast.py, server.py, .github/workflows/nightly-forecast.yml.
  Removed: lib/screens/payments/transactions_ledger_screen.dart.
- SQL to run: supabase/12_sales_report_and_qr_only.sql (after 02, 10 and 11).
- Checks: `flutter analyze` no new issues (same 8 older info notes); Python dry runs of
  wacky_forecast.py (all 5 models) and train_forecast.py on a test CSV (data/daily_transactions.csv
  split into made-up sale types, for testing only) ran and printed the ranking; `flutter test` 22/22.

### 28. Fixes found while testing the app: duplicate payment error, update check 404
- FIX: driver "Payment received" on an order that already had a payment failed with HTTP 409
  (duplicate). record_payment now returns the existing payment instead, and the driver sees
  "This order was already paid (₱.. by ..). Nothing was added." Added to
  supabase/12_sales_report_and_qr_only.sql (section 5; file not run yet).
- FIX: the in-app update check always got 404: the website serves the repo's top folder, but
  version.json was only in web/. Copied to version.json at the top. Works after you push to GitHub
  (also for phones that already have the app). Update both copies for each new release.
- Files: supabase/12_sales_report_and_qr_only.sql, lib/screens/payments/driver_remittance_screen.dart,
  version.json (new, copy of web/version.json).
- SQL to run: supabase/12_sales_report_and_qr_only.sql (same file as #27).
- Checks: `flutter analyze` no new issues.

### 29. Day-by-day comparison from Nov 3, 2026; web app online; "Refiller" on walk-ins; SMTP password removed
- **Days compared from Nov 3, 2026:** the screen showed "Days compared 1" because only 1 day had a
  saved forecast from every model. The scripts now also save each model's TEST prediction for every
  day from Nov 3, 2026 to the last finished day (new table model_backtest, supabase/13). Each model
  is trained only on days before Nov 3 and predicts each test day from the real sales up to the day
  before; all models use the same days. The Demand Forecast screen uses these days: same
  "Days compared" on every tab (= test days with sales), Forecast History lists them day by day.
  The real-use check (forecasts saved before the day) is still shown underneath as one line.
  Until the forecast runs again after supabase/13, the screen falls back to the saved forecasts.
  Test (made-up CSV): all 5 models + baseline got the same 61 test days.
- **Walk-in records say "Refiller":** Admin > Walk-in & Direct Sales: filter "Refiller" / "All
  refillers"; each walk-in shows "Refiller: <name>" (direct orders still "Driver: <name>").
  Sales Report column "Driver / Refiller"; walk-in rows show "Refiller: <name>".
- **Web app online:** https://yamisogeki-art.github.io/wackyWater.github.io/app/ (folder app/ in
  the repo, served by GitHub Pages). New users can register (email OTP + ID photo), log in and order
  in a browser. The download page has a new "Open the web app" button. Built with
  `flutter build web --release -o build/web_app`, then app/index.html written by hand (base href
  /wackyWater.github.io/app/), because web/index.html is the download page, not Flutter's template.
  The web build has NO forecast key (the "Run forecast" button stays off there; the nightly job runs it).
  To update the web app later: rebuild, copy build/web_app to app/ (without app-release.apk and the
  .md files), keep app/index.html, commit and push.
- **FIX (web):** registration's ID photo used dart:io File + Image.file, which crash in a browser.
  It now keeps the photo in memory (XFile + Image.memory): works on phones and on the web.
  File: lib/screens/auth/register_screen.dart.
- **SECURITY:** SMTP_CONFIGURATION.md and web/SMTP_CONFIGURATION.md contained the Gmail app password
  in plain text, public on GitHub and on the website. Removed from both files; it is still in the git
  history, so the app password must be revoked and replaced (Google Account > Security > App
  passwords), then `supabase secrets set SMTP_PASS=<new>`.
- Files: supabase/13_model_backtest_days.sql, forecasting/wacky_forecast.py, train_forecast.py,
  lib/screens/admin/model_forecast_screen.dart, lib/screens/payments/walk_in_screen.dart,
  lib/screens/admin/daily_transactions_screen.dart, lib/screens/auth/register_screen.dart,
  app/ (web build), index.html, web/index.html, SMTP_CONFIGURATION.md, web/SMTP_CONFIGURATION.md.
- SQL to run: supabase/13_model_backtest_days.sql, then run the forecast once
  (`python wacky_forecast.py`) so the day-by-day test is saved.

### 30. Clearer Register / Log In buttons; Terms and Conditions checkbox blocks sign-up (2026-12-08)
- **Login screen:** "Don't have an account? Register here" small text link replaced by a full-width
  outlined button **REGISTER HERE** (icon, bold, light-blue fill) under a "Don't have an account?" label.
- **Register screen:** "Already have an account? Log In" replaced by a full-width **LOG IN HERE**
  button in the same style. The labels sit on a white pill so they stay readable over the blue wave.
- **Terms checkbox on the first step:** "I have read and agree to the Terms and Conditions and the
  Data Privacy Notice." with a "Read the Terms and Conditions" link that opens the full terms
  (sections 1-11, Data Privacy Act RA 10173). The box is yellow until checked, green when checked.
  "Accept" in the terms window also checks it.
- **Validation gate:** SEND VERIFICATION CODE (the email OTP step) is disabled until the box is
  checked, with a hint under it; `_nextFromAccount` also refuses without it. On the last step the
  same checkbox is shown again and COMPLETE REGISTRATION is disabled without it (and
  `_submitRegistration` still checks it), so no account can be created without agreeing.
- Tested in the web build: button disabled before checking, enabled after; terms window opens; no errors.
- Files: lib/screens/auth/login_screen.dart, lib/screens/auth/register_screen.dart, app/ (web build).
- SQL to run: none.

### 31. Version 1.5.0+19 published (APK + web); LSTM description updated (2026-12-08)
- LSTM tab text (ForecastModelType in lib/screens/admin/model_forecast_screen.dart) now says it
  predicts how far each day is above/below the 28-day average and is the average of 5 networks.
- Version 1.4.0+18 -> 1.5.0+19 (pubspec.yaml, kAppVersion in settings_screen.dart).
- APK built with `flutter build apk --release --target-platform android-arm,android-arm64`
  (85.7 MB). The full build with x86_64 was 107 MB, over GitHub's 100 MB file limit; x86_64 is only
  for emulators/PCs, so phones are not affected. Copied to app-release.apk and web/app-release.apk;
  version.json and web/version.json updated, so installed apps offer the update.
- Built WITHOUT FORECAST_API_KEY: the Render forecast server (wackysmart-forecast.onrender.com)
  answers 404, i.e. it is not deployed yet, so the in-app "Run forecast" button cannot work anyway.
  Run forecasts with `python wacky_forecast.py` or the nightly GitHub job.
- Web app (app/) rebuilt.
- Checked the live database with the public key: 02, 03, 04, 10, 11 are already there; 12 and 13 are
  NOT (no sales_report, daily_sales_by_source, model_backtest, daily_sales.source). Until 12 runs,
  the admin Sales Report and QR receiving in this version show errors.
- SQL to run: supabase/12_sales_report_and_qr_only.sql, then supabase/13_model_backtest_days.sql,
  then the forecast once.

### 32. Version 1.5.1+20: Add driver fix, forecast key message, separate Walk-in / Direct delivery, no filters in Order History (2026-12-09)
- **FIX Add driver:** the deployed create-driver Edge Function answered 400 "email and full_name are
  required" because the app sent `fullName`. The app now sends `full_name` (and `fullName`,
  `vehicle_type`/`vehicle` for older versions), lower-cases the email, saves vehicle and phone on the
  new profile afterwards if the function returns the id, and shows only the server's message
  instead of "minified:a_6(status: 400, ...)". File: lib/screens/admin/admin_drivers_screen.dart.
  (The create-driver source is not in this repo; only its answer was used.)
- **FIX "Forecast server key not set":** builds without FORECAST_API_KEY (web app, current APK; the
  Render server is not deployed) no longer show a red error. Demand Forecast's "Run new forecast"
  opens a note that forecasts come from the forecasting program (nightly job or
  `python wacky_forecast.py`); the dashboard's refresh just reloads saved forecasts.
  Files: lib/services/forecast_service.dart (canRunFromApp, notRunnableHere),
  lib/screens/admin/model_forecast_screen.dart, lib/screens/admin/admin_dashboard_tab.dart.
- "Days compared 1" on Demand Forecast is not a code bug: it changes once supabase/13 is run and the
  forecast is run once (day-by-day test from Nov 3).
- **Walk-in / Direct delivery:** the Walk-in | Direct delivery switch is removed; the screen shows only
  the kind the driver tapped (title + icon). Direct delivery: customer name is required (field always
  shown, Charge refuses without it), barangay chip kept. Walk-in: location chip removed (area is
  always the station, Libertad (Poblacion), Tungawan); name stays optional. Each list shows only its
  own kind of sale; barangay filter only on Direct delivery. File: lib/screens/payments/walk_in_screen.dart.
- **Customer Order History:** barangay and date filters removed; all the customer's orders are shown.
  File: lib/screens/customer/order_history_screen.dart.
- Version 1.5.1+20 (pubspec.yaml, settings_screen.dart); APK (arm/arm64, 85.7 MB), web app,
  version.json and web/version.json updated.
- SQL to run: none new (12 and 13 still pending).

### 33. Version 1.5.2+21: date filter back in Customer Order History (2026-12-09)
- The date filter (DateRangeFilterBar) is back on the customer's Order History; the barangay
  filter stays removed. "No orders match these filters." shows when no order is in the chosen dates.
  File: lib/screens/customer/order_history_screen.dart.
- Version 1.5.2+21; APK (arm/arm64), web app, version.json and web/version.json updated.
- SQL to run: none new (12 and 13 still pending).

### 34. Version 1.5.3+22: driver Online gate; Assign button locks as "Assigned", unlocks as "Reassign" (2026-12-09)
- **Driver Online gate** (new lib/widgets/driver_online_gate.dart: DriverOnlineGate, ensureOnline,
  goOnline). While the driver is Offline:
  - the Route tab shows "You are offline" with a Go Online button instead of the map/stops;
  - Home's button reads "Go Online to start route" (grey, lock icon) and asks to go Online first;
  - a stop's Navigate button asks to go Online first and does not open navigation otherwise.
  Going Online uses the same location start as the Online switch. Viewing a delivery's details,
  walk-ins, remittance and emergency reports are not blocked.
  Files: lib/screens/driver/driver_home_screen.dart, lib/screens/driver/driver_route_screen.dart.
- **Assign Deliveries** (lib/screens/admin/delivery_requests_screen.dart, _soleDriver/_assignState):
  when every open order of a barangay (or all orders under "Select All") is already assigned to the
  shown driver, the button is locked and reads "Assigned" (green, lock icon). Choosing a different
  driver in the dropdown unlocks it as "Reassign to <name>" (orange); choosing the same driver again
  locks it again. With pending orders it stays "Assign to <name>". After assigning, it locks.
- Version 1.5.3+22; APK (arm/arm64), web app, version.json and web/version.json updated.
- SQL to run: none.

### 35. Version 1.5.4+23: "Unpaid" notification to the customer (2026-12-09)
- **New SQL supabase/14_customer_unpaid_notifications.sql:** table customer_notifications (customer
  reads own rows and may only set read_at; admin reads all; Realtime on). Function
  notify_customer_if_unpaid(order_id) writes one 'order_unpaid' row per order when the order is
  delivered, no payments row exists, and the sale row's amount_paid is below its total (read as json,
  so it works whether total_amount or amount exists). Triggers: after insert on customer_transactions
  (complete_delivery writes it right after marking the order delivered), after update of status on
  delivery_requests (other paths), and after insert on payments, which marks the notice read
  (paid later by record_payment, so the banner disappears).
- **App:** new lib/services/customer_notification_service.dart (Realtime stream, phone notification
  for new unpaid notices, `unpaid` list) and lib/widgets/unpaid_banner.dart (red "Unpaid order" strip
  above the bottom menu on every customer tab: gallons, amount due, View = History, close = mark read).
  Started in CustomerHomeScreen, stopped on sign-out (lib/main.dart). Order History shows a red
  "Unpaid" tag on delivered orders whose sale is unpaid. Texts in tr() with Tagalog + Bisaya.
- Until SQL 14 is run the app works as before (the notices stream only logs an error).
- Version 1.5.4+23; APK (arm/arm64), web app, version.json and web/version.json updated.
- SQL to run: supabase/14_customer_unpaid_notifications.sql.
