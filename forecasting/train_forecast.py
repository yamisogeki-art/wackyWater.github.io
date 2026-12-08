#!/usr/bin/env python3
"""
Train all 5 forecasting models for WackySmart, test them against 4 baselines, and save their forecasts.

Models (daily total gallons)
  lstm      LSTM: last 14 days + weekday, holidays (and weather); predicts the deviation
            from the 28-day average, Huber loss, average of 5 networks
  lightgbm  gradient-boosted trees on lags, rolling means, calendar
  xgboost   gradient-boosted trees, same features (comparison)
  arima     seasonal ARIMA(1,0,1)(1,0,1)7, past totals only
  linear    linear regression on yesterday, last week, 7/28-day means, weekday
Baselines (metrics + forecast_history only, never primary; every model should beat them)
  baseline     average of the previous 7 days
  baseline_30  average of the previous 30 days
  naive_1      yesterday's gallons
  naive_7      same weekday last week

Testing: every model trains on the days before --test-start and is tested on --test-start ->
--test-end (default: last finished day), in three scopes (model_metrics.scope):
  daily_total (1 day ahead), weekly_total (7-day total), monthly_total (30-day total).
Weekly/monthly forecasts are made recursively from every test day with only the data before it.

Reads   daily_gallons(log_date, gallons)            view, from supabase/04_forecast_history.sql
        or --csv file with log_date,gallons[,area]  (several rows per day are summed)
Writes  forecast_history(target_date, model, predicted_gallons, made_on)   future days only
        forecast_runs(model, trained_at, data_through, test_days, mae, rmse, mape, wape)   daily scope
        and, unless --no-app-tables, the app's forecasts + model_metrics (all 3 scopes) tables too.

The model and test code lives in wacky_forecast.py (same folder), so both scripts give
the same numbers. wacky_forecast.py additionally makes weekly/monthly totals,
per-barangay forecasts and the delivery schedule.

Usage (PowerShell)
  pip install -r requirements.txt            # + tensorflow for the LSTM
  $env:SUPABASE_URL = "https://<project>.supabase.co"
  $env:SUPABASE_SERVICE_KEY = "<service_role / secret key>"
  python train_forecast.py                   # train + save
  python train_forecast.py --csv gallon_logs.csv --dry-run --no-weather   # offline test
  # tune settings on October without touching the real test days (Nov 3 onward):
  python train_forecast.py --csv gallon_logs.csv --test-start 2026-10-06 --test-end 2026-11-02 --dry-run
"""
from __future__ import annotations

import argparse
import os
from datetime import datetime, timezone

import numpy as np
import pandas as pd

import wacky_forecast as wf

MODELS = list(wf.MODEL_RUNNERS)          # lstm, lightgbm, xgboost, arima, linear


def load_daily(args, url: str, key: str) -> pd.Series:
    """Daily total gallons indexed by date (days without sales are absent)."""
    if args.csv:
        df = pd.read_csv(args.csv)
        date_col = "log_date" if "log_date" in df.columns else "sale_date"
        df = df[[date_col, "gallons"]].dropna()
        df[date_col] = pd.to_datetime(df[date_col]).dt.normalize()
        return df.groupby(date_col)["gallons"].sum().astype(float).sort_index()
    rows = wf._rest_get(f"{url}/rest/v1/daily_gallons", key,
                        {"select": "log_date,gallons", "order": "log_date.asc"})
    if not rows:
        raise SystemExit("daily_gallons is empty. Run supabase/04_forecast_history.sql and record some sales.")
    df = pd.DataFrame(rows).dropna()
    df["log_date"] = pd.to_datetime(df["log_date"]).dt.normalize()
    return df.groupby("log_date")["gallons"].sum().astype(float).sort_index()


