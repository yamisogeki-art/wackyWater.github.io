#!/usr/bin/env python3
"""
Wacky Water demand forecasting and delivery scheduling.

Models
  PRIMARY : LSTM       (daily total  +  per-barangay global LSTM)
  BACKUP  : LightGBM   (and XGBoost for the daily total, kept as a comparison)

Data
  gallon_logs(log_date, gallons, area)      <- history (or --csv with the same columns)
Writes
  forecasts(forecast_date, predicted_gallons, model_version, created_at)        daily total, all models
  area_forecasts(forecast_date, area, predicted_gallons, model_version,
                 is_primary, created_at)                                         per barangay, all models
Scheduling (--schedule-date)
  daily_area_demand(delivery_date, area, orders, gallons) ordered by the 3-tier rule queue,
  with forecast gallons as the tie-breaker inside a tier, scheduled until the 300-gal daily target is met.

SQL for the new table (run once in Supabase):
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

# Delivery rules: daily target of 300 gal, no fill-up ceiling
TARGET = 300.0
STALE_DAYS, TIER1_MIN_ORDERS, FORECAST_DAYS = 3, 3, 3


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


def load_from_csv(path: str) -> tuple[pd.Series, dict[str, pd.Series]]:
    df = pd.read_csv(path, parse_dates=["log_date"])
    df["gallons"] = pd.to_numeric(df["gallons"], errors="coerce")
    df = df.dropna(subset=["log_date", "gallons"])
    daily = df.groupby("log_date")["gallons"].sum().sort_index().astype(float)
    return daily, _extract_barangay_series(df)


def load_from_supabase(url: str, key: str) -> tuple[pd.Series, dict[str, pd.Series]]:
    rows = _rest_get(
        f"{url}/rest/v1/gallon_logs",
        key,
        {"select": "log_date,gallons,area", "order": "log_date.asc"},
    )
    if not rows:
        raise ValueError("No rows returned from gallon_logs.")

    df = pd.DataFrame(rows)
    df["log_date"] = pd.to_datetime(df["log_date"])
    df["gallons"] = pd.to_numeric(df["gallons"], errors="coerce")
    df = df.dropna(subset=["log_date", "gallons"])
    daily = df.groupby("log_date")["gallons"].sum().sort_index().astype(float)
    return daily, _extract_barangay_series(df)


def to_continuous(daily: pd.Series) -> tuple[pd.Series, pd.Series]:
    idx = pd.date_range(daily.index.min(), daily.index.max(), freq="D")
    observed = pd.Series(idx.isin(daily.index), index=idx)
    filled = daily.reindex(idx).interpolate(limit_direction="both").fillna(0.0)
    return filled, observed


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

    all_dates = [d for d in series.index if d >= first and observed[d]]
    full = build_frame(series, observed, all_dates)
    final = factory()
    final.fit(X_fn(full), full["y"])

    def predict_row(hist, d):
        row = pd.DataFrame([features_for(hist, d)])
        return final.predict(X_fn(row))[0]

    live = recursive_forecast(predict_row, series, future_start, horizon)
    return back, live


# --------------------------------------------------------------------------
# NEW: LSTM for the daily total (primary)
# --------------------------------------------------------------------------
def run_lstm_model(series, observed, test_dates, future_start, horizon):
    """Same contract as run_tree_model: returns (backtest predictions, live forecast)."""
    import tensorflow as tf
    from tensorflow.keras import Model, layers

    W = LSTM_WINDOW
    vals = series.values.astype(float)
    idx = series.index
    dow = idx.dayofweek.values
    scale = max(float(series[observed].mean()), 1.0)

    def x_seq(v, dw):
        a = 2 * np.pi * np.asarray(dw) / 7
        return np.stack([np.asarray(v) / scale, np.sin(a), np.cos(a)], 1)

    def dec(dw):
        a = 2 * np.pi * dw / 7
        return [np.sin(a), np.cos(a)]

    def make_xy(positions):
        X = np.array([x_seq(vals[i - W:i], dow[i - W:i]) for i in positions], dtype="float32")
        D = np.array([dec(dow[i]) for i in positions], dtype="float32")
        y = np.array([vals[i] / scale for i in positions], dtype="float32")
        return X, D, y

    def fit(positions):
        tf.keras.utils.set_random_seed(SEED)
        seq = layers.Input((W, 3))
        d = layers.Input((2,))
        h = layers.LSTM(32)(seq)
        z = layers.Dense(32, activation="relu")(layers.Concatenate()([h, d]))
        m = Model([seq, d], layers.Dense(1)(z))
        m.compile(optimizer=tf.keras.optimizers.Adam(1e-3), loss="mse")
        X, D, y = make_xy(positions)
        cut = int(len(y) * 0.85)
        m.fit([X[:cut], D[:cut]], y[:cut], validation_data=([X[cut:], D[cut:]], y[cut:]),
              epochs=150, batch_size=32, verbose=0,
              callbacks=[tf.keras.callbacks.EarlyStopping(patience=15, restore_best_weights=True)])
        return m

    first_pos = W
    test_pos = list(idx.get_indexer(test_dates))
    train_pos = [i for i in range(first_pos, len(idx)) if observed.iloc[i] and i < test_pos[0]]
    if not train_pos:
        train_pos = [i for i in range(first_pos, len(idx)) if observed.iloc[i]]
    m = fit(train_pos)
    Xt, Dt, _ = make_xy(test_pos)
    back = pd.Series(np.maximum(m.predict([Xt, Dt], verbose=0).ravel() * scale, 0.0), index=test_dates)

    m_full = fit([i for i in range(first_pos, len(idx)) if observed.iloc[i]])
    hist_v, hist_d = list(vals), list(dow)
    live = {}
    for k in range(horizon):
        d = future_start + pd.Timedelta(days=k)
        x = x_seq(hist_v[-W:], hist_d[-W:])[None].astype("float32")
        yhat = float(max(0.0, m_full.predict([x, np.array([dec(d.dayofweek)], dtype="float32")],
                                             verbose=0)[0, 0] * scale))
        live[d] = yhat
        hist_v.append(yhat)
        hist_d.append(d.dayofweek)
    return back, live


# --------------------------------------------------------------------------
# NEW: per-barangay forecasting (global LSTM + global LightGBM)
# --------------------------------------------------------------------------
def build_area_panel(by_barangay: dict[str, pd.Series]) -> pd.DataFrame:
    panel = pd.DataFrame(by_barangay).fillna(0.0)
    full = pd.date_range(panel.index.min(), panel.index.max(), freq="D")
    return panel.reindex(full, fill_value=0.0)


def make_samples(panel: pd.DataFrame, origins, with_target: bool = True) -> dict:
    Y = panel.values.astype(float)
    T, B = Y.shape
    dow = pd.date_range(panel.index[0], periods=T + A_HORIZON, freq="D").dayofweek.values
    win, wdow, fdow, bid, org, tgt = [], [], [], [], [], []
    for t in origins:
        for b in range(B):
            win.append(Y[t - A_WINDOW + 1:t + 1, b])
            wdow.append(dow[t - A_WINDOW + 1:t + 1])
            fdow.append(dow[t + 1:t + 1 + A_HORIZON])
            bid.append(b)
            org.append(t)
            if with_target:
                tgt.append(Y[t + 1:t + 1 + A_HORIZON, b])
    S = dict(win=np.array(win), wdow=np.array(wdow), fdow=np.array(fdow),
             bid=np.array(bid), org=np.array(org))
    if with_target:
        S["y"] = np.array(tgt)
    return S


def _lgb_matrix(S: dict) -> np.ndarray:
    w = S["win"]
    nz = w > 0
    since = np.where(nz.any(1), np.argmax(nz[:, ::-1], axis=1), A_WINDOW)
    base = np.column_stack([w[:, -1], w[:, -7:].mean(1), w[:, -14:].mean(1),
                            w.mean(1), nz.mean(1), since])
    n = len(base)
    return np.column_stack([np.repeat(base, A_HORIZON, 0),
                            np.tile(np.arange(1, A_HORIZON + 1), n),
                            np.repeat(S["bid"], A_HORIZON),
                            S["fdow"].reshape(-1)])


def area_lgb(train: dict, test: dict) -> np.ndarray:
    import lightgbm as lgb
    m = lgb.LGBMRegressor(objective="tweedie", tweedie_variance_power=1.3, n_estimators=400,
                          learning_rate=0.03, num_leaves=15, min_child_samples=30, subsample=0.8,
                          subsample_freq=1, colsample_bytree=0.8, random_state=SEED, verbose=-1)
    m.fit(_lgb_matrix(train), train["y"].reshape(-1), categorical_feature=[7, 8])
    return m.predict(_lgb_matrix(test)).clip(0).reshape(-1, A_HORIZON)


def _lstm_inputs(S: dict) -> list:
    ang = 2 * np.pi * S["wdow"] / 7
    seq = np.concatenate([np.log1p(S["win"])[..., None], np.sin(ang)[..., None],
                          np.cos(ang)[..., None]], -1).astype("float32")
    fa = 2 * np.pi * S["fdow"] / 7
    return [seq, S["bid"].reshape(-1, 1).astype("int32"),
            np.concatenate([np.sin(fa), np.cos(fa)], 1).astype("float32")]


def area_lstm(train: dict, test: dict, n_area: int) -> np.ndarray:
    import tensorflow as tf
    from tensorflow.keras import Model, layers
    tf.keras.utils.set_random_seed(SEED)
    seq = layers.Input((A_WINDOW, 3))
    bid = layers.Input((1,), dtype="int32")
    fut = layers.Input((2 * A_HORIZON,))
    h = layers.LSTM(48)(seq)
    e = layers.Flatten()(layers.Embedding(n_area, 4)(bid))
    z = layers.Dense(64, activation="relu")(layers.Concatenate()([h, e, fut]))
    z = layers.Dropout(0.2)(z)
    m = Model([seq, bid, fut], layers.Dense(A_HORIZON)(z))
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


def area_score(y: np.ndarray, p: np.ndarray, n_area: int) -> dict:
    e = p - y
    yt, pt = (a.reshape(-1, n_area, A_HORIZON).sum(1) for a in (y, p))
    return {"MAE": np.abs(e).mean(), "RMSE": np.sqrt((e ** 2).mean()),
            "WAPE%": np.abs(e).sum() / max(y.sum(), 1e-9) * 100,
            "TotalMAE": np.abs(pt - yt).mean(),
            "TotalWAPE%": np.abs(pt - yt).sum() / max(yt.sum(), 1e-9) * 100}


def area_backtest(panel: pd.DataFrame, test_days: int, models: list[str]) -> dict:
    T, B = panel.shape
    ts = T - test_days
    train = make_samples(panel, range(A_WINDOW - 1, ts - A_HORIZON))
    test = make_samples(panel, range(ts - 1, T - A_HORIZON, A_HORIZON))
    print(f"per-barangay backtest {panel.index[ts].date()} -> {panel.index[-1].date()}  "
          f"({B} barangays, {len(train['y'])} train / {len(test['y'])} test samples)")
    res = {"naive (7d mean)": area_score(
        test["y"], np.repeat(test["win"][:, -7:].mean(1, keepdims=True), A_HORIZON, 1), B)}
    for name in models:
        try:
            res[name] = area_score(test["y"], _area_fit(name, train, test, B), B)
        except Exception as ex:
            print(f"  ! {name} per-barangay backtest failed: {ex}")
    print(pd.DataFrame(res).T.round(2).to_string())
    return res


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
    last_delivery : {area: Timestamp of last delivery}   (from gallon_logs)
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
def metrics(actual: pd.Series, pred: pd.Series) -> dict:
    e = actual - pred
    nz = actual > 0
    mape = float((np.abs(e[nz]) / actual[nz]).mean() * 100) if nz.any() else 0.0
    return {"mae": float(np.abs(e).mean()), "rmse": float(np.sqrt((e ** 2).mean())),
            "mape": mape, "wape": float(np.abs(e).sum() / max(actual.sum(), 1e-9) * 100),
            "n": int(len(actual))}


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


# --------------------------------------------------------------------------
# CLI entry point
# --------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--csv", help="read gallon_logs CSV (log_date,gallons,area) instead of Supabase")
    ap.add_argument("--test-days", type=int, default=60)
    ap.add_argument("--primary", choices=["lstm", "lightgbm"], default="lstm")
    ap.add_argument("--dry-run", action="store_true", help="write CSVs instead of posting to Supabase")
    ap.add_argument("--out", default="forecast_output")
    ap.add_argument("--schedule-date", help="YYYY-MM-DD to schedule from daily_area_demand")
    ap.add_argument("--drivers", nargs="*", default=[], help="optional driver IDs to split the route")
    ap.add_argument("--max-gallons", type=float, default=200.0, help="per-driver gallon threshold")
    args = ap.parse_args()

    url = normalize_supabase_url(os.environ.get("SUPABASE_URL", ""))
    key = os.environ.get("SUPABASE_SERVICE_KEY", "")

    if args.csv:
        daily, by_barangay = load_from_csv(args.csv)
    else:
        if not url or not key:
            raise SystemExit("Set SUPABASE_URL and SUPABASE_SERVICE_KEY, or pass --csv.")
        daily, by_barangay = load_from_supabase(url, key)

    series, observed = to_continuous(daily)
    if len(series) < LSTM_WINDOW + 2:
        raise SystemExit(f"Need at least {LSTM_WINDOW + 2} continuous days, got {len(series)}.")

    last = series.index[-1]
    today = pd.Timestamp(date.today())
    future_start = last + pd.Timedelta(days=1)
    horizon = max(7, (today - last).days + 7)
    n_test = min(args.test_days, max(1, len(series) - LSTM_WINDOW - 1))
    test_dates = list(series.index[-n_test:])

    print(f"{len(daily)} logged days, {series.index[0].date()} -> {last.date()}, "
          f"backtest {test_dates[0].date()} -> {test_dates[-1].date()}, horizon {horizon}d")

    # ---------------- daily total: LSTM (primary) + LightGBM / XGBoost ----------------
    runners = {
        "lstm": lambda: run_lstm_model(series, observed, test_dates, future_start, horizon),
        "lightgbm": lambda: run_tree_model(make_lightgbm, series, observed, test_dates, future_start, horizon),
        "xgboost": lambda: run_tree_model(make_xgboost, series, observed, test_dates, future_start, horizon),
    }
    now_iso = datetime.now(timezone.utc).isoformat()
    forecast_rows: list[dict] = []
    for name, fn in runners.items():
        try:
            back, live = fn()
        except Exception as e:                       # ImportError (tensorflow/xgboost) or fit failure
            print(f"{name:9s} skipped ({e}).")
            continue
        mask = observed.loc[back.index]
        m = metrics(series.loc[back.index][mask], back[mask])
        print(f"{name:9s} MAE {m['mae']:7.2f}  RMSE {m['rmse']:7.2f}  MAPE {m['mape']:5.1f}%  "
              f"WAPE {m['wape']:5.1f}%  (n={m['n']})")
        for d, v in live.items():
            forecast_rows.append({"forecast_date": str(d.date()), "predicted_gallons": round(float(v), 2),
                                  "model_version": name, "created_at": now_iso})

    # ---------------- per barangay ----------------
    area_rows: list[dict] = []
    area_primary = None
    if len(by_barangay) >= 2:
        panel = build_area_panel(by_barangay)
        if len(panel) >= A_WINDOW + A_HORIZON + args.test_days + 30:
            res = area_backtest(panel, args.test_days, ["lstm", "lightgbm"])
            primary = args.primary if args.primary in res else "lightgbm"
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
            print("per-barangay: not enough history for window + horizon + backtest, skipped.")
    else:
        print("per-barangay: gallon_logs has no usable 'area' values, skipped.")

    # ---------------- delivery schedule ----------------
    schedule_rows: list[dict] = []
    if args.schedule_date:
        if not url or not key:
            raise SystemExit("Set SUPABASE_URL and SUPABASE_SERVICE_KEY to query daily_area_demand.")
        sdate = date.fromisoformat(args.schedule_date)
        demand = fetch_area_demand(url, key, sdate)
        last_delivery = {a: s[s > 0].loc[: pd.Timestamp(sdate) - pd.Timedelta(days=1)].index.max()
                         for a, s in by_barangay.items()}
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
        if schedule_rows:
            pd.DataFrame(schedule_rows).to_csv(f"{args.out}/delivery_schedule.csv", index=False)
        print(f"wrote CSVs to {args.out}/")
        return

    post(url, key, "forecasts", forecast_rows, "forecast_date,model_version", False)
    print("saved forecasts to Supabase")
    if area_rows:
        post(url, key, "area_forecasts", area_rows, "forecast_date,area,model_version", False)
        print("saved area_forecasts to Supabase")


if __name__ == "__main__":
    main()