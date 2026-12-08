#!/usr/bin/env python3
"""
Wacky Water demand forecasting and delivery scheduling.

Models (daily total, all saved to `forecasts` and compared in `model_metrics`)
  LSTM, LightGBM, XGBoost, ARIMA (seasonal, 7-day cycle), Linear Regression.
  Baselines (metrics only, never primary):
    baseline     average of the previous 7 days
    baseline_30  average of the previous 30 days
    naive_1      yesterday's gallons
    naive_7      same weekday last week
  Per-barangay: global LSTM + LightGBM.

Evaluation (every model and baseline is tested the same way, on the same test days)
  Every model is trained on the days before --test-start and then tested on
  --test-start -> --test-end (default: the last finished day). Three scopes, saved to model_metrics.scope:
    daily_total    forecast 1 day ahead            (what the app shows as "tomorrow")
    weekly_total   7-day total, forecast 7 days ahead recursively from every test day
    monthly_total  30-day total, forecast 30 days ahead recursively from every test day
  Weekly/monthly use only data before each starting day, exactly like the app's live forecast.
  Ranking per scope: lowest WAPE, ties MAE, RMSE, MAPE. A Diebold-Mariano test shows whether
  each model's daily errors really differ from the rank-1 model's.

Data
  daily_sales(sale_date, area, gallons, channel, source)   <- history: every gallon sold
      channel = delivery (app orders + direct orders) | walk_in | manual_log (gallon_logs)
      source  = app_order | direct_order | walk_in | gallon_log   (supabase/12; the sale type)
      (or --csv with columns log_date,gallons,area[,channel][,source])
  The daily total every model learns from = ALL sources added up (app orders + direct orders +
  walk-ins + gallon logs). The run prints each source's gallons and share; the app splits a
  model's forecast by source with those shares. Per-barangay models and "last delivery" use
  deliveries + manual logs only (walk-ins happen at the station, not in the barangay).
Writes
  forecasts(forecast_date, predicted_gallons, model_version, is_primary, created_at)  daily total, all models
  model_metrics(run_at, model_version, scope, mae, rmse, mape, wape, n)               backtest results
  area_forecasts(forecast_date, area, predicted_gallons, model_version,
                 is_primary, created_at)                                         per barangay, all models
Scheduling (--schedule-date)
  daily_area_demand(delivery_date, area, orders, gallons) ordered by the 3-tier rule queue,
  with forecast gallons as the tie-breaker inside a tier, scheduled until the 300-gal daily target is met.

SQL: supabase/01_wackysmart_update.sql creates every table/view used here. For reference:
  create table forecast_summaries (
    run_date date, period text, start_date date, end_date date,
    predicted_gallons numeric, low_gallons numeric, high_gallons numeric,
    known_orders_gallons numeric, model_version text, is_primary boolean, created_at timestamptz,
    primary key (run_date, period, model_version));
  create table area_forecasts (
    forecast_date date, area text, predicted_gallons numeric, model_version text,
    is_primary boolean, created_at timestamptz,
    primary key (forecast_date, area, model_version));
"""
from __future__ import annotations

import argparse
import json
import os
import warnings
from datetime import date, datetime, timezone

import numpy as np
import pandas as pd

warnings.filterwarnings("ignore")

LAGS = [1, 2, 3, 7, 14, 21, 28]
FEATURES = ["lag_1", "lag_7", "roll_mean_7", "roll_mean_28", "dow", "dom"]
LSTM_WINDOW = 14          # daily-total LSTM
A_WINDOW = 28             # per-barangay models: days of history
A_HORIZON = 14            # per-barangay models: days ahead (direct multi-step)
SEED = 42
LSTM_SEEDS = 5            # daily-total LSTM: number of networks averaged (different random starts)
LSTM_UNITS = 16           # daily-total LSTM: size of the LSTM layer
LSTM_LEVEL_DAYS = 28      # daily-total LSTM predicts the deviation from this many days' average
TOTAL_H = 30            # daily-total direct model: days ahead (covers tomorrow, weeks 1-4, next 30 days)

# Exogenous features (holidays + weather). Filled by init_exog(); empty = models run without them.
EXOG: pd.DataFrame | None = None
EXOG_COLS: list[str] = []
# Station location for the weather download. MUST be the same point as stationLat/stationLng
# in the app (lib/constants/pricing.dart used 7.6800, 122.4800 - about 20 km from this one).
# Pin the real refilling station on a map and put the same numbers in both places.
LAT, LON = 7.5995716, 122.4237811   # Wacky Water station, Tungawan (same as the app)
# Eid'l Fitr and Eid'l Adha are national holidays (dates change every year, set by proclamation)
# and matter in Zamboanga Sibugay. Add them here each year, plus town fiestas, e.g. "2026-03-20".
EXTRA_HOLIDAYS: list[str] = []

# Delivery rules: daily target of 300 gal, no fill-up ceiling
TARGET = 300.0
STALE_DAYS, TIER1_MIN_ORDERS, FORECAST_DAYS = 3, 3, 3


def local_today() -> pd.Timestamp:
    """Today in the Philippines. Render runs in UTC (8 hours behind), so date.today() is wrong there."""
    try:
        from zoneinfo import ZoneInfo
        return pd.Timestamp(datetime.now(ZoneInfo("Asia/Manila")).date())
    except Exception:                                   # no tz database: UTC + 8 h
        return pd.Timestamp((datetime.now(timezone.utc) + pd.Timedelta(hours=8)).date())


def normalize_supabase_url(raw_url: str) -> str:
    cleaned = raw_url.strip().rstrip("/")
    if cleaned.endswith("/rest/v1"):
        cleaned = cleaned[: -len("/rest/v1")].rstrip("/")
    return cleaned


# --------------------------------------------------------------------------
# REST helpers & Data loading  (unchanged)
# --------------------------------------------------------------------------
def _rest_get(url: str, key: str, params: dict) -> list[dict]:
    import requests

    headers = {"apikey": key, "Authorization": f"Bearer {key}"}
    rows, start, page = [], 0, 1000
    while True:
        h = {**headers, "Range-Unit": "items", "Range": f"{start}-{start + page - 1}"}
        r = requests.get(url, headers=h, params=params, timeout=60)
        r.raise_for_status()
        chunk = r.json()
        rows += chunk
        if len(chunk) < page:
            return rows
        start += page


def _extract_barangay_series(df: pd.DataFrame) -> dict[str, pd.Series]:
    """Return {barangay_label: daily_gallons_series} if an area column exists."""
    area_col = None
    for candidate in ("area", "barangay", "barangay_name"):
        if candidate in df.columns:
            area_col = candidate
            break
    if area_col is None:
        return {}

    clean = df.copy()
    clean[area_col] = clean[area_col].fillna("").astype(str).str.strip()
    clean = clean[clean[area_col] != ""]
    if clean.empty:
        return {}

    out: dict[str, pd.Series] = {}
    for area, grp in clean.groupby(area_col):
        s = grp.groupby("log_date")["gallons"].sum().sort_index().astype(float)
        if not s.empty:
            out[str(area)] = s
    return out


AREA_CHANNELS = {"delivery", "manual_log"}   # channels that describe demand IN a barangay


SOURCE_LABELS = {"app_order": "App orders", "direct_order": "Direct orders",
                 "walk_in": "Walk-ins", "gallon_log": "Gallon logs (historical)"}


def report_sources(df: pd.DataFrame, days: int = 28) -> None:
    """Print gallons per sale type (all history and the last `days` days). All of them are
    added up into the daily total the models learn from."""
    if "source" not in df.columns or df["source"].isna().all():
        print("sale type: daily_sales has no 'source' column yet (run supabase/12): "
              "all sales are still in the daily total.")
        return
    recent = df[df["log_date"] >= df["log_date"].max() - pd.Timedelta(days=days - 1)]
    tot_all, tot_recent = df["gallons"].sum(), recent["gallons"].sum()
    print(f"sale types in the daily total (all used for training; share of the last {days} days):")
    for src, label in SOURCE_LABELS.items():
        g_all = df.loc[df["source"] == src, "gallons"].sum()
        g_rec = recent.loc[recent["source"] == src, "gallons"].sum()
        share = g_rec / tot_recent * 100 if tot_recent > 0 else 0.0
        print(f"  {label:26s} {g_all:9.0f} gal total  {g_rec:7.0f} gal recent ({share:4.1f}%)")
    print(f"  {'all sources':26s} {tot_all:9.0f} gal total  {tot_recent:7.0f} gal recent")


