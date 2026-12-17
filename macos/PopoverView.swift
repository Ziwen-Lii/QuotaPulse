import SwiftUI

// ============================================================================
// Reusable Precision Quota Meter Bar (Native macOS Control Center Feel)
// ============================================================================

struct QuotaProgressBar: View {
    let fraction: Double // 0..1
    let paceMarker: Double? // 0..1 expected position along bar
    let fillColor: Color
    let trackColor: Color
    let markerColor: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let clamped = max(0, min(1, fraction))
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(trackColor)
                    .frame(height: height)

                Capsule(style: .continuous)
                    .fill(fillColor)
                    .frame(width: max(clamped > 0 ? height : 0, w * clamped), height: height)
                    .animation(.easeOut(duration: 0.35), value: clamped)

                if let pm = paceMarker {
                    let pos = max(2, min(w - 2, w * max(0, min(1, pm))))
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(markerColor)
                        .frame(width: 1.5, height: height + 3)
                        .offset(x: pos - 0.75)
                }
            }
            .frame(height: height + 3)
        }
        .frame(height: height + 3)
    }
}

// ============================================================================
// Smart Routing Advisor Pill ("Which Agent Has Best Headroom Right Now")
// ============================================================================

struct SmartAdvisorBanner: View {
    let rec: QuotaRecommendation
    let tokens: SurfaceTokens

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(tokens.providerColor(rec.bestProviderId ?? "antigravity", remaining: nil))
                Text(rec.headline)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 2)
            }
            if let caution = rec.caution, !caution.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                    Text(caution)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.orange)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.groupFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.5)
                )
        )
    }
}

// ============================================================================
// Main Menu Bar Popover (Clean, Restrained, 3-Tab AI Command Hub)
// ============================================================================

struct SyncStatusLineView: View {
    @ObservedObject var store: QuotaStore
    @ObservedObject var clock: QuotaClock
    let tokens: SurfaceTokens

    var body: some View {
        if let toast = store.toastMessage {
            Text(toast)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.green)
                .lineLimit(1)
        } else {
            Text(
                store.lastCopyNotice
                    ? "已复制额度摘要"
                    : (store.isRefreshing
                        ? "正在同步本地额度..."
                        : QPFormat.relativeSync(store.snapshot?.collectedEpochMs, now: clock.now))
            )
            .font(.system(size: 10.5, weight: .regular))
            .foregroundColor(store.lastCopyNotice ? .green : tokens.tertiaryText)
        }
    }
}

