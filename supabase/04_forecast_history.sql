-- =====================================================================
-- WackySmart: tables and views read by model_forecast_screen.dart (the
-- 6-tab "Demand Forecast" screen) and written by forecasting/train_forecast.py.
-- Run once in the Supabase SQL Editor, after 01-03. Safe to run again.
-- =====================================================================

-- Actual gallons per day: every channel (app deliveries, walk-in sales, gallon logs).
create or replace view public.daily_gallons with (security_invoker = true) as
  select sale_date as log_date, sum(gallons) as gallons
    from public.daily_sales
   group by sale_date;

-- Gallons per day per area, for the delivery plan's split by barangay.
-- Walk-ins are left out: they happen at the station, not in the barangay.
create or replace view public.daily_area_gallons with (security_invoker = true) as
  select sale_date as log_date, area, sum(gallons) as gallons
    from public.daily_sales
   where channel in ('delivery', 'manual_log') and area is not null
   group by sale_date, area;

-- One stored forecast per day per model. Only future days are written, so each
-- past day keeps the forecast that was made before it happened (used for the
-- live MAE / RMSE / MAPE on the screen).
create table if not exists public.forecast_history (
  target_date        date not null,
  model              text not null,   -- lstm | lightgbm | xgboost | arima | linear | baseline
  predicted_gallons  numeric not null,
  made_on            date,            -- last day of data the forecast was based on
  created_at         timestamptz not null default now(),
  primary key (target_date, model)
);

-- One row per model per training run, with its backtest scores.
create table if not exists public.forecast_runs (
  id            bigint generated always as identity primary key,
  model         text not null,
  trained_at    timestamptz not null default now(),
  data_through  date,
  test_days     integer,
  mae           numeric,
  rmse          numeric,
  mape          numeric,
  wape          numeric
);
create index if not exists forecast_runs_model_idx on public.forecast_runs (model, trained_at desc);

alter table public.forecast_history enable row level security;
alter table public.forecast_runs    enable row level security;
drop policy if exists "admin reads forecast history" on public.forecast_history;
drop policy if exists "admin reads forecast runs"    on public.forecast_runs;
create policy "admin reads forecast history" on public.forecast_history
  for select to authenticated using (public.is_admin());
create policy "admin reads forecast runs" on public.forecast_runs
  for select to authenticated using (public.is_admin());
-- The Python script writes with the service key, which bypasses RLS.