def _frame_to_series(df: pd.DataFrame) -> tuple[pd.Series, dict[str, pd.Series], dict[str, pd.Series]]:
    """-> (daily total of every channel, per-barangay demand, per-barangay deliveries)."""
    df["log_date"] = pd.to_datetime(df["log_date"])
    df["gallons"] = pd.to_numeric(df["gallons"], errors="coerce")
    df = df.dropna(subset=["log_date", "gallons"])
    if "channel" not in df.columns:
        df["channel"] = "manual_log"
    report_sources(df)
    daily = df.groupby("log_date")["gallons"].sum().sort_index().astype(float)   # every sale type
    area_df = df[df["channel"].isin(AREA_CHANNELS)]
    return daily, _extract_barangay_series(area_df), _extract_barangay_series(area_df)


def load_from_csv(path: str):
    df = pd.read_csv(path)
    return _frame_to_series(df)


def load_from_supabase(url: str, key: str):
    try:
        rows = _rest_get(f"{url}/rest/v1/daily_sales", key,
                         {"select": "sale_date,gallons,area,channel,source", "order": "sale_date.asc"})
    except Exception:                       # before supabase/12 there is no `source` column
        rows = _rest_get(f"{url}/rest/v1/daily_sales", key,
                         {"select": "sale_date,gallons,area,channel", "order": "sale_date.asc"})
    if not rows:
        raise ValueError("No rows returned from daily_sales.")
    df = pd.DataFrame(rows).rename(columns={"sale_date": "log_date"})
    return _frame_to_series(df)


def skip_reason(e: Exception) -> str:
    """Plain explanation + fix for a model that could not run."""
    msg = str(e)
    for pkg, hint in (("tensorflow", "pip install tensorflow"), ("keras", "pip install tensorflow"),
                      ("statsmodels", "pip install statsmodels"), ("xgboost", "pip install xgboost"),
                      ("lightgbm", "pip install lightgbm")):
        if pkg in msg.lower():
            return f"{msg}  ->  fix: {hint}"
    return msg


def check_saved_forecasts(url: str, key: str, models) -> None:
    """Read the forecasts table back and print how many future days each model has."""
    tomorrow = (local_today() + pd.Timedelta(days=1)).date()
    try:
        rows = _rest_get(f"{url}/rest/v1/forecasts", key,
                         {"select": "model_version,forecast_date", "forecast_date": f"gte.{tomorrow}"})
    except Exception as e:
        print(f"check: could not read forecasts back ({e})")
        return
    df = pd.DataFrame(rows)
    print(f"\ncheck: forecasts saved in Supabase from {tomorrow} (the app needs 7+ days per model)")
    for m in models:
        part = df[df["model_version"] == m] if not df.empty else df
        if part.empty:
            print(f"  {m:9s} NONE  <- this tab will be empty in the app")
        else:
            n = part["forecast_date"].nunique()
            flag = "" if n >= 7 else "  <- fewer than 7 days: re-run with the latest script"
            print(f"  {m:9s} {n:3d} days  ({part['forecast_date'].min()} -> {part['forecast_date'].max()}){flag}")


def to_continuous(daily: pd.Series) -> tuple[pd.Series, pd.Series]:
    idx = pd.date_range(daily.index.min(), daily.index.max(), freq="D")
    observed = pd.Series(idx.isin(daily.index), index=idx)
    filled = daily.reindex(idx).interpolate(limit_direction="both").fillna(0.0)
    return filled, observed


# --------------------------------------------------------------------------
# NEW: requested demand, fill rate, holidays and weather
# --------------------------------------------------------------------------
def load_requested(url: str, key: str, csv: str | None = None):
    """Requested gallons per delivery date (what customers asked for), from daily_area_demand or a CSV."""
    if csv:
        d, by, _ = load_from_csv(csv)
        return d, by
    rows = _rest_get(f"{url}/rest/v1/daily_area_demand", key,
                     {"select": "delivery_date,area,gallons", "order": "delivery_date.asc"})
    if not rows:
        raise ValueError("daily_area_demand returned no rows")
    df = pd.DataFrame(rows).rename(columns={"delivery_date": "log_date"})
    df["log_date"] = pd.to_datetime(df["log_date"])
    df["gallons"] = pd.to_numeric(df["gallons"], errors="coerce")
    df = df.dropna(subset=["log_date", "gallons"])
    daily = df.groupby("log_date")["gallons"].sum().sort_index().astype(float)
    return daily, _extract_barangay_series(df)


def fill_rate_report(delivered: pd.Series, requested: pd.Series, days: int = 30) -> None:
    both = pd.concat([delivered.rename("delivered"), requested.rename("requested")], axis=1).dropna()
    both = both[both.requested > 0]
    if both.empty:
        print("fill rate: no overlapping days between gallon_logs and the requested data.")
        return

    def rate(df):
        return df.delivered.sum() / df.requested.sum() * 100

    recent = both.tail(days)
    print(f"fill rate (delivered / requested): all {rate(both):.0f}%, last {len(recent)} days "
          f"{rate(recent):.0f}%  ({len(both)} common days)")
    if rate(both) < 90:
        print("  -> part of the demand is cut or deferred. Train on requested (--train-on requested) "
              "so the forecast reflects real demand, not capacity.")
    elif rate(both) > 105:
        print("  -> delivered > requested: check that daily_area_demand includes every order (all statuses).")


def _easter(year: int) -> date:
    a, b, c = year % 19, year // 100, year % 100
    d, e = divmod(b, 4)
    f = (b + 8) // 25
    g = (b - f + 1) // 3
    h = (19 * a + b - d - g + 15) % 30
    i, k = divmod(c, 4)
    l = (32 + 2 * e + 2 * i - h - k) % 7
    m = (a + 11 * h + 22 * l) // 451
    month, day = divmod(h + l - 7 * m + 114, 31)
    return date(year, month, day + 1)


def ph_holidays(years) -> set:
    """Fixed + movable Philippine holidays (no Eid / one-off proclamations; add those to EXTRA_HOLIDAYS)."""
    out = set()
    for y in years:
        for m, d in [(1, 1), (4, 9), (5, 1), (6, 12), (8, 21), (11, 1), (11, 2), (11, 30),
                     (12, 8), (12, 24), (12, 25), (12, 30), (12, 31)]:
            out.add(pd.Timestamp(y, m, d))
        aug31 = pd.Timestamp(y, 8, 31)                       # National Heroes Day: last Monday of August
        out.add(aug31 - pd.Timedelta(days=aug31.dayofweek))
        easter = pd.Timestamp(_easter(y))                    # Maundy Thursday, Good Friday, Black Saturday
        out.update([easter - pd.Timedelta(days=n) for n in (3, 2, 1)])
    out.update(pd.Timestamp(x) for x in EXTRA_HOLIDAYS)
    return out


def fetch_weather(start: pd.Timestamp, end: pd.Timestamp) -> pd.DataFrame:
    """Daily max temperature (C) and rainfall (mm) from Open-Meteo (free, no key): archive for past days,
    forecast API for the last few days and up to ~15 days ahead."""
    import requests
    today = local_today()

    def get(base, s, e):
        r = requests.get(base, params={
            "latitude": LAT, "longitude": LON, "start_date": s.strftime("%Y-%m-%d"),
            "end_date": e.strftime("%Y-%m-%d"), "daily": "temperature_2m_max,precipitation_sum",
            "timezone": "Asia/Manila"}, timeout=60)
        r.raise_for_status()
        d = r.json()["daily"]
        return pd.DataFrame({"tmax": d["temperature_2m_max"], "rain": d["precipitation_sum"]},
                            index=pd.to_datetime(d["time"]))

    parts = []
    arch_end = min(end, today - pd.Timedelta(days=6))
    if start <= arch_end:
        parts.append(get("https://archive-api.open-meteo.com/v1/archive", start, arch_end))
    fc_start, fc_end = max(start, arch_end + pd.Timedelta(days=1)), min(end, today + pd.Timedelta(days=15))
    if fc_start <= fc_end:
        parts.append(get("https://api.open-meteo.com/v1/forecast", fc_start, fc_end))
    return pd.concat(parts) if parts else pd.DataFrame(columns=["tmax", "rain"])


