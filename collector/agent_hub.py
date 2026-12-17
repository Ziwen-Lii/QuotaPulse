#!/usr/bin/env python3
"""
QuotaPulse 3.0 — Multi-Agent Configuration, Profile, MCP & Skills Hub
Discovers and safely manages local AI coding agent configs (Codex, Claude Code,
T3 Code, OpenCode, Antigravity, GitHub Copilot, CodeBuddy, CC-Switch profiles,
unified MCP servers, Skills, and local proxy tunnels).

SECURITY INVARIANT:
- Never outputs, caches, or logs API keys, auth tokens, cookies, or secrets.
- Every config write creates an automatic timestamped backup and writes atomically.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import fnmatch
import json
import os
import re
import shutil
import socket
import sqlite3
import subprocess
import tempfile
import time
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

HOME = Path.home()
CACHE_DIR = HOME / ".cache" / "quotapulse"
AGENTS_CACHE_FILE = CACHE_DIR / "agents.json"

def _node_bin_dirs() -> List[str]:
    """Discover Node version-manager bin directories without hard-coding a version."""
    dirs: List[str] = []
    nvm_root = HOME / ".nvm" / "versions" / "node"
    if nvm_root.exists():
        try:
            for vdir in sorted(nvm_root.iterdir(), reverse=True):
                b = vdir / "bin"
                if b.is_dir():
                    dirs.append(str(b))
        except Exception:
            pass
    for candidate in (
        HOME / "Library" / "pnpm",
        HOME / ".volta" / "bin",
        HOME / ".bun" / "bin",
    ):
        if candidate.is_dir():
            dirs.append(str(candidate))
    return dirs


DEFAULT_PATH_DIRS = [
    str(HOME / ".local" / "bin"),
    *_node_bin_dirs(),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
]


def now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def find_bin(name: str, extra: Optional[List[str]] = None) -> Optional[str]:
    candidates: List[str] = list(extra or [])
    w = shutil.which(name)
    if w:
        candidates.append(w)
    for d in DEFAULT_PATH_DIRS:
        candidates.append(os.path.join(d, name))
    for c in candidates:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


def sanitize_endpoint(url: Optional[str]) -> Optional[str]:
    """Return only scheme://host[:port] with zero query/credentials."""
    if not url or not isinstance(url, str):
        return None
    u = url.strip()
    if not u:
        return None
    try:
        p = urllib.parse.urlparse(u)
        if p.hostname:
            port_part = f":{p.port}" if p.port else ""
            scheme = p.scheme or "https"
            return f"{scheme}://{p.hostname}{port_part}"
    except Exception:
        pass
    return None


def _is_local_host(host: str) -> bool:
    h = (host or "").lower()
    return h in ("127.0.0.1", "localhost", "::1") or h.startswith("192.168.") or h.startswith("10.")


def read_macos_proxy() -> Dict[str, Any]:
    """Inspect active HTTP/HTTPS proxy from env vars or macOS scutil --proxy."""
    info: Dict[str, Any] = {"host": None, "port": None, "exceptions": []}
    for env_key in ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"):
        raw = os.environ.get(env_key)
        if raw:
            try:
                p = urllib.parse.urlparse(raw if "://" in raw else f"http://{raw}")
                if p.hostname and p.port:
                    info["host"] = p.hostname
                    info["port"] = int(p.port)
                    return info
            except Exception:
                pass
    try:
        out = subprocess.check_output(["scutil", "--proxy"], text=True, timeout=1.5)
        https_en = re.search(r"\bHTTPSEnable\s*:\s*1\b", out)
        http_en = re.search(r"\bHTTPEnable\s*:\s*1\b", out)
        if https_en:
            mh = re.search(r"\bHTTPSProxy\s*:\s*(\S+)", out)
            mp = re.search(r"\bHTTPSPort\s*:\s*(\d+)", out)
            if mh and mp:
                info["host"] = mh.group(1)
                info["port"] = int(mp.group(1))
        elif http_en:
            mh = re.search(r"\bHTTPProxy\s*:\s*(\S+)", out)
            mp = re.search(r"\bHTTPPort\s*:\s*(\d+)", out)
            if mh and mp:
                info["host"] = mh.group(1)
                info["port"] = int(mp.group(1))
        ex_m = re.search(r"ExceptionsList\s*:\s*<array>\s*\{(.*?)\}", out, re.S)
        if ex_m:
            info["exceptions"] = re.findall(r"\d+\s*:\s*(\S+)", ex_m.group(1))
    except Exception:
        pass
    return info


def _host_bypasses_proxy(host: str, exceptions: List[str]) -> bool:
    h = host.lower()
    for pat in exceptions:
        p = pat.lower()
        if fnmatch.fnmatch(h, p) or (p.startswith("*.") and h.endswith(p[1:])):
            return True
    return False


