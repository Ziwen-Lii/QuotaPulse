<p align="center">
  <img src="docs/assets/icon.png" width="128" height="128" alt="QuotaPulse Icon" />
</p>

<h1 align="center">QuotaPulse 3.0</h1>

<p align="center">
  <strong>Native macOS AI Quota Monitor, Usage Analytics &amp; Multi-Agent Command Center</strong><br/>
  纯原生 SwiftUI + AppKit（常驻仅 ~23 MB 物理内存 · 闲置 CPU 0.0% · 零 Electron / 零 WebView）
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(Apple%20Silicon)-000000?style=flat-square&logo=apple" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/SwiftUI%20%2B%20AppKit-Pure%20Native-F05138?style=flat-square&logo=swift" alt="SwiftUI" />
  <img src="https://img.shields.io/badge/Memory-~23%20MB%20Footprint-39D353?style=flat-square" alt="Memory" />
  <img src="https://img.shields.io/badge/MCP-Ready-58A6FF?style=flat-square" alt="MCP Ready" />
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT" />
</p>

---

## Why QuotaPulse?

**QuotaPulse 3.0** unifies the best workflows of **CodexBar** (live quota bars & reset countdowns), **ccusage** (local token/cost/model analytics), **CC-Switch** (multi-agent provider & profile switching), and **GitHub Contribution Heatmaps** into a single ultra-lightweight native macOS menu bar app + morphable desktop widget + detached Command Center window.

| Capability | QuotaPulse 3.0 | Typical Quota Bar | Config Switcher (Electron/Tauri) | CLI Analytics |
| :--- | :---: | :---: | :---: | :---: |
| Pure Native SwiftUI + AppKit (~23 MB RAM, 0% idle CPU) | **Yes** | Yes | No | CLI only |
| Real-Time Quotas + Pace ETA + Smart Routing Advisor | **Yes** | Partial | No | No |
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
      <img src="docs/assets/popover-analytics.png" alt="Usage Analytics" /><br/>
      <sub><strong>ccusage-Grade Cost Trend · Cache Efficiency · Top Models</strong></sub>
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
- **Apple-Native Menu Bar**: Defaults to crisp monochrome micro-bars that blend with macOS Wi-Fi & Battery indicators; switchable between `原生单色 / 彩色微条 / 紧凑数值 / 仅图标`.
- **Smart Routing Advisor**: Scores active providers by remaining headroom, burn pace (`willLastToReset`), and reset proximity — immediately recommending which agent to prioritize and flagging low quotas or expiring Codex reset credits.
- **Core + Extensible Multi-Provider Support**:
  - Core native collectors: **Antigravity (AGY)**, **Codex CLI**, **OpenCode Go**.
  - On-demand extra providers (via local `codexbar` CLI, zero overhead when disabled): **Claude Code**, **Cursor**, **GitHub Copilot**, **Gemini CLI**, **WorkBuddy**, **Kimi**, **DeepSeek**, **MiniMax**, **OpenRouter**, **Grok**.
- **Low-Quota System Notifications**: Native macOS notifications when remaining quota drops `<= 15%` / `<= 5%` or Codex free reset credits expire within 12h (deduplicated per reset cycle).
- **3 Morphable Desktop Widgets**: Standard Card (`4×2`), Floating Dynamic Pill, and Full Heatmap Card — with desktop-layer pinning, always-on-top toggle, opacity slider, and multi-monitor off-screen protection.

### 2. Local Cost, Cache Efficiency & Model Analytics (`分析` Tab)
- **KPI Overview**: Today, 7-day, 30-day tokens & equivalent USD cost, plus **7-day cache savings USD & cache savings rate (%)**.
- **7-Day Stacked Cost Chart**: Hover any day to inspect per-provider breakdown (`AGY / Codex / OC`).
- **7-Day Top Models Leaderboard**: Proportional breakdown by model cost and token volume.
- **GitHub Contribution Heatmap**: Up to 20 weeks, filterable by `All / AGY / Codex / OC` and `Tokens / $`, tracking active days & current/longest streaks.

### 3. Multi-Agent Config, Profile, MCP & Skills Hub (`Agents` Tab & Command Center)
- **Safe Atomic Hot-Switching** (auto-backup to `~/.cache/quotapulse/config-backups/` before every write; **zero secrets ever logged, cached, or displayed**):
  - **Codex CLI** (`~/.codex/config.toml`): Hot-switch default `model` and `model_reasoning_effort` (`low / med / high / xhigh / max`).
  - **Claude Code** (`~/.claude/settings.json` + `~/.cc-switch/cc-switch.db`): One-click CC-Switch profile switching + automatic localhost proxy TCP health & latency checks.
  - **OpenCode / OpenChamber** (`~/.config/opencode/opencode.json`): Toggle MCP servers on/off directly.
  - **T3 Code / Antigravity**: Inspect enabled provider instances and jump straight to config files.
- **Unified MCP & Skills Browser**: Aggregates MCP servers and installed Skills across T3 Code, Codex, Claude Code, OpenCode, and shared `~/.agents/skills` with instant search and one-click `SKILL.md` opening.
- **Local Proxy / LaunchAgent Monitor**: Live `UP/OFF` status and bound ports for local AI tunnels and proxies.

### 4. Built for Zero Lag & Low Power
- **Sleep/Wake Aware**: Automatically pauses all timers on display sleep / lid close, resumes on wake with a debounced refresh.
- **Apple Silicon E-Core Scheduling**: Background timer refreshes run on `.utility` QoS + `os.nice(8)` with timer coalescing `.tolerance`.
- **Zero Idle Churn**: Hidden providers are skipped (`--skip-providers`); countdown timers & animations stop when popover/window is closed; Command Center window completely deallocates its view hierarchy on close.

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
./bin/quotapulse           # Cached instant quota summary (add --live to refresh)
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
- `quota_status` — Live/cached quotas, burn pace, reset countdowns, smart routing recommendation & 7d telemetry
- `quota_render_html` — Standalone styled HTML quota dashboard snapshot
- `agent_configs` — Sanitized local agent configs, CC-Switch profiles, unified MCPs, skills counts & tunnel status

---

## Privacy & Security

- **100% Local-First**: Reads local CLI outputs, caches, and config metadata only. No telemetry, no cloud relay.
- **Zero Credential Exposure**: `agent_hub.py` and `quota_collector.py` strictly redact all API keys, OAuth tokens, and cookies before caching, rendering, or returning MCP responses.

## License

[MIT](LICENSE)