def init_exog(start: pd.Timestamp, end: pd.Timestamp, use_weather: bool = True) -> None:
    """Build the date -> [is_holiday, near_holiday, tmax, rain] table used by every model."""
    global EXOG, EXOG_COLS
    days = pd.date_range(start, end, freq="D")
    hol = ph_holidays(range(days[0].year - 1, days[-1].year + 2))
    one = pd.Timedelta(days=1)
    ex = pd.DataFrame(index=days)
    ex["is_holiday"] = [float(d in hol) for d in days]
    ex["near_holiday"] = [float(d not in hol and ((d - one) in hol or (d + one) in hol)) for d in days]
    if use_weather:
        try:
            w = fetch_weather(days[0], days[-1]).reindex(days)
            if w.dropna().empty:
                raise ValueError("no weather returned")
            clim = w.dropna().tail(30).mean()        # beyond the ~15-day forecast: recent 30-day average
            w = w.fillna(clim)
            ex["tmax"] = w["tmax"] / 40.0
            ex["rain"] = w["rain"].clip(upper=100) / 50.0
            print(f"weather loaded ({LAT}, {LON}); days beyond the ~15-day forecast use the recent average.")
        except Exception as e:
            print(f"weather unavailable ({e}); using calendar + holiday features only.")
    EXOG, EXOG_COLS = ex, list(ex.columns)
    FEATURES.extend(c for c in EXOG_COLS if c not in FEATURES)


def exog_matrix(dates) -> np.ndarray:
    dates = pd.DatetimeIndex(dates)
    if EXOG is None or not EXOG_COLS:
        return np.zeros((len(dates), 0))
    return EXOG.reindex(dates).fillna(0.0).values.astype(float)


# --------------------------------------------------------------------------
# Daily-total features & tree models  (unchanged)
# --------------------------------------------------------------------------
def features_for(hist: pd.Series, d: pd.Timestamp) -> dict:
    f = {}
    for k in LAGS:
        f[f"lag_{k}"] = hist.get(d - pd.Timedelta(days=k), np.nan)
    for w in (7, 14, 28):
        win = hist.loc[d - pd.Timedelta(days=w): d - pd.Timedelta(days=1)]
        f[f"roll_mean_{w}"] = win.mean() if len(win) else np.nan
    win7 = hist.loc[d - pd.Timedelta(days=7): d - pd.Timedelta(days=1)]
    f["roll_std_7"] = win7.std() if len(win7) > 1 else np.nan
    f["dow"] = d.dayofweek
    f["dom"] = d.day
    f["month"] = d.month
    f["is_weekend"] = int(d.dayofweek >= 5)
    f["is_payday_week"] = int(d.day in (13, 14, 15, 16, 28, 29, 30, 31, 1))
    if EXOG is not None:
        for c in EXOG_COLS:
            f[c] = float(EXOG[c].get(d, np.nan))
    return f


def build_frame(series: pd.Series, observed: pd.Series, dates) -> pd.DataFrame:
    rows = []
    for d in dates:
        r = features_for(series.loc[: d - pd.Timedelta(days=1)], d)
        r["date"] = d
        r["y"] = series.loc[d]
        r["observed"] = bool(observed.loc[d])
        rows.append(r)
    return pd.DataFrame(rows).set_index("date")


def make_lightgbm(min_child_samples: int = 25):
    import lightgbm as lgb

    return lgb.LGBMRegressor(
        n_estimators=150, learning_rate=0.03, num_leaves=4,
        min_child_samples=max(2, min_child_samples), subsample=0.7, subsample_freq=1,
        colsample_bytree=0.7, reg_lambda=10.0, random_state=42, verbose=-1,
    )


def make_xgboost():
    import xgboost as xgb

    return xgb.XGBRegressor(
        n_estimators=150, learning_rate=0.03, max_depth=2, min_child_weight=10,
        subsample=0.7, colsample_bytree=0.7, reg_lambda=10.0, random_state=42, n_jobs=2,
    )


def recursive_forecast(predict_row, series: pd.Series, start: pd.Timestamp, horizon: int):
    hist = series.copy()
    out = {}
    for i in range(horizon):
        d = start + pd.Timedelta(days=i)
        yhat = float(max(0.0, predict_row(hist, d)))
        out[d] = yhat
        hist.loc[d] = yhat
    return out


def run_tree_model(factory, series, observed, test_dates, future_start, horizon,
                   X_fn=lambda df: df[FEATURES]):
    first = series.index[0] + pd.Timedelta(days=7)
    train_dates = [d for d in series.index if d >= first and d < test_dates[0] and observed[d]]
    if not train_dates:
        train_dates = [d for d in series.index if d >= first and observed[d]]
    train = build_frame(series, observed, train_dates)

    model = factory()
    model.fit(X_fn(train), train["y"])
    test = build_frame(series, observed, test_dates)
    back = pd.Series(np.maximum(model.predict(X_fn(test)), 0.0), index=test.index)

    def test_row(hist, d):
        return model.predict(X_fn(pd.DataFrame([features_for(hist, d)])))[0]

    def fc(origin, h):
        """h-day recursive forecast from `origin`, using only days before it (test model)."""
        hist = series.loc[: origin - pd.Timedelta(days=1)]
        return np.array(list(recursive_forecast(test_row, hist, origin, h).values()))

    all_dates = [d for d in series.index if d >= first and observed[d]]
    full = build_frame(series, observed, all_dates)
    final = factory()
    final.fit(X_fn(full), full["y"])

    def predict_row(hist, d):
        row = pd.DataFrame([features_for(hist, d)])
        return final.predict(X_fn(row))[0]

    live = recursive_forecast(predict_row, series, future_start, horizon)
    return back, live, fc


# --------------------------------------------------------------------------
# Linear Regression and ARIMA (benchmarks), same contract as run_tree_model
# --------------------------------------------------------------------------
class LinearModel:
    """Ordinary least squares (tiny ridge for stability) on yesterday, last week,
    7- and 28-day averages and the weekday (one-hot)."""

    def __init__(self, ridge: float = 1e-3):
        self.ridge, self.coef = ridge, None

    def fit(self, X, y):
        X = np.c_[np.ones(len(X)), np.asarray(X, float)]
        A = X.T @ X + self.ridge * np.eye(X.shape[1])
        self.coef = np.linalg.solve(A, X.T @ np.asarray(y, float))
        return self

    def predict(self, X):
        return np.c_[np.ones(len(X)), np.asarray(X, float)] @ self.coef


def linear_X(df: pd.DataFrame) -> np.ndarray:
    num = df[["lag_1", "lag_7", "roll_mean_7", "roll_mean_28"]].to_numpy(float)
    dow = np.eye(7)[df["dow"].astype(int).to_numpy()][:, 1:]   # Monday = reference day
    return np.c_[num, dow]


def run_linear_model(series, observed, test_dates, future_start, horizon):
    return run_tree_model(LinearModel, series, observed, test_dates, future_start, horizon, X_fn=linear_X)


def run_arima_model(series, observed, test_dates, future_start, horizon):
    """Seasonal ARIMA(1,0,1)(1,0,1)7 with a constant. Uses only past gallon totals.
    Backtest = one-day-ahead forecasts with parameters fitted on the training part."""
    from statsmodels.tsa.statespace.sarimax import SARIMAX

    y = series.astype(float).asfreq("D")
    cfg = dict(order=(1, 0, 1), seasonal_order=(1, 0, 1, 7), trend="c",
               enforce_stationarity=False, enforce_invertibility=False)
    train = y[y.index < test_dates[0]]
    res = SARIMAX(train, **cfg).fit(disp=False, maxiter=300)
    one_step = res.apply(y).get_prediction(start=test_dates[0], end=test_dates[-1], dynamic=False)
    back = pd.Series(np.maximum(one_step.predicted_mean.to_numpy(), 0.0), index=test_dates)

    def fc(origin, h):
        """h-day forecast from `origin` with the test parameters, using only days before it."""
        r = res.apply(y.loc[: origin - pd.Timedelta(days=1)])
        return np.maximum(r.forecast(steps=h).to_numpy(), 0.0)

    full = SARIMAX(y, **cfg).fit(disp=False, maxiter=300)
    steps = (future_start - y.index[-1]).days + horizon - 1
    f_all = full.forecast(steps=steps)
    live = {d: float(max(0.0, f_all.loc[d])) for d in
            [future_start + pd.Timedelta(days=k) for k in range(horizon)] if d in f_all.index}
    return back, live, fc


