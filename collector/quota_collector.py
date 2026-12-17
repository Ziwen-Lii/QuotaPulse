#!/usr/bin/env python3
"""
QuotaPulse Telemetry Collector
Reads real-time quota, rate limits, reset countdowns, burn pace, and local token/cost stats
for Antigravity (AGY), Codex, OpenCode / OpenCode Go, and T3 Code.

All credentials stay strictly inside each official CLI/local tool. Never logs or exposes secrets.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import glob
import json
import os
import re
import select
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

HOME = Path.home()
CACHE_DIR = HOME / ".cache" / "quotapulse"
CACHE_FILE = CACHE_DIR / "latest.json"
HISTORY_FILE = CACHE_DIR / "history.jsonl"
RATES_CACHE_FILE = CACHE_DIR / "t3_rates_cache.json"
T3_RAW_MEMO_FILE = CACHE_DIR / "t3_raw_memo.json"

_PROCS_LOCK = threading.Lock()
_ACTIVE_PROCS: set = set()


def _register_proc(proc: subprocess.Popen) -> None:
    with _PROCS_LOCK:
        _ACTIVE_PROCS.add(proc)


def _unregister_proc(proc: subprocess.Popen) -> None:
    with _PROCS_LOCK:
        _ACTIVE_PROCS.discard(proc)


def _terminate_active_procs(*_args: Any) -> None:
    with _PROCS_LOCK:
        procs = list(_ACTIVE_PROCS)
    for p in procs:
        try:
            if p.poll() is None:
                p.terminate()
        except Exception:
            pass
    deadline = time.time() + 0.4
    for p in procs:
        rem = max(0.0, deadline - time.time())
        try:
            p.wait(timeout=rem)
        except Exception:
            try:
                p.kill()
            except Exception:
                pass


def _run_managed(
    cmd: List[str],
    timeout: float,
    env: Optional[Dict[str, str]] = None,
) -> Tuple[int, str, str]:
    """Run a CLI subprocess while registering it for clean teardown on SIGTERM."""
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
    )
    _register_proc(proc)
    try:
        out, err = proc.communicate(timeout=timeout)
        return proc.returncode, out or "", err or ""
    except subprocess.TimeoutExpired:
        try:
            proc.terminate()
            out, err = proc.communicate(timeout=1.0)
        except Exception:
            try:
                proc.kill()
                proc.communicate(timeout=0.5)
            except Exception:
                pass
        raise
    finally:
        _unregister_proc(proc)

DEFAULT_PATH_DIRS = [
    str(HOME / ".local" / "bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
]


def now_utc() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def iso_utc(ts: Optional[dt.datetime] = None) -> str:
    d = ts or now_utc()
    return d.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(value: Optional[str]) -> Optional[dt.datetime]:
    if not value or not isinstance(value, str):
        return None
    v = value.strip()
    if not v:
        return None
    try:
        if v.endswith("Z"):
            v = v[:-1] + "+00:00"
        return dt.datetime.fromisoformat(v).astimezone(dt.timezone.utc)
    except Exception:
        return None


def find_binary(name: str, extra_candidates: Optional[List[str]] = None) -> Optional[str]:
    candidates: List[str] = []
    if extra_candidates:
        candidates.extend(extra_candidates)
    found = shutil.which(name)
    if found:
        candidates.append(found)
    for d in DEFAULT_PATH_DIRS:
        candidates.append(os.path.join(d, name))
    for c in candidates:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


def read_t3_settings() -> Dict[str, Any]:
    path = HOME / ".t3" / "userdata" / "settings.json"
    if not path.exists():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return {}


def compute_pace(used_percent: Optional[float], window_minutes: Optional[int], resets_at_iso: Optional[str]) -> Optional[Dict[str, Any]]:
    if used_percent is None or not window_minutes or window_minutes <= 0 or not resets_at_iso:
        return None
    reset_dt = parse_iso(resets_at_iso)
    if not reset_dt:
        return None
    now = now_utc()
    remaining_sec = (reset_dt - now).total_seconds()
    total_sec = float(window_minutes) * 60.0
    if remaining_sec <= 0:
        return {
            "expectedUsedPercent": 100.0,
            "deltaPercent": round(used_percent - 100.0, 1),
            "willLastToReset": True,
            "stage": "resetting",
            "etaSeconds": 0,
            "summary": "即将重置",
        }
    elapsed_sec = max(0.0, total_sec - remaining_sec)
    expected_used = min(100.0, max(0.0, (elapsed_sec / total_sec) * 100.0))
    delta = used_percent - expected_used
    will_last = True
    eta_seconds: Optional[int] = None

    # Require a minimum observation period so the first minutes right after a reset
    # do not extrapolate a tiny burst into a false "will run out early" warning.
    min_elapsed_sec = max(60.0, min(1800.0, total_sec * 0.05))
    if used_percent > 0.5 and elapsed_sec > min_elapsed_sec:
        rate_per_sec = used_percent / elapsed_sec
        rem_quota = max(0.0, 100.0 - used_percent)
        if rate_per_sec > 0:
            est_sec_to_empty = rem_quota / rate_per_sec
            if est_sec_to_empty < remaining_sec:
                will_last = False
                eta_seconds = int(est_sec_to_empty)

    if delta >= 18:
        stage = "farAhead"
    elif delta >= 6:
        stage = "ahead"
    elif delta <= -18:
        stage = "farBehind"
    elif delta <= -6:
        stage = "behind"
    else:
        stage = "onTrack"

    return {
        "expectedUsedPercent": round(expected_used, 1),
        "deltaPercent": round(delta, 1),
        "willLastToReset": will_last,
        "stage": stage,
        "etaSeconds": eta_seconds,
    }


def make_window(
    wid: str,
    label: str,
    window_minutes: Optional[int],
    used_percent: Optional[float] = None,
    remaining_percent: Optional[float] = None,
    resets_at: Optional[str] = None,
    group: Optional[str] = None,
    description: Optional[str] = None,
    pace: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    if used_percent is None and remaining_percent is not None:
        used_percent = max(0.0, min(100.0, 100.0 - float(remaining_percent)))
    if remaining_percent is None and used_percent is not None:
        remaining_percent = max(0.0, min(100.0, 100.0 - float(used_percent)))
    used_r = round(float(used_percent), 2) if used_percent is not None else None
    rem_r = round(float(remaining_percent), 2) if remaining_percent is not None else None

    computed_pace = pace or compute_pace(used_r, window_minutes, resets_at)

    return {
        "id": wid,
        "label": label,
        "group": group,
        "windowMinutes": window_minutes,
        "usedPercent": used_r,
        "remainingPercent": rem_r,
        "resetsAt": resets_at,
        "description": description,
        "pace": computed_pace,
    }


# ---------------------------------------------------------------------------
# 1. Antigravity (AGY) Collector
# ---------------------------------------------------------------------------

def detect_agy_identity() -> Tuple[Optional[str], Optional[str]]:
    """Find AGY email and tier from local non-secret logs / metadata."""
    email: Optional[str] = None
    plan: Optional[str] = None

    # Check T3 antigravity logs for email (strictly ignoring token lines)
    log_patterns = [
        str(HOME / ".t3" / "userdata" / "providers" / "antigravity" / "*" / "antigravity-acp" / "log" / "*.log"),
        str(HOME / ".gemini" / "antigravity-cli" / "log" / "*.log"),
    ]
    candidates: List[Tuple[float, str]] = []
    for pat in log_patterns:
        for fp in glob.glob(pat):
            try:
                candidates.append((os.path.getmtime(fp), fp))
            except OSError:
                pass
    candidates.sort(reverse=True)
    email_re = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
    for _, fp in candidates[:4]:
        try:
            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                head = f.read(65536)
            for m in email_re.findall(head):
                if not any(bad in m.lower() for bad in ["example.com", "noreply", "localhost", "google.com"]):
                    email = m
                    break
            if "Google AI Ultra" in head or "ULTRA" in head:
                plan = "Google AI Ultra"
            elif "Google AI Pro" in head:
                plan = "Google AI Pro"
            if email:
                break
        except OSError:
            pass
    return email, plan


def fetch_agy() -> Dict[str, Any]:
    t0 = time.time()
    agy_bin = find_binary("agy", [str(HOME / ".local" / "bin" / "agy")])
    email, detected_plan = detect_agy_identity()

    result: Dict[str, Any] = {
        "id": "antigravity",
        "shortName": "AGY",
        "name": "Antigravity",
        "status": "error",
        "source": "agy-cli",
        "account": email,
        "plan": detected_plan or "Google AI",
        "headlineWindowId": "gemini-weekly",
        "secondaryWindowId": "gemini-5h",
        "windows": [],
        "groups": [],
        "extras": {},
        "updatedAt": iso_utc(),
        "latencyMs": 0,
        "error": None,
    }

    if not agy_bin:
        result["error"] = "未找到 agy CLI"
        result["latencyMs"] = int((time.time() - t0) * 1000)
        return result

    env = os.environ.copy()
    # Clear active session RPC env vars so `agy usage --json` cleanly probes user quota standalone
    for k in [
        "ANTIGRAVITY_LS_ADDRESS",
        "ANTIGRAVITY_CSRF_TOKEN",
        "ANTIGRAVITY_AGENT",
        "ANTIGRAVITY_TRAJECTORY_ID",
        "ANTIGRAVITY_CONVERSATION_ID",
        "ANTIGRAVITY_APP_DATA_DIR",
        "GEMINI_HOME",
    ]:
        env.pop(k, None)

    try:
        rc, stdout_s, stderr_s = _run_managed([agy_bin, "usage", "--json"], timeout=30, env=env)
        raw = stdout_s.strip()
        if rc != 0 or not raw:
            raise RuntimeError(stderr_s.strip() or f"exit {rc}")

        # Sometimes spinner/log lines could precede JSON; locate first '{'
        idx = raw.find("{")
        if idx > 0:
            raw = raw[idx:]
        payload = json.loads(raw)
        cmd_data = ((payload.get("command") or {}).get("data")) or {}
        groups_raw = cmd_data.get("groups") or []

        windows: List[Dict[str, Any]] = []
        groups_out: List[Dict[str, Any]] = []

        for g in groups_raw:
            gname = g.get("name") or "Models"
            gdesc = g.get("description") or ""
            short_group = "Gemini" if "gemini" in gname.lower() else ("Claude & GPT" if "claude" in gname.lower() else gname)
            group_buckets = []
            for b in g.get("buckets") or []:
                bid = b.get("id") or f"{short_group}-{b.get('window', 'w')}"
                win_tag = (b.get("window") or "").lower()
                wmins = 10080 if win_tag == "weekly" else (300 if win_tag == "5h" else None)
                rem_frac = b.get("remaining_fraction")
                rem_pct = float(rem_frac) * 100.0 if rem_frac is not None else None
                resets_at = b.get("reset_time") or None
                wlabel = "周额度" if win_tag == "weekly" else ("5小时" if win_tag == "5h" else b.get("name", bid))
                w = make_window(
                    wid=bid,
                    label=f"{short_group} · {wlabel}",
                    window_minutes=wmins,
                    remaining_percent=rem_pct,
                    resets_at=resets_at,
                    group=short_group,
                    description=b.get("description"),
                )
                windows.append(w)
                group_buckets.append(w)

            # Parse model list from description if present
            models_list: List[str] = []
            if ":" in gdesc:
                models_list = [m.strip() for m in gdesc.split(":", 1)[1].split(",") if m.strip()]
            groups_out.append({
                "name": short_group,
                "fullName": gname,
                "models": models_list,
                "buckets": group_buckets,
            })

        result["status"] = "ok"
        result["windows"] = windows
        result["groups"] = groups_out
        if windows:
            # Prefer Gemini weekly as headline, Gemini 5h as secondary
            ids = [w["id"] for w in windows]
            result["headlineWindowId"] = "gemini-weekly" if "gemini-weekly" in ids else ids[0]
            result["secondaryWindowId"] = "gemini-5h" if "gemini-5h" in ids else (ids[1] if len(ids) > 1 else None)
    except Exception as exc:
        result["error"] = str(exc)[:180]

    result["updatedAt"] = iso_utc()
    result["latencyMs"] = int((time.time() - t0) * 1000)
    return result


# ---------------------------------------------------------------------------
# 2. Codex Collector (Official app-server JSON-RPC + local JSONL fallback)
# ---------------------------------------------------------------------------

def fetch_codex_fallback_jsonl() -> Optional[Dict[str, Any]]:
    sessions_dir = HOME / ".codex" / "sessions"
    if not sessions_dir.exists():
        return None
    files: List[Tuple[float, Path]] = []
    for p in sessions_dir.rglob("*.jsonl"):
        try:
            files.append((p.stat().st_mtime, p))
        except OSError:
            pass
    files.sort(reverse=True)
    for _, fp in files[:6]:
        try:
            lines = fp.read_text(encoding="utf-8", errors="ignore").splitlines()
            for line in reversed(lines):
                if '"rate_limits"' in line and '"token_count"' in line:
                    obj = json.loads(line)
                    rl = (obj.get("payload") or {}).get("rate_limits")
                    if rl:
                        return rl
        except Exception:
            continue
    return None


def fetch_codex() -> Dict[str, Any]:
    t0 = time.time()
    codex_bin = find_binary("codex", [str(HOME / ".local" / "bin" / "codex")])

    result: Dict[str, Any] = {
        "id": "codex",
        "shortName": "CDX",
        "name": "Codex",
        "status": "error",
        "source": "codex-app-server",
        "account": None,
        "plan": None,
        "headlineWindowId": None,
        "secondaryWindowId": None,
        "windows": [],
        "groups": [],
        "extras": {},
        "updatedAt": iso_utc(),
        "latencyMs": 0,
        "error": None,
    }

    got: Dict[int, Dict[str, Any]] = {}
    if codex_bin:
        proc = None
        try:
            proc = subprocess.Popen(
                [codex_bin, "app-server", "--stdio"],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            _register_proc(proc)
            reqs = [
                {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": "quotapulse", "version": "1.0.0"}}},
                {"jsonrpc": "2.0", "method": "initialized"},
                {"jsonrpc": "2.0", "id": 2, "method": "account/read", "params": {}},
                {"jsonrpc": "2.0", "id": 3, "method": "account/rateLimits/read", "params": {}},
            ]
            assert proc.stdin is not None and proc.stdout is not None
            for r in reqs:
                proc.stdin.write(json.dumps(r) + "\n")
            proc.stdin.flush()

            deadline = time.time() + 10.0
            while time.time() < deadline and len(got) < 3:
                remaining = max(0.05, deadline - time.time())
                rlist, _, _ = select.select([proc.stdout], [], [], min(0.5, remaining))
                if not rlist:
                    if proc.poll() is not None:
                        break
                    continue
                line = proc.stdout.readline()
                if not line:
                    break
                try:
                    msg = json.loads(line)
                    if "id" in msg and isinstance(msg["id"], int):
                        got[msg["id"]] = msg
                except Exception:
                    continue
        except Exception as exc:
            result["error"] = f"app-server: {exc}"
        finally:
            if proc is not None:
                for stream in (proc.stdin, proc.stdout, proc.stderr):
                    try:
                        if stream is not None:
                            stream.close()
                    except Exception:
                        pass
                _unregister_proc(proc)
                try:
                    proc.terminate()
                    proc.wait(timeout=1.5)
                except Exception:
                    try:
                        proc.kill()
                        proc.wait(timeout=1.0)
                    except Exception:
                        pass
                _unregister_proc(proc)

    acct_res = (got.get(2) or {}).get("result") or {}
    rl_res = (got.get(3) or {}).get("result") or {}

    if acct_res.get("account"):
        acct = acct_res["account"]
        result["account"] = acct.get("email")
        result["plan"] = acct.get("planType") or acct.get("type")

    rl = rl_res.get("rateLimits")
    if not rl:
        # Fallback to local session JSONL
        fb = fetch_codex_fallback_jsonl()
        if fb:
            result["source"] = "local-session"
            rl = {
                "planType": fb.get("plan_type"),
                "primary": {
                    "usedPercent": (fb.get("primary") or {}).get("used_percent"),
                    "windowDurationMins": (fb.get("primary") or {}).get("window_minutes"),
                    "resetsAt": (fb.get("primary") or {}).get("resets_at"),
                } if fb.get("primary") else None,
                "secondary": {
                    "usedPercent": (fb.get("secondary") or {}).get("used_percent"),
                    "windowDurationMins": (fb.get("secondary") or {}).get("window_minutes"),
                    "resetsAt": (fb.get("secondary") or {}).get("resets_at"),
                } if fb.get("secondary") else None,
                "credits": fb.get("credits"),
            }

    if rl:
        if not result["plan"] and rl.get("planType"):
            result["plan"] = rl.get("planType")
        windows: List[Dict[str, Any]] = []

        def add_codex_win(key: str, obj: Optional[Dict[str, Any]]) -> None:
            if not obj or obj.get("usedPercent") is None:
                return
            wmins = obj.get("windowDurationMins")
            resets_raw = obj.get("resetsAt")
            resets_iso = None
            if isinstance(resets_raw, (int, float)) and resets_raw > 0:
                resets_iso = iso_utc(dt.datetime.fromtimestamp(resets_raw, tz=dt.timezone.utc))
            elif isinstance(resets_raw, str):
                resets_iso = resets_raw
            if wmins == 43200:
                lbl = "月额度 (30天)"
                wid = "codex-monthly"
            elif wmins == 10080:
                lbl = "周额度 (7天)"
                wid = "codex-weekly"
            elif wmins == 300:
                lbl = "5小时窗口"
                wid = "codex-5h"
            elif isinstance(wmins, int) and wmins >= 1440 and wmins % 1440 == 0:
                lbl = f"{wmins // 1440}天窗口"
                wid = f"codex-{key}"
            elif isinstance(wmins, int) and wmins >= 60 and wmins % 60 == 0:
                lbl = f"{wmins // 60}小时窗口"
                wid = f"codex-{key}"
            else:
                lbl = f"{wmins}m 窗口" if wmins else ("主窗口" if key == "primary" else "次窗口")
                wid = f"codex-{key}"
            windows.append(
                make_window(
                    wid=wid,
                    label=lbl,
                    window_minutes=wmins,
                    used_percent=float(obj["usedPercent"]),
                    resets_at=resets_iso,
                    group="Codex",
                )
            )

        add_codex_win("primary", rl.get("primary"))
        add_codex_win("secondary", rl.get("secondary"))

        # Check additional rateLimitsByLimitId entries if different from codex
        by_id = rl_res.get("rateLimitsByLimitId") or {}
        for lid, item in by_id.items():
            if lid == "codex" or not isinstance(item, dict):
                continue
            p = item.get("primary")
            if p and p.get("usedPercent") is not None:
                resets_raw = p.get("resetsAt")
                resets_iso = iso_utc(dt.datetime.fromtimestamp(resets_raw, tz=dt.timezone.utc)) if isinstance(resets_raw, (int, float)) and resets_raw > 0 else None
                windows.append(
                    make_window(
                        wid=f"codex-{lid}",
                        label=item.get("limitName") or lid,
                        window_minutes=p.get("windowDurationMins"),
                        used_percent=float(p["usedPercent"]),
                        resets_at=resets_iso,
                        group=item.get("limitName") or lid,
                    )
                )

        reset_credits_raw = rl_res.get("rateLimitResetCredits") or {}
        avail_credits = []
        for c in reset_credits_raw.get("credits") or []:
            if c.get("status") == "available":
                exp = c.get("expiresAt")
                exp_iso = iso_utc(dt.datetime.fromtimestamp(exp, tz=dt.timezone.utc)) if isinstance(exp, (int, float)) and exp > 0 else exp
                avail_credits.append({
                    "title": c.get("title") or "Full reset",
                    "expiresAt": exp_iso,
                })
        avail_credits.sort(key=lambda x: x.get("expiresAt") or "9999")

        credits_info = rl.get("credits") or {}
        result["extras"] = {
            "resetCreditsCount": reset_credits_raw.get("availableCount", len(avail_credits)),
            "resetCredits": avail_credits,
            "nextResetCreditExpiresAt": avail_credits[0]["expiresAt"] if avail_credits else None,
            "creditsBalance": credits_info.get("balance"),
            "hasCredits": bool(credits_info.get("hasCredits")),
            "unlimited": bool(credits_info.get("unlimited")),
        }

        # Headline should reflect the most meaningful (longest) quota window — e.g. Codex
        # reports a 5-hour primary + weekly secondary, so showing the fresh 5h window as the
        # headline would misleadingly read "100%" while the weekly allowance is 67%.
        def _window_rank(w: Dict[str, Any]) -> int:
            wm = w.get("windowMinutes") or 0
            if wm >= 43200:
                return 0  # monthly
            if wm >= 10080:
                return 1  # weekly
            if wm >= 1440:
                return 2  # multi-day
            if wm >= 360:
                return 3  # multi-hour
            return 4

        if windows:
            ranked = sorted(windows, key=lambda w: (_window_rank(w), w["id"]))
            headline = ranked[0]
            rest = ranked[1:]
            secondary = next((w for w in rest if (w.get("windowMinutes") or 0) <= 360), rest[0] if rest else None)
            ordered = [headline] + ([secondary] if secondary else []) + [w for w in rest if w is not secondary]
            result["windows"] = ordered
            result["headlineWindowId"] = headline["id"]
            result["secondaryWindowId"] = secondary["id"] if secondary else None
        else:
            result["windows"] = windows

        result["status"] = "ok"
        result["error"] = None
    elif not result["error"]:
        result["error"] = "未检测到 Codex 本地登录或额度数据"

    result["updatedAt"] = iso_utc()
    result["latencyMs"] = int((time.time() - t0) * 1000)
    return result


# ---------------------------------------------------------------------------
# 3. OpenCode / OpenCode Go Collector
# ---------------------------------------------------------------------------

def read_opencode_local_db() -> Dict[str, Any]:
    db_path = HOME / ".local" / "share" / "opencode" / "opencode.db"
    stats: Dict[str, Any] = {
        "available": False,
        "integrations": [],
        "todayTokens": 0,
        "weekTokens": 0,
        "weekMessages": 0,
        "cacheHitRate": None,
        "topModels": [],
    }
    if not db_path.exists():
        return stats
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=2.0)
        cur = conn.cursor()
        stats["available"] = True
        try:
            creds = cur.execute("SELECT integration_id, label FROM credential").fetchall()
            stats["integrations"] = [
                {"id": r[0], "label": r[1]}
                for r in creds
                if r[0] and not str(r[0]).startswith("mcp_")
            ]
        except Exception:
            pass

        now_ms = int(time.time() * 1000)
        day_start = dt.datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
        day_ms = int(day_start.timestamp() * 1000)
        week_ms = now_ms - 7 * 86400 * 1000

        rows = cur.execute(
            "SELECT time_created, data FROM session_message WHERE type=? AND time_created >= ?",
            ("assistant", week_ms),
        ).fetchall()

        today_tok = 0
        week_tok = 0
        total_inp = 0
        total_cache_read = 0
        models: Dict[str, int] = {}

        for ts, raw in rows:
            try:
                d = json.loads(raw)
            except Exception:
                continue
            tok = d.get("tokens") or {}
            inp = int(tok.get("input") or 0)
            out = int(tok.get("output") or 0)
            reas = int(tok.get("reasoning") or 0)
            cr = int((tok.get("cache") or {}).get("read") or 0)
            cw = int((tok.get("cache") or {}).get("write") or 0)
            tot = inp + out + reas + cr + cw
            week_tok += tot
            total_inp += inp
            total_cache_read += cr
            if ts >= day_ms:
                today_tok += tot
            m = d.get("model") or {}
            mid = m.get("id") or "unknown"
            pid = m.get("providerID") or ""
            label = f"{pid}/{mid}" if pid else mid
            models[label] = models.get(label, 0) + tot

        stats["todayTokens"] = today_tok
        stats["weekTokens"] = week_tok
        stats["weekMessages"] = len(rows)
        denom = total_inp + total_cache_read
        if denom > 0:
            stats["cacheHitRate"] = round((total_cache_read / denom) * 100.0, 1)
        stats["topModels"] = [
            {"model": k, "tokens": v}
            for k, v in sorted(models.items(), key=lambda x: -x[1])[:4]
        ]
        conn.close()
    except Exception:
        pass
    return stats


def _find_codexbar_bin() -> Optional[str]:
    return find_binary(
        "codexbar",
        [
            "/opt/homebrew/bin/codexbar",
            "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI",
        ],
    )


def fetch_opencode(codexbar_bin: Optional[str] = None) -> Dict[str, Any]:
    t0 = time.time()
    local_stats = read_opencode_local_db()
    if codexbar_bin is None:
        codexbar_bin = _find_codexbar_bin()

    result: Dict[str, Any] = {
        "id": "opencode",
        "shortName": "OC",
        "name": "OpenCode Go",
        "status": "error",
        "source": "opencode-local",
        "account": None,
        "plan": "OpenCode Go",
        "headlineWindowId": None,
        "secondaryWindowId": None,
        "windows": [],
        "groups": [],
        "extras": local_stats,
        "updatedAt": iso_utc(),
        "latencyMs": 0,
        "error": None,
    }

    if codexbar_bin:
        try:
            rc, stdout_s, _ = _run_managed(
                [codexbar_bin, "usage", "--provider", "opencodego", "--json"],
                timeout=25,
            )
            raw = stdout_s.strip()
            if rc == 0 and raw:
                idx = raw.find("[")
                if idx > 0:
                    raw = raw[idx:]
                arr = json.loads(raw)
                if isinstance(arr, list) and arr:
                    item = arr[0]
                    usage = item.get("usage") or {}
                    labels = item.get("rateWindowLabels") or {}
                    paces = item.get("pace") or {}
                    windows: List[Dict[str, Any]] = []

                    mapping = [
                        ("primary", "oc-5h", labels.get("primary") or "5小时"),
                        ("secondary", "oc-weekly", labels.get("secondary") or "周额度"),
                        ("tertiary", "oc-monthly", labels.get("tertiary") or "月额度"),
                    ]
                    zh_map = {"5-hour": "5小时窗口", "Weekly": "周额度", "Monthly": "月额度"}
                    for key, wid, lbl in mapping:
                        wobj = usage.get(key)
                        if not isinstance(wobj, dict) or wobj.get("usedPercent") is None:
                            continue
                        pobj = paces.get(key)
                        pace_clean = None
                        if isinstance(pobj, dict):
                            pace_clean = {
                                "expectedUsedPercent": pobj.get("expectedUsedPercent"),
                                "deltaPercent": pobj.get("deltaPercent"),
                                "willLastToReset": pobj.get("willLastToReset", True),
                                "stage": pobj.get("stage"),
                                "etaSeconds": pobj.get("etaSeconds"),
                            }
                        windows.append(
                            make_window(
                                wid=wid,
                                label=zh_map.get(lbl, lbl),
                                window_minutes=wobj.get("windowMinutes"),
                                used_percent=float(wobj["usedPercent"]),
                                resets_at=wobj.get("resetsAt"),
                                group="OpenCode Go",
                                pace=pace_clean,
                            )
                        )
                    if windows:
                        result["status"] = "ok"
                        result["source"] = item.get("source") or "local+cli"
                        result["windows"] = windows
                        # Pick the most constrained (highest usedPercent) or monthly/weekly as headline
                        ids = [w["id"] for w in windows]
                        result["headlineWindowId"] = "oc-monthly" if "oc-monthly" in ids else ids[-1]
                        result["secondaryWindowId"] = "oc-weekly" if "oc-weekly" in ids else (ids[0] if len(ids) > 1 else None)
        except Exception as exc:
            result["error"] = f"opencodego probe: {exc}"

    if result["status"] != "ok" and local_stats.get("available"):
        # Even without quota percentages, surface local telemetry cleanly
        result["status"] = "partial"
        result["error"] = result["error"] or "仅本地 Token 统计可用（未检测到 OpenCode Go 限额接口）"

    result["updatedAt"] = iso_utc()
    result["latencyMs"] = int((time.time() - t0) * 1000)
    return result


EXTRA_PROVIDER_META: Dict[str, Dict[str, str]] = {
    "claude": {"shortName": "CLD", "name": "Claude Code", "cbId": "claude"},
    "cursor": {"shortName": "CUR", "name": "Cursor", "cbId": "cursor"},
    "copilot": {"shortName": "CPL", "name": "GitHub Copilot", "cbId": "copilot"},
    "gemini": {"shortName": "GEM", "name": "Gemini CLI", "cbId": "gemini"},
    "workbuddy": {"shortName": "WB", "name": "WorkBuddy", "cbId": "workbuddy"},
    "kimi": {"shortName": "KMI", "name": "Kimi", "cbId": "kimi"},
    "minimax": {"shortName": "MMX", "name": "MiniMax", "cbId": "minimax"},
    "deepseek": {"shortName": "DS", "name": "DeepSeek", "cbId": "deepseek"},
    "openrouter": {"shortName": "OR", "name": "OpenRouter", "cbId": "openrouter"},
    "grok": {"shortName": "GRK", "name": "Grok", "cbId": "grok"},
    "mimo": {"shortName": "MIM", "name": "Xiaomi MiMo", "cbId": "mimo"},
    "zai": {"shortName": "ZAI", "name": "智谱 Z.AI", "cbId": "zai"},
}


def fetch_codexbar_extra(pid: str, codexbar_bin: Optional[str] = None) -> Dict[str, Any]:
    """Generic quota probe for any extra agent supported by local CodexBar CLI."""
    t0 = time.time()
    meta = EXTRA_PROVIDER_META.get(pid, {"shortName": pid[:3].upper(), "name": pid.capitalize(), "cbId": pid})
    if codexbar_bin is None:
        codexbar_bin = _find_codexbar_bin()
    result: Dict[str, Any] = {
        "id": pid,
        "shortName": meta["shortName"],
        "name": meta["name"],
        "status": "error",
        "source": "codexbar-cli",
        "account": None,
        "plan": None,
        "headlineWindowId": None,
        "secondaryWindowId": None,
        "windows": [],
        "groups": [],
        "extras": {},
        "updatedAt": iso_utc(),
        "latencyMs": 0,
        "error": None,
    }
    if not codexbar_bin:
        result["error"] = "未找到 codexbar CLI"
        result["latencyMs"] = int((time.time() - t0) * 1000)
        return result

    try:
        rc, stdout_s, stderr_s = _run_managed(
            [codexbar_bin, "usage", "--provider", meta["cbId"], "--json", "--web-timeout", "10"],
            timeout=16,
        )
        raw = stdout_s.strip()
        if rc != 0 or not raw:
            raise RuntimeError((stderr_s.strip() or f"exit {rc}")[:120])
        idx = raw.find("[")
        if idx > 0:
            raw = raw[idx:]
        arr = json.loads(raw)
        if not isinstance(arr, list) or not arr:
            raise RuntimeError("无返回数据")
        item = arr[0]
        if item.get("error"):
            err_msg = item["error"].get("message") if isinstance(item["error"], dict) else str(item["error"])
            raise RuntimeError(str(err_msg)[:140])
        usage = item.get("usage") or {}
        labels = item.get("rateWindowLabels") or {}
        paces = item.get("pace") or {}
        result["account"] = usage.get("accountEmail") or item.get("accountEmail")
        result["plan"] = usage.get("loginMethod") or item.get("plan")
        windows: List[Dict[str, Any]] = []
        zh_map = {"5-hour": "5小时窗口", "Session": "会话窗口", "Weekly": "周额度", "Monthly": "月额度", "Daily": "日额度"}
        for key, suf, default_lbl in [
            ("primary", "primary", labels.get("primary") or "主窗口"),
            ("secondary", "secondary", labels.get("secondary") or "次窗口"),
            ("tertiary", "tertiary", labels.get("tertiary") or "长周期"),
        ]:
            wobj = usage.get(key)
            if not isinstance(wobj, dict) or wobj.get("usedPercent") is None:
                continue
            pobj = paces.get(key)
            pace_clean = None
            if isinstance(pobj, dict):
                pace_clean = {
                    "expectedUsedPercent": pobj.get("expectedUsedPercent"),
                    "deltaPercent": pobj.get("deltaPercent"),
                    "willLastToReset": pobj.get("willLastToReset", True),
                    "stage": pobj.get("stage"),
                    "etaSeconds": pobj.get("etaSeconds"),
                }
            windows.append(
                make_window(
                    wid=f"{pid}-{suf}",
                    label=zh_map.get(default_lbl, default_lbl),
                    window_minutes=wobj.get("windowMinutes"),
                    used_percent=float(wobj["usedPercent"]),
                    resets_at=wobj.get("resetsAt"),
                    group=meta["name"],
                    pace=pace_clean,
                )
            )
        if windows:
            result["status"] = "ok"
            result["source"] = item.get("source") or "codexbar-cli"
            result["windows"] = windows
            result["headlineWindowId"] = windows[0]["id"]
            result["secondaryWindowId"] = windows[1]["id"] if len(windows) > 1 else None
        else:
            result["error"] = "未检测到已登录账号或配额窗口"
    except Exception as exc:
        result["error"] = str(exc)[:140]

    result["updatedAt"] = iso_utc()
    result["latencyMs"] = int((time.time() - t0) * 1000)
    return result


def compute_recommendation(providers: List[Dict[str, Any]]) -> Dict[str, Any]:
    """Compute a smart 'Which Agent to Use Right Now' routing recommendation."""
    scored: List[Tuple[float, Dict[str, Any], Dict[str, Any]]] = []
    cautions: List[str] = []

    for p in providers:
        if p.get("status") not in ("ok", "stale"):
            continue
        wins = p.get("windows") or []
        if not wins:
            continue
        hid = p.get("headlineWindowId")
        head = next((w for w in wins if w["id"] == hid), wins[0])
        rem = head.get("remainingPercent")
        if rem is None:
            continue
        pace = head.get("pace") or {}
        delta = pace.get("deltaPercent") or 0.0
        will_last = pace.get("willLastToReset", True)
        # Headroom score favors higher remaining %, bonus if behind pace, penalty if burning fast
        score = float(rem) - max(0.0, float(delta)) * 0.45 + (8.0 if will_last else -18.0)
        scored.append((score, p, head))

        if rem <= 20:
            cautions.append(f"{p['shortName']} 仅剩 {int(round(rem))}%")
        elif not will_last:
            cautions.append(f"{p['shortName']} 消耗偏快")

        if p["id"] == "codex":
            ex = p.get("extras") or {}
            cnt = ex.get("resetCreditsCount") or 0
            exp = parse_iso(ex.get("nextResetCreditExpiresAt"))
            if cnt > 0 and exp:
                hrs = (exp - now_utc()).total_seconds() / 3600.0
                if 0 < hrs <= 36:
                    cautions.append(f"Codex {cnt}张重置券 {int(max(1, round(hrs)))}h 后过期")

    scored.sort(key=lambda x: -x[0])
    if not scored:
        return {
            "bestProviderId": None,
            "bestProviderName": None,
            "headline": "等待额度数据同步",
            "caution": cautions[0] if cautions else None,
        }

    best_score, best_p, best_head = scored[0]
    best_rem = int(round(best_head["remainingPercent"]))
    headline = f"推荐优先 {best_p['name']}（余量 {best_rem}%）"
    return {
        "bestProviderId": best_p["id"],
        "bestProviderName": best_p["name"],
        "headline": headline,
        "caution": " · ".join(cautions[:2]) if cautions else None,
    }


# ---------------------------------------------------------------------------
# 4. T3 Code Local Usage Summary Aggregator
# ---------------------------------------------------------------------------

def _assign_levels(values: List[float]) -> List[int]:
    """Assign GitHub-like 0..4 intensity levels using positive quantiles."""
    pos = sorted(v for v in values if v > 0)
    if not pos:
        return [0] * len(values)
    n = len(pos)
    q1 = pos[min(n - 1, int(n * 0.25))]
    q2 = pos[min(n - 1, int(n * 0.50))]
    q3 = pos[min(n - 1, int(n * 0.78))]
    levels: List[int] = []
    for v in values:
        if v <= 0:
            levels.append(0)
        elif v <= q1:
            levels.append(1)
        elif v <= q2:
            levels.append(2)
        elif v <= q3:
            levels.append(3)
        else:
            levels.append(4)
    return levels


def _summarize_t3_buckets(buckets: List[Dict[str, Any]], out: Dict[str, Any], today_date: dt.date) -> Dict[str, Any]:
    today_str = today_date.strftime("%Y-%m-%d")
    days_7 = [(today_date - dt.timedelta(days=i)).strftime("%Y-%m-%d") for i in range(6, -1, -1)]
    days_7_set = set(days_7)
    days_30 = [(today_date - dt.timedelta(days=i)).strftime("%Y-%m-%d") for i in range(29, -1, -1)]
    days_30_set = set(days_30)

    # Build a GitHub-aligned 20-week grid ending on the current week's Saturday (or today)
    # GitHub Sunday=0 .. Saturday=6
    today_sun_idx = (today_date.weekday() + 1) % 7
    end_of_week = today_date + dt.timedelta(days=(6 - today_sun_idx))
    weeks_count = 20
    grid_start = end_of_week - dt.timedelta(days=weeks_count * 7 - 1)
    all_grid_dates = [grid_start + dt.timedelta(days=i) for i in range(weeks_count * 7)]

    grid_map: Dict[str, Dict[str, Any]] = {}
    for d_obj in all_grid_dates:
        ds = d_obj.strftime("%Y-%m-%d")
        grid_map[ds] = {
            "day": ds,
            "weekday": (d_obj.weekday() + 1) % 7,  # 0=Sun..6=Sat
            "isFuture": d_obj > today_date,
            "tokens": 0,
            "costUsd": 0.0,
            "sessions": 0,
            "antigravityTokens": 0,
            "antigravityCost": 0.0,
            "codexTokens": 0,
            "codexCost": 0.0,
            "opencodeTokens": 0,
            "opencodeCost": 0.0,
        }

    daily_map: Dict[str, Dict[str, Any]] = {
        d: {"day": d, "tokens": 0, "costUsd": 0.0, "antigravity": 0.0, "codex": 0.0, "opencode": 0.0, "other": 0.0}
        for d in days_7
    }
    daily_30_map: Dict[str, Dict[str, Any]] = {
        d: {"day": d, "tokens": 0, "costUsd": 0.0, "antigravity": 0.0, "codex": 0.0, "opencode": 0.0, "other": 0.0}
        for d in days_30
    }
    model_map_today: Dict[str, Dict[str, Any]] = {}
    model_map_7d: Dict[str, Dict[str, Any]] = {}
    model_map_30d: Dict[str, Dict[str, Any]] = {}
    cache_acc: Dict[str, Dict[str, Tuple[int, int]]] = {"today": {}, "last7d": {}, "last30d": {}}

    def add_prov(bucket_name: str, bucket_target: Dict[str, Any], prov: str, toks: int, cost: float, sav: float, sess: int, uncached_inp: int, cached_inp: int) -> None:
        bp = bucket_target["byProvider"].setdefault(
            prov, {"tokens": 0, "costUsd": 0.0, "cacheSavingsUsd": 0.0, "sessions": 0}
        )
        bp["tokens"] += toks
        bp["costUsd"] = round(bp["costUsd"] + cost, 4)
        bp["cacheSavingsUsd"] = round(bp["cacheSavingsUsd"] + sav, 4)
        bp["sessions"] += sess
        u0, c0 = cache_acc[bucket_name].get(prov, (0, 0))
        cache_acc[bucket_name][prov] = (u0 + uncached_inp, c0 + cached_inp)
        bucket_target["tokens"] += toks
        bucket_target["costUsd"] = round(bucket_target["costUsd"] + cost, 4)
        bucket_target["cacheSavingsUsd"] = round(bucket_target["cacheSavingsUsd"] + sav, 4)
        bucket_target["sessions"] += sess

    for b in buckets:
        day = b.get("day")
        if not day:
            continue
        prov = b.get("provider") or "other"
        t = b.get("totals") or {}
        uncached_inp = int(t.get("uncachedInputTokens") or 0)
        cached_inp = int(t.get("cachedInputTokens") or 0)
        cache_create = int(t.get("cacheCreationTokens") or 0)
        out_tok = int(t.get("outputTokens") or 0)
        toks = uncached_inp + cached_inp + cache_create + out_tok
        cost = float(b.get("costUsd") or 0.0)
        sav = float(b.get("cacheSavingsUsd") or 0.0)
        sess = int(b.get("sessions") or 0)

        if day in grid_map:
            gm = grid_map[day]
            gm["tokens"] += toks
            gm["costUsd"] = round(gm["costUsd"] + cost, 2)
            gm["sessions"] += sess
            if prov == "antigravity":
                gm["antigravityTokens"] += toks
                gm["antigravityCost"] = round(gm["antigravityCost"] + cost, 2)
            elif prov == "codex":
                gm["codexTokens"] += toks
                gm["codexCost"] = round(gm["codexCost"] + cost, 2)
            elif prov == "opencode":
                gm["opencodeTokens"] += toks
                gm["opencodeCost"] = round(gm["opencodeCost"] + cost, 2)

        mname = b.get("model") or "unknown"
        mk = f"{prov}:{mname}"

        if day in days_30_set:
            add_prov("last30d", out["last30d"], prov, toks, cost, sav, sess, uncached_inp, cached_inp)
            dm30 = daily_30_map[day]
            dm30["tokens"] += toks
            dm30["costUsd"] = round(dm30["costUsd"] + cost, 2)
            if prov in ("antigravity", "codex", "opencode"):
                dm30[prov] = round(dm30[prov] + cost, 2)
            else:
                dm30["other"] = round(dm30["other"] + cost, 2)
            mm30 = model_map_30d.setdefault(mk, {"provider": prov, "model": mname, "tokens": 0, "costUsd": 0.0})
            mm30["tokens"] += toks
            mm30["costUsd"] = round(mm30["costUsd"] + cost, 2)

        if day not in days_7_set:
            continue

        add_prov("last7d", out["last7d"], prov, toks, cost, sav, sess, uncached_inp, cached_inp)
        mm7 = model_map_7d.setdefault(mk, {"provider": prov, "model": mname, "tokens": 0, "costUsd": 0.0})
        mm7["tokens"] += toks
        mm7["costUsd"] = round(mm7["costUsd"] + cost, 2)

        if day == today_str:
            add_prov("today", out["today"], prov, toks, cost, sav, sess, uncached_inp, cached_inp)
            mm0 = model_map_today.setdefault(mk, {"provider": prov, "model": mname, "tokens": 0, "costUsd": 0.0})
            mm0["tokens"] += toks
            mm0["costUsd"] = round(mm0["costUsd"] + cost, 2)

        dm = daily_map[day]
        dm["tokens"] += toks
        dm["costUsd"] = round(dm["costUsd"] + cost, 2)
        if prov in ("antigravity", "codex", "opencode"):
            dm[prov] = round(dm[prov] + cost, 2)
        else:
            dm["other"] = round(dm["other"] + cost, 2)

    for bname in ("today", "last7d", "last30d"):
        for prov, bp in out[bname]["byProvider"].items():
            u0, c0 = cache_acc[bname].get(prov, (0, 0))
            denom = u0 + c0
            if denom > 0:
                bp["cacheHitRate"] = round((c0 / denom) * 100.0, 1)

    ordered_days = [grid_map[d.strftime("%Y-%m-%d")] for d in all_grid_dates]

    # Compute 0..4 quantile levels for all & per-provider (tokens and cost)
    lvl_all_tok = _assign_levels([x["tokens"] for x in ordered_days])
    lvl_all_cost = _assign_levels([x["costUsd"] for x in ordered_days])
    lvl_agy_tok = _assign_levels([x["antigravityTokens"] for x in ordered_days])
    lvl_agy_cost = _assign_levels([x["antigravityCost"] for x in ordered_days])
    lvl_cdx_tok = _assign_levels([x["codexTokens"] for x in ordered_days])
    lvl_cdx_cost = _assign_levels([x["codexCost"] for x in ordered_days])
    lvl_oc_tok = _assign_levels([x["opencodeTokens"] for x in ordered_days])
    lvl_oc_cost = _assign_levels([x["opencodeCost"] for x in ordered_days])

    for i, item in enumerate(ordered_days):
        item["levels"] = {
            "allTokens": lvl_all_tok[i],
            "allCost": lvl_all_cost[i],
            "antigravityTokens": lvl_agy_tok[i],
            "antigravityCost": lvl_agy_cost[i],
            "codexTokens": lvl_cdx_tok[i],
            "codexCost": lvl_cdx_cost[i],
            "opencodeTokens": lvl_oc_tok[i],
            "opencodeCost": lvl_oc_cost[i],
        }

    # Calculate streaks up to today
    past_days = [x for x in ordered_days if not x["isFuture"]]
    active_days = sum(1 for x in past_days if x["tokens"] > 0)
    longest_streak = 0
    run = 0
    for x in past_days:
        if x["tokens"] > 0:
            run += 1
            if run > longest_streak:
                longest_streak = run
        else:
            run = 0
    current_streak = 0
    for x in reversed(past_days):
        if x["tokens"] > 0:
            current_streak += 1
        else:
            # Allow today having 0 if yesterday was active
            if x["day"] == today_str and current_streak == 0:
                continue
            break

    out["heatmap"] = {
        "weeks": weeks_count,
        "days": ordered_days,
        "activeDays": active_days,
        "currentStreak": current_streak,
        "longestStreak": longest_streak,
        "totalTokens": sum(x["tokens"] for x in past_days),
        "totalCostUsd": round(sum(x["costUsd"] for x in past_days), 2),
    }
    out["dailyTrend"] = [daily_map[d] for d in days_7]
    out["dailyTrend30d"] = [daily_30_map[d] for d in days_30]
    out["topModelsToday"] = sorted(model_map_today.values(), key=lambda x: (-x["costUsd"], -x["tokens"]))[:8]
    out["topModels7d"] = sorted(model_map_7d.values(), key=lambda x: (-x["costUsd"], -x["tokens"]))[:8]
    out["topModels30d"] = sorted(model_map_30d.values(), key=lambda x: (-x["costUsd"], -x["tokens"]))[:8]
    gross_7d = out["last7d"]["costUsd"] + out["last7d"]["cacheSavingsUsd"]
    out["cacheEfficiency7d"] = round((out["last7d"]["cacheSavingsUsd"] / gross_7d) * 100.0, 1) if gross_7d > 0 else 0.0
    return out


# ---------------------------------------------------------------------------
# 3b. Live Raw-Log Usage Aggregator (keeps Analytics fresh even when T3 Code's
#     own usage-summary cache is stale; reads only local derived token counters,
#     never prompt content, and prices them with the local litellm rates table)
# ---------------------------------------------------------------------------

T3_USERDATA = HOME / ".t3" / "userdata"
_FIRST_PARTY_RATE_PROVIDERS = {"anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"}
_RATE_TIER_RE = re.compile(r"^input_cost_per_token_above_(\d{1,7})k_tokens(?:_priority|_ultrafast)?$")


def _finite_num(v: Any) -> Optional[float]:
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    f = float(v)
    if f != f or f in (float("inf"), float("-inf")):
        return None
    return f


def _read_token_rates(
    entry: Dict[str, Any],
    suffix: str = "",
    parent: Optional[Dict[str, float]] = None,
    default_output: Optional[float] = None,
) -> Optional[Dict[str, float]]:
    i = _finite_num(entry.get(f"input_cost_per_token{suffix}"))
    a = _finite_num(entry.get(f"output_cost_per_token{suffix}"))
    if a is None:
        a = default_output
    if i is None or a is None:
        return None

    def cache_rate(key: str, parent_key: str, default: float) -> float:
        v = _finite_num(entry.get(f"{key}{suffix}"))
        if v is not None:
            return v
        if parent is not None and parent.get("inputCostPerToken", 0) > 0:
            pv = _finite_num(parent.get(parent_key))
            if pv is not None:
                return pv / parent["inputCostPerToken"] * i
        return default

    cache_create = cache_rate("cache_creation_input_token_cost", "cacheCreationCostPerToken", i)
    return {
        "inputCostPerToken": i,
        "outputCostPerToken": a,
        "cacheReadCostPerToken": cache_rate("cache_read_input_token_cost", "cacheReadCostPerToken", i),
        "cacheCreationCostPerToken": cache_create,
        "cacheCreation1hCostPerToken": cache_rate(
            "cache_creation_input_token_cost_above_1hr", "cacheCreation1hCostPerToken", cache_create
        ),
    }


def _read_speed_rates(entry: Dict[str, Any], base: Dict[str, float], prefix: str = "") -> Dict[str, Any]:
    pse = entry.get("provider_specific_entry")
    fm = _finite_num(pse.get("fast")) if isinstance(pse, dict) else None
    if fm is not None and fm > 0:
        fast = {k: v * fm for k, v in base.items()}
    else:
        fast = _read_token_rates(entry, f"{prefix}_priority", base)
    return {"standard": base, "fast": fast, "ultrafast": _read_token_rates(entry, f"{prefix}_ultrafast", base)}


def _parse_rate_table(doc: Dict[str, Any]) -> Dict[str, Dict[str, Any]]:
    table: Dict[str, Dict[str, Any]] = {}
    for name, entry in doc.items():
        if not isinstance(entry, dict):
            continue
        base = _read_token_rates(entry, "")
        if base is None:
            continue
        key = name.strip().lower()
        if not key:
            continue
        rates: Dict[str, Any] = dict(_read_speed_rates(entry, base, ""))
        tiers: List[Dict[str, Any]] = []
        thresholds = set()
        for field in entry.keys():
            m = _RATE_TIER_RE.match(field)
            if m:
                thresholds.add(m.group(1))
        for t in sorted(thresholds, key=lambda x: -int(x)):
            suffix = f"_above_{t}k_tokens"
            tier_base = _read_token_rates(entry, suffix, base, base["outputCostPerToken"]) or base
            tiers.append({"threshold": int(t) * 1000, "rate": _read_speed_rates(entry, tier_base, suffix)})
        rates["tiers"] = tiers
        table[key] = rates

    aliases: Dict[str, List[Any]] = {}
    for key, rate in table.items():
        if "/" in key:
            prov, bare = key.split("/", 1)[0], key.rsplit("/", 1)[1]
        else:
            prov, bare = "", key
        if not bare or bare == key or bare in table:
            continue
        first_party = prov in _FIRST_PARTY_RATE_PROVIDERS
        cur = aliases.get(bare)
        if cur is None:
            aliases[bare] = [rate, first_party]
        elif first_party and not cur[1]:
            # First-party provider always wins its bare model alias, even at equal rates
            aliases[bare] = [rate, first_party]
        elif cur[0] is not None and cur[0] != rate and first_party == cur[1]:
            aliases[bare] = [None, first_party]
    for bare, (rate, _fp) in aliases.items():
        if rate is not None and bare not in table:
            table[bare] = rate
    return table


def _lookup_rate(table: Dict[str, Dict[str, Any]], model: Optional[str]) -> Optional[Dict[str, Any]]:
    if not model:
        return None
    key = model.strip().lower().split("[", 1)[0]
    return table.get(key)


def _rates_at(rate_entry: Dict[str, Any], speed: str, totals: Tuple[int, int, int, int, int], model_calls: int = 1) -> Dict[str, float]:
    prompt = totals[0] + totals[1] + totals[2]
    avg = prompt / max(1, model_calls or 1)
    chosen = None
    for tier in rate_entry.get("tiers") or []:
        if avg > tier["threshold"]:
            chosen = tier["rate"]
            break
    base_rates = chosen or rate_entry
    base = base_rates["standard"]
    if speed == "standard":
        return base
    return base_rates.get(speed) or rate_entry.get(speed) or base


def _file_sig(path: Path) -> Optional[List[int]]:
    try:
        st = path.stat()
        return [int(st.st_mtime_ns), int(st.st_size)]
    except OSError:
        return None


def _load_rates_table() -> Dict[str, Dict[str, Any]]:
    rates_path = T3_USERDATA / "usage-model-rates.json"
    sig = _file_sig(rates_path)
    if sig is None:
        return {}
    try:
        if RATES_CACHE_FILE.exists():
            cached = json.loads(RATES_CACHE_FILE.read_text(encoding="utf-8"))
            if cached.get("sig") == sig and isinstance(cached.get("table"), dict):
                return cached["table"]
    except Exception:
        pass
    try:
        rates_doc = json.loads(rates_path.read_text(encoding="utf-8")).get("document") or {}
        table = _parse_rate_table(rates_doc)
    except Exception:
        return {}
    if table:
        try:
            CACHE_DIR.mkdir(parents=True, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=str(CACHE_DIR), prefix="rates.", suffix=".tmp")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump({"sig": sig, "table": table}, f, separators=(",", ":"))
            os.replace(tmp, RATES_CACHE_FILE)
        except Exception:
            pass
    return table


def _aggregate_t3_raw_usage(cutoff_day: str, today_str: str) -> Dict[str, List[Dict[str, Any]]]:
    """Aggregate per-day usage buckets directly from T3 Code's raw local caches.

    Mirrors T3 Code's own dedupe + litellm pricing closely enough to be accurate to
    <0.3% on overlapping days, which lets QuotaPulse show fresh today / last-7d data
    even when T3 Code's summary cache has not been rebuilt for days.
    """
    rates_table = _load_rates_table()
    if not rates_table:
        return {}

    tz = dt.datetime.now().astimezone().tzinfo
    try:
        start_dt = dt.datetime.strptime(cutoff_day, "%Y-%m-%d").replace(tzinfo=tz)
        today_dt = dt.datetime.strptime(today_str, "%Y-%m-%d").date()
        end_dt = dt.datetime.combine(today_dt + dt.timedelta(days=1), dt.time.min, tzinfo=tz)
    except Exception:
        return {}
    start_ms = start_dt.timestamp() * 1000.0
    end_ms = end_dt.timestamp() * 1000.0

    # day -> [buckets]
    by_day: Dict[str, Dict[Tuple[str, str], Dict[str, Any]]] = {}

    def day_of(ts: Any) -> Optional[str]:
        f = _finite_num(ts)
        if f is None or f < start_ms or f >= end_ms:
            return None
        try:
            d = dt.datetime.fromtimestamp(f / 1000.0, tz)
        except Exception:
            return None
        ds = d.strftime("%Y-%m-%d")
        if ds < cutoff_day or ds > today_str:
            return None
        return ds

    def add_record(
        day: Optional[str],
        provider: str,
        model: str,
        rate_model: Optional[str],
        totals: Tuple[int, int, int, int, int],
        speed: str,
        model_calls: int,
        session_id: str,
    ) -> None:
        if not day or not model:
            return
        rate = _lookup_rate(rates_table, rate_model) or _lookup_rate(rates_table, model)
        if rate is not None:
            r = _rates_at(rate, speed, totals, model_calls)
            cost = (
                totals[0] * r["inputCostPerToken"]
                + totals[1] * r["cacheReadCostPerToken"]
                + totals[2] * r["cacheCreationCostPerToken"]
                + totals[3] * r["outputCostPerToken"]
            )
            savings = totals[1] * (r["inputCostPerToken"] - r["cacheReadCostPerToken"])
        else:
            cost = 0.0
            savings = 0.0
        buckets = by_day.setdefault(day, {})
        key = (provider, model)
        b = buckets.get(key)
        if b is None:
            b = {
                "day": day,
                "provider": provider,
                "model": model,
                "totals": {"uncachedInputTokens": 0, "cachedInputTokens": 0, "cacheCreationTokens": 0, "outputTokens": 0, "reasoningTokens": 0},
                "costUsd": 0.0,
                "cacheSavingsUsd": 0.0,
                "records": 0,
                "_sessions": set(),
            }
            buckets[key] = b
        t = b["totals"]
        t["uncachedInputTokens"] += int(totals[0])
        t["cachedInputTokens"] += int(totals[1])
        t["cacheCreationTokens"] += int(totals[2])
        t["outputTokens"] += int(totals[3])
        t["reasoningTokens"] += int(totals[4])
        b["costUsd"] += cost
        b["cacheSavingsUsd"] += savings
        b["records"] += 1
        if session_id:
            b["_sessions"].add(session_id)

    # ---- A. Transcript scan cache (Codex CLI / Claude Code / etc.) ----
    scan_path = T3_USERDATA / "usage-scan-cache-v18.json"
    if scan_path.exists():
        try:
            scan = json.loads(scan_path.read_text(encoding="utf-8"))
            models = scan.get("models") or []
            sessions = scan.get("sessions") or []
            speeds = ("standard", "fast", "ultrafast")
            seen_dedupe: set = set()

            def arr_at(arr: List[Any], idx: Any) -> Optional[str]:
                if isinstance(idx, int) and 0 <= idx < len(arr):
                    v = arr[idx]
                    return v if isinstance(v, str) else None
                return None

            for info in (scan.get("files") or {}).values():
                if not isinstance(info, dict):
                    continue
                prov = info.get("p")
                if not isinstance(prov, str) or prov == "grok":
                    continue
                for rr in list(info.get("r") or []) + list(info.get("t") or []):
                    if not isinstance(rr, list) or len(rr) < 11:
                        continue
                    ts = _finite_num(rr[0])
                    if ts is None or ts < start_ms:
                        continue
                    model = arr_at(models, rr[1])
                    if not model:
                        continue
                    day = day_of(ts)
                    if day is None:
                        continue
                    dedupe_key = rr[8] if isinstance(rr[8], str) and rr[8] else None
                    if dedupe_key:
                        if dedupe_key in seen_dedupe:
                            continue
                        seen_dedupe.add(dedupe_key)
                    sp_idx = rr[10] if isinstance(rr[10], int) and 0 <= rr[10] < 3 else 0
                    rate_model = arr_at(models, rr[11]) if len(rr) > 11 else None
                    model_calls = int(rr[14]) if len(rr) > 14 and _finite_num(rr[14]) is not None else 1
                    session_id = arr_at(sessions, rr[2]) or ""
                    add_record(
                        day,
                        prov,
                        model,
                        rate_model,
                        (int(rr[3]), int(rr[4]), int(rr[5]), int(rr[6]), int(rr[7])),
                        speeds[sp_idx],
                        model_calls,
                        session_id,
                    )
        except Exception:
            pass

    # ---- B. Antigravity cache (union-find over shared message keys, component-wise max merge) ----
    agy_path = T3_USERDATA / "usage-antigravity-cache-v1.json"
    if agy_path.exists():
        try:
            agy = json.loads(agy_path.read_text(encoding="utf-8"))
            strings = agy.get("strings") or []

            def sat(idx: Any) -> Optional[str]:
                if isinstance(idx, int) and 0 <= idx < len(strings):
                    v = strings[idx]
                    return v if isinstance(v, str) else None
                return None

            nodes: List[Dict[str, Any]] = []
            parent: List[int] = []
            sizes: List[int] = []
            keymap: Dict[str, int] = {}

            def find(x: int) -> int:
                while parent[x] != x:
                    parent[x] = parent[parent[x]]
                    x = parent[x]
                return x

            def merge(a: int, b: int) -> None:
                ra, rb = find(a), find(b)
                if ra == rb:
                    return
                if sizes[ra] < sizes[rb]:
                    ra, rb = rb, ra
                A, B = nodes[ra], nodes[rb]
                if B["mq"] > A["mq"]:
                    win_model, win_mq = B["model"], B["mq"]
                else:
                    win_model, win_mq = A["model"], A["mq"]
                if B["tq"] > A["tq"] or (B["tq"] == A["tq"] and B["ts"] < A["ts"]):
                    win_ts, win_tq = B["ts"], B["tq"]
                else:
                    win_ts, win_tq = A["ts"], A["tq"]
                win_owner = A if A["owner"] < B["owner"] else B
                nodes[ra] = {
                    "ts": win_ts,
                    "model": win_model,
                    "modelId": A["modelId"] if A["modelId"] else B["modelId"],
                    "mq": win_mq,
                    "tq": win_tq,
                    "owner": min(A["owner"], B["owner"]),
                    "sessionId": win_owner["sessionId"],
                    "totals": tuple(max(A["totals"][i], B["totals"][i]) for i in range(5)),
                }
                parent[rb] = ra
                sizes[ra] += sizes[rb]

            for db, info in (agy.get("databases") or {}).items():
                if not isinstance(info, dict):
                    continue
                mmap: Dict[Any, Optional[str]] = {}
                for pair in info.get("m") or []:
                    if isinstance(pair, list) and len(pair) == 2 and _finite_num(pair[0]) is not None:
                        mmap[pair[0]] = sat(pair[1]) if pair[1] is not None else None
                for rr in info.get("c") or []:
                    if not isinstance(rr, list) or len(rr) < 13:
                        continue
                    ts = _finite_num(rr[0])
                    if ts is None:
                        continue
                    model = sat(rr[1])
                    mq = int(_finite_num(rr[10]) or 0)
                    if not model or mq != 4:
                        resolved = mmap.get(rr[9])
                        if resolved:
                            model = resolved
                            mq = max(mq, 3)
                    if not model and rr[9]:
                        model = f"antigravity-model-{rr[9]}"
                    if not model:
                        continue
                    idx = len(nodes)
                    nodes.append({
                        "ts": ts,
                        "model": model,
                        "modelId": rr[9],
                        "mq": mq,
                        "tq": int(_finite_num(rr[11]) or 0),
                        "owner": idx,
                        "sessionId": sat(rr[2]) or "",
                        "totals": (int(rr[3]), int(rr[4]), int(rr[5]), int(rr[6]), int(rr[7])),
                    })
                    parent.append(idx)
                    sizes.append(1)
                    keys = rr[12]
                    if isinstance(keys, list):
                        for k in keys:
                            if not isinstance(k, str):
                                continue
                            prev = keymap.get(k)
                            if prev is not None:
                                merge(idx, prev)
                            keymap[k] = idx
            roots: Dict[int, Dict[str, Any]] = {}
            for i in range(len(nodes)):
                r = find(i)
                if r not in roots:
                    roots[r] = nodes[r]
            for node in roots.values():
                if node["ts"] < start_ms:
                    continue
                day = day_of(node["ts"])
                if day is None:
                    continue
                add_record(day, "antigravity", node["model"], None, node["totals"], "standard", 1, node["sessionId"])
        except Exception:
            pass

    # ---- C. OpenCode cache ----
    oc_path = T3_USERDATA / "usage-opencode-cache-v1.json"
    if oc_path.exists():
        try:
            oc = json.loads(oc_path.read_text(encoding="utf-8"))
            strings = oc.get("strings") or []

            def sat2(idx: Any) -> Optional[str]:
                if isinstance(idx, int) and 0 <= idx < len(strings):
                    v = strings[idx]
                    return v if isinstance(v, str) else None
                return None

            seen_oc: set = set()
            for info in (oc.get("databases") or {}).values():
                if not isinstance(info, dict):
                    continue
                for rr in info.get("r") or []:
                    if not isinstance(rr, list) or len(rr) != 11:
                        continue
                    ts = _finite_num(rr[0])
                    if ts is None or ts < start_ms:
                        continue
                    model = sat2(rr[1])
                    if not model:
                        continue
                    day = day_of(ts)
                    if day is None:
                        continue
                    dk = rr[10] if isinstance(rr[10], str) and rr[10] else None
                    if dk:
                        if dk in seen_oc:
                            continue
                        seen_oc.add(dk)
                    rate_model = sat2(rr[2]) if rr[2] is not None else None
                    add_record(
                        day,
                        "opencode",
                        model,
                        rate_model,
                        (int(rr[4]), int(rr[5]), int(rr[6]), int(rr[7]), int(rr[8])),
                        "standard",
                        1,
                        sat2(rr[3]) or "",
                    )
        except Exception:
            pass

    result: Dict[str, List[Dict[str, Any]]] = {}
    for day, buckets in by_day.items():
        out_list: List[Dict[str, Any]] = []
        for b in buckets.values():
            b["sessions"] = len(b.pop("_sessions"))
            b["costUsd"] = round(b["costUsd"], 6)
            b["cacheSavingsUsd"] = round(b["cacheSavingsUsd"], 6)
            out_list.append(b)
        result[day] = out_list
    return result


def _load_or_aggregate_t3_raw_usage(cutoff_day: str, today_str: str) -> Dict[str, List[Dict[str, Any]]]:
    sigs = {
        "rates": _file_sig(T3_USERDATA / "usage-model-rates.json"),
        "scan": _file_sig(T3_USERDATA / "usage-scan-cache-v18.json"),
        "agy": _file_sig(T3_USERDATA / "usage-antigravity-cache-v1.json"),
        "oc": _file_sig(T3_USERDATA / "usage-opencode-cache-v1.json"),
    }
    try:
        if T3_RAW_MEMO_FILE.exists():
            memo = json.loads(T3_RAW_MEMO_FILE.read_text(encoding="utf-8"))
            if (
                memo.get("cutoff") == cutoff_day
                and memo.get("today") == today_str
                and memo.get("sigs") == sigs
                and isinstance(memo.get("byDay"), dict)
            ):
                return memo["byDay"]
    except Exception:
        pass
    by_day = _aggregate_t3_raw_usage(cutoff_day, today_str)
    if by_day:
        try:
            CACHE_DIR.mkdir(parents=True, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=str(CACHE_DIR), prefix="t3memo.", suffix=".tmp")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(
                    {"cutoff": cutoff_day, "today": today_str, "sigs": sigs, "byDay": by_day},
                    f,
                    separators=(",", ":"),
                )
            os.replace(tmp, T3_RAW_MEMO_FILE)
        except Exception:
            pass
    return by_day


def _empty_t3_summary() -> Dict[str, Any]:
    return {
        "available": False,
        "readAt": None,
        "summaryReadAt": None,
        "dataFreshness": "unavailable",
        "rawAugmented": False,
        "rawAugmentedDays": [],
        "today": {"tokens": 0, "costUsd": 0.0, "cacheSavingsUsd": 0.0, "sessions": 0, "byProvider": {}},
        "last7d": {"tokens": 0, "costUsd": 0.0, "cacheSavingsUsd": 0.0, "sessions": 0, "byProvider": {}},
        "last30d": {"tokens": 0, "costUsd": 0.0, "cacheSavingsUsd": 0.0, "sessions": 0, "byProvider": {}},
        "cacheEfficiency7d": 0.0,
        "dailyTrend": [],
        "dailyTrend30d": [],
        "heatmap": {
            "weeks": 20,
            "days": [],
            "activeDays": 0,
            "currentStreak": 0,
            "longestStreak": 0,
            "totalTokens": 0,
            "totalCostUsd": 0.0,
        },
        "topModelsToday": [],
        "topModels7d": [],
        "topModels30d": [],
    }


def read_t3_usage_summary() -> Dict[str, Any]:
    """Read T3 Code's usage summary cache and transparently backfill stale days
    from T3's raw local caches so 'today / last 7d / heatmap' stay accurate."""
    out = _empty_t3_summary()
    path = T3_USERDATA / "usage-summary-cache-v1.json"
    today_date = dt.datetime.now().date()
    today_str = today_date.strftime("%Y-%m-%d")
    tz = dt.datetime.now().astimezone().tzinfo

    summary_buckets: List[Dict[str, Any]] = []
    summary_read_at: Optional[dt.datetime] = None
    cutoff_day: Optional[str] = None

    if path.exists():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            entries = data.get("entries") or []
            best_summary: Dict[str, Any] = {}
            for e in entries:
                if not isinstance(e, dict):
                    continue
                s = e.get("summary") or {}
                if len(s.get("buckets") or []) > len(best_summary.get("buckets") or []):
                    best_summary = s
            if best_summary:
                summary = best_summary
                summary_buckets = [b for b in (summary.get("buckets") or []) if isinstance(b, dict)]
                out["available"] = bool(summary_buckets)
                out["readAt"] = summary.get("readAt")
                out["summaryReadAt"] = summary.get("readAt")
                summary_read_at = parse_iso(summary.get("readAt"))
                candidates: List[str] = []
                if isinstance(summary.get("untilDay"), str):
                    candidates.append(summary["untilDay"])
                if summary_read_at is not None:
                    candidates.append(summary_read_at.astimezone(tz).strftime("%Y-%m-%d"))
                if candidates:
                    cutoff_day = min(candidates)
        except Exception:
            pass

    now = now_utc()
    summary_age_sec = (now - summary_read_at).total_seconds() if summary_read_at else None
    stale = (
        not summary_buckets
        or cutoff_day is None
        or cutoff_day < today_str
        or summary_age_sec is None
        or summary_age_sec > 600
    )

    raw_by_day: Dict[str, List[Dict[str, Any]]] = {}
    if stale:
        raw_start = cutoff_day or (today_date - dt.timedelta(days=139)).strftime("%Y-%m-%d")
        if raw_start > today_str:
            raw_start = today_str
        raw_by_day = _load_or_aggregate_t3_raw_usage(raw_start, today_str)

    merged: List[Dict[str, Any]] = []
    replaced_days: List[str] = []
    if summary_buckets and cutoff_day:
        merged.extend(b for b in summary_buckets if isinstance(b.get("day"), str) and b["day"] < cutoff_day)
        summary_tail_days = sorted({b["day"] for b in summary_buckets if isinstance(b.get("day"), str) and b["day"] >= cutoff_day})
        for d in summary_tail_days:
            if d not in raw_by_day:
                merged.extend(b for b in summary_buckets if b.get("day") == d)
        for d in sorted(raw_by_day.keys()):
            if cutoff_day <= d <= today_str:
                merged.extend(raw_by_day[d])
                replaced_days.append(d)
    elif raw_by_day:
        for d in sorted(raw_by_day.keys()):
            merged.extend(raw_by_day[d])
            replaced_days.append(d)
    else:
        merged = list(summary_buckets)

    if not merged:
        return out

    out["available"] = True
    out["rawAugmented"] = bool(replaced_days)
    out["rawAugmentedDays"] = replaced_days
    if today_str in replaced_days:
        freshness = "live"
    elif summary_age_sec is not None and summary_age_sec <= 1800 and not replaced_days:
        freshness = "fresh"
    elif replaced_days:
        freshness = "augmented"
    elif summary_age_sec is not None and summary_age_sec <= 1800:
        freshness = "fresh"
    else:
        freshness = "stale"
    out["dataFreshness"] = freshness
    try:
        return _summarize_t3_buckets(merged, out, today_date)
    except Exception:
        return out


