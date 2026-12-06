# WackySmart change log

A record of every change made to the WackySmart app (Flutter), database (Supabase SQL)
and forecasting (Python), newest at the bottom. Add a new entry for every change.

Project: C:\Users\ACER\StudioProjects\Final1 (package `final1`)
Database: https://hsrsuuyqqtyqeutcvorp.supabase.co

## SQL files: run in this order, once each

| # | File | What it does | Status |
|---|------|--------------|--------|
| 1 | supabase/01_wackysmart_update.sql | Guards, server functions, payments, views, forecast tables | Run (2026-12-06) |
| 2 | supabase/02_walk_in_confirmation.sql | Walk-in: driver records, admin confirms, locked | Not yet run |
| 3 | supabase/03_notifications_and_fixes.sql | Admin notifications + cancel-order fix | Not yet run |
| 4 | supabase/04_forecast_history.sql | daily_gallons, daily_area_gallons, forecast_history, forecast_runs | Not yet run |
| 5 | supabase/05_hotfix_profiles_and_cancel.sql | HOTFIX: profiles.updated_at + cancel-order status rule | Run now |
| 6 | supabase/06_fix_complete_delivery_total.sql | HOTFIX: driver Complete Delivery "non-DEFAULT value into total_amount" | Run (2026-12-07) |
| 7 | supabase/07_fix_complete_delivery_batch_status.sql | HOTFIX: Complete Delivery batch_status check | Run (2026-12-07) |
| 8 | supabase/08_lock_account_name.sql | Account name can no longer be changed after registration (phone still can) | Run (2026-12-07) |
| 9 | supabase/09_fix_complete_delivery_source_type.sql | HOTFIX: Complete Delivery source_type check | Run (2026-12-07) |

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