# --------------------------------------------------------------------------
# LSTM for the daily total
# --------------------------------------------------------------------------
def run_lstm_model(series, observed, test_dates, future_start, horizon,
                   n_seeds: int | None = None, units: int | None = None):
    """LSTM that predicts how far a day will be ABOVE or BELOW the average of the previous 28 days
    (the level comes for free; the network learns weekday, holiday and weather effects on top).
    Huber loss (close to absolute error, which WAPE/MAE measure). n_seeds networks with different
    random starts are averaged, which makes the result stable on a small data set.
    Same contract as run_tree_model: returns (backtest predictions, live forecast, fc)."""
    import tensorflow as tf
    from tensorflow.keras import Model, layers

    n_seeds = n_seeds or LSTM_SEEDS
    units = units or LSTM_UNITS
    W = LSTM_WINDOW
    vals = series.values.astype(float)
    idx = series.index
    scale = max(float(series[observed].mean()), 1.0)
    k_ex = len(EXOG_COLS)

    def x_seq(v, dates):                     # last W days: gallons, weekday, holidays/weather
        dates = pd.DatetimeIndex(dates)
        a = 2 * np.pi * dates.dayofweek.values / 7
        base = np.stack([np.asarray(v, float) / scale, np.sin(a), np.cos(a)], 1)
        return np.concatenate([base, exog_matrix(dates)], 1)

    def dec(day, hist):                      # target day: weekday, 7-day level, holidays/weather
        a = 2 * np.pi * day.dayofweek / 7
        return [np.sin(a), np.cos(a), float(np.mean(hist[-7:])) / scale] + list(exog_matrix([day])[0])

    def level(hist):                         # the network predicts the deviation from this average.
        return float(np.mean(hist[-LSTM_LEVEL_DAYS:]))   # 28 days: steady, so 30-day forecasts do not drift

    def make_xy(positions):
        X = np.array([x_seq(vals[i - W:i], idx[i - W:i]) for i in positions], dtype="float32")
        D = np.array([dec(idx[i], vals[:i]) for i in positions], dtype="float32")
        L = np.array([level(vals[:i]) for i in positions])
        y = ((vals[positions] - L) / scale).astype("float32")
        return X, D, y, L

    def fit_one(X, D, y, seed):
        tf.keras.utils.set_random_seed(seed)
        seq = layers.Input((W, 3 + k_ex))
        d = layers.Input((3 + k_ex,))
        h = layers.LSTM(units, dropout=0.1)(seq)
        z = layers.Dense(16, activation="relu")(layers.Concatenate()([h, d]))
        z = layers.Dropout(0.2)(z)
        m = Model([seq, d], layers.Dense(1)(z))
        m.compile(optimizer=tf.keras.optimizers.Adam(1e-3), loss=tf.keras.losses.Huber(delta=0.5))
        cut = int(len(y) * 0.85)             # last 15% of the training days = validation (early stopping)
        m.fit([X[:cut], D[:cut]], y[:cut], validation_data=([X[cut:], D[cut:]], y[cut:]),
              epochs=200, batch_size=32, verbose=0,
              callbacks=[tf.keras.callbacks.EarlyStopping(patience=20, restore_best_weights=True)])
        return m

    def fit(positions):
        X, D, y, _ = make_xy(positions)
        return [fit_one(X, D, y, SEED + s) for s in range(n_seeds)]

    def predict(models, X, D, L):
        X, D = tf.constant(X, tf.float32), tf.constant(D, tf.float32)
        r = np.mean([m([X, D], training=False).numpy().ravel() for m in models], axis=0)
        return np.maximum(L + r * scale, 0.0)

    def recursive(models, hist_v, hist_d, start, h):
        hv, hd, out = list(hist_v), list(hist_d), []
        for k in range(h):
            d = start + pd.Timedelta(days=k)
            x = x_seq(hv[-W:], hd[-W:])[None].astype("float32")
            dd = np.array([dec(d, hv)], dtype="float32")
            yhat = float(predict(models, x, dd, np.array([level(hv)]))[0])
            out.append(yhat)
            hv.append(yhat)
            hd.append(d)
        return out

    first_pos = 28                           # 28 days of history for the 28-day level
    test_pos = list(idx.get_indexer(test_dates))
    train_pos = [i for i in range(first_pos, len(idx)) if observed.iloc[i] and i < test_pos[0]]
    if not train_pos:
        train_pos = [i for i in range(first_pos, len(idx)) if observed.iloc[i]]
    models = fit(train_pos)
    Xt, Dt, _, Lt = make_xy(test_pos)
    back = pd.Series(predict(models, Xt, Dt, Lt), index=test_dates)

    def fc(origin, h):
        """h-day recursive forecast from `origin`, using only days before it (test model)."""
        p = idx.get_loc(origin)
        return np.array(recursive(models, vals[:p], idx[:p], origin, h))

    models_full = fit([i for i in range(first_pos, len(idx)) if observed.iloc[i]])
    live_vals = recursive(models_full, vals, idx, future_start, horizon)
    live = {future_start + pd.Timedelta(days=k): v for k, v in enumerate(live_vals)}
    return back, live, fc


# --------------------------------------------------------------------------
# NEW: per-barangay forecasting (global LSTM + global LightGBM)
# --------------------------------------------------------------------------
def build_area_panel(by_barangay: dict[str, pd.Series], observed: pd.Series | None = None) -> pd.DataFrame:
    """Daily gallons per barangay. A barangay with no row on a LOGGED day = 0 gallons (real zero).
    A day with no logs at all (missing data) is interpolated, never treated as zero, and flagged in
    panel.attrs['obs'] so scoring can skip it."""
    raw = pd.DataFrame(by_barangay)
    full = pd.date_range(raw.index.min(), raw.index.max(), freq="D")
    raw = raw.reindex(full)
    if observed is not None:
        obs = np.asarray(observed.reindex(full, fill_value=False), dtype=bool)
    else:
        obs = full.isin(raw.dropna(how="all").index)
    raw.loc[obs] = raw.loc[obs].fillna(0.0)
    panel = raw.interpolate(limit_direction="both").fillna(0.0)
    panel.attrs["obs"] = obs
    return panel


def make_samples(panel: pd.DataFrame, origins, with_target: bool = True, h: int = A_HORIZON) -> dict:
    Y = panel.values.astype(float)
    T, B = Y.shape
    ext = pd.date_range(panel.index[0], periods=T + h, freq="D")
    dow = ext.dayofweek.values
    ex_all = exog_matrix(ext)
    obs = panel.attrs.get("obs")
    obs_ext = np.r_[np.asarray(obs, dtype=bool), np.ones(h, dtype=bool)] if obs is not None \
        else np.ones(T + h, dtype=bool)
    win, wdow, fdow, bid, org, tgt, wex, fex, ymask = [], [], [], [], [], [], [], [], []
    for t in origins:
        for b in range(B):
            win.append(Y[t - A_WINDOW + 1:t + 1, b])
            wdow.append(dow[t - A_WINDOW + 1:t + 1])
            fdow.append(dow[t + 1:t + 1 + h])
            wex.append(ex_all[t - A_WINDOW + 1:t + 1])
            fex.append(ex_all[t + 1:t + 1 + h])
            bid.append(b)
            org.append(t)
            if with_target:
                tgt.append(Y[t + 1:t + 1 + h, b])
                ymask.append(obs_ext[t + 1:t + 1 + h])
    S = dict(win=np.array(win), wdow=np.array(wdow), fdow=np.array(fdow),
             bid=np.array(bid), org=np.array(org), wex=np.array(wex), fex=np.array(fex))
    if with_target:
        S["y"] = np.array(tgt)
        S["ymask"] = np.array(ymask)
    return S


def _lgb_matrix(S: dict) -> np.ndarray:
    w = S["win"]
    nz = w > 0
    since = np.where(nz.any(1), np.argmax(nz[:, ::-1], axis=1), A_WINDOW)
    base = np.column_stack([w[:, -1], w[:, -7:].mean(1), w[:, -14:].mean(1),
                            w.mean(1), nz.mean(1), since])
    n = len(base)
    h = S["fdow"].shape[1]
    return np.column_stack([np.repeat(base, h, 0),
                            np.tile(np.arange(1, h + 1), n),
                            np.repeat(S["bid"], h),
                            S["fdow"].reshape(-1),
                            S["fex"].reshape(n * h, S["fex"].shape[2])])


def area_lgb(train: dict, test: dict) -> np.ndarray:
    import lightgbm as lgb
    m = lgb.LGBMRegressor(objective="tweedie", tweedie_variance_power=1.3, n_estimators=400,
                          learning_rate=0.03, num_leaves=15, min_child_samples=30, subsample=0.8,
                          subsample_freq=1, colsample_bytree=0.8, random_state=SEED, verbose=-1)
    m.fit(_lgb_matrix(train), train["y"].reshape(-1), categorical_feature=[7, 8])
    return m.predict(_lgb_matrix(test)).clip(0).reshape(-1, test["fdow"].shape[1])


