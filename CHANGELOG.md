# Changelog

## v3.2.0 — 2026-12-17

### Performance & Smoothness
- **120× faster raw usage backfill**: Added two-tier `mtime_ns + size` memoization (`t3_rates_cache.json` and `t3_raw_memo.json`), cutting idle `read_t3_usage_summary()` CPU time from ~640 ms to ~5 ms and eliminating 21 MB JSON re-parses on every poll cycle.
- **120fps Canvas Heatmap**: Replaced 140 individual SwiftUI cell views with a single hardware-accelerated `Canvas` + continuous coordinate hover tracking (`onContinuousHover`), eliminating cell-gap hover flicker and layout churn.
- **Scoped 30s Clock Ticker**: Isolated `QuotaClock` from `QuotaStore` so countdown updates only re-render small text badges rather than charts, heatmaps, and agent lists.
- **Stutter-free Spinner & Bounded Scrollable Popover**: Replaced `.repeatForever` toggle hacks with monotonic `TimelineView(.animation)` while refreshing, pinned the header/tab switcher above a bounded `ScrollView`, and coalesced overlapping extra-provider refresh requests.
- **Clean Process Tree Teardown**: Collector subprocesses (`agy`, `codex`, `codexbar`) are registered and cleanly terminated on `SIGTERM`/watchdog timeout, leaving zero orphan processes.

### UI & Command Center Upgrades
- **2-Column Pro Command Center Quota Grid**: Wide window displays all provider cards side-by-side with embedded 24h sparklines, sub-windows, cache hit rates, and quick KPI tiles, plus native shortcuts (`⌘1`–`⌘5`, `⌘R`, `⌘,`, `⇧⌘C`).
- **Interactive 24h Sparkline Scrubber**: Hover along any provider's 24h sparkline to scrub exact timestamp and remaining %; `history.jsonl` now tags active `headlineWindowId` and uses net cycle depletion so window switches/micro-replenishments never produce fake plunges.
- **Disambiguated Menu Bar Badges**: Extra providers use distinct 2-character tags (`CL` Claude, `CU` Cursor, `CP` Copilot, `GM` Gemini, etc.) with dynamic column widths so `Codex` (`C`) and `Claude` (`CL`) never collide.

### Functional Completeness
- **Time-Scoped Model Analytics**: Top Models leaderboard now switches between `今日 / 7日 / 30日`, daily chart hover displays per-provider cost breakdown, and cache hit rate is surfaced for Codex and AGY as well as OpenCode.
- **System-Proxy-Aware Endpoint Probing**: Reads macOS `scutil --proxy` / `HTTPS_PROXY` and probes remote endpoints via HTTP `CONNECT`, fixing false "代理离线" badges on Codex (`api.openai.com`) and OpenCode.
- **Full Multi-Agent Controls**: Added dynamic Codex model discovery (`models_cache.json`), Codex CC-Switch profile switching (preserving `[mcp_servers]`/`[plugins]`/`[projects]`), Claude Code model switching, truthful CC-Switch active-profile matching (clearing stale `model` overrides), unified MCP toggles across OpenCode + Codex + T3 Code, Skills source filters, and safe LaunchAgent start/stop controls.
- **Configurable Alerts & Web Sync**: Added customizable low-quota alert thresholds (`≤10% / 15% / 20% / 25%`), desktop widget click-to-open, dynamic widget multi-provider sizing, and updated `ui/dashboard.html`, CLI, and MCP server to v3.2.

## v3.1.0 — 2026-12-17

### Live Analytics
- **Raw-log usage backfill**: When T3 Code's own `usage-summary-cache-v1.json` is stale, QuotaPulse now aggregates T3's raw local caches (`usage-scan-cache-v18.json`, `usage-antigravity-cache-v1.json`, `usage-opencode-cache-v1.json`) directly, mirroring T3's dedupe (including Antigravity's union-find key merge) and litellm pricing (context tiers, fast/ultrafast tiers, first-party model aliases). Today, last-7d, last-30d, top models and the 20-week heatmap stay accurate; a `LIVE` freshness banner reports how many days were backfilled. Cost parity with T3's own summary is within 0.1% on complete days.
- **Mixed-provider trend chart**: Added an explicit `其他` segment/legend so non-core providers never get folded into OpenCode's color.
- **Heatmap tooltip consistency**: OpenCode daily cost is now shown in USD like the other providers, and other-provider cost is surfaced separately.

### Quota Accuracy
- **Codex long-window headline**: Weekly/monthly allowances now headline instead of the freshly reset 5-hour window; the 5-hour window is shown as the secondary metric (and vice versa when a monthly window exists).
- **Pace ETA noise guard**: Burn-rate pace now requires a minimum observation period, preventing the first minutes after a reset from raising false "burning too fast" warnings.
- **24h quota history trend**: Expanded provider rows show a 24h sparkline from the rolling history file plus recent burn %, hourly rate and time-to-empty; resets and sudden window/metric switches restart the sample window cleanly.

### Agent Hub & UI Robustness
- **Native NSMenu pickers** replace SwiftUI `Menu` for Codex model and CC-Switch profile selection — crisp checkmarks and reliable inside popovers.
- **Scan/mutation safety**: Added 20s/15s watchdogs for agent scans and config writes, serialized mutations to prevent overlapping writes, surfaced real error reasons in toasts, and made Node version-manager path discovery dynamic.
- **Extra providers**: Added Xiaomi MiMo (`mimo`) and 智谱 Z.AI (`zai`) to the on-demand provider catalog.
- **Context menu**: Added "打开偏好设置…" (`⌘,`).
- **Side-effect-free previews**: `--render-preview` no longer mutates `UserDefaults`, renders 10 deterministic views, and masks account emails in snapshots.

## v3.0.0 — 2026-12-17

- Initial public release: native SwiftUI + AppKit quota monitor, ccusage-grade analytics, GitHub heatmap, 3 morphable desktop widgets, multi-agent config/MCP/skills hub, CLI and MCP server.
