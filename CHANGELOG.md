# Changelog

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