def _lstm_inputs(S: dict) -> list:
    ang = 2 * np.pi * S["wdow"] / 7
    seq = np.concatenate([np.log1p(S["win"])[..., None], np.sin(ang)[..., None],
                          np.cos(ang)[..., None], S["wex"]], -1).astype("float32")
    fa = 2 * np.pi * S["fdow"] / 7
    return [seq, S["bid"].reshape(-1, 1).astype("int32"),
            np.concatenate([np.sin(fa), np.cos(fa),
                            S["fex"].reshape(len(fa), fa.shape[1] * S["fex"].shape[2])], 1).astype("float32")]


def area_lstm(train: dict, test: dict, n_area: int) -> np.ndarray:
    import tensorflow as tf
    from tensorflow.keras import Model, layers
    tf.keras.utils.set_random_seed(SEED)
    h_out = train["fdow"].shape[1]
    seq = layers.Input((A_WINDOW, 3 + train["wex"].shape[2]))
    bid = layers.Input((1,), dtype="int32")
    fut = layers.Input((h_out * (2 + train["fex"].shape[2]),))
    h = layers.LSTM(48)(seq)
    e = layers.Flatten()(layers.Embedding(n_area, 4)(bid))
    z = layers.Dense(64, activation="relu")(layers.Concatenate()([h, e, fut]))
    z = layers.Dropout(0.2)(z)
    m = Model([seq, bid, fut], layers.Dense(h_out)(z))
    m.compile(optimizer=tf.keras.optimizers.Adam(1e-3), loss="mse")

    scale = max(float(train["y"].mean()), 1.0)
    X = _lstm_inputs(train)
    y = (train["y"] / scale).astype("float32")
    order = np.argsort(train["org"], kind="stable")
    cut = int(len(order) * 0.85)
    tr, va = order[:cut], order[cut:]
    m.fit([a[tr] for a in X], y[tr], validation_data=([a[va] for a in X], y[va]),
          epochs=80, batch_size=128, verbose=0,
          callbacks=[tf.keras.callbacks.EarlyStopping(patience=8, restore_best_weights=True)])
    return (m.predict(_lstm_inputs(test), verbose=0) * scale).clip(0)


def _area_fit(name, train, test, n_area):
    return area_lstm(train, test, n_area) if name == "lstm" else area_lgb(train, test)


def area_forecast(panel: pd.DataFrame, models: list[str]) -> dict[str, pd.DataFrame]:
    """{model: DataFrame(index=forecast_date, columns=area)}"""
    T, B = panel.shape
    train = make_samples(panel, range(A_WINDOW - 1, T - A_HORIZON))
    cur = make_samples(panel, [T - 1], with_target=False)
    days = pd.date_range(panel.index[-1] + pd.Timedelta(days=1), periods=A_HORIZON, freq="D")
    out = {}
    for name in models:
        try:
            out[name] = pd.DataFrame(_area_fit(name, train, cur, B).T, index=days, columns=panel.columns)
        except Exception as ex:
            print(f"  ! {name} per-barangay forecast failed: {ex}")
    return out



# --------------------------------------------------------------------------
# Weekly / monthly totals (daily-total series)
# --------------------------------------------------------------------------
PERIODS = [  # (label, start_idx, end_idx, kind)  idx are 0-based days after the last logged day
    ("tomorrow", 0, 1, "tomorrow"),
    ("week_1", 0, 7, "week"),
    ("week_2", 7, 14, "week"),
    ("week_3", 14, 21, "week"),
    ("week_4", 21, 28, "week"),
    ("next_30d", 0, TOTAL_H, "month"),
]
def build_summaries(pf: dict, ranges: dict, primary: str, run_date, now_iso: str,
                    known: pd.Series | None = None) -> list[dict]:
    """known = requested gallons already placed for future dates; a forecast is never below them."""
    rows = []
    for name, s in pf.items():
        for label, a, b, kind in PERIODS:
            v = float(s.iloc[a:b].sum())
            lo, hi = ranges.get(name, {}).get(kind, (1.0, 1.0))
            kn = 0.0
            if known is not None and len(known):
                kn = float(known[(known.index >= s.index[a]) & (known.index <= s.index[b - 1])].sum())
            v = max(v, kn)
            lo_v, hi_v = min(max(v * lo, kn), v), max(v * hi, v)   # range always brackets the forecast
            rows.append({"run_date": str(run_date.date()), "period": label,
                         "start_date": str(s.index[a].date()), "end_date": str(s.index[b - 1].date()),
                         "predicted_gallons": round(v, 1), "low_gallons": round(lo_v, 1),
                         "high_gallons": round(hi_v, 1), "known_orders_gallons": round(kn, 1),
                         "model_version": name,
                         "is_primary": name == primary, "created_at": now_iso})
    return rows

# --------------------------------------------------------------------------
# NEW: delivery schedule = 3-tier rule queue + forecast volume
# --------------------------------------------------------------------------
def fetch_area_demand(url: str, key: str, delivery_date: date) -> pd.DataFrame:
    rows = _rest_get(f"{url}/rest/v1/daily_area_demand", key,
                     {"select": "delivery_date,area,orders,gallons",
                      "delivery_date": f"eq.{delivery_date.isoformat()}"})
    df = pd.DataFrame(rows, columns=["delivery_date", "area", "orders", "gallons"])
    df["area"] = df["area"].astype(str).str.strip()
    df["orders"] = pd.to_numeric(df["orders"], errors="coerce").fillna(0).astype(int)
    df["gallons"] = pd.to_numeric(df["gallons"], errors="coerce").fillna(0.0)
    return df


def build_delivery_schedule(demand: pd.DataFrame, last_delivery: dict, forecast: pd.DataFrame,
                            delivery_date: date, driver_ids: list[str] | None = None,
                            max_gallons_per_driver: float = 200.0) -> list[dict]:
    """
    demand        : area, orders, gallons for delivery_date (daily_area_demand)
    last_delivery : {area: Timestamp of last delivery}   (from daily_sales: deliveries + manual logs)
    forecast      : index = forecast_date, columns = area  (primary model, gallons)

    Tier 1: orders >= 3 and no delivery in 3+ days | Tier 2: no delivery in 3+ days | Tier 3: normal.
    Inside a tier: higher forecast gallons (next 3 days) first, then longest wait.
    Areas are added whole, in that order, until the 300-gal daily target is reached (no ceiling, so the
    last area may carry the route past 300). The rest stay pending and their tier rises next rebuild.
    """
    if demand.empty:
        return []
    dd = pd.Timestamp(delivery_date)
    fc_win = forecast.loc[(forecast.index >= dd) & (forecast.index < dd + pd.Timedelta(days=FORECAST_DAYS))]
    fc = fc_win.sum() if len(fc_win) else pd.Series(dtype=float)

    df = demand.copy()
    df["days_since"] = [(dd - last_delivery[a]).days if a in last_delivery else 999 for a in df["area"]]
    df["forecast_gal_3d"] = df["area"].map(fc).fillna(0.0).astype(float)
    df["tier"] = np.where((df.orders >= TIER1_MIN_ORDERS) & (df.days_since >= STALE_DAYS), 1,
                          np.where(df.days_since >= STALE_DAYS, 2, 3))
    df = df.sort_values(["tier", "forecast_gal_3d", "days_since"],
                        ascending=[True, False, False]).reset_index(drop=True)

    loads = {d: 0.0 for d in (driver_ids or [])}
    total, rank, rows = 0.0, 0, []
    for _, r in df.iterrows():
        scheduled = total < TARGET
        row = {"delivery_date": delivery_date.isoformat(), "area": r.area, "tier": int(r.tier),
               "orders": int(r.orders), "gallons": round(float(r.gallons), 2),
               "forecast_gal_3d": round(r.forecast_gal_3d, 1), "days_since": int(r.days_since),
               "scheduled": bool(scheduled), "priority_rank": None, "driver_id": None,
               "over_capacity": False}
        if scheduled:
            total += r.gallons
            rank += 1
            row["priority_rank"] = rank
            if loads:
                d = min(loads, key=loads.get)
                loads[d] += r.gallons
                row.update(driver_id=d, over_capacity=loads[d] > max_gallons_per_driver)
        rows.append(row)
    status = "target met" if total >= TARGET else "below target, no more demand"
    print(f"route load {total:.0f} gal vs {TARGET:.0f} target ({status}); "
          f"{sum(not r['scheduled'] for r in rows)} area(s) deferred")
    return rows


