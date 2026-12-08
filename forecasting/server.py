"""
WackySmart forecast server (FastAPI) - the bridge between the app and wacky_forecast.py.

The app never receives forecast numbers from this server. It only asks it to START a run:

    App "Run forecast"  --GET /forecast-->  this server  --runs-->  wacky_forecast.py
    wacky_forecast.py   --writes-->  Supabase (forecasts, area_forecasts, forecast_summaries, model_metrics)
    App                 --reads-->   Supabase   (Forecast screen, Dashboard, Delivery Schedule)

Environment variables (set them on Render > your service > Environment):
    SUPABASE_URL           https://<project>.supabase.co
    SUPABASE_SERVICE_KEY   service_role key (Supabase > Project Settings > API). Never put it in the app.
    FORECAST_API_KEY       a NEW random key; the app is built with the same value
    FORECAST_PRIMARY       auto (default: rank 1 by WAPE among the models that ran), or
                           lightgbm, xgboost, arima, linear, lstm (LSTM needs TensorFlow + more RAM)

Run locally:   uvicorn server:app --host 0.0.0.0 --port 8000
"""
from __future__ import annotations

import os
import subprocess
import sys
import threading
from datetime import datetime, timezone
from pathlib import Path

import requests
from fastapi import FastAPI, Header, HTTPException

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "wacky_forecast.py"

SUPABASE_URL = os.environ.get("SUPABASE_URL", "").rstrip("/")
SERVICE_KEY = os.environ.get("SUPABASE_SERVICE_KEY", "")
API_KEY = os.environ.get("FORECAST_API_KEY", "")
PRIMARY = os.environ.get("FORECAST_PRIMARY", "auto")

app = FastAPI(title="WackySmart forecast server")

_lock = threading.Lock()
_state: dict = {"running": False, "started_at": None, "finished_at": None, "ok": None, "log_tail": ""}


def _is_admin(bearer: str | None) -> bool:
    """The API key is inside every APK, so also require a signed-in admin."""
    if not bearer or not bearer.lower().startswith("bearer "):
        return False
    token = bearer.split(" ", 1)[1]
    try:
        user = requests.get(
            f"{SUPABASE_URL}/auth/v1/user",
            headers={"apikey": SERVICE_KEY, "Authorization": f"Bearer {token}"},
            timeout=15,
        )
        if user.status_code != 200:
            return False
        uid = user.json().get("id")
        prof = requests.get(
            f"{SUPABASE_URL}/rest/v1/profiles",
            params={"id": f"eq.{uid}", "select": "role,is_active"},
            headers={"apikey": SERVICE_KEY, "Authorization": f"Bearer {SERVICE_KEY}"},
            timeout=15,
        )
        rows = prof.json() if prof.status_code == 200 else []
        return bool(rows) and rows[0].get("role") == "admin" and rows[0].get("is_active", True) is not False
    except requests.RequestException:
        return False


def _run() -> None:
    cmd = [sys.executable, str(SCRIPT), "--primary", PRIMARY, "--out", "/tmp/forecast_output"]
    ok, tail = False, ""
    try:
        proc = subprocess.run(cmd, cwd=HERE, capture_output=True, text=True, timeout=60 * 30)
        ok = proc.returncode == 0
        tail = (proc.stdout + "\n" + proc.stderr)[-3000:]
    except subprocess.TimeoutExpired:
        tail = "Stopped after 30 minutes."
    except Exception as e:  # noqa: BLE001
        tail = f"Could not start: {e}"
    with _lock:
        _state.update(running=False, ok=ok, log_tail=tail,
                      finished_at=datetime.now(timezone.utc).isoformat())
    print(tail, flush=True)  # shows in the Render logs


def _check(x_api_key: str | None, authorization: str | None) -> None:
    if not API_KEY or not SUPABASE_URL or not SERVICE_KEY:
        raise HTTPException(500, "Server is missing SUPABASE_URL, SUPABASE_SERVICE_KEY or FORECAST_API_KEY.")
    if x_api_key != API_KEY:
        raise HTTPException(401, "Wrong API key.")
    if not _is_admin(authorization):
        raise HTTPException(403, "Only an admin can run the forecast.")


@app.get("/")
@app.get("/health")
def health():
    return {"ok": True, "running": _state["running"]}


@app.get("/forecast", status_code=202)
def forecast(x_api_key: str | None = Header(default=None), authorization: str | None = Header(default=None)):
    """Starts a run in the background and answers at once (training takes minutes)."""
    _check(x_api_key, authorization)
    with _lock:
        if _state["running"]:
            return {"status": "already_running", "started_at": _state["started_at"]}
        _state.update(running=True, ok=None, log_tail="",
                      started_at=datetime.now(timezone.utc).isoformat(), finished_at=None)
    threading.Thread(target=_run, daemon=True).start()
    return {"status": "started", "started_at": _state["started_at"]}


@app.get("/forecast/status")
def status(x_api_key: str | None = Header(default=None), authorization: str | None = Header(default=None)):
    _check(x_api_key, authorization)
    return _state