# ---------------------------------------------------------------------------
# Unified Snapshot + Atomic Cache + Rolling History
# ---------------------------------------------------------------------------

def _make_skipped_provider(pid: str, short_name: str, name: str, prev: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    if prev and isinstance(prev, dict):
        cloned = dict(prev)
        cloned["status"] = "paused"
        return cloned
    return {
        "id": pid,
        "shortName": short_name,
        "name": name,
        "status": "paused",
        "source": "skipped",
        "account": None,
        "plan": None,
        "headlineWindowId": None,
        "secondaryWindowId": None,
        "windows": [],
        "groups": [],
        "extras": {},
        "updatedAt": iso_utc(),
        "latencyMs": 0,
        "error": None,
    }


def read_history_rows(max_lines: int = 600) -> List[Dict[str, Any]]:
    """Read recent quota samples from history.jsonl (oldest -> newest)."""
    if not HISTORY_FILE.exists():
        return []
    rows: List[Dict[str, Any]] = []
    try:
        lines = HISTORY_FILE.read_text(encoding="utf-8", errors="ignore").splitlines()[-max_lines:]
        for line in lines:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            if isinstance(obj, dict) and isinstance(obj.get("ts"), (int, float)) and isinstance(obj.get("m"), dict):
                rows.append(obj)
        rows.sort(key=lambda r: r["ts"])
    except Exception:
        pass
    return rows


def compute_history_trend(snapshot: Dict[str, Any], history_rows: List[Dict[str, Any]]) -> Dict[str, Any]:
    """Derive 24h quota sparkline points + recent burn rate / ETA from rolling history."""
    now_ms = float(snapshot.get("collectedEpochMs") or time.time() * 1000)
    window_ms = 24 * 3600 * 1000.0
    bucket_ms = window_ms / 24.0
    head_win_map = {
        p["id"]: p.get("headlineWindowId")
        for p in (snapshot.get("providers") or [])
        if isinstance(p, dict) and p.get("id")
    }
    out: Dict[str, Any] = {}
    for item in snapshot.get("menuBarSummary") or []:
        pid = item.get("id")
        cur = item.get("remainingPercent")
        if not pid or cur is None:
            continue
        cur = float(cur)
        cur_wid = head_win_map.get(pid)
        pts: List[Tuple[float, float]] = []
        for row in history_rows:
            ts = float(row["ts"])
            if ts < now_ms - window_ms or ts > now_ms + 5000:
                continue
            wmap = row.get("w")
            if isinstance(wmap, dict) and cur_wid and wmap.get(pid) and wmap.get(pid) != cur_wid:
                continue
            val = row["m"].get(pid)
            if isinstance(val, (int, float)):
                pts.append((ts, float(val)))
        pts.append((now_ms, cur))
        pts.sort(key=lambda p: p[0])

        # Find most recent reset or discontinuity within the 24h window
        start_idx = 0
        reset_ts: Optional[float] = None
        for i in range(len(pts) - 1, 0, -1):
            t1, v1 = pts[i]
            t0, v0 = pts[i - 1]
            if v1 - v0 > 6.0:
                reset_ts = t1
                start_idx = i
                break
            # Large drop minutes apart is a window/metric switch — restart cleanly here.
            if (v0 - v1) > 8.0 and (t1 - t0) < 20 * 60 * 1000:
                reset_ts = t1
                start_idx = i
                break

        active_pts = pts[start_idx:] if reset_ts is not None else pts
        start_ts, start_val = active_pts[0]
        # Net depletion over active cycle (avoids double-counting sliding-window micro bounces)
        burn = max(0.0, start_val - cur)
        span_hours = max(0.0, (now_ms - start_ts) / 3600000.0)
        rate = (burn / span_hours) if span_hours >= 0.5 and burn > 0.05 else 0.0
        eta_hours: Optional[float] = None
        will_hit_before_reset = False
        if rate > 0.05 and cur > 0:
            eta_hours = round(cur / rate, 1)
            reset_dt = parse_iso(item.get("resetsAt"))
            if reset_dt is not None:
                reset_hours = (reset_dt - now_utc()).total_seconds() / 3600.0
                will_hit_before_reset = 0 < eta_hours < reset_hours

        # Sparkline shows the active cycle when >=2 post-reset samples exist; avoids misleading pre-switch cliffs
        spark_pts = active_pts if (reset_ts is None or len(active_pts) >= 2) else active_pts
        buckets: Dict[int, List[float]] = {}
        for ts, v in spark_pts:
            b = int((ts - (now_ms - window_ms)) // bucket_ms)
            buckets[b] = [ts, round(v, 2)]
        points = [{"t": round(v[0]), "v": v[1]} for _, v in sorted(buckets.items())][-24:]
        out[str(pid)] = {
            "points": points,
            "recentBurnPct": round(burn, 2),
            "spanHours": round(span_hours, 2),
            "burnPctPerHour": round(rate, 3),
            "etaHours": eta_hours,
            "willHitBeforeReset": will_hit_before_reset,
            "sinceReset": reset_ts is not None,
            "resetAtEpochMs": int(reset_ts) if reset_ts else None,
        }
    return out


def collect_all(skip_providers: Optional[set] = None, extra_providers: Optional[List[str]] = None) -> Dict[str, Any]:
    t0 = time.time()
    skip = skip_providers or set()
    extras_list = [e for e in (extra_providers or []) if e in EXTRA_PROVIDER_META and e not in skip]
    prev_snap = read_cached() or {}
    prev_by_id = {p.get("id"): p for p in (prev_snap.get("providers") or []) if isinstance(p, dict)}
    codexbar_bin = _find_codexbar_bin()

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, 4 + len(extras_list))) as pool:
        f_agy = None if "antigravity" in skip else pool.submit(fetch_agy)
        f_codex = None if "codex" in skip else pool.submit(fetch_codex)
        f_oc = None if "opencode" in skip else pool.submit(fetch_opencode, codexbar_bin)
        f_t3 = pool.submit(read_t3_usage_summary)
        f_extras = {eid: pool.submit(fetch_codexbar_extra, eid, codexbar_bin) for eid in extras_list}

        agy = f_agy.result() if f_agy else _make_skipped_provider("antigravity", "AGY", "Antigravity", prev_by_id.get("antigravity"))
        codex = f_codex.result() if f_codex else _make_skipped_provider("codex", "CDX", "Codex", prev_by_id.get("codex"))
        oc = f_oc.result() if f_oc else _make_skipped_provider("opencode", "OC", "OpenCode Go", prev_by_id.get("opencode"))
        t3 = f_t3.result()
        extra_results = [f_extras[eid].result() for eid in extras_list]

    all_providers = [agy, codex, oc] + extra_results

    # Preserve last known good windows on transient single-provider timeout (avoid blank "--%" flicker)
    for p in all_providers:
        if not p.get("windows"):
            old = prev_by_id.get(p["id"])
            if old and old.get("windows"):
                p["windows"] = old["windows"]
                p["headlineWindowId"] = old.get("headlineWindowId")
                p["secondaryWindowId"] = old.get("secondaryWindowId")
                p["groups"] = old.get("groups") or p.get("groups")
                p["account"] = p.get("account") or old.get("account")
                p["plan"] = p.get("plan") or old.get("plan")
                p["status"] = "stale"
                p["error"] = None

    # Attach T3 today/7d stats onto each provider for convenience
    for p in all_providers:
        pid = p["id"]
        t0_prov = (t3["today"]["byProvider"]).get(pid, {"tokens": 0, "costUsd": 0.0, "cacheSavingsUsd": 0.0, "sessions": 0})
        t7_prov = (t3["last7d"]["byProvider"]).get(pid, {"tokens": 0, "costUsd": 0.0, "cacheSavingsUsd": 0.0, "sessions": 0})
        p["t3Usage"] = {
            "today": t0_prov,
            "last7d": t7_prov,
        }
        if (p.get("extras") or {}).get("cacheHitRate") is None and t7_prov.get("cacheHitRate") is not None:
            p.setdefault("extras", {})["cacheHitRate"] = t7_prov["cacheHitRate"]

    # Build quick menu bar summary
    def headline_metrics(p: Dict[str, Any]) -> Dict[str, Any]:
        hid = p.get("headlineWindowId")
        win = next((w for w in p.get("windows") or [] if w["id"] == hid), None)
        if not win and p.get("windows"):
            win = p["windows"][0]
        sec_id = p.get("secondaryWindowId")
        sec = next((w for w in p.get("windows") or [] if w["id"] == sec_id), None)
        return {
            "id": p["id"],
            "shortName": p["shortName"],
            "name": p["name"],
            "status": p["status"],
            "remainingPercent": win["remainingPercent"] if win else None,
            "usedPercent": win["usedPercent"] if win else None,
            "secondaryRemainingPercent": sec["remainingPercent"] if sec else None,
            "secondaryUsedPercent": sec["usedPercent"] if sec else None,
            "resetsAt": win["resetsAt"] if win else None,
        }

    recommendation = compute_recommendation(all_providers)

    snapshot = {
        "schemaVersion": 3,
        "collectedAt": iso_utc(),
        "collectedEpochMs": int(time.time() * 1000),
        "durationMs": int((time.time() - t0) * 1000),
        "recommendation": recommendation,
        "providers": all_providers,
        "menuBarSummary": [headline_metrics(p) for p in all_providers],
        "t3Summary": t3,
    }
    try:
        snapshot["historyTrend"] = compute_history_trend(snapshot, read_history_rows())
    except Exception:
        snapshot["historyTrend"] = {}

    write_cache(snapshot)
    append_history(snapshot)
    return snapshot