# --------------------------------------------------------------------------
# Metrics & Supabase writer
# --------------------------------------------------------------------------
MAPE_MIN_SHARE = 0.3   # MAPE only counts days with at least 30% of a normal (median) day's gallons


def backtest_rows(run_at: str, name: str, back: pd.Series, series: pd.Series, observed: pd.Series) -> list[dict]:
    """One row per test day with sales: the model's test prediction and what was really sold.
    Saved to model_backtest (supabase/13) so the app can compare every model day by day."""
    return [{"run_at": run_at, "model_version": name, "forecast_date": str(d.date()),
             "predicted_gallons": round(float(back[d]), 2), "actual_gallons": round(float(series[d]), 2)}
            for d in back.index if bool(observed.get(d, False))]


def save_backtest(url: str, key: str, rows: list[dict]) -> None:
    if not rows:
        return
    try:
        post(url, key, "model_backtest", rows, "run_at,model_version,forecast_date", False)
        print(f"saved {len(rows)} model_backtest rows (day-by-day test) to Supabase")
    except Exception as e:
        print(f"model_backtest not saved ({e}). Run supabase/13_model_backtest_days.sql to create it.")


def rank_key(m: dict) -> tuple:
    """Model ranking: lowest WAPE first; ties go to MAE, then RMSE, then MAPE (same as the app)."""
    return (m["wape"], m["mae"], m["rmse"], m["mape"])


def metrics(actual: pd.Series, pred: pd.Series) -> dict:
    """MAPE divides each error by that day's gallons, so one day with 5 gal sold and 200 forecast
    counts as a 3900% error and swamps the average. MAPE therefore skips very low days
    (< 30% of the median day: closed / half days, unlogged days). WAPE, MAE and RMSE use every day."""
    e = actual - pred
    floor = MAPE_MIN_SHARE * float(actual[actual > 0].median()) if (actual > 0).any() else 0.0
    ok = actual >= max(floor, 1e-9)
    mape = float((np.abs(e[ok]) / actual[ok]).mean() * 100) if ok.any() else 0.0
    return {"mae": float(np.abs(e).mean()), "rmse": float(np.sqrt((e ** 2).mean())),
            "mape": mape, "wape": float(np.abs(e).sum() / max(actual.sum(), 1e-9) * 100),
            "n": int(len(actual)), "mape_skipped": int((~ok).sum())}


TEST_START = "2026-11-03"   # every model is tested on the same days: this date -> the last finished day


def test_window(series: pd.Series, start: str = TEST_START, end: str | None = None) -> list:
    """Test days = start -> end (default: the last finished day). Models train on the days before
    start, are tested on these days, then retrain on everything for the live forecast.
    Use --test-end only to tune settings on an earlier period without touching the real test days."""
    s = pd.Timestamp(start)
    e = pd.Timestamp(end) if end else series.index[-1]
    dates = [d for d in series.index if s <= d <= e]
    if len(dates) < 7 or series.index.get_loc(dates[0]) < LSTM_WINDOW + 28:
        raise SystemExit(f"Test start {start} leaves too little data: need 7+ test days and "
                         f"{LSTM_WINDOW + 28}+ training days before it.")
    return dates


def report_low_days(series: pd.Series, observed: pd.Series, test_dates: list) -> None:
    """Show the very low days in the test window: they are what pushed MAPE above 100% before."""
    t = series.loc[test_dates][observed.loc[test_dates]]
    floor = MAPE_MIN_SHARE * float(t[t > 0].median()) if (t > 0).any() else 0.0
    low = t[t < floor]
    if len(low):
        print(f"{len(low)} test day(s) below {floor:.0f} gal (30% of a normal day), left out of MAPE only: "
              + ", ".join(f"{d.date()} {v:.0f}" for d, v in low.items()))
        print("  -> check these days in the app: closed, half day, or sales not logged?")


# --------------------------------------------------------------------------
# Baselines, weekly/monthly backtest, significance test, full evaluation
# --------------------------------------------------------------------------
BASELINES = {   # name -> description. Metrics only, never ranked or primary. Every model should beat them.
    "baseline": "average of previous 7 days",
    "baseline_30": "average of previous 30 days",
    "naive_1": "yesterday's gallons",
    "naive_7": "same weekday last week",
}
SCOPES = [("daily_total", 1, "1 day ahead"),          # (model_metrics.scope, days, description)
          ("weekly_total", 7, "7-day total"),
          ("monthly_total", 30, "30-day total")]


def baseline_forecast(name: str, hist, h: int) -> np.ndarray:
    """Forecast h days after `hist` (array of past daily gallons) with a baseline rule."""
    hist = np.asarray(hist, float)
    if name == "naive_7":                              # repeat last week day by day
        last7 = hist[-7:]
        return np.array([last7[k % len(last7)] for k in range(h)])
    n = {"naive_1": 1, "baseline": 7, "baseline_30": 30}[name]
    return np.full(h, float(hist[-n:].mean()))


def run_baseline(name, series, observed, test_dates, future_start, horizon):
    """Same contract as the models: (1-day-ahead test predictions, live forecast, fc)."""
    vals, idx = series.values.astype(float), series.index
    back = pd.Series([baseline_forecast(name, vals[:idx.get_loc(d)], 1)[0] for d in test_dates],
                     index=test_dates)

    def fc(origin, h):
        return baseline_forecast(name, vals[:idx.get_loc(origin)], h)

    live_v = baseline_forecast(name, vals, horizon)
    live = {future_start + pd.Timedelta(days=k): float(v) for k, v in enumerate(live_v)}
    return back, live, fc


def horizon_metrics(fc, series: pd.Series, observed: pd.Series, test_dates: list, h: int) -> dict | None:
    """Real h-day test: from every test day that still has h test days after it, forecast h days
    using only the days before it, then compare the forecast total with the actual total
    (both summed over the days that have sales logged). None if the test period is shorter than h."""
    last = test_dates[-1]
    act, pred = [], []
    for o in test_dates:
        days = pd.date_range(o, periods=h, freq="D")
        if days[-1] > last:
            break
        m = observed.loc[days].to_numpy()
        if not m.any():
            continue
        p = np.asarray(fc(o, h), float)
        act.append(float(series.loc[days].to_numpy()[m].sum()))
        pred.append(float(p[m].sum()))
    if not act:
        return None
    return metrics(pd.Series(act), pd.Series(pred))


def dm_test(err_a: np.ndarray, err_b: np.ndarray) -> float:
    """Diebold-Mariano test (Harvey-Leybourne-Newbold small-sample correction) on absolute daily
    errors. Returns the p-value: below 0.05 = the two models' accuracy really differs."""
    d = np.abs(np.asarray(err_a, float)) - np.abs(np.asarray(err_b, float))
    n = len(d)
    if n < 3 or np.allclose(d, d[0]):
        return 1.0
    stat = d.mean() / np.sqrt(d.var(ddof=0) / n)
    stat *= np.sqrt((n - 1) / n)                       # HLN correction for 1-step-ahead forecasts
    try:
        from scipy.stats import t
        return float(2 * t.sf(abs(stat), n - 1))
    except Exception:                                  # no scipy: normal approximation
        from math import erfc, sqrt
        return float(erfc(abs(stat) / sqrt(2)))


MODEL_RUNNERS = {
    "lstm": lambda *a: run_lstm_model(*a),
    "lightgbm": lambda *a: run_tree_model(make_lightgbm, *a),
    "xgboost": lambda *a: run_tree_model(make_xgboost, *a),
    "arima": lambda *a: run_arima_model(*a),
    "linear": lambda *a: run_linear_model(*a),
}


