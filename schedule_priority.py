#!/usr/bin/env python3
"""
Route planning that follows route_planning_flowchart.png exactly:

  Load data (orders, history, forecast)
  -> Group pending orders by area
  -> Area not served in 3+ days?
        No  -> Tier 0  Normal cycle
        Yes -> 3+ pending orders in area?
                  Yes -> Tier 2  High priority
                  No  -> Tier 1  Priority
  -> Sort areas by tier (2 first), then order count (most first)
  -> Add orders to route (no gallon limit)
  -> Show route and gauge (target 300 gal)

"Served" = the area has a row in daily_area_gallons (completed deliveries).
The forecast does not change the order (the flowchart sorts by tier, then order
count); it is attached per area so the app can show expected extra demand.

Usage: python schedule_priority.py [--date 2026-12-03] [--model lstm] [--dry-run]

!! The pending-orders query in load_pending() assumes a table `orders` with
!! columns area, gallons, status ('pending'). Change it to match your app's table.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass

import numpy as np
import pandas as pd

TIER_LABEL = {0: "Normal cycle", 1: "Priority", 2: "High priority"}


@dataclass
class Rules:
    idle_days: int = 3             # "Area not served in 3+ days?"
    pending_threshold: int = 3     # "3+ pending orders in area?"
    target_gallons: float = 300.0  # gauge target


def build_route(pending: pd.DataFrame, last_served: pd.Series, today,
                forecast: pd.Series | None = None, rules: Rules = Rules()):
    """
    pending     : one row per pending order, columns [area, gallons]
    last_served : last delivery date per area (index = area, values = Timestamp)
    forecast    : optional predicted gallons per area (display only)
    Returns (route DataFrame, gauge dict).
    """
    today = pd.Timestamp(today).normalize()
    if pending.empty:
        return pd.DataFrame(), dict(total_gallons=0.0, target=rules.target_gallons, pct=0.0)

    grouped = (pending.groupby("area")
                      .agg(pending_orders=("gallons", "size"), pending_gallons=("gallons", "sum"))
                      .reset_index())
    rows = []
    for r in grouped.itertuples():
        last = last_served.get(r.area)
        days = (today - pd.Timestamp(last)).days if last is not None and not pd.isna(last) else None
        idle = days is None or days >= rules.idle_days       # never served counts as not served
        if not idle:
            tier = 0
        elif r.pending_orders >= rules.pending_threshold:
            tier = 2
        else:
            tier = 1
        rows.append(dict(area=r.area, tier=tier, tier_label=TIER_LABEL[tier],
                         pending_orders=int(r.pending_orders),
                         pending_gallons=float(r.pending_gallons),
                         days_since_last_served=days,
                         forecast_gallons=(round(float(forecast[r.area]), 1)
                                           if forecast is not None and r.area in forecast.index else None)))

    route = (pd.DataFrame(rows)
               .sort_values(["tier", "pending_orders", "area"], ascending=[False, False, True])
               .reset_index(drop=True))
    route.insert(0, "rank", route.index + 1)
    route["cumulative_gallons"] = route["pending_gallons"].cumsum()

    total = float(route["pending_gallons"].sum())
    gauge = dict(total_gallons=total, target=rules.target_gallons,
                 pct=round(100 * total / rules.target_gallons, 1))
    return route, gauge


# ------------------------------------------------------------------ I/O ----
def load_last_served(sb) -> pd.Series:
    rows, start, page = [], 0, 1000
    while True:
        res = (sb.table("daily_area_gallons").select("log_date,area")
                 .order("log_date").order("area").range(start, start + page - 1).execute())
        rows += res.data
        if len(res.data) < page:
            break
        start += page
    df = pd.DataFrame(rows)
    df["log_date"] = pd.to_datetime(df["log_date"])
    return df.groupby("area")["log_date"].max()


def load_pending(sb) -> pd.DataFrame:
    res = sb.table("orders").select("area,gallons").eq("status", "pending").execute()   # <- adjust
    return pd.DataFrame(res.data, columns=["area", "gallons"])


def load_forecast(sb, model: str, date: str):
    for m in (model, "lightgbm"):                      # LightGBM is the backup
        r = (sb.table("forecast_area_history").select("area,predicted_gallons")
               .eq("model", m).eq("target_date", date).execute())
        if r.data:
            return m, pd.Series({x["area"]: x["predicted_gallons"] for x in r.data})
    return None, None


def main():
    from train_forecast import get_client
    ap = argparse.ArgumentParser()
    ap.add_argument("--date", help="route date YYYY-MM-DD (default: today)")
    ap.add_argument("--model", default="lstm", choices=["lstm", "lightgbm", "baseline"])
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    sb = get_client()
    date = args.date or pd.Timestamp.today().strftime("%Y-%m-%d")
    pending, last_served = load_pending(sb), load_last_served(sb)
    model, forecast = load_forecast(sb, args.model, date)
    if forecast is None:
        print(f"(no forecast stored for {date}; forecast column left empty)")

    route, gauge = build_route(pending, last_served, date, forecast)
    if route.empty:
        raise SystemExit("No pending orders.")
    print(f"\nRoute for {date}\n{route.to_string(index=False)}")
    print(f"\nGauge: {gauge['total_gallons']:.0f} / {gauge['target']:.0f} gal ({gauge['pct']}%)")

    if not args.dry_run:
        rows = [dict(schedule_date=date, rank=int(r.rank), area=r.area, tier=int(r.tier),
                     pending_orders=int(r.pending_orders), pending_gallons=float(r.pending_gallons),
                     forecast_gallons=None if r.forecast_gallons is None or pd.isna(r.forecast_gallons)
                     else float(r.forecast_gallons),
                     days_since_last_served=None if r.days_since_last_served is None
                     or pd.isna(r.days_since_last_served) else int(r.days_since_last_served),
                     model=model) for r in route.itertuples()]
        sb.table("delivery_schedule").upsert(rows, on_conflict="schedule_date,area").execute()
        print("Saved to delivery_schedule.")


if __name__ == "__main__":
    main()