def main():
    ap = argparse.ArgumentParser(description="Train LSTM, LightGBM, XGBoost, ARIMA and Linear Regression.")
    ap.add_argument("--csv", help="read log_date,gallons from a CSV instead of Supabase")
    ap.add_argument("--models", nargs="*", default=MODELS, choices=MODELS, help="which models to train")
    ap.add_argument("--primary", default="auto", choices=["auto", *MODELS],
                    help="model marked is_primary (Delivery Schedule). auto (default) = daily rank 1 by WAPE, "
                         "ties MAE, RMSE, MAPE. The app's Dashboard always uses the rank-1 model; "
                         "the Forecast screen shows all 5.")
    ap.add_argument("--test-start", default=wf.TEST_START,
                    help="first test day (YYYY-MM-DD); every model is tested from here to --test-end")
    ap.add_argument("--test-end", default=None,
                    help="last test day (default: the last finished day). Set it only to tune on an earlier period")
    ap.add_argument("--lstm-seeds", type=int, default=wf.LSTM_SEEDS,
                    help="LSTM networks averaged (default 5; 1 = fastest, less stable)")
    ap.add_argument("--horizon", type=int, default=30, help="days to forecast after today (30 = full month)")
    ap.add_argument("--no-weather", action="store_true", help="skip the Open-Meteo weather download")
    ap.add_argument("--no-app-tables", action="store_true", help="do not also write forecasts/model_metrics")
    ap.add_argument("--dry-run", action="store_true", help="write CSVs instead of saving to Supabase")
    ap.add_argument("--out", default="forecast_output")
    args = ap.parse_args()
    wf.LSTM_SEEDS = max(1, args.lstm_seeds)

    url = wf.normalize_supabase_url(os.environ.get("SUPABASE_URL", ""))
    key = os.environ.get("SUPABASE_SERVICE_KEY", "")
    if not args.csv and (not url or not key):
        raise SystemExit("Set $env:SUPABASE_URL and $env:SUPABASE_SERVICE_KEY, or pass --csv.")

    daily = load_daily(args, url, key)
    daily = daily[daily.index < wf.local_today()]       # today is still in progress: finished days only
    series, observed = wf.to_continuous(daily)
    if len(series) < wf.LSTM_WINDOW + 30:
        raise SystemExit(f"Need at least {wf.LSTM_WINDOW + 30} days of sales, got {len(series)}.")

    today = wf.local_today()
    last = series.index[-1]
    future_start = last + pd.Timedelta(days=1)
    horizon = max(args.horizon, (today - last).days + args.horizon)   # always reaches past today
    test_dates = wf.test_window(series, args.test_start, args.test_end)
    n_test = len(test_dates)
    wf.init_exog(series.index[0], future_start + pd.Timedelta(days=horizon + 30), use_weather=not args.no_weather)

    print(f"{int(observed.sum())} days with sales, {series.index[0].date()} -> {last.date()}")
    wf.report_low_days(series, observed, test_dates)
    print(f"test {test_dates[0].date()} -> {test_dates[-1].date()} ({n_test} days), "
          f"forecast {future_start.date()} -> {(future_start + pd.Timedelta(days=horizon - 1)).date()}\n")

    now_iso = datetime.now(timezone.utc).isoformat()
    ev = wf.evaluate_all(args.models, series, observed, test_dates, future_start, horizon, now_iso)
    wf.print_rankings(ev, test_dates)

    ranking = ev["ranking"]["daily_total"]
    if not ranking:
        raise SystemExit("No model could be trained.")
    primary = args.primary if args.primary in ranking else ranking[0]
    print(f"\nmodel marked primary (Delivery Schedule): {primary}. The app's Dashboard uses the daily rank-1 model.")

    daily_scores = ev["scores"]["daily_total"]
    history_rows, run_rows, app_rows = [], [], []
    for name, live in ev["live"].items():
        m = daily_scores.get(name)
        if m:
            run_rows.append({"model": name, "trained_at": now_iso, "data_through": str(last.date()),
                             "test_days": m["n"], "mae": round(m["mae"], 3), "rmse": round(m["rmse"], 3),
                             "mape": round(m["mape"], 3), "wape": round(m["wape"], 3)})
        for d, v in live.items():
            g = round(float(max(0.0, v)), 2)
            history_rows.append({"target_date": str(d.date()), "model": name, "predicted_gallons": g,
                                 "made_on": str(last.date()), "created_at": now_iso})
            if name not in wf.BASELINES:
                app_rows.append({"forecast_date": str(d.date()), "predicted_gallons": g,
                                 "model_version": name, "is_primary": name == primary, "created_at": now_iso})
    metric_rows, bt_rows = ev["metric_rows"], ev["bt_rows"]

    if args.dry_run:
        os.makedirs(args.out, exist_ok=True)
        pd.DataFrame(history_rows).to_csv(f"{args.out}/forecast_history.csv", index=False)
        pd.DataFrame(run_rows).to_csv(f"{args.out}/forecast_runs.csv", index=False)
        pd.DataFrame(app_rows).to_csv(f"{args.out}/forecasts.csv", index=False)
        pd.DataFrame(metric_rows).to_csv(f"{args.out}/model_metrics.csv", index=False)
        pd.DataFrame(bt_rows).to_csv(f"{args.out}/model_backtest.csv", index=False)
        print(f"\ndry run: wrote CSVs to {args.out}/")
        return

    wf.post_forecasts(url, key, "forecast_history", history_rows, "target_date", "target_date,model")
    wf.post(url, key, "forecast_runs", run_rows, None, False)
    print(f"\nsaved {len(history_rows)} forecast_history rows and {len(run_rows)} forecast_runs rows")
    if not args.no_app_tables:
        wf.post_forecasts(url, key, "forecasts", app_rows, "forecast_date", "forecast_date,model_version")
        wf.post(url, key, "model_metrics", metric_rows, "run_at,model_version,scope", False)
        print("saved forecasts + model_metrics (daily, weekly and monthly scopes)")
        wf.save_backtest(url, key, bt_rows)
        wf.check_saved_forecasts(url, key, MODELS)


if __name__ == "__main__":
    np.random.seed(wf.SEED)
    main()