def evaluate_all(models: list[str], series: pd.Series, observed: pd.Series, test_dates: list,
                 future_start: pd.Timestamp, horizon: int, now_iso: str) -> dict:
    """Train and test every model and baseline on the same days, in every scope.
    Returns dict(scores={scope: {name: metrics}}, live={name: {date: gallons}},
                 metric_rows=[model_metrics rows], bt_rows=[model_backtest rows],
                 ranking={scope: [model names, best first]}, errors={name: daily errors})."""
    scores = {s: {} for s, _, _ in SCOPES}
    live_all, metric_rows, bt_rows, errors = {}, [], [], {}
    n_test = len(test_dates)
    for name in [*models, *BASELINES]:
        try:
            if name in BASELINES:
                back, live, fc = run_baseline(name, series, observed, test_dates, future_start, horizon)
            else:
                back, live, fc = MODEL_RUNNERS[name](series, observed, test_dates, future_start, horizon)
        except Exception as e:                       # ImportError (tensorflow/xgboost) or fit failure
            print(f"{name:11s} SKIPPED: {skip_reason(e)}")
            continue
        live_all[name] = live
        mask = observed.loc[back.index]
        actual = series.loc[back.index][mask]
        errors[name] = (actual - back[mask]).to_numpy()
        bt_rows += backtest_rows(now_iso, name, back, series, observed)
        for scope, h, _ in SCOPES:
            if h == 1:
                m = metrics(actual, back[mask])
            elif h <= n_test:
                m = horizon_metrics(fc, series, observed, test_dates, h)
            else:
                m = None
            if m is None:
                continue
            scores[scope][name] = m
            metric_rows.append({"run_at": now_iso, "model_version": name, "scope": scope,
                                "mae": round(m["mae"], 3), "rmse": round(m["rmse"], 3),
                                "mape": round(m["mape"], 3), "wape": round(m["wape"], 3), "n": m["n"]})
        d = scores["daily_total"].get(name)
        if d:
            print(f"{name:11s} {'tested' if name in BASELINES else 'trained'}  daily WAPE {d['wape']:5.1f}%  MAE {d['mae']:7.2f}  "
                  f"RMSE {d['rmse']:7.2f}  MAPE {d['mape']:5.1f}%  (n={d['n']})")
    ranking = {s: sorted((n for n in models if n in scores[s]), key=lambda n: rank_key(scores[s][n]))
               for s, _, _ in SCOPES}
    return dict(scores=scores, live=live_all, metric_rows=metric_rows, bt_rows=bt_rows,
                ranking=ranking, errors=errors)


def print_rankings(ev: dict, test_dates: list) -> None:
    """One table per scope: models ranked (WAPE, ties MAE, RMSE, MAPE), then the baselines."""
    best_base = lambda sc: min((b for b in BASELINES if b in sc), key=lambda b: sc[b]["wape"], default=None)
    for scope, h, label in SCOPES:
        sc, rk = ev["scores"][scope], ev["ranking"][scope]
        if not rk:
            print(f"\n{scope}: skipped (needs at least {h} test days, have {len(test_dates)})")
            continue
        n = sc[rk[0]]["n"]
        note = "" if h == 1 else f", {n} overlapping windows"
        if h > 1 and n < 10:
            note += " - few windows: treat this ranking as indicative only"
        print(f"\n{scope} ({label}{note}). Lower is better.")
        print(f"  {'#':>2}  {'model':11s} {'WAPE':>6} {'MAE':>8} {'RMSE':>8} {'MAPE':>6}"
              + ("   DM p vs #1" if h == 1 else ""))
        for i, name in enumerate(rk, 1):
            m = sc[name]
            dm = ""
            if h == 1:
                dm = "         -" if i == 1 else f"  {dm_test(ev['errors'][name], ev['errors'][rk[0]]):10.3f}"
            print(f"  {i:>2}  {name:11s} {m['wape']:5.1f}% {m['mae']:8.1f} {m['rmse']:8.1f} {m['mape']:5.1f}%{dm}")
        for b in BASELINES:
            if b in sc:
                m = sc[b]
                print(f"   -  {b:11s} {m['wape']:5.1f}% {m['mae']:8.1f} {m['rmse']:8.1f} {m['mape']:5.1f}%"
                      f"   ({BASELINES[b]})")
        bb = best_base(sc)
        if bb:
            beat = [nm for nm in rk if sc[nm]["wape"] < sc[bb]["wape"]]
            print(f"  {len(beat)}/{len(rk)} models beat the best baseline ({bb}, WAPE {sc[bb]['wape']:.1f}%)")
        if h == 1 and len(rk) > 1:
            print("  DM p = Diebold-Mariano test against rank 1: below 0.05 means the difference is real,"
                  " above 0.05 means it may be chance.")


def post(url: str, key: str, table: str, rows: list[dict], on_conflict: str | None, ignore_duplicates: bool):
    import requests

    if not rows:
        return
    prefer = "resolution=ignore-duplicates" if ignore_duplicates else "resolution=merge-duplicates"
    headers = {"apikey": key, "Authorization": f"Bearer {key}",
               "Content-Type": "application/json", "Prefer": prefer}
    for i in range(0, len(rows), 500):
        r = requests.post(f"{url}/rest/v1/{table}", headers=headers,
                          params={"on_conflict": on_conflict} if on_conflict else None,
                          data=json.dumps(rows[i: i + 500]), timeout=60)
        if r.status_code >= 300:
            raise RuntimeError(f"{table}: {r.status_code} {r.text}")


def post_forecasts(url: str, key: str, table: str, rows: list[dict], date_field: str, on_conflict: str) -> None:
    """Save forecasts without rewriting history.
    Days after today: replaced by the newest run (latest information).
    Today and earlier: inserted only if no forecast exists yet. A day that has started keeps the
    forecast that was made BEFORE it, so 'stored forecast vs. actual' in the app stays honest
    even when sales logging is a few days behind."""
    cut = str(local_today().date())
    future = [r for r in rows if r[date_field] > cut]
    started = [r for r in rows if r[date_field] <= cut]
    post(url, key, table, future, on_conflict, False)
    post(url, key, table, started, on_conflict, True)


def history_rows_from(forecast_rows: list[dict], made_on: str) -> list[dict]:
    """forecasts rows -> forecast_history rows (the table the Forecast History card compares with sales)."""
    return [{"target_date": r["forecast_date"], "model": r["model_version"],
             "predicted_gallons": max(0.0, r["predicted_gallons"]), "made_on": made_on,
             "created_at": r["created_at"]} for r in forecast_rows]


