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


def probe_tcp(url: Optional[str], timeout_sec: float = 0.45) -> Dict[str, Any]:
    """Fast TCP reachability + latency check (never sends credentials)."""
    if not url:
        return {"status": "unknown", "latencyMs": None}
    try:
        p = urllib.parse.urlparse(url)
        host = p.hostname
        if not host:
            return {"status": "unknown", "latencyMs": None}
        port = p.port or (443 if p.scheme == "https" else 80)
        is_local = host in ("127.0.0.1", "localhost", "::1") or host.startswith("192.168.") or host.startswith("10.")
        t0 = time.time()
        with socket.create_connection((host, port), timeout=timeout_sec):
            ms = int(round((time.time() - t0) * 1000))
            return {"status": "online", "latencyMs": ms, "isLocal": is_local}
    except Exception:
        try:
            p = urllib.parse.urlparse(url)
            host = p.hostname or ""
            is_local = host in ("127.0.0.1", "localhost", "::1") or host.startswith("192.168.") or host.startswith("10.")
        except Exception:
            is_local = False
        return {"status": "offline", "latencyMs": None, "isLocal": is_local}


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


def scan_all(ping_remote: bool = False) -> Dict[str, Any]:
    t0 = time.time()
    cc_profiles = read_cc_switch_profiles()

    # Unified MCP map keyed by lowercase name
    mcp_map: Dict[str, Dict[str, Any]] = {}

    def register_mcp(
        name: str,
        agent: str,
        transport: str,
        target: str,
        enabled: bool = True,
        opencode_toggleable: bool = False,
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
                "enabled": False,
                "opencodeToggleable": False,
                "opencodeEnabled": False,
            },
        )
        if agent not in entry["agents"] and enabled:
            entry["agents"].append(agent)
        if enabled:
            entry["enabled"] = True
        if opencode_toggleable:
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
                if tk.startswith("mcp_servers.") and tk.count(".") == 1:
                    mname = tk.split(".", 1)[1].strip('"')
                    en = tv.get("enabled", "true").lower() != "false"
                    transport = "http" if tv.get("url") else "stdio"
                    target = sanitize_endpoint(tv.get("url")) or os.path.basename(tv.get("command") or "")
                    register_mcp(mname, "Codex", transport, target, enabled=en)
                    if en:
                        codex_mcps += 1
                elif tk.startswith("plugins.") and tv.get("enabled", "true").lower() == "true":
                    codex_plugins += 1
        except Exception:
            pass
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
                register_mcp(mname, "Claude", transport, target, enabled=True)
                claude_mcps += 1
        except Exception:
            pass
    # Match current Claude endpoint against CC-Switch profiles
    claude_profiles = cc_profiles.get("claude") or []
    for prof in claude_profiles:
        if prof.get("host") and claude_endpoint and prof["host"].rstrip("/") == claude_endpoint.rstrip("/"):
            claude_active_profile_name = prof["name"]
            break
    if not claude_active_profile_name and claude_endpoint and "127.0.0.1" in claude_endpoint:
        claude_active_profile_name = f"本地代理 ({urllib.parse.urlparse(claude_endpoint).port})"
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
                    t3_enabled_providers.append(pcfg.get("displayName") or pid)
            for mname, mcfg in (t3d.get("mcpServers") or {}).items():
                if not isinstance(mcfg, dict):
                    continue
                en = bool(mcfg.get("enabled", True))
                tr = mcfg.get("transport") or {}
                ttype = tr.get("type") or "stdio"
                target = sanitize_endpoint(tr.get("url")) or os.path.basename(str(tr.get("command") or ""))
                register_mcp(mname, "T3 Code", ttype, target, enabled=en)
                if en:
                    t3_mcps += 1
        except Exception:
            pass

    # 4. OpenCode / OpenChamber
    oc_cfg = HOME / ".config" / "opencode" / "opencode.json"
    oc_bin = find_bin("opencode")
    oc_providers: List[str] = []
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
            servers = ((ocd.get("mcp") or {}).get("servers")) or {}
            for mname, mcfg in servers.items():
                if not isinstance(mcfg, dict):
                    continue
                en = not bool(mcfg.get("disabled", False))
                ttype = mcfg.get("type") or ("remote" if mcfg.get("url") else "local")
                cmd = mcfg.get("command")
                cmd_name = os.path.basename(cmd[0]) if isinstance(cmd, list) and cmd else os.path.basename(str(cmd or ""))
                target = sanitize_endpoint(mcfg.get("url")) or cmd_name
                register_mcp(mname, "OpenCode", ttype, target, enabled=en, opencode_toggleable=True)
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
            register_mcp(cm["name"], a.capitalize(), cm["transport"], cm["target"], enabled=True)

    # Probe endpoints in parallel (always probe localhost fast; remote only when ping_remote=True)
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
            is_local = host in ("127.0.0.1", "localhost", "::1")
            if is_local or ping_remote:
                futs[aid] = pool.submit(probe_tcp, url, 0.5 if is_local else 1.5)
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
            "providerLabel": codex_provider,
            "endpoint": codex_endpoint,
            "endpointStatus": (probes.get("codex") or {}).get("status", "configured"),
            "latencyMs": (probes.get("codex") or {}).get("latencyMs"),
            "mcpCount": codex_mcps,
            "skillCount": len(codex_skills),
            "pluginCount": codex_plugins,
            "profiles": cc_profiles.get("codex") or [],
            "modelChoices": [
                "gpt-6.3-astra",
                "gpt-6.2-astra",
                "gpt-6.1-terra",
                "gpt-6.1-sol",
                "gpt-5.6-sol",
                "gpt-5.4",
            ],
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
            "mcpCount": claude_mcps,
            "skillCount": len(claude_skills),
            "pluginCount": 0,
            "profiles": claude_profiles,
            "modelChoices": claude_picker_models[:8],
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
            "activeModel": ", ".join(oc_providers) if oc_providers else "OpenCode Go",
            "reasoningEffort": None,
            "providerLabel": "OpenCode Go" + (f" + {len(oc_providers)} 自定义" if oc_providers else ""),
            "endpoint": oc_endpoint,
            "endpointStatus": (probes.get("opencode") or {}).get("status", "configured"),
            "latencyMs": (probes.get("opencode") or {}).get("latencyMs"),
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