def write_cache(snapshot: Dict[str, Any]) -> None:
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=str(CACHE_DIR), prefix="latest.", suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(snapshot, f, ensure_ascii=False, indent=2)
        os.replace(tmp, CACHE_FILE)
    except Exception:
        pass


def append_history(snapshot: Dict[str, Any]) -> None:
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        head_wins = {
            p["id"]: p.get("headlineWindowId")
            for p in (snapshot.get("providers") or [])
            if isinstance(p, dict) and p.get("id") and p.get("headlineWindowId")
        }
        row = {
            "ts": snapshot["collectedEpochMs"],
            "m": {
                item["id"]: item["remainingPercent"]
                for item in snapshot["menuBarSummary"]
                if item["remainingPercent"] is not None
            },
            "w": head_wins,
        }
        with open(HISTORY_FILE, "a", encoding="utf-8") as f:
            f.write(json.dumps(row) + "\n")
        # Keep history file tidy (~400 recent entries) with atomic replacement
        lines = HISTORY_FILE.read_text(encoding="utf-8").splitlines()
        if len(lines) > 450:
            fd, tmp = tempfile.mkstemp(dir=str(CACHE_DIR), prefix="history.", suffix=".tmp")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write("\n".join(lines[-400:]) + "\n")
            os.replace(tmp, HISTORY_FILE)
    except Exception:
        pass