# --------------------------------------------------------------------------
# CLI entry point
# --------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--csv", help="read a CSV (log_date,gallons,area[,channel]) instead of Supabase")
    ap.add_argument("--test-start", default=TEST_START,
                    help="first test day (YYYY-MM-DD); every model is tested from here to --test-end")
    ap.add_argument("--test-end", default=None,
                    help="last test day (default: the last finished day). Set it only to tune on an earlier period")
    ap.add_argument("--lstm-seeds", type=int, default=LSTM_SEEDS,
                    help="LSTM networks averaged (default 5; 1 = fastest, less stable)")
    ap.add_argument("--primary", choices=["auto", "lstm", "lightgbm", "xgboost", "arima", "linear"], default="auto",
                    help="model marked is_primary (Delivery Schedule, per-barangay). auto = rank 1 by WAPE "
                         "(ties: MAE, RMSE, MAPE) among the models that ran")
    ap.add_argument("--dry-run", action="store_true", help="write CSVs instead of posting to Supabase")
    ap.add_argument("--out", default="forecast_output")
    ap.add_argument("--schedule-date", help="YYYY-MM-DD to schedule from daily_area_demand")
    ap.add_argument("--drivers", nargs="*", default=[], help="optional driver IDs to split the route")
    ap.add_argument("--max-gallons", type=float, default=200.0, help="per-driver gallon threshold")
    ap.add_argument("--train-on", choices=["delivered", "requested"], default="delivered",
                    help="demand series to learn from: daily_sales (delivered) or daily_area_demand (requested)")
    ap.add_argument("--requested-csv", help="requested demand CSV (log_date,gallons,area) instead of daily_area_demand")
    ap.add_argument("--no-weather", action="store_true", help="skip the Open-Meteo weather download")
    args = ap.parse_args()
    globals()["LSTM_SEEDS"] = max(1, args.lstm_seeds)

    url = normalize_supabase_url(os.environ.get("SUPABASE_URL", ""))
    key = os.environ.get("SUPABASE_SERVICE_KEY", "")

    if args.csv:
        daily, by_barangay, delivered_by = load_from_csv(args.csv)
    else:
        if not url or not key:
            raise SystemExit("Set SUPABASE_URL and SUPABASE_SERVICE_KEY, or pass --csv.")
        daily, by_barangay, delivered_by = load_from_supabase(url, key)

    today = local_today()
    # Today is still in progress: its partial sales would look like a very low day and drag every
    # forecast down. Train only on finished days.
    daily = daily[daily.index < today]
    by_barangay = {a: s[s.index < today] for a, s in by_barangay.items() if (s.index < today).any()}
    delivered_daily = daily
    req_daily = None
    try:
        if args.requested_csv or (not args.csv and url and key):
            req_daily, req_by = load_requested(url, key, args.requested_csv)
    except Exception as e:
        print(f"requested data unavailable ({e}).")
    if req_daily is not None:
        fill_rate_report(delivered_daily, req_daily)
    if args.train_on == "requested":
        if req_daily is None:
            print("--train-on requested: no requested data found, falling back to delivered.")
        else:                                   # today and later are still receiving orders: not complete
            daily = req_daily[req_daily.index < today]
            by_barangay = {a: s[s.index < today] for a, s in req_by.items() if (s.index < today).any()}
            print("training on REQUESTED gallons.")

    series, observed = to_continuous(daily)
    if len(series) < LSTM_WINDOW + 2:
        raise SystemExit(f"Need at least {LSTM_WINDOW + 2} continuous days, got {len(series)}.")

    last = series.index[-1]
    future_start = last + pd.Timedelta(days=1)
    horizon = max(TOTAL_H, (today - last).days + TOTAL_H)   # 30 days per model (weekly / monthly totals in the app)
    init_exog(series.index[0], last + pd.Timedelta(days=max(TOTAL_H, A_HORIZON, horizon) + 30),
              use_weather=not args.no_weather)
    n_gap = int((~observed).sum())
    if n_gap:
        print(f"{n_gap} day(s) in the range have no logs at all: interpolated for features, "
              f"excluded from daily scoring.")
    known = req_daily[req_daily.index > last] if req_daily is not None else None
    test_dates = test_window(series, args.test_start, args.test_end)

    print(f"{len(daily)} logged days, {series.index[0].date()} -> {last.date()}")
    print(f"train {series.index[0].date()} -> {(test_dates[0] - pd.Timedelta(days=1)).date()}, "
          f"test {test_dates[0].date()} -> {test_dates[-1].date()} ({len(test_dates)} days), "
          f"then every model retrains on all days and forecasts {horizon}d")
    report_low_days(series, observed, test_dates)

    # ---------------- daily total: 5 models + 4 baselines, tested daily / weekly / monthly ----------
    runners = list(MODEL_RUNNERS)
    now_iso = datetime.now(timezone.utc).isoformat()
    ev = evaluate_all(runners, series, observed, test_dates, future_start, horizon, now_iso)
    print_rankings(ev, test_dates)
    metric_rows, bt_rows = ev["metric_rows"], ev["bt_rows"]
    ranking = ev["ranking"]["daily_total"]

    forecast_rows: list[dict] = []
    for name in runners:                                  # baselines are not saved as forecasts
        for d, v in ev["live"].get(name, {}).items():
            forecast_rows.append({"forecast_date": str(d.date()), "predicted_gallons": round(float(v), 2),
                                  "model_version": name, "is_primary": False, "created_at": now_iso})

    # is_primary: daily rank 1 (--primary auto), or the --primary model when it ran.
    ran = {r["model_version"] for r in forecast_rows}
    if args.primary != "auto" and args.primary in ran:
        daily_primary = args.primary
    else:
        daily_primary = ranking[0] if ranking else None
    for r in forecast_rows:
        r["is_primary"] = r["model_version"] == daily_primary
    if daily_primary:
        wk = ev["ranking"]["weekly_total"][:1]
        mo = ev["ranking"]["monthly_total"][:1]
        print(f"\nmodel marked primary (Delivery Schedule): {daily_primary} (daily rank 1). "
              f"Weekly rank 1: {wk[0] if wk else '-'}, monthly rank 1: {mo[0] if mo else '-'}.")

    # ---------------- weekly / monthly totals (from each model's daily forecast, no extra training) ----
    summary_rows: list[dict] = []
    pf = {}
    for name in runners:
        rows = sorted((r for r in forecast_rows if r["model_version"] == name), key=lambda r: r["forecast_date"])
        if not rows:                                                 # model was skipped
            continue
        s_m = pd.Series({pd.Timestamp(r["forecast_date"]): r["predicted_gallons"] for r in rows}, dtype=float)
        s_m = s_m[s_m.index > today]                                 # "tomorrow" really is tomorrow
        if len(s_m) >= TOTAL_H:
            pf[name] = s_m.iloc[:TOTAL_H]
    if pf:
        summary_rows = build_summaries(pf, {}, daily_primary, today, now_iso, known)
        show = pd.DataFrame([r for r in summary_rows if r["model_version"] == daily_primary])
        if not show.empty:
            print(f"\nforecast totals ({daily_primary}):")
            print(show[["period", "start_date", "end_date", "predicted_gallons",
                        "known_orders_gallons"]].to_string(index=False))

    # ---------------- per barangay ----------------
    area_rows: list[dict] = []
    area_primary = None
    if len(by_barangay) >= 2:
        panel = build_area_panel(by_barangay, observed)
        if len(panel) >= A_WINDOW + A_HORIZON + 30:
            primary = daily_primary if args.primary == "auto" else args.primary
            preds = area_forecast(panel, ["lstm", "lightgbm"])
            primary = primary if primary in preds else next(iter(preds), None)
            print(f"per-barangay primary model: {primary}")
            for name, f in preds.items():
                for d, r in f.iterrows():
                    for area, v in r.items():
                        area_rows.append({"forecast_date": str(d.date()), "area": area,
                                          "predicted_gallons": round(float(v), 2), "model_version": name,
                                          "is_primary": name == primary, "created_at": now_iso})
            area_primary = preds.get(primary)
        else:
            print("per-barangay: not enough history, skipped.")
    else:
        print("per-barangay: daily_sales has no usable 'area' values, skipped.")

    # ---------------- delivery schedule ----------------
    schedule_rows: list[dict] = []
    if args.schedule_date:
        if not url or not key:
            raise SystemExit("Set SUPABASE_URL and SUPABASE_SERVICE_KEY to query daily_area_demand.")
        sdate = date.fromisoformat(args.schedule_date)
        demand = fetch_area_demand(url, key, sdate)
        last_delivery = {a: s[s > 0].loc[: pd.Timestamp(sdate) - pd.Timedelta(days=1)].index.max()
                         for a, s in delivered_by.items()}
        last_delivery = {a: d for a, d in last_delivery.items() if pd.notna(d)}
        fc = area_primary if area_primary is not None else pd.DataFrame()
        if fc.empty:
            print("no per-barangay forecast available: ordering by tier and waiting time only.")
        schedule_rows = build_delivery_schedule(demand, last_delivery, fc, sdate,
                                                args.drivers, args.max_gallons)
        print(f"built {len(schedule_rows)} schedule rows for {sdate.isoformat()}")

    if args.dry_run:
        os.makedirs(args.out, exist_ok=True)
        pd.DataFrame(forecast_rows).to_csv(f"{args.out}/forecasts.csv", index=False)
        pd.DataFrame(area_rows).to_csv(f"{args.out}/area_forecasts.csv", index=False)
        pd.DataFrame(summary_rows).to_csv(f"{args.out}/forecast_summaries.csv", index=False)
        pd.DataFrame(metric_rows).to_csv(f"{args.out}/model_metrics.csv", index=False)
        pd.DataFrame(bt_rows).to_csv(f"{args.out}/model_backtest.csv", index=False)
        if schedule_rows:
            pd.DataFrame(schedule_rows).to_csv(f"{args.out}/delivery_schedule.csv", index=False)
        print(f"wrote CSVs to {args.out}/")
        return

    post_forecasts(url, key, "forecasts", forecast_rows, "forecast_date", "forecast_date,model_version")
    check_saved_forecasts(url, key, list(runners))
    print("saved forecasts to Supabase")
    # The app's Forecast History card reads forecast_history. Before, only train_forecast.py wrote it,
    # so runs started from the app (this script) never added history, which is why ARIMA and Linear had none.
    try:
        post_forecasts(url, key, "forecast_history", history_rows_from(forecast_rows, str(last.date())),
                       "target_date", "target_date,model")
        print("saved forecast_history to Supabase")
    except Exception as e:
        print(f"forecast_history not saved ({e}). Run supabase/04_forecast_history.sql to create it.")
    if summary_rows:
        post(url, key, "forecast_summaries", summary_rows, "run_date,period,model_version", False)
        print("saved forecast_summaries to Supabase")
    if area_rows:
        post(url, key, "area_forecasts", area_rows, "forecast_date,area,model_version", False)
        print("saved area_forecasts to Supabase")
    if metric_rows:
        post(url, key, "model_metrics", metric_rows, "run_at,model_version,scope", False)
        print("saved model_metrics to Supabase")
    save_backtest(url, key, bt_rows)


if __name__ == "__main__":
    main()