def set_codex_top_key(key: str, value: str) -> Dict[str, Any]:
    cfg = HOME / ".codex" / "config.toml"
    if not cfg.exists():
        return {"ok": False, "error": "~/.codex/config.toml 不存在"}
    backup_file(cfg)
    lines = cfg.read_text(encoding="utf-8").splitlines(keepends=True)
    new_lines: List[str] = []
    replaced = False
    in_table = False
    pattern = re.compile(rf"^(\s*){re.escape(key)}\s*=")

    for line in lines:
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            if not in_table and not replaced:
                new_lines.append(f'{key} = "{value}"\n')
                replaced = True
            in_table = True
        if not in_table and not replaced and pattern.match(line):
            new_lines.append(f'{key} = "{value}"\n')
            replaced = True
            continue
        new_lines.append(line)

    if not replaced:
        new_lines.insert(0, f'{key} = "{value}"\n')

    atomic_write_text(cfg, "".join(new_lines))
    return {"ok": True, "key": key, "value": value}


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

    # Sync model if profile defines ANTHROPIC_MODEL
    if prof_env.get("ANTHROPIC_MODEL"):
        cur["model"] = prof_env["ANTHROPIC_MODEL"]
    elif prof_cfg.get("model"):
        cur["model"] = prof_cfg["model"]
    elif not prof_env:
        # Official Claude profile: clear custom proxy model override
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
    return {"ok": True, "server": target_key, "enabled": enabled}


def main() -> int:
    parser = argparse.ArgumentParser(description="QuotaPulse Multi-Agent Config Hub")
    parser.add_argument("--scan", action="store_true", help="Scan all local agents, MCPs, skills & tunnels")
    parser.add_argument("--ping", action="store_true", help="Include remote endpoint TCP latency probes")
    parser.add_argument("--set-codex-model", type=str, help="Safely set top-level model in ~/.codex/config.toml")
    parser.add_argument("--set-codex-effort", type=str, help="Safely set model_reasoning_effort in ~/.codex/config.toml")
    parser.add_argument("--apply-claude-profile", type=str, help="Safely apply a CC-Switch Claude profile ID")
    parser.add_argument("--toggle-opencode-mcp", nargs=2, metavar=("NAME", "ON_OFF"), help="Toggle OpenCode MCP server")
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

    if args.apply_claude_profile:
        res = apply_claude_cc_switch_profile(args.apply_claude_profile.strip())
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    if args.toggle_opencode_mcp:
        name, state = args.toggle_opencode_mcp
        en = state.lower() in ("1", "true", "on", "yes", "enable")
        res = toggle_opencode_mcp(name, en)
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    data = scan_all(ping_remote=args.ping)
    print(json.dumps(data, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
