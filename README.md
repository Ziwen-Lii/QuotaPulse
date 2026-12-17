<p align="center">
  <img src="docs/assets/icon.png" width="128" height="128" alt="QuotaPulse Icon" />
</p>

<h1 align="center">QuotaPulse 3.2</h1>

<p align="center">
  <strong>Native macOS AI Quota Monitor, Live Usage Analytics &amp; Multi-Agent Command Center</strong><br/>
  纯原生 SwiftUI + AppKit（常驻仅 ~25 MB 物理内存 · 闲置 CPU 0.0% · 零 Electron / 零 WebView）
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(Apple%20Silicon)-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/SwiftUI%20%2B%20AppKit-Pure%20Native-F05138?style=flat-square&logo=swift" alt="SwiftUI" />
  <img src="https://img.shields.io/badge/Memory-~25%20MB%20Footprint-39D353?style=flat-square" alt="Memory" />
  <img src="https://img.shields.io/badge/MCP-Ready-58A6FF?style=flat-square" alt="MCP Ready" />
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT" />
</p>

---

## Why QuotaPulse?

**QuotaPulse 3.2** unifies the best workflows of **CodexBar** (live quota bars & reset countdowns), **ccusage** (local token/cost/model analytics), **CC-Switch** (multi-agent provider & profile switching), and **GitHub Contribution Heatmaps** into a single ultra-lightweight native macOS menu bar app + morphable desktop widget + detached Command Center window.

| Capability | QuotaPulse 3.2 | Typical Quota Bar | Config Switcher (Electron/Tauri) | CLI Analytics |
| :--- | :---: | :---: | :---: | :---: |
| Pure Native SwiftUI + AppKit (~25 MB RAM, 0% idle CPU) | **Yes** | Yes | No | CLI only |
| Real-Time Quotas + Pace ETA + Smart Routing Advisor | **Yes** | Partial | No | No |
| Live Usage Analytics Backfilled from Raw Local Logs | **Yes** | No | No | Partial |
| 24h Quota Sparkline + Recent Burn Rate / ETA | **Yes** | No | No | No |
| Morphable Floating Desktop Widgets (3 sizes) | **Yes** | Partial | No | No |
| GitHub-Style 20-Week Daily Heatmap + Streaks | **Yes** | No | No | No |
| Cost / Cache-Savings % / Top Models Analytics | **Yes** | Partial | No | Yes |
| Multi-Agent Config & CC-Switch Profile Hot-Switcher | **Yes** | No | Yes | No |
| Unified MCP Servers & Skills Inventory + Proxy Health | **Yes** | No | Partial | No |
| Built-in MCP Server (`quota_status`, `agent_configs`) | **Yes** | No | No | No |

---

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/popover-quota.png" alt="Live Quotas &amp; Smart Advisor" /><br/>
      <sub><strong>Live Quotas · Smart Routing Advisor · GitHub Heatmap</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/popover-analytics.png" alt="Live Usage Analytics" /><br/>
      <sub><strong>Live-Backfilled Cost Trend · Cache Efficiency · Top Models</strong></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/popover-expanded.png" alt="24h Quota Sparkline" /><br/>
      <sub><strong>Expanded Provider · 24h Sparkline · Reset-Aware Burn Trend</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/popover-settings.png" alt="Themes &amp; Appearance" /><br/>
      <sub><strong>4 Native Themes · 5 Heatmap Palettes · 4 Menu Bar Formats</strong></sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/assets/command-center.png" width="88%" alt="Detached AI Command Center Window" /><br/>
  <sub><strong>Detached Native AI Command Center (<code>⌘O</code>) — Frees Memory Automatically on Close</strong></sub>
</p>

---

## Core Features

