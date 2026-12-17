import SwiftUI

// ============================================================================
// Authentic GitHub-Style Daily Quota / Activity Heatmap (Native SwiftUI)
// ============================================================================

struct GitHubHeatmapView: View {
    @ObservedObject var store: QuotaStore
    let tokens: SurfaceTokens
    let weeksToShow: Int
    let cellSize: CGFloat
    let cellSpacing: CGFloat
    let compact: Bool

    @State private var hoveredDay: HeatmapDay? = nil

    private var gridColumns: [[HeatmapDay]] {
        guard let hm = store.snapshot?.t3Summary?.heatmap, !hm.days.isEmpty else { return [] }
        let totalWeeks = hm.days.count / 7
        let count = min(weeksToShow, totalWeeks)
        let startWeek = max(0, totalWeeks - count)
        var cols: [[HeatmapDay]] = []
        cols.reserveCapacity(count)
        for w in startWeek..<totalWeeks {
            let s = w * 7
            let e = min(s + 7, hm.days.count)
            cols.append(Array(hm.days[s..<e]))
        }
        return cols
    }

    private func monthLabelFor(colIndex: Int, cols: [[HeatmapDay]]) -> String? {
        guard colIndex < cols.count, let first = cols[colIndex].first else { return nil }
        let curMonth = QPFormat.monthLabel(first.day)
        if colIndex == 0 {
            // Avoid crowding col 0 if col 1 starts a new month immediately
            if cols.count > 1, let next = cols[1].first, QPFormat.monthLabel(next.day) != curMonth {
                return nil
            }
            return curMonth
        }
        if let prev = cols[colIndex - 1].first, QPFormat.monthLabel(prev.day) != curMonth {
            return curMonth
        }
        return nil
    }

