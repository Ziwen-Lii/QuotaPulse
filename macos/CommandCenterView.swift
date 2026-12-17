import SwiftUI

// ============================================================================
// Detached Native macOS Command Center Window (820 x 600, Resizable, Zero Idle RAM)
// Completely released on close; unifies Quotas, Analytics, Agents, MCP & Settings.
// ============================================================================

private struct SidebarSyncFooter: View {
    @ObservedObject var store: QuotaStore
    @ObservedObject var clock: QuotaClock
    let tokens: SurfaceTokens

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(store.isRefreshing ? "正在同步..." : QPFormat.relativeSync(store.snapshot?.collectedEpochMs, now: clock.now))
                .font(.system(size: 10))
                .foregroundColor(tokens.tertiaryText)
            Text("已接入 \(store.visibleProviders.count) 个平台")
                .font(.system(size: 9.5))
                .foregroundColor(tokens.tertiaryText)
        }
    }
}

struct CommandCenterRootView: View {
    @ObservedObject var store: QuotaStore
    var disableScrollForSnapshot: Bool = false
    @Environment(\.colorScheme) private var systemScheme

    private var effectiveDark: Bool {
        if let pref = store.style.preferredColorScheme {
            return pref == .dark
        }
        return systemScheme == .dark
    }

    private var tokens: SurfaceTokens {
        SurfaceTokens(style: store.style, isDark: effectiveDark)
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left Native Sidebar
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg.rectangle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(tokens.providerColor("antigravity", remaining: nil))
                    VStack(alignment: .leading, spacing: 0.5) {
                        Text("QuotaPulse")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(tokens.primaryText)
                        Text("AI 指挥中心 · v3.2")
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.tertiaryText)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 36)
                .padding(.bottom, 10)

                ForEach(Array(CommandCenterSection.allCases.enumerated()), id: \.element.id) { idx, sec in
                    let active = store.commandCenterSection == sec
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.commandCenterSection = sec
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: sec.symbol)
                                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                .frame(width: 18)
                            Text(sec.title)
                                .font(.system(size: 12, weight: active ? .semibold : .regular))
                            Spacer()
                        }
                        .foregroundColor(active ? tokens.primaryText : tokens.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7.5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? tokens.pillActiveFill : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                }

                Spacer()

                if let toast = store.toastMessage {
                    Text(toast)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.green)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                }

                // Bottom sync bar
                VStack(alignment: .leading, spacing: 6) {
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                    HStack {
                        SidebarSyncFooter(store: store, clock: store.clock, tokens: tokens)
                        Spacer()
                        QuietIconButton(
                            symbol: "arrow.clockwise",
                            tokens: tokens,
                            active: false,
                            spinning: store.isRefreshing,
                            helpText: "刷新实时额度 (⌘R)"
                        ) {
                            store.onRequestRefresh?()
                        }
                        .keyboardShortcut("r", modifiers: .command)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .frame(width: 174)
            .background(tokens.groupFill.opacity(0.65))

            Rectangle()
                .fill(tokens.hairline)
                .frame(width: 0.5)

            // Right Detail Canvas
            if disableScrollForSnapshot {
                detailCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    detailCanvas
                }
            }
        }
        .background(tokens.canvasOverlay)
        .overlay(
            // Hidden native keyboard shortcut responders (⌘C copy, ⌘, settings)
            Group {
                Button("") { store.onRequestCopySummary?() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("") { store.commandCenterSection = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
        )
        .preferredColorScheme(store.style.preferredColorScheme)
    }

    private var detailCanvas: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch store.commandCenterSection {
            case .quota:
                quotaWideView
            case .analytics:
                AnalyticsView(store: store, tokens: tokens, wide: true)
            case .agents:
                AgentHubView(store: store, tokens: tokens, wide: true, showOnlyMcpSkills: false)
            case .mcpSkills:
                AgentHubView(store: store, tokens: tokens, wide: true, showOnlyMcpSkills: true)
            case .settings:
                SettingsDrawerView(store: store, tokens: tokens, embeddedInWindow: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: - Wide Pro Quota Dashboard (At-a-Glance Cards + 24h Sparklines + Heatmap)

    private var quotaWideView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                if let rec = store.snapshot?.recommendation {
                    SmartAdvisorBanner(rec: rec, tokens: tokens)
                        .frame(maxHeight: .infinity)
                }
                if let t3 = store.snapshot?.t3Summary, t3.available {
                    HStack(spacing: 12) {
                        quickMiniStat("今日", value: QPFormat.usd(t3.today.costUsd), accent: tokens.providerColor("antigravity", remaining: nil))
                        quickMiniStat("7日省", value: QPFormat.usd(t3.last7d.cacheSavingsUsd), accent: tokens.providerColor("opencode", remaining: nil))
                        quickMiniStat("连击", value: "\(t3.heatmap?.currentStreak ?? 0)天", accent: tokens.providerColor("codex", remaining: nil))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tokens.groupFill)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5))
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            let providers = store.visibleProviders
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(providers) { prov in
                    WideProviderCard(
                        provider: prov,
                        store: store,
                        clock: store.clock,
                        tokens: tokens,
                        trend: store.snapshot?.historyTrend?[prov.id]
                    )
                }
            }

            GitHubHeatmapView(
                store: store,
                tokens: tokens,
                weeksToShow: 20,
                cellSize: 15.5,
                cellSpacing: 4.5,
                compact: false
            )
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tokens.groupFill)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5))
            )
        }
    }

    private func quickMiniStat(_ title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Circle().fill(accent).frame(width: 5, height: 5)
                Text(title)
                    .font(.system(size: 9.5))
                    .foregroundColor(tokens.tertiaryText)
            }
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundColor(tokens.primaryText)
        }
    }
}