### 1. Menu Bar & Real-Time Quotas (`额度` Tab + Floating Desktop Widgets)
- **Apple-Native Menu Bar**: Defaults to crisp monochrome micro-bars that blend with macOS Wi-Fi & Battery indicators; switchable between `原生单色 / 彩色微条 / 紧凑数值 / 仅图标`, with collision-free 1–2 char badges across all extra providers (`C` Codex, `CL` Claude, `CU` Cursor, etc.).
- **Correct Long-Window Headline**: Codex's fresh 5-hour window no longer masks the weekly/monthly allowance — headlines prioritize monthly → weekly → 5h, with the secondary window shown right beside it.
- **Smart Routing Advisor**: Scores active providers by remaining headroom, burn pace (`willLastToReset`), and reset proximity — immediately recommending which agent to prioritize and flagging low quotas or expiring Codex reset credits. Pace ETA uses a minimum observation window so the first minutes after a reset never trigger false "burning too fast" warnings.
- **Core + Extensible Multi-Provider Support**:
  - Core native collectors: **Antigravity (AGY)**, **Codex CLI**, **OpenCode Go**.
  - On-demand extra providers (via local `codexbar` CLI, zero overhead when disabled): **Claude Code**, **Cursor**, **GitHub Copilot**, **Gemini CLI**, **WorkBuddy**, **Kimi**, **DeepSeek**, **MiniMax**, **OpenRouter**, **Grok**, **Xiaomi MiMo**, **智谱 Z.AI**.
- **Configurable Low-Quota Alerts**: Native macOS notifications with configurable threshold (`≤10% / 15% / 20% / 25%`) plus 12h Codex free reset credit expiration warnings (deduplicated per reset cycle).
- **3 Morphable Desktop Widgets**: Standard Card (`4×2`), Floating Dynamic Pill, and Full Heatmap Card — with click-to-open, desktop-layer pinning, always-on-top toggle, opacity slider, dynamic multi-provider sizing, and multi-monitor off-screen protection.

### 2. Live Local Usage & Cost Analytics (`分析` Tab & Command Center)
- **Memoized Raw-Log Live Backfill (~5 ms idle)**: T3 Code only rebuilds its usage summary when its own usage page is opened, which can leave local summaries days stale. QuotaPulse transparently detects a stale summary, aggregates T3's raw local caches (`usage-scan-cache-v18.json`, `usage-antigravity-cache-v1.json`, `usage-opencode-cache-v1.json`) using mirrored dedupe + litellm pricing, and memoizes parsed rate tables & per-day buckets by `(mtime_ns, size)` so idle cycles finish in ~5 ms. A `LIVE` banner shows exactly how many days were backfilled.
- **KPI Overview**: Today, 7-day, 30-day tokens & equivalent USD cost, plus **7-day cache savings USD & cache savings rate (%)** and per-provider cache hit rates.
- **7-Day Stacked Cost Chart**: Hover any day to inspect total + per-provider breakdown (`AGY / Codex / OC / 其他`).
- **Time-Scoped Top Models Leaderboard**: Switch smoothly between `今日 / 7日 / 30日` proportional breakdowns.
- **120fps Canvas GitHub Heatmap**: Up to 20 weeks rendered in a single hardware-accelerated SwiftUI `Canvas` with continuous flicker-free hover, filterable by `All / AGY / Codex / OC` and `Tokens / $`, tracking active days & current/longest streaks.

### 3. 24h Quota History Trend (Interactive Sparkline + Burn ETA)
- Every refresh appends a window-tagged sample to `~/.cache/quotapulse/history.jsonl`; expanding any provider (or viewing the 2-column Command Center grid) reveals a **24h sparkline** with continuous hover scrubbing (`HH:mm · %`), recent net consumption %, hourly burn rate, and estimated time-to-empty.
- Window- & reset-aware: filters samples by `headlineWindowId` and cleanly restarts on resets or window switches instead of drawing misleading pre-switch drops.