def probe_tcp(
    url: Optional[str],
    timeout_sec: float = 0.45,
    proxy_info: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Fast TCP (or HTTP CONNECT via system proxy) reachability + latency check."""
    if not url:
        return {"status": "unknown", "latencyMs": None, "isLocal": False, "viaProxy": False}
    try:
        p = urllib.parse.urlparse(url)
        host = p.hostname
        if not host:
            return {"status": "unknown", "latencyMs": None, "isLocal": False, "viaProxy": False}
        port = p.port or (443 if p.scheme == "https" else 80)
        is_local = _is_local_host(host)
        t0 = time.time()

        if (
            not is_local
            and proxy_info
            and proxy_info.get("host")
            and proxy_info.get("port")
            and not _host_bypasses_proxy(host, proxy_info.get("exceptions") or [])
        ):
            try:
                with socket.create_connection((proxy_info["host"], int(proxy_info["port"])), timeout=timeout_sec) as sock:
                    sock.settimeout(timeout_sec)
                    req = f"CONNECT {host}:{port} HTTP/1.1\r\nHost: {host}:{port}\r\n\r\n".encode("ascii")
                    sock.sendall(req)
                    resp = sock.recv(512).decode("latin-1", errors="ignore")
                    if resp.startswith("HTTP/") and " 200" in resp.splitlines()[0]:
                        ms = int(round((time.time() - t0) * 1000))
                        return {"status": "online", "latencyMs": ms, "isLocal": False, "viaProxy": True}
            except Exception:
                pass

        with socket.create_connection((host, port), timeout=timeout_sec):
            ms = int(round((time.time() - t0) * 1000))
            return {"status": "online", "latencyMs": ms, "isLocal": is_local, "viaProxy": False}
    except Exception:
        try:
            p = urllib.parse.urlparse(url)
            host = p.hostname or ""
            is_local = _is_local_host(host)
        except Exception:
            is_local = False
        return {"status": "offline" if is_local else "timeout", "latencyMs": None, "isLocal": is_local, "viaProxy": False}


def parse_toml_top_and_tables(text: str) -> Tuple[Dict[str, str], Dict[str, Dict[str, str]]]:
    """Lightweight stdlib-only TOML reader for Codex config.toml (handles Python 3.9+)."""
    top: Dict[str, str] = {}
    tables: Dict[str, Dict[str, str]] = {}
    cur_table: Optional[str] = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            cur_table = line.strip("[]").strip()
            tables.setdefault(cur_table, {})
            continue
        if "=" in line:
            k, v = line.split("=", 1)
            k = k.strip().strip('"').strip("'")
            v = v.strip()
            # strip inline comment outside quotes
            if v.startswith('"'):
                m = re.match(r'^"([^"]*)"', v)
                val = m.group(1) if m else v.strip('"')
            elif v.startswith("'"):
                m = re.match(r"^'([^']*)'", v)
                val = m.group(1) if m else v.strip("'")
            else:
                val = v.split("#", 1)[0].strip()
            if cur_table is None:
                top[k] = val
            else:
                tables[cur_table][k] = val
    return top, tables


def read_cc_switch_profiles() -> Dict[str, List[Dict[str, Any]]]:
    """Read sanitized CC-Switch provider profiles by app_type (ZERO secrets)."""
    db = HOME / ".cc-switch" / "cc-switch.db"
    grouped: Dict[str, List[Dict[str, Any]]] = {}
    if not db.exists():
        return grouped
    try:
        conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=1.5)
        rows = conn.execute(
            "SELECT id, app_type, name, website_url, category, is_current, settings_config "
            "FROM providers ORDER BY is_current DESC, COALESCE(sort_index, 999), name"
        ).fetchall()
        conn.close()
        for pid, app_type, name, website, category, is_cur, cfg_raw in rows:
            host = sanitize_endpoint(website)
            model = None
            has_key = False
            try:
                cfg = json.loads(cfg_raw) if cfg_raw else {}
            except Exception:
                cfg = {}
            if isinstance(cfg, dict):
                env = cfg.get("env") if isinstance(cfg.get("env"), dict) else {}
                if env:
                    host = sanitize_endpoint(env.get("ANTHROPIC_BASE_URL")) or host
                    model = (
                        env.get("ANTHROPIC_MODEL")
                        or env.get("ANTHROPIC_DEFAULT_SONNET_MODEL")
                        or env.get("ANTHROPIC_DEFAULT_OPUS_MODEL")
                    )
                    has_key = bool(env.get("ANTHROPIC_AUTH_TOKEN") or env.get("ANTHROPIC_API_KEY"))
                if not model and isinstance(cfg.get("config"), str):
                    top, tables = parse_toml_top_and_tables(cfg["config"])
                    model = top.get("model")
                    for tk, tv in tables.items():
                        if tk.startswith("model_providers.") and tv.get("base_url"):
                            host = sanitize_endpoint(tv.get("base_url")) or host
                if cfg.get("auth"):
                    has_key = True
                if cfg.get("baseUrl"):
                    host = sanitize_endpoint(cfg.get("baseUrl")) or host

            display_name = (name or "").strip() or (urllib.parse.urlparse(host).hostname if host else None) or pid[:8]
            grouped.setdefault(app_type, []).append({
                "id": pid,
                "name": display_name,
                "host": host,
                "model": model,
                "category": category or "custom",
                "isCurrent": bool(is_cur),
                "hasKey": has_key,
            })
    except Exception:
        pass
    return grouped


def read_cc_switch_mcps() -> List[Dict[str, Any]]:
    db = HOME / ".cc-switch" / "cc-switch.db"
    out: List[Dict[str, Any]] = []
    if not db.exists():
        return out
    try:
        conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=1.5)
        rows = conn.execute(
            "SELECT name, enabled_claude, enabled_codex, enabled_gemini, enabled_opencode, server_config "
            "FROM mcp_servers"
        ).fetchall()
        conn.close()
        for name, ec, ex, eg, eo, sc_raw in rows:
            try:
                sc = json.loads(sc_raw) if sc_raw else {}
            except Exception:
                sc = {}
            transport = sc.get("type") or ("http" if sc.get("url") else "stdio")
            target = sanitize_endpoint(sc.get("url")) or os.path.basename(str(sc.get("command") or ""))
            agents = []
            if ec:
                agents.append("claude")
            if ex:
                agents.append("codex")
            if eg:
                agents.append("gemini")
            if eo:
                agents.append("opencode")
            out.append({
                "name": name,
                "transport": transport,
                "target": target,
                "agents": agents,
                "source": "cc-switch",
                "enabled": bool(agents),
            })
    except Exception:
        pass
    return out


def scan_skills_dir(directory: Path, source_label: str) -> List[Dict[str, Any]]:
    skills: List[Dict[str, Any]] = []
    if not directory.exists():
        return skills
    try:
        for child in sorted(directory.iterdir(), key=lambda p: p.name.lower()):
            if not child.is_dir() or child.name.startswith("."):
                continue
            skill_md = child / "SKILL.md"
            desc = ""
            if skill_md.exists():
                try:
                    head = skill_md.read_text(encoding="utf-8", errors="ignore")[:1200]
                    m = re.search(r"(?m)^description:\s*(.+)$", head)
                    if m:
                        desc = m.group(1).strip().strip('"').strip("'")[:110]
                except Exception:
                    pass
            skills.append({
                "id": f"{source_label}:{child.name}",
                "name": child.name,
                "source": source_label,
                "path": str(child),
                "skillFile": str(skill_md) if skill_md.exists() else str(child),
                "description": desc,
            })
    except Exception:
        pass
    return skills


def scan_local_tunnels() -> List[Dict[str, Any]]:
    """Inspect local AI proxy / tunnel LaunchAgents and check whether loaded."""
    la_dir = HOME / "Library" / "LaunchAgents"
    if not la_dir.exists():
        return []

    loaded_map: Dict[str, Optional[int]] = {}
    try:
        out = subprocess.check_output(["launchctl", "list"], text=True, timeout=2.0)
        for line in out.splitlines()[1:]:
            parts = line.split("\t")
            if len(parts) >= 3:
                pid_str, _, lbl = parts[0], parts[1], parts[2]
                loaded_map[lbl] = int(pid_str) if pid_str.isdigit() else None
    except Exception:
        pass

    keywords = ("codex", "claude", "openchamber", "cliproxy", "model-mux", "mimo", "berry", "quotapulse")
    tunnels: List[Dict[str, Any]] = []
    for p in sorted(la_dir.glob("*.plist")):
        name = p.stem
        if not any(k in name.lower() for k in keywords):
            continue
        pid = loaded_map.get(name)
        is_loaded = name in loaded_map
        # Extract any local port mentioned in plist safely
        port: Optional[int] = None
        try:
            txt = p.read_text(encoding="utf-8", errors="ignore")
            m = re.search(r"127\.0\.0\.1:(\d{4,5})|localhost:(\d{4,5})|--port[^\d]{1,8}(\d{4,5})", txt)
            if m:
                port = int(next(g for g in m.groups() if g))
        except Exception:
            pass
        port_open = None
        if port:
            probe = probe_tcp(f"http://127.0.0.1:{port}", timeout_sec=0.25)
            port_open = probe["status"] == "online"
        tunnels.append({
            "label": name,
            "shortName": re.sub(r"^(com|local|org|io)\.[^.]+\.", "", name),
            "plistPath": str(p),
            "loaded": is_loaded,
            "running": pid is not None or bool(port_open),
            "pid": pid,
            "port": port,
            "portOpen": port_open,
        })
    return tunnels


def _load_codex_model_choices(active_model: Optional[str]) -> List[str]:
    choices: List[str] = []
    cache_path = HOME / ".codex" / "models_cache.json"
    if cache_path.exists():
        try:
            d = json.loads(cache_path.read_text(encoding="utf-8"))
            models = d.get("models") if isinstance(d, dict) else d
            if isinstance(models, list):
                for m in models:
                    if not isinstance(m, dict):
                        continue
                    slug = m.get("slug") or m.get("id")
                    if isinstance(slug, str) and slug and "auto-review" not in slug:
                        if slug not in choices:
                            choices.append(slug)
        except Exception:
            pass
    if not choices:
        choices = [
            "gpt-6.3-astra",
            "gpt-6.2-astra",
            "gpt-6.2-sol",
            "gpt-6.1-terra",
            "gpt-6.1-sol",
            "gpt-5.6-sol",
            "gpt-5.4",
        ]
    if active_model and active_model not in ("default", "") and active_model not in choices:
        choices.insert(0, active_model)
    return choices[:14]


def _normalize_t3_provider_label(pid: str, display_name: Optional[str]) -> str:
    raw = (display_name or pid or "").strip()
    low = raw.lower()
    if low.startswith("antigravity"):
        return "Antigravity"
    if low == "codex":
        return "Codex"
    if low == "opencode":
        return "OpenCode"
    if "claude" in low:
        return "Claude"
    return raw


def scan_all(ping_remote: bool = False) -> Dict[str, Any]:
    t0 = time.time()
    cc_profiles = read_cc_switch_profiles()
    proxy_info = read_macos_proxy()

    # Unified MCP map keyed by lowercase name
    mcp_map: Dict[str, Dict[str, Any]] = {}

    def register_mcp(
        name: str,
        agent: str,
        transport: str,
        target: str,
        enabled: bool = True,
        toggleable: bool = False,
    ) -> None:
        key = name.strip().lower()
        if not key:
            return
        entry = mcp_map.setdefault(
            key,
            {
                "id": key,
                "name": name.strip(),
                "transport": transport or "stdio",
                "target": target or "",
                "agents": [],
                "agentStates": [],
                "enabled": False,
                "opencodeToggleable": False,
                "opencodeEnabled": False,
            },
        )
        if agent not in entry["agents"]:
            entry["agents"].append(agent)
        existing_state = next((s for s in entry["agentStates"] if s["agent"] == agent), None)
        if existing_state is None:
            entry["agentStates"].append({"agent": agent, "enabled": enabled, "toggleable": toggleable})
        else:
            existing_state["enabled"] = existing_state["enabled"] or enabled
            existing_state["toggleable"] = existing_state["toggleable"] or toggleable
        entry["enabled"] = any(s["enabled"] for s in entry["agentStates"])
        if agent == "OpenCode" and toggleable:
            entry["opencodeToggleable"] = True
            entry["opencodeEnabled"] = enabled
        if target and not entry["target"]:
            entry["target"] = target

    # 1. Codex CLI
    codex_cfg = HOME / ".codex" / "config.toml"
    codex_bin = find_bin("codex")
    codex_model = None
    codex_effort = None
    codex_provider = "openai"
    codex_endpoint = "https://api.openai.com"
    codex_mcps = 0
    codex_plugins = 0
    if codex_cfg.exists():
        try:
            top, tables = parse_toml_top_and_tables(codex_cfg.read_text(encoding="utf-8", errors="ignore"))
            codex_model = top.get("model")
            codex_effort = top.get("model_reasoning_effort")
            codex_provider = top.get("model_provider") or "openai"
            if codex_provider != "openai":
                mp_tbl = tables.get(f"model_providers.{codex_provider}") or {}
                codex_endpoint = sanitize_endpoint(mp_tbl.get("base_url")) or codex_endpoint
            for tk, tv in tables.items():
                if tk.startswith("mcp_servers.") and ".env" not in tk and ".tools." not in tk and tk.count(".") == 1:
                    mname = tk.split(".", 1)[1].strip('"')
                    en = tv.get("enabled", "true").lower() != "false"
                    transport = "http" if tv.get("url") else "stdio"
                    target = sanitize_endpoint(tv.get("url")) or os.path.basename(tv.get("command") or "")
                    register_mcp(mname, "Codex", transport, target, enabled=en, toggleable=True)
                    if en:
                        codex_mcps += 1
                elif tk.startswith("plugins.") and tv.get("enabled", "true").lower() == "true":
                    codex_plugins += 1
        except Exception:
            pass
    codex_profiles = cc_profiles.get("codex") or []
    codex_active_profile: Optional[str] = None
    for prof in codex_profiles:
        prof["isCurrent"] = False
    if codex_provider == "openai":
        for prof in codex_profiles:
            if prof["id"] == "codex-official" or (prof.get("category") == "official" and not prof.get("host")):
                prof["isCurrent"] = True
                codex_active_profile = prof["name"]
                break
    else:
        for prof in codex_profiles:
            if prof.get("host") and codex_endpoint and prof["host"].rstrip("/") == codex_endpoint.rstrip("/"):
                prof["isCurrent"] = True
                codex_active_profile = prof["name"]
                break
    codex_skills = scan_skills_dir(HOME / ".codex" / "skills", "Codex")

    # 2. Claude Code
    claude_cfg = HOME / ".claude" / "settings.json"
    claude_json = HOME / ".claude.json"
    claude_bin = find_bin("claude")
    claude_model = None
    claude_endpoint = "https://api.anthropic.com"
    claude_has_key = False
    claude_mcps = 0
    claude_picker_models: List[str] = []
    claude_active_profile_name: Optional[str] = None
    if claude_cfg.exists():
        try:
            cd = json.loads(claude_cfg.read_text(encoding="utf-8"))
            env = cd.get("env") or {}
            claude_endpoint = sanitize_endpoint(env.get("ANTHROPIC_BASE_URL")) or "https://api.anthropic.com"
            claude_model = (
                cd.get("model")
                or env.get("ANTHROPIC_MODEL")
                or env.get("ANTHROPIC_DEFAULT_SONNET_MODEL")
                or env.get("ANTHROPIC_DEFAULT_OPUS_MODEL")
            )
            claude_has_key = bool(env.get("ANTHROPIC_API_KEY") or env.get("ANTHROPIC_AUTH_TOKEN"))
            for opt in ((cd.get("modelPicker") or {}).get("options") or [])[:12]:
                if isinstance(opt, dict) and opt.get("model"):
                    claude_picker_models.append(str(opt["model"]))
        except Exception:
            pass
    if claude_json.exists():
        try:
            cj = json.loads(claude_json.read_text(encoding="utf-8"))
            for mname, mcfg in (cj.get("mcpServers") or {}).items():
                if not isinstance(mcfg, dict):
                    continue
                transport = mcfg.get("type") or ("http" if mcfg.get("url") else "stdio")
                target = sanitize_endpoint(mcfg.get("url")) or os.path.basename(str(mcfg.get("command") or ""))
                register_mcp(mname, "Claude", transport, target, enabled=True, toggleable=False)
                claude_mcps += 1
        except Exception:
            pass
    # Match live Claude endpoint/model truthfully against CC-Switch profiles (never fake isCurrent)
    claude_profiles = cc_profiles.get("claude") or []
    db_flagged = {p["id"] for p in claude_profiles if p.get("isCurrent")}
    for prof in claude_profiles:
        prof["isCurrent"] = False
    is_official_ep = claude_endpoint.rstrip("/") == "https://api.anthropic.com"
    ep_matches: List[Dict[str, Any]] = []
    for prof in claude_profiles:
        ph = (prof.get("host") or "").rstrip("/")
        if is_official_ep and (prof["id"] == "claude-official" or (prof.get("category") == "official" and not ph)):
            ep_matches.append(prof)
        elif ph and ph == claude_endpoint.rstrip("/"):
            ep_matches.append(prof)
    if ep_matches:
        chosen = next((p for p in ep_matches if p.get("model") and p.get("model") == claude_model), None)
        if chosen is None:
            chosen = next((p for p in ep_matches if p["id"] in db_flagged), ep_matches[0])
        chosen["isCurrent"] = True
        claude_active_profile_name = chosen["name"]
    if not claude_active_profile_name and claude_endpoint and _is_local_host(urllib.parse.urlparse(claude_endpoint).hostname or ""):
        claude_active_profile_name = f"外部代理 (:{urllib.parse.urlparse(claude_endpoint).port})"
    for default_cm in ("claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5"):
        if default_cm not in claude_picker_models:
            claude_picker_models.append(default_cm)
    if claude_model and claude_model not in claude_picker_models:
        claude_picker_models.insert(0, claude_model)
    claude_skills = scan_skills_dir(HOME / ".claude" / "skills", "Claude")

    # 3. T3 Code
    t3_cfg = HOME / ".t3" / "userdata" / "settings.json"
    t3_bin = find_bin("t3")
    t3_enabled_providers: List[str] = []
    t3_mcps = 0
    if t3_cfg.exists():
        try:
            t3d = json.loads(t3_cfg.read_text(encoding="utf-8"))
            for pid, pcfg in (t3d.get("providerInstances") or {}).items():
                if isinstance(pcfg, dict) and pcfg.get("enabled", True):
                    lbl = _normalize_t3_provider_label(pid, pcfg.get("displayName"))
                    if lbl not in t3_enabled_providers:
                        t3_enabled_providers.append(lbl)
            for mname, mcfg in (t3d.get("mcpServers") or {}).items():
                if not isinstance(mcfg, dict):
                    continue
                en = bool(mcfg.get("enabled", True))
                tr = mcfg.get("transport") or {}
                ttype = tr.get("type") or "stdio"
                target = sanitize_endpoint(tr.get("url")) or os.path.basename(str(tr.get("command") or ""))
                register_mcp(mname, "T3 Code", ttype, target, enabled=en, toggleable=True)
                if en:
                    t3_mcps += 1
        except Exception:
            pass

    # 4. OpenCode / OpenChamber
    oc_cfg = HOME / ".config" / "opencode" / "opencode.json"
    oc_bin = find_bin("opencode")
    oc_providers: List[str] = []
    oc_models: List[str] = []
    oc_endpoint: Optional[str] = None
    oc_mcps = 0
    if oc_cfg.exists():
        try:
            ocd = json.loads(oc_cfg.read_text(encoding="utf-8"))
            for pname, pcfg in (ocd.get("providers") or {}).items():
                if isinstance(pcfg, dict):
                    oc_providers.append(pcfg.get("name") or pname)
                    bu = (pcfg.get("settings") or {}).get("baseURL")
                    if bu and not oc_endpoint:
                        oc_endpoint = sanitize_endpoint(bu)
                    for mkey in (pcfg.get("models") or {}).keys():
                        oc_models.append(mkey.split("/")[-1])
            servers = ((ocd.get("mcp") or {}).get("servers")) or {}
            for mname, mcfg in servers.items():
                if not isinstance(mcfg, dict):
                    continue
                en = not bool(mcfg.get("disabled", False))
                ttype = mcfg.get("type") or ("remote" if mcfg.get("url") else "local")
                cmd = mcfg.get("command")
                cmd_name = os.path.basename(cmd[0]) if isinstance(cmd, list) and cmd else os.path.basename(str(cmd or ""))
                target = sanitize_endpoint(mcfg.get("url")) or cmd_name
                register_mcp(mname, "OpenCode", ttype, target, enabled=en, toggleable=True)
                if en:
                    oc_mcps += 1
        except Exception:
            pass
    oc_skills = scan_skills_dir(HOME / ".config" / "opencode" / "skills", "OpenCode")

    # 5. Antigravity (AGY)
    agy_bin = find_bin("agy")
    agy_skills = scan_skills_dir(HOME / ".agents" / "skills", "Shared")

    # 6. Merge CC-Switch MCP entries if any not yet registered
    for cm in read_cc_switch_mcps():
        for a in cm["agents"]:
            register_mcp(cm["name"], a.capitalize(), cm["transport"], cm["target"], enabled=True, toggleable=False)

    # Probe endpoints in parallel (always probe localhost fast; remote via system proxy when ping_remote=True)
    probe_targets: Dict[str, Optional[str]] = {
        "claude": claude_endpoint,
        "codex": codex_endpoint,
        "opencode": oc_endpoint,
    }
    probes: Dict[str, Dict[str, Any]] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        futs = {}
        for aid, url in probe_targets.items():
            if not url:
                continue
            host = urllib.parse.urlparse(url).hostname or ""
            is_local = _is_local_host(host)
            if is_local or ping_remote:
                futs[aid] = pool.submit(probe_tcp, url, 0.45 if is_local else 1.5, proxy_info)
        for aid, fut in futs.items():
            probes[aid] = fut.result()

    agents = [
        {
            "id": "codex",
            "name": "Codex CLI",
            "installed": bool(codex_bin or codex_cfg.exists()),
            "binaryPath": codex_bin,
            "configPath": str(codex_cfg) if codex_cfg.exists() else None,
            "activeModel": codex_model or "default",
            "reasoningEffort": codex_effort or "high",
            "providerLabel": codex_active_profile or codex_provider,
            "endpoint": codex_endpoint,
            "endpointStatus": (probes.get("codex") or {}).get("status", "configured"),
            "latencyMs": (probes.get("codex") or {}).get("latencyMs"),
            "viaProxy": bool((probes.get("codex") or {}).get("viaProxy")),
            "mcpCount": codex_mcps,
            "skillCount": len(codex_skills),
            "pluginCount": codex_plugins,
            "profiles": codex_profiles,
            "modelChoices": _load_codex_model_choices(codex_model),
            "effortChoices": ["low", "medium", "high", "xhigh", "max"],
        },
        {
            "id": "claude",
            "name": "Claude Code",
            "installed": bool(claude_bin or claude_cfg.exists()),
            "binaryPath": claude_bin,
            "configPath": str(claude_cfg) if claude_cfg.exists() else None,
            "activeModel": claude_model or "default",
            "reasoningEffort": None,
            "providerLabel": claude_active_profile_name or (urllib.parse.urlparse(claude_endpoint).hostname if claude_endpoint else "Anthropic"),
            "endpoint": claude_endpoint,
            "endpointStatus": (probes.get("claude") or {}).get("status", "configured"),
            "latencyMs": (probes.get("claude") or {}).get("latencyMs"),
            "viaProxy": bool((probes.get("claude") or {}).get("viaProxy")),
            "mcpCount": claude_mcps,
            "skillCount": len(claude_skills),
            "pluginCount": 0,
            "profiles": claude_profiles,
            "modelChoices": claude_picker_models[:10],
            "effortChoices": [],
        },
        {
            "id": "antigravity",
            "name": "Antigravity (AGY)",
            "installed": bool(agy_bin or Path("/Applications/Antigravity.app").exists()),
            "binaryPath": agy_bin,
            "configPath": str(HOME / ".gemini") if (HOME / ".gemini").exists() else None,
            "activeModel": "Gemini 4 / Claude 5.5",
            "reasoningEffort": None,
            "providerLabel": "Google AI",
            "endpoint": "https://antigravity.google",
            "endpointStatus": "configured",
            "latencyMs": None,
            "viaProxy": False,
            "mcpCount": 0,
            "skillCount": len(agy_skills),
            "pluginCount": 0,
            "profiles": [],
            "modelChoices": [],
            "effortChoices": [],
        },
        {
            "id": "t3code",
            "name": "T3 Code",
            "installed": bool(t3_bin or t3_cfg.exists() or Path("/Applications/T3 Code (Beta).app").exists()),
            "binaryPath": t3_bin,
            "configPath": str(t3_cfg) if t3_cfg.exists() else None,
            "activeModel": f"{len(t3_enabled_providers)} 个接入引擎",
            "reasoningEffort": None,
            "providerLabel": " · ".join(t3_enabled_providers[:4]) if t3_enabled_providers else "未启用",
            "endpoint": None,
            "endpointStatus": "configured",
            "latencyMs": None,
            "viaProxy": False,
            "mcpCount": t3_mcps,
            "skillCount": len(agy_skills),
            "pluginCount": 0,
            "profiles": [],
            "modelChoices": [],
            "effortChoices": [],
        },
        {
            "id": "opencode",
            "name": "OpenCode / OpenChamber",
            "installed": bool(oc_bin or oc_cfg.exists() or Path("/Applications/OpenChamber.app").exists()),
            "binaryPath": oc_bin,
            "configPath": str(oc_cfg) if oc_cfg.exists() else None,
            "activeModel": (oc_models[0] if oc_models else (", ".join(oc_providers) if oc_providers else "OpenCode Go")),
            "reasoningEffort": None,
            "providerLabel": "OpenCode Go" + (f" + {', '.join(oc_providers)}" if oc_providers else ""),
            "endpoint": oc_endpoint,
            "endpointStatus": (probes.get("opencode") or {}).get("status", "configured"),
            "latencyMs": (probes.get("opencode") or {}).get("latencyMs"),
            "viaProxy": bool((probes.get("opencode") or {}).get("viaProxy")),
            "mcpCount": oc_mcps,
            "skillCount": len(oc_skills),
            "pluginCount": 0,
            "profiles": [],
            "modelChoices": [],
            "effortChoices": [],
        },
    ]

    all_skills = agy_skills + codex_skills + claude_skills + oc_skills
    tunnels = scan_local_tunnels()

    payload = {
        "scannedAt": now_iso(),
        "durationMs": int((time.time() - t0) * 1000),
        "systemProxy": f"{proxy_info['host']}:{proxy_info['port']}" if proxy_info.get("host") and proxy_info.get("port") else None,
        "agents": agents,
        "mcpServers": sorted(mcp_map.values(), key=lambda x: (not x["enabled"], x["name"].lower())),
        "skills": all_skills,
        "skillCounts": {
            "total": len(all_skills),
            "shared": len(agy_skills),
            "codex": len(codex_skills),
            "claude": len(claude_skills),
            "opencode": len(oc_skills),
        },
        "tunnels": tunnels,
    }

    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=str(CACHE_DIR), prefix="agents.", suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False, indent=2)
        os.replace(tmp, AGENTS_CACHE_FILE)
    except Exception:
        pass
    return payload


# ---------------------------------------------------------------------------
# Safe Atomic Config Mutators (Always backup first, preserve mode/comments!)
# ---------------------------------------------------------------------------

def backup_file(path: Path) -> Optional[Path]:
    if not path.exists():
        return None
    ts = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    bdir = CACHE_DIR / "config-backups"
    bdir.mkdir(parents=True, exist_ok=True)
    dst = bdir / f"{path.name}.{ts}.bak"
    shutil.copy2(path, dst)
    return dst


def atomic_write_text(path: Path, content: str, preserve_mode: bool = True) -> None:
    mode = path.stat().st_mode if (preserve_mode and path.exists()) else 0o600
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
        os.chmod(tmp, mode & 0o777)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def set_codex_top_keys(updates: Dict[str, Optional[str]]) -> None:
    """Atomically set or remove top-level keys in ~/.codex/config.toml while preserving tables."""
    cfg = HOME / ".codex" / "config.toml"
    if not cfg.exists():
        raise FileNotFoundError("~/.codex/config.toml 不存在")
    lines = cfg.read_text(encoding="utf-8").splitlines(keepends=True)
    remaining = dict(updates)
    new_lines: List[str] = []
    in_table = False

    def flush_pending() -> None:
        for k, val in list(remaining.items()):
            if val is not None:
                new_lines.append(f"{k} = {val}\n" if val in ("true", "false") else f'{k} = "{val}"\n')
            remaining.pop(k, None)

    for line in lines:
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            if not in_table and remaining:
                flush_pending()
            in_table = True
        if not in_table and "=" in line and not stripped.startswith("#"):
            matched_k = None
            for k in remaining.keys():
                if re.match(rf"^\s*{re.escape(k)}\s*=", line):
                    matched_k = k
                    break
            if matched_k is not None:
                val = remaining.pop(matched_k)
                if val is not None:
                    new_lines.append(f"{matched_k} = {val}\n" if val in ("true", "false") else f'{matched_k} = "{val}"\n')
                continue
        new_lines.append(line)

    if remaining:
        prepend: List[str] = []
        for k, val in remaining.items():
            if val is not None:
                prepend.append(f"{k} = {val}\n" if val in ("true", "false") else f'{k} = "{val}"\n')
        new_lines = prepend + new_lines

    atomic_write_text(cfg, "".join(new_lines))


def set_codex_top_key(key: str, value: str) -> Dict[str, Any]:
    cfg = HOME / ".codex" / "config.toml"
    if not cfg.exists():
        return {"ok": False, "error": "~/.codex/config.toml 不存在"}
    backup_file(cfg)
    set_codex_top_keys({key: value})
    return {"ok": True, "key": key, "value": value}


def _set_codex_toml_section(section: str, kv_lines: List[str]) -> None:
    """Replace or append a specific [section] table in ~/.codex/config.toml."""
    cfg = HOME / ".codex" / "config.toml"
    lines = cfg.read_text(encoding="utf-8").splitlines(keepends=True)
    header = f"[{section}]"
    out: List[str] = []
    i = 0
    replaced = False
    while i < len(lines):
        s = lines[i].strip()
        if s == header:
            out.append(header + "\n")
            out.extend(l + ("\n" if not l.endswith("\n") else "") for l in kv_lines)
            replaced = True
            i += 1
            while i < len(lines):
                ns = lines[i].strip()
                if ns.startswith("[") and ns.endswith("]"):
                    break
                i += 1
            continue
        out.append(lines[i])
        i += 1
    if not replaced:
        if out and not out[-1].endswith("\n"):
            out.append("\n")
        out.append("\n" + header + "\n")
        out.extend(l + ("\n" if not l.endswith("\n") else "") for l in kv_lines)
    atomic_write_text(cfg, "".join(out))


def set_claude_model(model: str) -> Dict[str, Any]:
    cfg_path = HOME / ".claude" / "settings.json"
    backup_file(cfg_path)
    cur: Dict[str, Any] = {}
    if cfg_path.exists():
        try:
            cur = json.loads(cfg_path.read_text(encoding="utf-8"))
        except Exception:
            cur = {}
    cur["model"] = model
    if isinstance(cur.get("env"), dict) and "ANTHROPIC_MODEL" in cur["env"]:
        cur["env"]["ANTHROPIC_MODEL"] = model
    atomic_write_text(cfg_path, json.dumps(cur, ensure_ascii=False, indent=2) + "\n")
    return {"ok": True, "model": model}


def apply_codex_cc_switch_profile(profile_id: str) -> Dict[str, Any]:
    """Safely apply a CC-Switch Codex profile while preserving user MCPs, plugins & projects."""
    db = HOME / ".cc-switch" / "cc-switch.db"
    cfg_path = HOME / ".codex" / "config.toml"
    auth_path = HOME / ".codex" / "auth.json"
    if not db.exists():
        return {"ok": False, "error": "未找到 ~/.cc-switch/cc-switch.db"}
    if not cfg_path.exists():
        return {"ok": False, "error": "~/.codex/config.toml 不存在"}

    conn = sqlite3.connect(str(db), timeout=3.0)
    row = conn.execute(
        "SELECT name, settings_config FROM providers WHERE id=? AND app_type='codex'",
        (profile_id,),
    ).fetchone()
    if not row:
        conn.close()
        return {"ok": False, "error": f"未找到 Codex 配置档: {profile_id}"}

    pname, raw_cfg = row
    try:
        prof_cfg = json.loads(raw_cfg) if raw_cfg else {}
    except Exception as exc:
        conn.close()
        return {"ok": False, "error": f"配置档 JSON 无效: {exc}"}

    backup_file(cfg_path)
    backup_file(auth_path)
    oauth_snap = CACHE_DIR / "config-backups" / "codex-chatgpt-oauth-auth.json"
    if auth_path.exists():
        try:
            cur_auth = json.loads(auth_path.read_text(encoding="utf-8"))
            if cur_auth.get("auth_mode") == "chatgpt":
                CACHE_DIR.mkdir(parents=True, exist_ok=True)
                oauth_snap.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(auth_path, oauth_snap)
        except Exception:
            pass

    toml_str = prof_cfg.get("config") or ""
    ptop, ptables = parse_toml_top_and_tables(toml_str)
    is_official = profile_id == "codex-official" or (not toml_str.strip() and not (prof_cfg.get("auth") or {}).get("OPENAI_API_KEY"))

    if is_official:
        set_codex_top_keys({
            "model_provider": "openai",
            "model_catalog_json": None,
            "disable_response_storage": None,
        })
        if oauth_snap.exists():
            atomic_write_text(auth_path, oauth_snap.read_text(encoding="utf-8"))
    else:
        updates: Dict[str, Optional[str]] = {
            "model_provider": ptop.get("model_provider") or "custom",
            "model_catalog_json": ptop.get("model_catalog_json"),
            "disable_response_storage": ptop.get("disable_response_storage"),
        }
        if ptop.get("model"):
            updates["model"] = ptop["model"]
        set_codex_top_keys(updates)
        mp_name = updates["model_provider"] or "custom"
        mp_tbl = ptables.get(f"model_providers.{mp_name}")
        if mp_tbl:
            kv_lines = [
                f"{k} = {v}" if v in ("true", "false") else f'{k} = "{v}"'
                for k, v in mp_tbl.items()
            ]
            _set_codex_toml_section(f"model_providers.{mp_name}", kv_lines)
        prof_auth = prof_cfg.get("auth")
        if isinstance(prof_auth, dict) and prof_auth:
            atomic_write_text(auth_path, json.dumps(prof_auth, ensure_ascii=False, indent=2) + "\n")

    try:
        conn.execute("UPDATE providers SET is_current=0 WHERE app_type='codex'")
        conn.execute("UPDATE providers SET is_current=1 WHERE id=? AND app_type='codex'", (profile_id,))
        conn.commit()
    finally:
        conn.close()
    return {"ok": True, "profile": pname or profile_id}


def apply_claude_cc_switch_profile(profile_id: str) -> Dict[str, Any]:
    """Safely apply a CC-Switch Claude profile directly to ~/.claude/settings.json."""
    db = HOME / ".cc-switch" / "cc-switch.db"
    cfg_path = HOME / ".claude" / "settings.json"
    if not db.exists():
        return {"ok": False, "error": "未找到 ~/.cc-switch/cc-switch.db"}
    conn = sqlite3.connect(str(db), timeout=3.0)
    row = conn.execute(
        "SELECT name, settings_config FROM providers WHERE id=? AND app_type='claude'",
        (profile_id,),
    ).fetchone()
    if not row:
        conn.close()
        return {"ok": False, "error": f"未找到 Claude 配置档: {profile_id}"}

    pname, raw_cfg = row
    try:
        prof_cfg = json.loads(raw_cfg) if raw_cfg else {}
    except Exception as exc:
        conn.close()
        return {"ok": False, "error": f"配置档 JSON 无效: {exc}"}

    backup_file(cfg_path)
    cur = {}
    if cfg_path.exists():
        try:
            cur = json.loads(cfg_path.read_text(encoding="utf-8"))
        except Exception:
            cur = {}

    # Replace Anthropic routing env keys cleanly while preserving permissions/non-auth settings
    new_env = dict(cur.get("env") or {})
    for k in list(new_env.keys()):
        if k.startswith("ANTHROPIC_"):
            new_env.pop(k, None)
    prof_env = prof_cfg.get("env") if isinstance(prof_cfg.get("env"), dict) else {}
    for k, v in prof_env.items():
        new_env[k] = v
    cur["env"] = new_env

    # Sync model if profile defines ANTHROPIC_MODEL; otherwise clear stale proxy model override
    if prof_env.get("ANTHROPIC_MODEL"):
        cur["model"] = prof_env["ANTHROPIC_MODEL"]
    elif prof_cfg.get("model"):
        cur["model"] = prof_cfg["model"]
    else:
        cur.pop("model", None)

    atomic_write_text(cfg_path, json.dumps(cur, ensure_ascii=False, indent=2) + "\n")
    try:
        conn.execute("UPDATE providers SET is_current=0 WHERE app_type='claude'")
        conn.execute("UPDATE providers SET is_current=1 WHERE id=? AND app_type='claude'", (profile_id,))
        conn.commit()
    finally:
        conn.close()

    return {"ok": True, "profile": pname or profile_id}


def toggle_opencode_mcp(server_name: str, enabled: bool) -> Dict[str, Any]:
    cfg_path = HOME / ".config" / "opencode" / "opencode.json"
    if not cfg_path.exists():
        return {"ok": False, "error": "~/.config/opencode/opencode.json 不存在"}
    backup_file(cfg_path)
    data = json.loads(cfg_path.read_text(encoding="utf-8"))
    servers = ((data.get("mcp") or {}).get("servers")) or {}
    target_key = next((k for k in servers.keys() if k.lower() == server_name.lower()), None)
    if not target_key:
        return {"ok": False, "error": f"未找到 MCP: {server_name}"}
    servers[target_key]["disabled"] = not enabled
    atomic_write_text(cfg_path, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    return {"ok": True, "agent": "OpenCode", "server": target_key, "enabled": enabled}


def toggle_codex_mcp(server_name: str, enabled: bool) -> Dict[str, Any]:
    cfg_path = HOME / ".codex" / "config.toml"
    if not cfg_path.exists():
        return {"ok": False, "error": "~/.codex/config.toml 不存在"}
    lines = cfg_path.read_text(encoding="utf-8").splitlines(keepends=True)
    target_section = None
    for line in lines:
        s = line.strip()
        if s.startswith("[mcp_servers.") and s.endswith("]"):
            sec = s[1:-1].strip()
            if ".env" not in sec and ".tools." not in sec and sec.count(".") == 1:
                mname = sec.split(".", 1)[1].strip('"')
                if mname.lower() == server_name.lower():
                    target_section = sec
                    break
    if not target_section:
        return {"ok": False, "error": f"Codex 中未找到 MCP: {server_name}"}

    backup_file(cfg_path)
    out: List[str] = []
    in_target = False
    wrote_enabled = False
    val_str = "true" if enabled else "false"
    header = f"[{target_section}]"
    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            if in_target and not wrote_enabled:
                out.append(f"enabled = {val_str}\n")
                wrote_enabled = True
            in_target = (s == header)
            out.append(line)
            continue
        if in_target and re.match(r"^\s*enabled\s*=", line):
            out.append(f"enabled = {val_str}\n")
            wrote_enabled = True
            continue
        out.append(line)
    if in_target and not wrote_enabled:
        if out and not out[-1].endswith("\n"):
            out.append("\n")
        out.append(f"enabled = {val_str}\n")
    atomic_write_text(cfg_path, "".join(out))
    return {"ok": True, "agent": "Codex", "server": server_name, "enabled": enabled}


def toggle_t3_mcp(server_name: str, enabled: bool) -> Dict[str, Any]:
    cfg_path = HOME / ".t3" / "userdata" / "settings.json"
    if not cfg_path.exists():
        return {"ok": False, "error": "~/.t3/userdata/settings.json 不存在"}
    backup_file(cfg_path)
    data = json.loads(cfg_path.read_text(encoding="utf-8"))
    servers = data.get("mcpServers") or {}
    target_key = next((k for k in servers.keys() if k.lower() == server_name.lower()), None)
    if not target_key:
        return {"ok": False, "error": f"T3 Code 中未找到 MCP: {server_name}"}
    servers[target_key]["enabled"] = enabled
    atomic_write_text(cfg_path, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    return {"ok": True, "agent": "T3 Code", "server": target_key, "enabled": enabled}


def toggle_mcp(agent: str, server_name: str, enabled: bool) -> Dict[str, Any]:
    ag = agent.strip().lower()
    if ag in ("opencode", "oc"):
        return toggle_opencode_mcp(server_name, enabled)
    if ag in ("codex", "cdx"):
        return toggle_codex_mcp(server_name, enabled)
    if ag in ("t3", "t3 code", "t3code"):
        return toggle_t3_mcp(server_name, enabled)
    return {"ok": False, "error": f"不支持切换 {agent} 的 MCP"}


def control_tunnel(label: str, action: str) -> Dict[str, Any]:
    """Start, stop, or restart a user LaunchAgent inside ~/Library/LaunchAgents."""
    clean = label.strip()
    if not clean or "/" in clean or ".." in clean or "quotapulse" in clean.lower():
        return {"ok": False, "error": "不允许控制该服务"}
    plist = HOME / "Library" / "LaunchAgents" / f"{clean}.plist"
    if not plist.exists():
        return {"ok": False, "error": f"未找到 {clean}.plist"}
    uid = os.getuid()
    domain_target = f"gui/{uid}/{clean}"
    act = action.strip().lower()
    try:
        if act in ("start", "restart"):
            if act == "restart":
                subprocess.run(["launchctl", "bootout", domain_target], capture_output=True, text=True, timeout=3.0)
            res = subprocess.run(["launchctl", "bootstrap", f"gui/{uid}", str(plist)], capture_output=True, text=True, timeout=4.0)
            if res.returncode != 0:
                subprocess.run(["launchctl", "kickstart", "-k", domain_target], capture_output=True, text=True, timeout=4.0)
            return {"ok": True, "label": clean, "action": act}
        if act == "stop":
            res = subprocess.run(["launchctl", "bootout", domain_target], capture_output=True, text=True, timeout=4.0)
            if res.returncode != 0:
                subprocess.run(["launchctl", "unload", str(plist)], capture_output=True, text=True, timeout=4.0)
            return {"ok": True, "label": clean, "action": "stop"}
        return {"ok": False, "error": f"未知动作: {action}"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)[:120]}


def main() -> int:
    parser = argparse.ArgumentParser(description="QuotaPulse Multi-Agent Config Hub")
    parser.add_argument("--scan", action="store_true", help="Scan all local agents, MCPs, skills & tunnels")
    parser.add_argument("--ping", action="store_true", help="Include remote endpoint TCP latency probes")
    parser.add_argument("--set-codex-model", type=str, help="Safely set top-level model in ~/.codex/config.toml")
    parser.add_argument("--set-codex-effort", type=str, help="Safely set model_reasoning_effort in ~/.codex/config.toml")
    parser.add_argument("--set-claude-model", type=str, help="Safely set model in ~/.claude/settings.json")
    parser.add_argument("--apply-claude-profile", type=str, help="Safely apply a CC-Switch Claude profile ID")
    parser.add_argument("--apply-codex-profile", type=str, help="Safely apply a CC-Switch Codex profile ID")
    parser.add_argument("--toggle-opencode-mcp", nargs=2, metavar=("NAME", "ON_OFF"), help="Toggle OpenCode MCP server")
    parser.add_argument("--toggle-mcp", nargs=3, metavar=("AGENT", "NAME", "ON_OFF"), help="Toggle MCP server for OpenCode/Codex/T3 Code")
    parser.add_argument("--tunnel-action", nargs=2, metavar=("LABEL", "ACTION"), help="Start/stop/restart a local LaunchAgent tunnel")
    args = parser.parse_args()

    if args.set_codex_model:
        res = set_codex_top_key("model", args.set_codex_model.strip())
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.set_codex_effort:
        eff = args.set_codex_effort.strip().lower()
        if eff not in ("low", "medium", "high", "xhigh", "max"):
            print(json.dumps({"ok": False, "error": f"无效推理强度: {eff}"}))
            return 1
        res = set_codex_top_key("model_reasoning_effort", eff)
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.set_claude_model:
        res = set_claude_model(args.set_claude_model.strip())
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.apply_claude_profile:
        res = apply_claude_cc_switch_profile(args.apply_claude_profile.strip())
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.apply_codex_profile:
        res = apply_codex_cc_switch_profile(args.apply_codex_profile.strip())
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.toggle_opencode_mcp:
        name, state = args.toggle_opencode_mcp
        en = state.lower() in ("1", "true", "on", "yes", "enable")
        res = toggle_opencode_mcp(name, en)
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.toggle_mcp:
        agent, name, state = args.toggle_mcp
        en = state.lower() in ("1", "true", "on", "yes", "enable")
        res = toggle_mcp(agent, name, en)
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.tunnel_action:
        lbl, act = args.tunnel_action
        res = control_tunnel(lbl, act)
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    data = scan_all(ping_remote=args.ping)
    print(json.dumps(data, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