    var body: some View {
        let hm = store.snapshot?.t3Summary?.heatmap
        let cols = gridColumns

        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            // Top bar: Title / Hover Readout + Filter (only in full mode)
            if !compact {
                HStack(alignment: .center, spacing: 6) {
                    Text("每日用量")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(tokens.primaryText)

                    Spacer(minLength: 4)

                    // Compact filter pills
                    HStack(spacing: 2) {
                        ForEach(HeatmapFilter.allCases) { f in
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    store.heatmapFilter = f
                                }
                            } label: {
                                Text(f.label)
                                    .font(.system(size: 10, weight: store.heatmapFilter == f ? .semibold : .medium))
                                    .foregroundColor(store.heatmapFilter == f ? tokens.primaryText : tokens.secondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(store.heatmapFilter == f ? tokens.pillActiveFill : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(tokens.pillFill)
                    )

                    // Metric switch button (Tokens / $)
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.heatmapMetric = (store.heatmapMetric == .tokens) ? .cost : .tokens
                        }
                    } label: {
                        Text(store.heatmapMetric == .tokens ? "Tok" : "$")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(tokens.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(tokens.pillFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("切换按 Token 数量或等效金额着色")
                }
            }

            // Fixed-height dynamic readout line (Zero layout jump on hover!)
            HStack(spacing: 6) {
                if let d = hoveredDay {
                    let toks = d.valueTokens(filter: store.heatmapFilter)
                    let cost = d.valueCost(filter: store.heatmapFilter)
                    Text(QPFormat.shortDate(d.day))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(tokens.primaryText)
                    if toks > 0 {
                        Text("\(QPFormat.tokens(toks)) · \(QPFormat.usd(cost))")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundColor(tokens.secondaryText)
                        if store.heatmapFilter == .all {
                            Spacer(minLength: 2)
                            providerBreakdownText(day: d)
                        }
                    } else {
                        Text("无使用记录")
                            .font(.system(size: 10.5))
                            .foregroundColor(tokens.tertiaryText)
                    }
                } else if let hm = hm {
                    if compact {
                        Text("每日热力")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(tokens.secondaryText)
                        Spacer(minLength: 4)
                        Text("活跃 \(hm.activeDays) 天 · 连续 \(hm.currentStreak) 天")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundColor(tokens.tertiaryText)
                    } else {
                        Text("活跃 \(hm.activeDays) 天 · 连续 \(hm.currentStreak) 天")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundColor(tokens.secondaryText)
                        Spacer(minLength: 4)
                        if let t3 = store.snapshot?.t3Summary {
                            Text("今日 \(QPFormat.usd(t3.today.costUsd)) · 7日 \(QPFormat.usd(t3.last7d.costUsd))")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                        }
                    }
                } else {
                    Text("等待本地用量数据...")
                        .font(.system(size: 10.5))
                        .foregroundColor(tokens.tertiaryText)
                }
            }
            .frame(height: 14, alignment: .leading)
            .lineLimit(1)

            // Month axis + 7-row Contribution Grid
            if !cols.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if !compact {
                        HStack(spacing: cellSpacing) {
                            Color.clear.frame(width: 14, height: 11)
                            ForEach(0..<cols.count, id: \.self) { ci in
                                Color.clear
                                    .frame(width: cellSize, height: 11)
                                    .overlay(alignment: .leading) {
                                        if let ml = monthLabelFor(colIndex: ci, cols: cols) {
                                            Text(ml)
                                                .font(.system(size: 9, weight: .medium))
                                                .foregroundColor(tokens.tertiaryText)
                                                .fixedSize()
                                        }
                                    }
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: cellSpacing) {
                        // Weekday labels (Mon / Wed / Fri)
                        if !compact {
                            VStack(spacing: cellSpacing) {
                                ForEach(0..<7, id: \.self) { row in
                                    let lbl = row == 1 ? "一" : (row == 3 ? "三" : (row == 5 ? "五" : ""))
                                    Text(lbl)
                                        .font(.system(size: 8.5, weight: .medium))
                                        .foregroundColor(tokens.tertiaryText)
                                        .frame(width: 14, height: cellSize, alignment: .leading)
                                }
                            }
                        }

                        // Week columns rendered via single hardware-accelerated Canvas (zero 140-view churn)
                        let totalW = CGFloat(cols.count) * cellSize + CGFloat(max(0, cols.count - 1)) * cellSpacing
                        let totalH = 7.0 * cellSize + 6.0 * cellSpacing
                        let stride = cellSize + cellSpacing
                        let corner = compact ? 2.2 : 2.8

                        Canvas { ctx, _ in
                            for (ci, weekDays) in cols.enumerated() {
                                let x = CGFloat(ci) * stride
                                for (ri, day) in weekDays.enumerated() {
                                    if day.isFuture { continue }
                                    let y = CGFloat(ri) * stride
                                    let lvl = day.level(filter: store.heatmapFilter, metric: store.heatmapMetric)
                                    let isHov = hoveredDay == day
                                    let baseRect = CGRect(x: x, y: y, width: cellSize, height: cellSize)
                                    let rect = isHov ? baseRect.insetBy(dx: -0.9, dy: -0.9) : baseRect
                                    let path = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)
                                    ctx.fill(path, with: .color(store.heatmapPalette.color(for: lvl, isDark: tokens.isDark)))
                                    if isHov {
                                        ctx.stroke(path, with: .color(tokens.primaryText.opacity(0.9)), lineWidth: 1.3)
                                    } else if lvl > 0 {
                                        ctx.stroke(
                                            Path(roundedRect: baseRect.insetBy(dx: 0.25, dy: 0.25), cornerRadius: corner, style: .continuous),
                                            with: .color(Color.white.opacity(tokens.isDark ? 0.08 : 0.25)),
                                            lineWidth: 0.5
                                        )
                                    }
                                }
                            }
                        }
                        .frame(width: totalW, height: totalH)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard loc.x >= 0, loc.y >= 0, loc.x <= totalW, loc.y <= totalH else {
                                    if hoveredDay != nil { hoveredDay = nil }
                                    return
                                }
                                let ci = min(cols.count - 1, max(0, Int(loc.x / stride)))
                                let ri = min(6, max(0, Int(loc.y / stride)))
                                if ci < cols.count && ri < cols[ci].count {
                                    let d = cols[ci][ri]
                                    let target: HeatmapDay? = d.isFuture ? nil : d
                                    if hoveredDay != target {
                                        hoveredDay = target
                                    }
                                }
                            case .ended:
                                if hoveredDay != nil {
                                    hoveredDay = nil
                                }
                            }
                        }
                    }
                }
            }

            // Bottom quiet legend row
            if !compact {
                HStack {
                    if let t3 = store.snapshot?.t3Summary {
                        Text("7日缓存节省 \(QPFormat.usd(t3.last7d.cacheSavingsUsd))")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundColor(tokens.tertiaryText)
                    }
                    Spacer()
                    HStack(spacing: 3) {
                        Text("少")
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.tertiaryText)
                        ForEach(0..<5, id: \.self) { lv in
                            RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                                .fill(store.heatmapPalette.color(for: lv, isDark: tokens.isDark))
                                .frame(width: 9, height: 9)
                        }
                        Text("多")
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.tertiaryText)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func providerBreakdownText(day: HeatmapDay) -> some View {
        let otherCost = max(0.0, day.costUsd - day.antigravityCost - day.codexCost - day.opencodeCost)
        let parts: [String] = [
            day.antigravityTokens > 0 ? "AGY \(QPFormat.usd(day.antigravityCost))" : nil,
            day.codexTokens > 0 ? "CDX \(QPFormat.usd(day.codexCost))" : nil,
            day.opencodeTokens > 0 ? "OC \(day.opencodeCost > 0.005 ? QPFormat.usd(day.opencodeCost) : QPFormat.tokens(day.opencodeTokens))" : nil,
            otherCost > 0.05 ? "其他 \(QPFormat.usd(otherCost))" : nil,
        ].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundColor(tokens.tertiaryText)
        }
    }
}
