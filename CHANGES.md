# WackySmart update: what changed and how to install it

Version 1.3.0+17 → 1.4.0+18. Your choices: **fixes + cleanup**, **delivery fee by town**,
**Python scheduling rules**, **payments module included**.

> I could not compile this here (no Flutter SDK available in my workspace), so run
> `flutter analyze` first and send me any errors; they will be small typing fixes.
> `login_screen.dart`, `register_screen.dart` and `forgot_password_screen.dart` were not
> sent to me, so copy yours into `lib/screens/auth/` unchanged.

---

## 1. Install, in this order

1. **Back up the database** (Supabase → Database → Backups, or export the tables).
2. If you already ran the old `payments_schema.sql`, drop the empty tables it made:
   `drop table if exists payments, remittances, damaged_gallons cascade;`
3. Run **`supabase/01_wackysmart_update.sql`** in the SQL editor. Read the messages at the
   bottom: if it says *duplicate sales found*, delete the extra rows it lists and run it again.
4. Replace your `lib/` with this one (keep your three auth screens), and replace `pubspec.yaml`.
5. `flutter pub get`, then `flutter analyze`.
6. Update the forecast server with `forecasting/wacky_forecast.py` (see section 6).
7. **Rotate the forecast API key** on Render (the old one was built into every APK).
   Build the app with `--dart-define=FORECAST_API_KEY=<new key>`.
8. Install the new app on **every** phone at the same time as step 3: old app versions can no
   longer place orders or write sales directly (the database now refuses it).
9. **Check your auth screens.** The SQL locks `email_otps`, `registration_attempts` and
   `password_reset_logs` so only your Edge Functions can use them. Search your
   `login_screen.dart`, `register_screen.dart` and `forgot_password_screen.dart` for those
   three names. If one of them reads or writes a table directly, registration or password
   reset will fail. Undo it for that table with
   `alter table public.<table> disable row level security;` (or move that step into the Edge Function).

**Assigning orders:** the Delivery Requests screen now updates the orders itself instead of
calling `admin_assign_orders`. The SQL adds an admin-only rule for this. If that function
exists in your database it is simply no longer used.

---

## 2. Database (`supabase/01_wackysmart_update.sql`)

| Change | Why |
|---|---|
| `is_admin()` / `is_driver()` read `profiles.role` | The payments script's versions read the JWT and were always false. |
| One spelling per status + constraint (`pending, assigned, in_transit, delivered, cancelled`) | Drivers wrote `Completed` / `Canceled`, which broke the customer history, the admin screens and made completed stops reappear. |
| **Guards** (triggers) on `profiles`, `delivery_requests`, `customer_transactions` | Customers/drivers can no longer change their role, prices, gallons or other people's orders, whatever the RLS policies say. |
| `create_order()` | Price, town fee, gallons limit, service-area check and customer name are set by the server. |
| `complete_delivery()` | One call: order → delivered, one sale at the price the customer was charged, payment if cash received. Replaces 3–4 separate writes. |
| `record_payment()`, `cancel_my_order()`, `update_my_profile()`, `submit_today_batch()` | Safe replacements for direct table writes. |
| Unique sale per order | Stops the double recording of a delivery. |
| `service_areas` table + `area_fee_per_gallon()` | Same barangay list and fee rule on the server as in the app. |
| `app_settings` keys: `price_per_gallon`, `delivery_tier_base/rt_lim/ipil`, `max_gallons_per_order` | The admin price dialog now really changes the prices (it used to save to keys nothing read). |
| `profiles.is_active` | Drivers are deactivated instead of half-deleted. |
| Payments module fixed: `order_id` gets the same type as your order ids, payments only through the RPCs, walk-in sales no longer readable/editable by customers, ledger view renamed `transactions_ledger` | The old script would have failed or been unsafe. |
| **`daily_sales`** view (deliveries + walk-ins + gallon logs) and `daily_sales_totals` | One source of truth for the charts and the forecast model. The client-side `daily_transactions` syncing (double counting) is gone. |
| `forecasts.is_primary`, `area_forecasts`, `forecast_summaries`, `model_metrics` | The app shows the model you call primary; the backtest results are saved. |
| `driver_locations.updated_at` set by the server | Phone clocks are not trusted. |

**Still check yourself:** an `app_settings` RLS policy so only `is_admin()` can write, and that the
`delivery-proofs` storage bucket is private.

`gallon_logs` is now for **historical / offline** sales only. App deliveries and walk-ins are
recorded automatically; if the admin also types them into gallon logs they count twice.
To check for overlap:
`select sale_date, channel, sum(gallons) from daily_sales group by 1,2 order by 1 desc;`

---

## 3. Customer app