def read_cached() -> Optional[Dict[str, Any]]:
    if not CACHE_FILE.exists():
        return None
    try:
        data = json.loads(CACHE_FILE.read_text(encoding="utf-8"))
        data["fromCache"] = True
        return data
    except Exception:
        return None


def main() -> int:
    def _on_sig(signum: int, _frame: Any) -> None:
        _terminate_active_procs()
        raise SystemExit(128 + signum)

    for _sig in (signal.SIGTERM, signal.SIGINT):
        try:
            signal.signal(_sig, _on_sig)
        except Exception:
            pass

    parser = argparse.ArgumentParser(description="QuotaPulse local quota collector")
    parser.add_argument("--cached", action="store_true", help="Return cached snapshot if present, else fetch live")
    parser.add_argument("--pretty", action="store_true", help="Pretty-print JSON output")
    parser.add_argument("--skip-providers", type=str, default="", help="Comma-separated provider IDs to skip polling")
    parser.add_argument("--extra-providers", type=str, default="", help="Comma-separated extra CodexBar provider IDs")
    parser.add_argument("--background", action="store_true", help="Lower process CPU priority for background polling")
    args = parser.parse_args()

    if args.background:
        try:
            os.nice(8)
        except Exception:
            pass

    skip_set = {s.strip().lower() for s in args.skip_providers.split(",") if s.strip()}
    extra_list = [s.strip().lower() for s in args.extra_providers.split(",") if s.strip()]

    snap: Optional[Dict[str, Any]] = None
    if args.cached:
        snap = read_cached()
    if snap is None:
        snap = collect_all(skip_providers=skip_set, extra_providers=extra_list)

    if args.pretty:
        print(json.dumps(snap, ensure_ascii=False, indent=2))
    else:
        print(json.dumps(snap, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