### 4. Multi-Agent Config, Profile, MCP & Skills Hub (`Agents` Tab & Command Center)
- **Safe Atomic Hot-Switching** (auto-backup to `~/.cache/quotapulse/config-backups/` before every write; **zero secrets ever logged, cached, or displayed**):
  - **Codex CLI** (`~/.codex/config.toml` + `models_cache.json`): Hot-switch dynamically discovered `model`, `model_reasoning_effort` (`low / med / high / xhigh / max`), and CC-Switch Codex profiles while preserving `[mcp_servers]`, `[plugins]`, and `[projects]`.
  - **Claude Code** (`~/.claude/settings.json` + `~/.cc-switch/cc-switch.db`): Truthful CC-Switch profile switching (clearing stale model overrides) + default `model` switcher + system-proxy-aware endpoint checks.
  - **Unified MCP Toggles**: Enable/disable MCP servers directly across **OpenCode**, **Codex**, and **T3 Code**.
  - **T3 Code / Antigravity**: Inspect deduplicated enabled provider instances and jump straight to config files.
- **System-Proxy-Aware Diagnostics**: Reads macOS `scutil --proxy` / `HTTPS_PROXY` and probes remote endpoints via HTTP `CONNECT` instead of mislabeling proxied APIs as offline.
- **Unified MCP & Skills Browser**: Aggregates MCP servers and installed Skills across T3 Code, Codex, Claude Code, OpenCode, and shared `~/.agents/skills` with source filters, instant search, and one-click `SKILL.md` opening.
- **Local Proxy / LaunchAgent Monitor**: Live `UP/OFF` status, bound ports, and one-click start/stop controls for local AI tunnels and proxies.

### 5. Built for Zero Lag & Low Power
- **Sleep/Wake Aware**: Automatically pauses all timers on display sleep / lid close, resumes on wake with a debounced refresh.
- **Apple Silicon E-Core Scheduling**: Background timer refreshes run on `.utility` QoS + `os.nice(8)` with timer coalescing `.tolerance` and clean process-tree teardown on exit/timeout.
- **Zero Idle Churn**: Hidden providers are skipped (`--skip-providers`); scoped `QuotaClock` prevents 30s ticks from invalidating charts/heatmaps; Command Center window completely deallocates its view hierarchy on close.
- **Side-Effect-Free Visual QA**: `--render-preview` renders 14 Retina snapshots (including Light Mode & Desktop Widgets) without touching user preferences and masks account emails in screenshots.

---

## Quick Start (macOS 14+ Apple Silicon)

```bash
git clone https://github.com/Ziwen-Lii/QuotaPulse.git
cd QuotaPulse

# Build native arm64 .app bundle (zero third-party Swift dependencies)
./macos/build_app.sh

# Install to /Applications/QuotaPulse.app + optional Login LaunchAgent
./install.sh
```

### Terminal CLI

```bash
./bin/quotapulse           # Cached instant quota summary + recommendation (add --live to refresh)
./bin/quotapulse --agents  # Multi-agent configs, MCPs, skills & proxy health
```

### MCP Server Integration

Add to your MCP client (e.g., T3 Code, Claude Code, Codex):

```json
{
  "quotapulse": {
    "command": "node",
    "args": ["/path/to/QuotaPulse/mcp/quotapulse-mcp.mjs"]
  }
}
```

Exposed MCP tools:
- `quota_status` — Live/cached quotas, burn pace, reset countdowns, smart routing recommendation & 7d telemetry (with live-backfilled usage)
- `quota_render_html` — Standalone styled HTML quota dashboard snapshot
- `agent_configs` — Sanitized local agent configs, CC-Switch profiles, unified MCPs, skills counts & tunnel status

---

## Privacy & Security

- **100% Local-First**: Reads local CLI outputs, caches, and config metadata only. No telemetry, no cloud relay.
- **Zero Credential Exposure**: `agent_hub.py` and `quota_collector.py` strictly redact all API keys, OAuth tokens, and cookies before caching, rendering, or returning MCP responses.
- **Aggregates Only Usage Counters**: Raw-log backfill reads derived per-request token counters from T3's local caches (never prompt text) and prices them with the locally cached model rate table.

## License

[MIT](LICENSE)
