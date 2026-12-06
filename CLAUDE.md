# CLAUDE.md: WackySmart / Wacky Water

Read this first in every session. Also read CHANGE_LOG.md (history of every change) and
CHANGES.md (install notes) before changing anything.

## What this is

Graduate CS thesis (WMSU), site: Libertad, Tungawan, Zamboanga Sibugay. A water-refilling and
delivery system:
- Flutter app `final1` (lib/): roles customer / driver / admin, routed by profiles.role.
- Supabase backend: https://hsrsuuyqqtyqeutcvorp.supabase.co (SQL in supabase/).
- Python forecasting (forecasting/): wacky_forecast.py trains LSTM, LightGBM, XGBoost, ARIMA,
  Linear Regression (+ 7-day baseline) on the `daily_sales` view and writes forecasts,
  model_metrics, forecast_summaries, area_forecasts. server.py = FastAPI trigger for Render.

## Rules (always)

1. After every change, add an entry to CHANGE_LOG.md: date, what changed, which files,
   and any SQL the user must run. Keep the SQL table at the top of that file up to date.
2. Database changes go in a NEW numbered file (supabase/04_..., 05_...). Never edit SQL files the
   user has already run. Each file must be safe to run twice.
3. After editing Dart, run `flutter analyze` and fix every error and warning before finishing.
   After editing Python, run it on a CSV with `--dry-run` (see Commands).
4. Never put the Supabase secret / service_role key (sb_secret_..., eyJ...) in the app, in git,
   or in chat. The app only has the publishable key (lib/main.dart). FORECAST_API_KEY is a
   separate random key passed with --dart-define.
5. The user works on Windows PowerShell: use `$env:NAME = "value"`, not `set`.
6. Explain results in plain words; the user is a student, not a professional developer.
7. Customer-facing text must be wrapped in tr('English text', [args]) (lib/services/translations.dart)
   and get Tagalog + Bisaya entries in _phrases. Driver/admin screens stay English.
8. Thesis honesty: report WAPE (not only MAPE), compare every model with the 7-day baseline, and
   say plainly when a model does not beat it. Simulated data must be labelled as simulated.

## Business rules

- Order statuses (only these): pending, assigned, in_transit, delivered, cancelled.
- Prices (app_settings): water ₱20/gal; delivery fee per gallon by town: Tungawan ₱5,
  R.T. Lim ₱10, Ipil ₱15. Older gallon_logs use ₱25/gal total.
- Area format: "<Barangay>, <Town>" (e.g. "Libertad (Poblacion), Tungawan"). gallon_logs may
  hold just "Libertad"; use barangayKey() in lib/screens/payments/barangay_filter.dart to match.
- Daily target 300 gal, no ceiling. Truck trip capacity 100 gal (lib/constants/ops_config.dart).
- Schedule tiers: 1 = 3+ orders and 3+ days since last delivery; 2 = 3+ days; 3 = rest;
  then higher 3-day forecast, then longest wait.
- Payments and confirmed walk-in sales are append-only (never edited or deleted).
- Walk-in sales: drivers record (Collected); admin confirms (Remitted). Admin cannot add them.
- Station: 7.5995716, 122.4237811 (same in the app maps and wacky_forecast.py LAT/LON).

## Database (key objects)

- profiles(id, full_name, phone, role, is_active); is_admin()/is_driver() read profiles.role.
- delivery_requests: created only via RPC create_order; guard trigger blocks price/role tampering.
- RPCs: create_order, cancel_my_order, update_my_profile, complete_delivery, record_payment,
  submit_today_batch, confirm_walk_in.
- Views: daily_sales (sale_date, area, gallons, channel), daily_sales_totals, area_last_delivery,
  transactions_ledger.
- admin_notifications: written by triggers (orders, records, walk-ins, reports, damage).

## Commands

    flutter pub get
    flutter analyze
    flutter test
    flutter build apk --release --dart-define=FORECAST_API_KEY=<random key>

    cd forecasting
    pip install -r requirements.txt
    python wacky_forecast.py --csv <gallon_logs.csv> --dry-run --no-weather --primary lightgbm
    # real run (needs $env:SUPABASE_URL and $env:SUPABASE_SERVICE_KEY):
    python wacky_forecast.py --primary lightgbm   # everything: models, summaries, areas, schedule
    python train_forecast.py --primary lightgbm   # only the 5 models + baseline (forecast_history)

## Not in this repo / user's own files

- lib/screens/auth/login_screen.dart, register_screen.dart, forgot_password_screen.dart.
  They must not read/write email_otps, registration_attempts, password_reset_logs directly
  (RLS blocks client access since migration 01).
- android/: notifications need POST_NOTIFICATIONS in AndroidManifest.xml and core library
  desugaring in android/app/build.gradle(.kts) (see CHANGES.md).

## Open work (as of 2026-12-07)

- Run supabase/02 and 03 if not yet run; do the Android setup; build and test on phones.
- Deploy forecasting/server.py to Render; set up the nightly GitHub workflow secrets.
- Run the LSTM (needs TensorFlow) and compare all 5 models for the thesis.
- Optional: Firebase Cloud Messaging so admin alerts arrive when the app is closed.
- Optional: driver and admin home headers in the new design (WaveHeader + HeaderStat exist).