private struct WideProviderCard: View {
    let provider: ProviderQuota
    @ObservedObject var store: QuotaStore
    @ObservedObject var clock: QuotaClock
    let tokens: SurfaceTokens
    let trend: HistoryTrend?

    @State private var hoveredPoint: HistoryPoint? = nil

    private func pacePos(_ win: QuotaWindow?) -> Double? {
        guard let exp = win?.pace?.expectedUsedPercent else { return nil }
        return (store.showRemaining ? (100.0 - exp) : exp) / 100.0
    }

    var body: some View {
        let head = provider.headlineWindow
        let val = store.metricValue(head)
        let color = tokens.providerColor(provider.id, remaining: head?.remainingPercent)

        VStack(alignment: .leading, spacing: 8) {
            // Card Header
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(color).frame(width: 7.5, height: 7.5)
                Text(provider.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(tokens.primaryText)
                if let plan = provider.plan, !plan.isEmpty, plan.lowercased() != provider.name.lowercased() {
                    Text(plan)
                        .font(.system(size: 10))
                        .foregroundColor(tokens.tertiaryText)
                        .lineLimit(1)
                }
                Spacer()
                Text(val.map { "\(Int(round($0)))%" } ?? "--")
                    .font(.system(size: 16, weight: .bold).monospacedDigit())
                    .foregroundColor(tokens.primaryText)
            }

            // Headline Progress Bar + Reset
            QuotaProgressBar(
                fraction: (val ?? 0) / 100.0,
                paceMarker: pacePos(head),
                fillColor: color,
                trackColor: tokens.trackFill,
                markerColor: tokens.primaryText.opacity(0.65),
                height: 5
            )

            HStack {
                if let head = head {
                    Text("\(head.label.replacingOccurrences(of: "Gemini · ", with: "")) · \(QPFormat.resetDescription(head.resetsAt, now: clock.now))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(tokens.secondaryText)
                } else if let err = provider.error {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                        .lineLimit(1)
                }
                Spacer()
                if provider.id == "codex", let cnt = provider.extras?.resetCreditsCount, cnt > 0 {
                    Text("\(cnt)次免费重置")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.orange)
                } else if let hit = provider.t3Usage?.last7d?.cacheHitRate ?? provider.extras?.cacheHitRate {
                    Text("缓存 \(String(format: "%.0f%%", hit))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(tokens.tertiaryText)
                }
            }

            // Compact secondary windows
            let subs = provider.windows.filter { $0.id != head?.id }.prefix(2)
            if !subs.isEmpty {
                VStack(spacing: 4.5) {
                    ForEach(Array(subs)) { w in
                        let wv = store.metricValue(w)
                        HStack(spacing: 6) {
                            Text(w.label.replacingOccurrences(of: "Gemini · ", with: ""))
                                .font(.system(size: 10))
                                .foregroundColor(tokens.tertiaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if w.resetsAt != nil {
                                Text(QPFormat.countdown(w.resetsAt, now: clock.now))
                                    .font(.system(size: 9.5).monospacedDigit())
                                    .foregroundColor(tokens.tertiaryText)
                            }
                            Text(wv.map { "\(Int(round($0)))%" } ?? "--")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundColor(tokens.secondaryText)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }
                }
                .padding(.top, 1)
            }

            // 24h Sparkline inline
            if let trend = trend, !trend.points.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if let hp = hoveredPoint {
                            Text("剩余 \(String(format: "%.1f%%", hp.v))")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundColor(tokens.primaryText)
                        } else if let span = trend.spanHours, span >= 0.5, let burn = trend.recentBurnPct, burn > 0.05 {
                            Text("近 \(span >= 1 ? String(format: "%.1fh", span) : "\(Int(round(span * 60)))m") 消耗 \(String(format: "%.1f%%", burn))")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                        } else {
                            Text("24h 趋势")
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.tertiaryText)
                        }
                        Spacer()
                        if let t0 = provider.t3Usage?.today, t0.tokens > 0 {
                            Text("今日 \(QPFormat.usd(t0.costUsd))")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                        }
                    }
                    QuotaSparkline(points: trend.points, color: color, height: 22, hoveredPoint: $hoveredPoint)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tokens.groupFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.5)
                )
        )
    }
}
