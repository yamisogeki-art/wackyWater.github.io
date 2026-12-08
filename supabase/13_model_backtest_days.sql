-- =====================================================================
-- WackySmart 13: day-by-day test results of every model.
-- Run once in the Supabase SQL Editor. Safe to run again.
--
-- The forecast scripts test every model on the SAME days: from the test
-- start (Nov 3, 2026) to the last finished day. Each model is trained only
-- on the days before Nov 3, then predicts each test day using the real
-- sales up to the day before. Before this file only the summary scores
-- (model_metrics) were saved; now each day's prediction is saved too, so
-- the Demand Forecast screen can compare all models day by day from Nov 3.
-- Written by wacky_forecast.py / train_forecast.py (service key); the
-- admin reads it in the app.
-- =====================================================================

create table if not exists public.model_backtest (
  run_at            timestamptz not null,
  model_version     text not null,          -- lstm | lightgbm | xgboost | arima | linear | baseline
  forecast_date     date not null,
  predicted_gallons numeric not null,
  actual_gallons    numeric not null,
  primary key (run_at, model_version, forecast_date)
);
create index if not exists model_backtest_model_idx
  on public.model_backtest (model_version, run_at desc);

alter table public.model_backtest enable row level security;
drop policy if exists "admin reads model backtest" on public.model_backtest;
create policy "admin reads model backtest" on public.model_backtest
  for select to authenticated using (public.is_admin());
revoke all on public.model_backtest from anon;
grant select on public.model_backtest to authenticated;