- **Order Water** calls `create_order`; the phone no longer decides the price. Fee shown by town.
- Placing an order from the **Order tab** no longer removes the bottom bar.
- **Order history**: estimated prices include the water (it showed only the fee); cancel uses the server.
- **Saved locations**: barangay detection checks the town (no more "Poblacion" → Ipil),
  waits before calling OpenStreetMap, works on web, no GPS prompt when just picking an address,
  editing an address never silently changes its barangay, labels like "Lola's house" allowed.
- **Settings / Profile**: name and phone saved through `update_my_profile` (role can't be touched),
  PH mobile format checked, dead push-notification switch removed, privacy notice rewritten for RA 10173,
  correct version shown. Language and text size are saved and text size now works.
- **Next order estimate**: fake "calculating" progress bar removed; described honestly as a rule
  (last delivery + saved frequency). `ml_training_screen.dart` → `next_order_estimate_screen.dart`.
- Household info: sensible limits and a hint when daily liters and order habits disagree.
- Home tabs keep their state; the reminder refreshes after editing household info.

## 4. Driver app

- **Delivered** → photo → confirm "cash received" → `complete_delivery`. Amount is the one the
  customer was charged (it used to collect the cheapest fee). No more `Completed` status.
- **Cannot deliver** sends a reason to the admin. **Call** button opens the phone app.
- Navigation uses the turn-by-turn screen (`driver_enroute_screen.dart` removed).
- **Sales records** rewritten: read-only list of the driver's sales, "Submit today's records"
  through the server, submitted records locked. Manual sale entry moved to the Walk-in screen
  (`transaction_record_screen.dart` and `driver_assign_orders_screen.dart` removed).
- Drawer: **Collections** (unpaid deliveries, cash to hand over), **Walk-in sale**, **Damaged gallons**.
- Going offline from the Profile tab really stops location sharing; a heartbeat keeps a parked
  driver online on the admin map. Emergency reports carry the driver id and ask for location.
- History no longer invents prices (₱25, ₱30, +₱20).

## 5. Admin app

- **Delivery schedule** rewritten with the Python rules: Tier 1 = 3+ orders and 3+ days since
  the last delivery, Tier 2 = 3+ days, Tier 3 = the rest; forecast (next 3 days, primary
  per-barangay model) then waiting time; barangays added until the **300-gal** target.
- **Assign deliveries**: town taken from ", Ipil" / ", R.T. Lim"; cancelled orders hidden;
  button says "Assign to …"; deactivated drivers not offered.
- **Sales records**: the manual "Record" step is gone (the server records each delivery);
  correct time column; warning on the Gallon Logs tab.
- **Dashboard**: one price dialog (water price + Tungawan / R.T. Lim / Ipil fees); no automatic
  forecast run on every visit; accuracy labelled "100 − MAPE"; shared target/capacity numbers
  (`lib/constants/ops_config.dart`).
- **Forecast**: no blank screen on errors; "next" forecast is really the next date; no built-in
  sample numbers labelled as LightGBM; explains that a server run can take minutes.
- **Drivers**: deactivate / reactivate instead of delete; validation; no broken drawer.
- **Driver map**: streams only in-transit orders, no repeated lookups, truck icon.
- **Emergency reports**: readable text (it was white on white), "Open in map".
- Drawer: Payments & Remittances, Transactions Ledger, Walk-in Sales, Damaged Gallons, Customers.
- Pages are built when first opened instead of all at login. Logging out closes every open page.

## 6. Forecast model (`forecasting/wacky_forecast.py`)

- Trains on **`daily_sales`** (real app deliveries + walk-ins + gallon logs), not only `gallon_logs`.
  Per-barangay models and "last delivery" use deliveries + logs (walk-ins are at the station).
- Marks `is_primary` on `forecasts` (default `--primary lstm`; falls back if TensorFlow is missing).
- Saves backtest results to **`model_metrics`**, use these in your results chapter.
- Tested here on synthetic data with LightGBM/XGBoost (TensorFlow not installed here).
- **Run it on a schedule** (nightly cron on Render or GitHub Actions). Training takes minutes; the
  app's "Run new forecast" button waits 90 s and then tells the admin to reload.
- Set `LAT, LON` to the real station location and put the **same** point in the app
  (the old app value 7.68, 122.48 and the script's 7.52, 122.38 are ~20 km apart).
- Add the yearly Eid'l Fitr / Eid'l Adha dates and town fiestas to `EXTRA_HOLIDAYS`.

---

## 7. For your paper

- Delivery fee: **per gallon, by town** (Tungawan / R.T. Lim / Ipil), enforced on the server.
- Scheduling: the 3-tier rule queue with a 300-gal daily target (section 5).
- ML: LSTM (primary) and LightGBM/XGBoost forecast **station-level daily demand** and
  **per-barangay demand**. The customer "next order" feature is a **rule-based reminder**, not ML.
- KYC: ML Kit only checks that **a face is present**; it does not match the face to the ID.
  `register_screen` was not reviewed, check whether the ID name is really read (no OCR package).
- Route display: OSRM draws the route in the order of the stops; it does **not** optimise the order.
- Accuracy: quote `model_metrics` (backtest), not only the dashboard figure.

## 8. Phone settings to check

- Android `AndroidManifest.xml`: location permissions, camera; `queries` entries for
  `tel` and `https` intents (needed by url_launcher on Android 11+).
- iOS `Info.plist`: `NSCameraUsageDescription`, `NSLocationWhenInUseUsageDescription`,
  `LSApplicationQueriesSchemes` with `tel`.
- Background tracking (screen off) needs a foreground service + `ACCESS_BACKGROUND_LOCATION`
  and the driver's consent; not included.

## Update: walk-in confirmation + day filters (2026-12-07)

Run `supabase/02_walk_in_confirmation.sql` once, after 01.

- Walk-in sales: only drivers record them. The server sets Expected (gallons × price);
  the driver enters Collected (blank = expected). The admin can no longer add walk-ins:
  Admin › Walk-in Sales shows Expected / Collected / Remitted per sale, and the admin types
  the amount received and presses Confirm (or "Confirm all that match"). Confirmed sales
  are locked; walk-in sales can never be edited or deleted from the app.
- Day filter: every records screen has "Pick a day" (full record of one day) next to
  All / Today / 7 days / 30 days / Custom: customer Order History, driver History and
  Sales records, admin Emergency reports, Gallon Logs, Walk-in, Payments, Ledger,
  Damaged gallons, Customers. Admin Sales Records' "Today" tab is now "By day" with
  ◀ date ▶ to move to any day.

## Update: 5 forecasting models (2026-12-07)

- forecasting/wacky_forecast.py trains and saves 5 daily-total models: LSTM, LightGBM, XGBoost,
  ARIMA (seasonal, 7-day cycle) and Linear Regression, plus a 7-day-average baseline (scores only).
  `--primary` accepts any of the 5. New dependency: statsmodels (in requirements.txt).
- Admin › Forecast is now one tab per model (★ = primary): today / tomorrow / 7-day forecasts,
  chart with the 300-gal target line, weekly/30-day cards (primary model), delivery plan with
  per-barangay demand, accuracy (backtest vs baseline + live stored-vs-actual) and history.
- Test on the real gallon_logs-v3 history (Oct 1 – Nov 29, 2026 hold-out, no weather):
  WAPE  Linear 37.2% · XGBoost 38.0% · LightGBM 38.1% · ARIMA 38.3% · baseline 40.8%.
  LSTM not tested here (TensorFlow not installed in the sandbox).

## Update: admin notifications, barangay filter, cancel fix (2026-12-07)

Run `supabase/03_notifications_and_fixes.sql` once, after 01 and 02.

- FIX: "violates check constraint delivery_requests_status_check" when cancelling. The old
  status rule from the original database is removed; only the 5-status rule stays.
- FIX: delivered orders showing ₱0.00 in the customer's Order History (0 is now treated as missing).
- Admin notifications: the database records new orders, cancellations, deliveries, submitted
  driver records, walk-in sales, emergency reports and damaged gallons in `admin_notifications`.
  The admin app shows them as Android notifications (while the app is open or in the background),
  a bell with the unread count on the dashboard, a "Notifications" item in the menu, and a list
  with Date / Barangay / Type filters. Tapping one opens the related screen.
- Barangay filter (next to the date filter): customer Order History, driver History and Sales
  records, driver and admin Walk-in, admin Sales Records (By day + Gallon Logs), Notifications.

### Android setup for notifications (flutter_local_notifications)

1. android/app/src/main/AndroidManifest.xml, inside <manifest>, above <application>:
       <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
2. android/app/build.gradle.kts (Kotlin):
       android {
           compileOptions {
               isCoreLibraryDesugaringEnabled = true
               sourceCompatibility = JavaVersion.VERSION_11
               targetCompatibility = JavaVersion.VERSION_11
           }
       }
       dependencies {
           coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
       }
   or android/app/build.gradle (Groovy):
       android { compileOptions { coreLibraryDesugaringEnabled true } }
       dependencies { coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4' }
3. flutter pub get, then rebuild (a hot reload is not enough).

Limit: when the admin app is fully closed (swiped away), Android stops it, so alerts show the
next time it opens (the bell and list still have them). Alerts on a closed app need Firebase
Cloud Messaging (Firebase project + google-services.json + a Supabase function).