struct PopoverRootView: View {
    @ObservedObject var store: QuotaStore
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
        ZStack {
            tokens.canvasOverlay
                .ignoresSafeArea()

            if store.showSettings {
                SettingsDrawerView(store: store, tokens: tokens)
                    .transition(.opacity)
            } else {
                mainDashboard
                    .transition(.opacity)
            }
        }
        .frame(width: 378)
        .preferredColorScheme(store.style.preferredColorScheme)
    }

    // MARK: - Main Popover Canvas

    @ViewBuilder
    private func scrollWrap<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if QuotaStore.isPreviewing {
            content()
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                content()
            }
            .frame(maxHeight: 590)
        }
    }

    private var mainDashboard: some View {
        VStack(spacing: 10) {
            // Minimal native header (title + quiet SF Symbol actions)
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("QuotaPulse")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(tokens.primaryText)
                    SyncStatusLineView(store: store, clock: store.clock, tokens: tokens)
                }

                Spacer()

                HStack(spacing: 3) {
                    QuietIconButton(
                        symbol: "arrow.clockwise",
                        tokens: tokens,
                        active: false,
                        spinning: store.isRefreshing && store.isPopoverOpen,
                        helpText: "刷新实时额度"
                    ) {
                        store.onRequestRefresh?()
                    }

                    QuietIconButton(
                        symbol: "arrow.up.left.and.arrow.down.right",
                        tokens: tokens,
                        active: false,
                        spinning: false,
                        helpText: "打开独立指挥中心窗口 (⌘O)"
                    ) {
                        let target: CommandCenterSection = store.activeTab == .analytics ? .analytics : (store.activeTab == .agents ? .agents : .quota)
                        store.onRequestOpenCommandCenter?(target)
                    }

                    QuietIconButton(
                        symbol: store.widgetVisible ? "rectangle.inset.filled.on.rectangle" : "rectangle.on.rectangle",
                        tokens: tokens,
                        active: store.widgetVisible,
                        spinning: false,
                        helpText: store.widgetVisible ? "隐藏桌面小组件" : "显示桌面小组件"
                    ) {
                        store.widgetVisible.toggle()
                    }

                    QuietIconButton(
                        symbol: "gearshape",
                        tokens: tokens,
                        active: false,
                        spinning: false,
                        helpText: "外观、平台接入与偏好设置"
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            store.showSettings = true
                        }
                    }
                }
            }
            .padding(.horizontal, 2)

            // Sleek 3-Tab Native Segmented Switcher (额度 / 分析 / Agents)
            HStack(spacing: 2) {
                ForEach(PopoverTab.allCases) { tab in
                    let active = store.activeTab == tab
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.activeTab = tab
                        }
                    } label: {
                        Text(tab.title)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundColor(active ? tokens.primaryText : tokens.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? tokens.pillActiveFill : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(tokens.pillFill))

            // Active Tab Body (scrollable when expanded or many extra providers)
            scrollWrap {
                switch store.activeTab {
                case .quota:
                    quotaTabBody
                case .analytics:
                    AnalyticsView(store: store, tokens: tokens, wide: false)
                case .agents:
                    AgentHubView(store: store, tokens: tokens, wide: false)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var quotaTabBody: some View {
        VStack(spacing: 10) {
            if let rec = store.snapshot?.recommendation {
                SmartAdvisorBanner(rec: rec, tokens: tokens)
            }

            // Grouped Provider Quotas Surface (Single clean inset group, NO nested boxes)
            VStack(spacing: 0) {
                let providers = store.visibleProviders
                if providers.isEmpty {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在读取本地 AGY / Codex / OpenCode 账号...")
                            .font(.system(size: 12))
                            .foregroundColor(tokens.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                } else {
                    ForEach(Array(providers.enumerated()), id: \.element.id) { idx, prov in
                        if idx > 0 {
                            Rectangle()
                                .fill(tokens.hairline)
                                .frame(height: 0.5)
                                .padding(.leading, 14)
                        }
                        ProviderRowView(
                            provider: prov,
                            store: store,
                            clock: store.clock,
                            tokens: tokens,
                            isExpanded: store.expandedProviderID == prov.id
                        ) {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                store.expandedProviderID = (store.expandedProviderID == prov.id) ? nil : prov.id
                            }
                        }
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tokens.groupFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(tokens.hairline, lineWidth: 0.5)
                    )
            )

            // GitHub-Style Daily Usage Heatmap Surface
            if store.showHeatmapInPopover {
                GitHubHeatmapView(
                    store: store,
                    tokens: tokens,
                    weeksToShow: 17,
                    cellSize: 13.5,
                    cellSpacing: 3.5,
                    compact: false
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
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
    }
}

// ============================================================================
// Single Provider Row with Smooth Progressive Disclosure
// ============================================================================

struct ProviderRowView: View {
    let provider: ProviderQuota
    @ObservedObject var store: QuotaStore
    @ObservedObject var clock: QuotaClock
    let tokens: SurfaceTokens
    let isExpanded: Bool
    let onTap: () -> Void

    @State private var isHovered = false
    @State private var hoveredSparkPoint: HistoryPoint? = nil

    private func pacePosition(_ win: QuotaWindow?) -> Double? {
        guard let exp = win?.pace?.expectedUsedPercent else { return nil }
        let pct = store.showRemaining ? (100.0 - exp) : exp
        return pct / 100.0
    }

    private var secondarySignalText: (text: String, isWarning: Bool)? {
        if provider.id == "codex" {
            if let count = provider.extras?.resetCreditsCount, count > 0 {
                if let hrs = QPFormat.hoursUntil(provider.extras?.nextResetCreditExpiresAt, now: clock.now), hrs > 0, hrs < 36 {
                    return ("\(count)次免费重置 · \(Int(ceil(hrs)))h后过期", true)
                }
                return ("\(count)次免费重置可用", false)
            }
            if let sec = provider.secondaryWindow, let v = store.metricValue(sec) {
                let short = sec.label.replacingOccurrences(of: "窗口", with: "").replacingOccurrences(of: "额度", with: "")
                return ("\(short) \(Int(round(v)))%", false)
            }
            return nil
        }
        if provider.id == "antigravity", let sec = provider.secondaryWindow, let v = store.metricValue(sec) {
            return ("5小时 \(Int(round(v)))%", false)
        }
        if provider.id == "opencode" {
            let parts: [String] = provider.windows.prefix(2).compactMap { w in
                guard let v = store.metricValue(w) else { return nil }
                let short = w.label.replacingOccurrences(of: "窗口", with: "").replacingOccurrences(of: "额度", with: "")
                return "\(short) \(Int(round(v)))%"
            }
            if !parts.isEmpty {
                return (parts.joined(separator: " · "), false)
            }
        }
        if let sec = provider.secondaryWindow, let v = store.metricValue(sec) {
            let short = sec.label.replacingOccurrences(of: "窗口", with: "").replacingOccurrences(of: "额度", with: "")
            return ("\(short) \(Int(round(v)))%", false)
        }
        return nil
    }

    var body: some View {
        let head = provider.headlineWindow
        let val = store.metricValue(head)
        let pctText = val.map { "\(Int(round($0)))%" } ?? "--"
        let color = tokens.providerColor(provider.id, remaining: head?.remainingPercent)

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 6) {
                    // Row 1: Identity + Value
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle()
                            .fill(color)
                            .frame(width: 7, height: 7)
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 1 }

                        Text(provider.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(tokens.primaryText)

                        if let plan = provider.plan, !plan.isEmpty, plan.lowercased() != provider.name.lowercased() {
                            Text(plan)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundColor(tokens.tertiaryText)
                        }

                        Spacer()

                        Text(pctText)
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundColor(tokens.primaryText)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(tokens.tertiaryText)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }

                    // Row 2: Precision meter bar
                    QuotaProgressBar(
                        fraction: (val ?? 0) / 100.0,
                        paceMarker: pacePosition(head),
                        fillColor: color,
                        trackColor: tokens.trackFill,
                        markerColor: tokens.primaryText.opacity(0.65),
                        height: 4.5
                    )

                    // Row 3: Quiet reset countdown + single secondary insight
                    HStack(spacing: 6) {
                        if let head = head {
                            let shortLabel = head.label.replacingOccurrences(of: "Gemini · ", with: "")
                            Text("\(shortLabel) · \(QPFormat.resetDescription(head.resetsAt, now: clock.now))")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundColor(tokens.secondaryText)
                        } else if let err = provider.error {
                            Text(err)
                                .font(.system(size: 10.5))
                                .foregroundColor(.orange)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if let sig = secondarySignalText {
                            Text(sig.text)
                                .font(.system(size: 10.5, weight: sig.isWarning ? .medium : .regular).monospacedDigit())
                                .foregroundColor(sig.isWarning ? Color.orange : tokens.tertiaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10.5)
                .background(isHovered ? tokens.pillFill.opacity(0.65) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }

            // Progressive disclosure detail drawer
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if (provider.account != nil && !(provider.account?.isEmpty ?? true)) || !provider.source.isEmpty {
                        HStack(spacing: 6) {
                            if let acct = provider.account, !acct.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "person.crop.circle")
                                        .font(.system(size: 9.5))
                                    Text(QuotaStore.isPreviewing ? QPFormat.maskEmail(acct) : acct)
                                        .font(.system(size: 10, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .foregroundColor(tokens.secondaryText)
                            }
                            Spacer(minLength: 4)
                            Text(provider.source)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundColor(tokens.tertiaryText)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(tokens.pillFill))
                        }
                    }

                    if provider.windows.count > 1 {
                        ForEach(provider.windows) { w in
                            let wv = store.metricValue(w)
                            let wcol = tokens.providerColor(provider.id, remaining: w.remainingPercent)
                            VStack(alignment: .leading, spacing: 3.5) {
                                HStack {
                                    Text(w.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(tokens.secondaryText)
                                    Spacer()
                                    if w.resetsAt != nil {
                                        Text(QPFormat.countdown(w.resetsAt, now: clock.now))
                                            .font(.system(size: 10).monospacedDigit())
                                            .foregroundColor(tokens.tertiaryText)
                                    }
                                    Text(wv.map { String(format: "%.0f%%", $0) } ?? "--")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundColor(tokens.primaryText)
                                        .frame(width: 34, alignment: .trailing)
                                }
                                QuotaProgressBar(
                                    fraction: (wv ?? 0) / 100.0,
                                    paceMarker: pacePosition(w),
                                    fillColor: wcol.opacity(0.88),
                                    trackColor: tokens.trackFill,
                                    markerColor: tokens.primaryText.opacity(0.55),
                                    height: 3.5
                                )
                            }
                        }
                    }

                    // Pace insight (always shown, including multi-window providers)
                    if let pace = provider.headlineWindow?.pace, let delta = pace.deltaPercent {
                        HStack(spacing: 6) {
                            Image(systemName: (pace.willLastToReset == false) ? "gauge.with.dots.needle.100percent" : "checkmark.circle")
                                .font(.system(size: 10.5))
                                .foregroundColor((pace.willLastToReset == false) ? .orange : tokens.secondaryText)
                            if pace.willLastToReset == false, let eta = pace.etaSeconds, eta > 0 {
                                let d = eta / 86400
                                let h = (eta % 86400) / 3600
                                Text("当前速率超前 \(Int(abs(round(delta))))% · 预计 \(d > 0 ? "\(d)天\(h)时" : "\(h)小时") 后触顶")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundColor(tokens.secondaryText)
                            } else {
                                Text(delta <= -10 ? "余量充裕（低于时间进度 \(Int(abs(round(delta))))%）" : "当前消耗节奏平稳")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundColor(tokens.secondaryText)
                            }
                        }
                    }

                    // Rolling 24h history sparkline + interactive crosshair scrubber
                    if let trend = store.snapshot?.historyTrend?[provider.id], !trend.points.isEmpty {
                        historyTrendRow(trend: trend, color: color)
                    }

                    // Subtle provider-specific telemetry footer (including cache hit rate for all providers)
                    let hitRate = provider.t3Usage?.last7d?.cacheHitRate ?? provider.extras?.cacheHitRate
                    HStack(spacing: 8) {
                        if let t0 = provider.t3Usage?.today, t0.tokens > 0 {
                            Text("今日 \(QPFormat.tokens(t0.tokens))/\(QPFormat.usd(t0.costUsd))")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if let t7 = provider.t3Usage?.last7d, t7.tokens > 0 {
                            Text("7日 \(QPFormat.tokens(t7.tokens))/\(QPFormat.usd(t7.costUsd))")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if let hit = hitRate {
                            Text("缓存 \(String(format: "%.0f%%", hit))")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: 2)
                        if let top = provider.extras?.topModels?.first {
                            Text(top.model.replacingOccurrences(of: "opencode-go/", with: ""))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(tokens.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .padding(.top, 1)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 11)
                .padding(.top, 2)
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func historyTrendRow(trend: HistoryTrend, color: Color) -> some View {
        let span = trend.spanHours ?? 0
        let burn = trend.recentBurnPct ?? 0
        let ready = span >= 0.5 && burn > 0.05
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 10))
                    .foregroundColor(tokens.secondaryText)
                if let hp = hoveredSparkPoint {
                    let timeStr = Self.sparkTimeFmt.string(from: Date(timeIntervalSince1970: hp.t / 1000.0))
                    Text("\(timeStr) · 剩余 \(String(format: "%.1f%%", hp.v))")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(tokens.primaryText)
                } else if ready {
                    Text("近 \(formatSpan(span)) 消耗 \(String(format: "%.1f", burn))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundColor(tokens.secondaryText)
                    if let eta = trend.etaHours, eta > 0 {
                        Text("· 约 \(formatETA(eta)) 后触顶")
                            .font(.system(size: 10.5, weight: trend.willHitBeforeReset == true ? .medium : .regular).monospacedDigit())
                            .foregroundColor(trend.willHitBeforeReset == true ? .orange : tokens.tertiaryText)
                    }
                } else if trend.sinceReset == true {
                    Text("新周期开始，正在积累趋势样本")
                        .font(.system(size: 10.5))
                        .foregroundColor(tokens.tertiaryText)
                } else {
                    Text("24h 趋势样本积累中（每轮刷新自动记录）")
                        .font(.system(size: 10.5))
                        .foregroundColor(tokens.tertiaryText)
                }
                Spacer(minLength: 2)
            }
            QuotaSparkline(points: trend.points, color: color, height: 28, hoveredPoint: $hoveredSparkPoint)
        }
        .padding(.top, 1)
    }

    private static let sparkTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private func formatSpan(_ hours: Double) -> String {
        if hours >= 1 { return String(format: "%.1f小时", hours) }
        return "\(max(1, Int(round(hours * 60))))分钟"
    }

    private func formatETA(_ hours: Double) -> String {
        if hours >= 48 {
            let d = Int(hours) / 24
            let h = (Int(hours) % 24) / 6 * 6
            return h > 0 ? "\(d)天\(h)时" : "\(d)天"
        }
        if hours >= 24 {
            let h = Int(round(hours - 24))
            return h > 0 ? "1天\(h)时" : "24小时"
        }
        return String(format: "%.1f小时", hours)
    }
}

// ============================================================================
// Compact 24h Sparkline (Recent Quota Trajectory from Rolling History)
// ============================================================================

struct QuotaSparkline: View {
    let points: [HistoryPoint]
    let color: Color
    var height: CGFloat = 26
    var hoveredPoint: Binding<HistoryPoint?> = .constant(nil)

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height
            let vals = points.map(\.v)
            let minV = max(0.0, (vals.min() ?? 0.0) - 2.0)
            let maxV = min(100.0, (vals.max() ?? 100.0) + 2.0)
            let span = max(1.0, maxV - minV)
            let firstT = points.first?.t ?? 0
            let lastT = points.last?.t ?? 1
            let timeSpan = max(1.0, lastT - firstT)
            let coords: [CGPoint] = points.map { p in
                let x = points.count == 1 ? w : w * CGFloat((p.t - firstT) / timeSpan)
                let y = h - CGFloat((p.v - minV) / span) * (h - 6) - 3
                return CGPoint(x: x, y: y)
            }
            let activeIdx: Int? = hoveredPoint.wrappedValue.flatMap { hp in
                points.firstIndex(where: { $0.t == hp.t })
            }

            ZStack {
                if coords.count >= 2 {
                    Path { path in
                        path.move(to: CGPoint(x: coords[0].x, y: h))
                        for c in coords { path.addLine(to: c) }
                        path.addLine(to: CGPoint(x: coords[coords.count - 1].x, y: h))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.28), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        path.move(to: coords[0])
                        for c in coords.dropFirst() { path.addLine(to: c) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
                if let ai = activeIdx, ai < coords.count {
                    Path { path in
                        path.move(to: CGPoint(x: coords[ai].x, y: 0))
                        path.addLine(to: CGPoint(x: coords[ai].x, y: h))
                    }
                    .stroke(color.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

                    Circle()
                        .fill(color)
                        .frame(width: 6.5, height: 6.5)
                        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.2))
                        .position(coords[ai])
                } else if let last = coords.last {
                    Circle()
                        .fill(color)
                        .frame(width: 5, height: 5)
                        .position(last)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !points.isEmpty else { return }
                switch phase {
                case .active(let loc):
                    let frac = max(0, min(1, Double(loc.x / w)))
                    let targetT = firstT + frac * timeSpan
                    let nearest = points.min(by: { abs($0.t - targetT) < abs($1.t - targetT) })
                    if hoveredPoint.wrappedValue?.t != nearest?.t {
                        hoveredPoint.wrappedValue = nearest
                    }
                case .ended:
                    if hoveredPoint.wrappedValue != nil {
                        hoveredPoint.wrappedValue = nil
                    }
                }
            }
        }
        .frame(height: height)
    }
}

// ============================================================================
// Quiet Native macOS Icon Button (Stutter-Free Monotonic Spin)
// ============================================================================

struct QuietIconButton: View {
    let symbol: String
    let tokens: SurfaceTokens
    let active: Bool
    let spinning: Bool
    let helpText: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if spinning {
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { ctx in
                        let deg = (ctx.date.timeIntervalSinceReferenceDate * 340.0).truncatingRemainder(dividingBy: 360.0)
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(tokens.primaryText)
                            .rotationEffect(.degrees(deg))
                    }
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(active ? tokens.primaryText : (hovered ? tokens.primaryText : tokens.secondaryText))
                }
            }
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? tokens.pillActiveFill : (hovered ? tokens.pillFill : Color.clear))
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(helpText)
    }
}

// ============================================================================
// Dedicated Settings View (Hidden cleanly behind ⚙️ Gear Icon)
// ============================================================================

struct SettingsDrawerView: View {
    @ObservedObject var store: QuotaStore
    let tokens: SurfaceTokens
    var embeddedInWindow: Bool = false
    @State private var tab: Int = 0 // 0 = 外观, 1 = 桌面与同步, 2 = 接入平台

    var body: some View {
        VStack(spacing: 11) {
            if !embeddedInWindow {
                // Back bar
                HStack {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            store.showSettings = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text("返回")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(tokens.primaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tokens.pillFill))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Text("偏好设置")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.primaryText)

                    Spacer()

                    Button {
                        store.onRequestQuit?()
                    } label: {
                        Text("退出")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(tokens.secondaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Native Segmented Tab Switcher
            HStack(spacing: 3) {
                tabButton("外观与配色", idx: 0)
                tabButton("桌面与同步", idx: 1)
                tabButton("接入平台", idx: 2)
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tokens.pillFill))

            settingsScrollWrap {
            if tab == 0 {
                VStack(spacing: 11) {
                    // 1. Appearance Style (2x2 visual swatch grid)
                    settingsGroup("外观风格") {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            ForEach(AppAppearanceStyle.allCases) { st in
                                let selected = store.style == st
                                Button {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        store.style = st
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(st.swatchColors.0)
                                                .frame(width: 22, height: 22)
                                            Circle()
                                                .fill(st.swatchColors.1)
                                                .frame(width: 8, height: 8)
                                        }
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                                        )

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(st.title)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundColor(tokens.primaryText)
                                            Text(st == .liquidGlass ? "跟随系统" : (st == .alabaster ? "柔白浅色" : "深色"))
                                                .font(.system(size: 9.5))
                                                .foregroundColor(tokens.tertiaryText)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(selected ? tokens.pillActiveFill : tokens.pillFill.opacity(0.65))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .strokeBorder(selected ? tokens.primaryText.opacity(0.45) : tokens.hairline, lineWidth: selected ? 1 : 0.5)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 2. GitHub Heatmap Palette (Independent from theme!)
                    settingsGroup("热力图配色") {
                        VStack(spacing: 6) {
                            ForEach(HeatmapPalette.allCases) { pal in
                                let selected = store.heatmapPalette == pal
                                Button {
                                    store.heatmapPalette = pal
                                } label: {
                                    HStack {
                                        Text(pal.title)
                                            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                            .foregroundColor(tokens.primaryText)
                                        Spacer()
                                        HStack(spacing: 3) {
                                            ForEach(0..<5, id: \.self) { lv in
                                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                                    .fill(pal.color(for: lv, isDark: tokens.isDark))
                                                    .frame(width: 11, height: 11)
                                            }
                                        }
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12))
                                            .foregroundColor(selected ? tokens.primaryText : tokens.tertiaryText)
                                            .padding(.leading, 4)
                                    }
                                    .padding(.vertical, 2.5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 3. Menu Bar Format
                    settingsGroup("顶栏显示样式") {
                        HStack(spacing: 4) {
                            ForEach(MenuBarFormat.allCases) { fmt in
                                Button {
                                    store.menuBarFormat = fmt
                                } label: {
                                    Text(fmt.title)
                                        .font(.system(size: 10.5, weight: store.menuBarFormat == fmt ? .semibold : .regular))
                                        .foregroundColor(store.menuBarFormat == fmt ? tokens.primaryText : tokens.secondaryText)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(store.menuBarFormat == fmt ? tokens.pillActiveFill : Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.pillFill))
                    }
                }
            } else if tab == 1 {
                VStack(spacing: 11) {
                    // Desktop Widget Controls
                    settingsGroup("桌面小组件") {
                        VStack(spacing: 9) {
                            Toggle(isOn: $store.widgetVisible) {
                                Text("在桌面上显示小组件")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.primaryText)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            HStack(spacing: 4) {
                                ForEach(WidgetLayoutMode.allCases) { lay in
                                    Button {
                                        store.widgetLayout = lay
                                        store.widgetVisible = true
                                    } label: {
                                        Text(lay.shortTitle)
                                            .font(.system(size: 10.5, weight: store.widgetLayout == lay ? .semibold : .regular))
                                            .foregroundColor(store.widgetLayout == lay ? tokens.primaryText : tokens.secondaryText)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(store.widgetLayout == lay ? tokens.pillActiveFill : Color.clear)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.pillFill))

                            Toggle(isOn: $store.widgetAlwaysOnTop) {
                                Text("置顶于 T3 Code 等应用之上")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.primaryText)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            HStack(spacing: 8) {
                                Text("背景不透明度")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.secondaryText)
                                Slider(value: $store.widgetOpacity, in: 0.65...1.0)
                                    .controlSize(.small)
                                Text("\(Int(round(store.widgetOpacity * 100)))%")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundColor(tokens.tertiaryText)
                                    .frame(width: 34, alignment: .trailing)
                            }

                            if store.widgetVisible {
                                HStack {
                                    Text("位置找不到了？")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(tokens.tertiaryText)
                                    Spacer()
                                    Button {
                                        store.onRequestResetWidgetPosition?()
                                    } label: {
                                        Text("重置到右上角")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(tokens.secondaryText)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tokens.pillFill))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Metric, Alerts & Auto-Refresh
                    settingsGroup("口径、提醒与同步") {
                        VStack(spacing: 8) {
                            HStack {
                                Text("额度口径")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.secondaryText)
                                Spacer()
                                HStack(spacing: 2) {
                                    segChoice("剩余 %", active: store.showRemaining) { store.showRemaining = true }
                                    segChoice("已用 %", active: !store.showRemaining) { store.showRemaining = false }
                                }
                                .padding(2)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tokens.pillFill))
                            }

                            HStack {
                                Text("后台自动刷新")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.secondaryText)
                                Spacer()
                                HStack(spacing: 2) {
                                    ForEach([60, 180, 300, 600], id: \.self) { sec in
                                        segChoice("\(sec / 60)m", active: store.refreshIntervalSec == sec) {
                                            store.refreshIntervalSec = sec
                                        }
                                    }
                                }
                                .padding(2)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tokens.pillFill))
                            }

                            Toggle(isOn: $store.lowQuotaAlertsEnabled) {
                                Text("低额度与重置券过期系统通知")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.primaryText)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            if store.lowQuotaAlertsEnabled {
                                HStack {
                                    Text("提醒阈值")
                                        .font(.system(size: 11))
                                        .foregroundColor(tokens.secondaryText)
                                    Spacer()
                                    HStack(spacing: 2) {
                                        ForEach([10, 15, 20, 25], id: \.self) { th in
                                            segChoice("≤\(th)%", active: store.lowQuotaThreshold == th) {
                                                store.lowQuotaThreshold = th
                                            }
                                        }
                                    }
                                    .padding(2)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tokens.pillFill))
                                }
                            }

                            Toggle(isOn: $store.launchAtLogin) {
                                Text("登录 macOS 时自动启动")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.primaryText)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                    }

                    // Modular heatmap toggle & diagnostics
                    settingsGroup("主面板与诊断") {
                        VStack(spacing: 8) {
                            Toggle(isOn: $store.showHeatmapInPopover) {
                                Text("主面板显示 GitHub 每日热力图")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(tokens.primaryText)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            HStack(spacing: 6) {
                                if let ms = store.snapshot?.durationMs {
                                    Text("上次采集 \(String(format: "%.1fs", Double(ms) / 1000.0))")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundColor(tokens.tertiaryText)
                                }
                                Spacer()
                                Button {
                                    store.onTestNotification?()
                                } label: {
                                    Text("测试通知")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(tokens.secondaryText)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tokens.pillFill))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    let bdir = FileManager.default.homeDirectoryForCurrentUser
                                        .appendingPathComponent(".cache/quotapulse/config-backups").path
                                    store.onOpenPath?(bdir, false)
                                } label: {
                                    Text("配置备份")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(tokens.secondaryText)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tokens.pillFill))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 11) {
                    settingsGroup("核心监控平台（隐藏后自动停止后台轮询）") {
                        VStack(spacing: 7) {
                            ForEach((store.snapshot?.providers ?? []).filter { ["antigravity", "codex", "opencode"].contains($0.id) }) { p in
                                let binding = Binding<Bool>(
                                    get: { !store.hiddenProviders.contains(p.id) },
                                    set: { _ in store.toggleProviderVisibility(p.id) }
                                )
                                Toggle(isOn: binding) {
                                    Text(p.name)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(tokens.primaryText)
                                }
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                        }
                    }

                    settingsGroup("扩展 Agent 额度接入（按需开启 · 零闲置开销）") {
                        ScrollView {
                            VStack(spacing: 7) {
                                ForEach(ExtraProviderSpec.catalog) { spec in
                                    let binding = Binding<Bool>(
                                        get: { store.enabledExtraProviders.contains(spec.id) },
                                        set: { _ in store.toggleExtraProvider(spec.id) }
                                    )
                                    Toggle(isOn: binding) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(spec.name)
                                                .font(.system(size: 11.5, weight: .medium))
                                                .foregroundColor(tokens.primaryText)
                                            Text(spec.subtitle)
                                                .font(.system(size: 9.5))
                                                .foregroundColor(tokens.tertiaryText)
                                        }
                                    }
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .frame(maxHeight: embeddedInWindow ? 320 : 210)
                    }
                }
            }
            }
        }
        .padding(.horizontal, embeddedInWindow ? 0 : 14)
        .padding(.vertical, embeddedInWindow ? 0 : 12)
    }

    @ViewBuilder
    private func settingsScrollWrap<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if embeddedInWindow || QuotaStore.isPreviewing {
            content()
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                content()
            }
            .frame(maxHeight: 580)
        }
    }

    private func tabButton(_ title: String, idx: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) { tab = idx }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: tab == idx ? .semibold : .regular))
                .foregroundColor(tab == idx ? tokens.primaryText : tokens.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(tab == idx ? tokens.pillActiveFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func segChoice(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundColor(active ? tokens.primaryText : tokens.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? tokens.pillActiveFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(tokens.tertiaryText)
                .padding(.horizontal, 2)
            content()
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tokens.groupFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(tokens.hairline, lineWidth: 0.5)
                        )
                )
        }
    }
}
