import SwiftUI

// ============================================================================
// Native SwiftUI Cost, Token & Model Efficiency Analytics (ccusage-grade)
// ============================================================================

struct AnalyticsView: View {
    @ObservedObject var store: QuotaStore
    let tokens: SurfaceTokens
    let wide: Bool

    @State private var hoveredDay: DailyTrendItem? = nil

    private var summary: T3Summary? { store.snapshot?.t3Summary }

    var body: some View {
        VStack(alignment: .leading, spacing: wide ? 14 : 10) {
            if let s = summary, s.available {
                // 0. Live Freshness Banner (when T3's summary cache lags behind raw logs)
                freshnessBanner(s)

                // 1. KPI Summary Strip
                kpiGrid(summary: s)

                // 2. 7-Day Stacked Cost Trend Chart
                if let trend = s.dailyTrend, !trend.isEmpty {
                    dailyBarChart(trend: trend)
                }

                // 3. Top Models Leaderboard (7d)
                if let models = s.topModels7d, !models.isEmpty {
                    topModelsCard(models: models)
                }

                // 4. Full Heatmap in Wide Command Center
                if wide {
                    GitHubHeatmapView(
                        store: store,
                        tokens: tokens,
                        weeksToShow: 20,
                        cellSize: 15.5,
                        cellSpacing: 4.5,
                        compact: false
                    )
                    .padding(14)
                    .background(cardSurface)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 22))
                        .foregroundColor(tokens.tertiaryText)
                    Text("等待本地用量统计数据...")
                        .font(.system(size: 12))
                        .foregroundColor(tokens.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(cardSurface)
            }
        }
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(tokens.groupFill)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.hairline, lineWidth: 0.5)
            )
    }

    // MARK: - Freshness Banner

    @ViewBuilder
    private func freshnessBanner(_ s: T3Summary) -> some View {
        let liveCol = tokens.providerColor("opencode", remaining: nil)
        if s.rawAugmented == true {
            let days = s.rawAugmentedDays?.count ?? 0
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(liveCol)
                Text(days > 0 ? "汇总缓存滞后 · 近 \(days) 天已用本机原始日志实时补齐" : "已用本机原始日志实时补齐用量")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 2)
                if s.dataFreshness == "live" {
                    Text("LIVE")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(liveCol)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(liveCol.opacity(0.16)))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(cardSurface)
        } else if s.dataFreshness == "stale" {
            HStack(spacing: 6) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
                Text("用量汇总数据较旧，未找到可补齐的本机原始缓存")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(cardSurface)
        }
    }

    // MARK: - KPI Grid

    private func kpiGrid(summary s: T3Summary) -> some View {
        let cols = wide
            ? [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            : [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

        let eff = s.cacheEfficiency7d ?? {
            let g = s.last7d.costUsd + s.last7d.cacheSavingsUsd
            return g > 0 ? (s.last7d.cacheSavingsUsd / g) * 100.0 : 0.0
        }()

        return LazyVGrid(columns: cols, spacing: wide ? 10 : 8) {
            kpiCard(
                title: "今日消耗",
                value: QPFormat.usd(s.today.costUsd),
                sub: "\(QPFormat.tokens(s.today.tokens)) tok · \(s.today.sessions ?? 0) 会话",
                accent: tokens.providerColor("antigravity", remaining: nil)
            )
            kpiCard(
                title: "近 7 日",
                value: QPFormat.usd(s.last7d.costUsd),
                sub: "\(QPFormat.tokens(s.last7d.tokens)) tok",
                accent: tokens.providerColor("codex", remaining: nil)
            )
            kpiCard(
                title: "7 日缓存节省",
                value: QPFormat.usd(s.last7d.cacheSavingsUsd),
                sub: String(format: "缓存省费率 %.1f%%", eff),
                accent: tokens.providerColor("opencode", remaining: nil)
            )
            if let m30 = s.last30d {
                kpiCard(
                    title: "近 30 日",
                    value: QPFormat.usd(m30.costUsd),
                    sub: "\(QPFormat.tokens(m30.tokens)) tok · 连续 \(s.heatmap?.currentStreak ?? 0)天",
                    accent: tokens.primaryText
                )
            } else {
                kpiCard(
                    title: "活跃连击",
                    value: "\(s.heatmap?.currentStreak ?? 0) 天",
                    sub: "累计活跃 \(s.heatmap?.activeDays ?? 0) 天",
                    accent: tokens.primaryText
                )
            }
        }
    }

    private func kpiCard(title: String, value: String, sub: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(accent).frame(width: 5.5, height: 5.5)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.secondaryText)
            }
            Text(value)
                .font(.system(size: wide ? 17 : 15, weight: .semibold).monospacedDigit())
                .foregroundColor(tokens.primaryText)
            Text(sub)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundColor(tokens.tertiaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(cardSurface)
    }

    // MARK: - 7-Day Stacked Cost Bar Chart

    private func dailyBarChart(trend: [DailyTrendItem]) -> some View {
        let maxCost = max(1.0, trend.map(\.costUsd).max() ?? 1.0)
        let agyCol = tokens.providerColor("antigravity", remaining: nil)
        let cdxCol = tokens.providerColor("codex", remaining: nil)
        let ocCol = tokens.providerColor("opencode", remaining: nil)
        let otherCol = tokens.secondaryText.opacity(0.55)
        let hasOther = trend.contains { max(0, $0.costUsd - $0.antigravity - $0.codex - $0.opencode) > 0.05 }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("近 7 日消费趋势")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(tokens.primaryText)

                Spacer()

                if let d = hoveredDay {
                    Text("\(QPFormat.shortDate(d.day)) · \(QPFormat.usd(d.costUsd)) (\(QPFormat.tokens(d.tokens)))")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundColor(tokens.primaryText)
                } else {
                    HStack(spacing: 8) {
                        legendDot("AGY", color: agyCol)
                        legendDot("Codex", color: cdxCol)
                        legendDot("OC", color: ocCol)
                        if hasOther {
                            legendDot("其他", color: otherCol)
                        }
                    }
                }
            }
            .frame(height: 15)

            HStack(alignment: .bottom, spacing: wide ? 14 : 8) {
                ForEach(trend) { item in
                    let isHov = hoveredDay == item
                    let totalFrac = max(0.0, min(1.0, item.costUsd / maxCost))
                    let barH: CGFloat = wide ? 86 : 68
                    let hTotal = max(item.costUsd > 0 ? 4 : 2, barH * totalFrac)
                    let otherCost = max(0, item.costUsd - item.antigravity - item.codex - item.opencode)
                    let sumSplit = max(0.0001, item.antigravity + item.codex + item.opencode + otherCost)
                    let hAgy = item.costUsd > 0 ? hTotal * (item.antigravity / sumSplit) : 0
                    let hCdx = item.costUsd > 0 ? hTotal * (item.codex / sumSplit) : 0
                    let hOc = item.costUsd > 0 ? hTotal * (item.opencode / sumSplit) : 0
                    let hOther = item.costUsd > 0 ? max(0, hTotal - hAgy - hCdx - hOc) : 0

                    VStack(spacing: 4) {
                        Text(item.costUsd >= 1 ? QPFormat.usd(item.costUsd) : "")
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundColor(isHov ? tokens.primaryText : tokens.tertiaryText)
                            .frame(height: 11)

                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(tokens.trackFill.opacity(0.6))
                                .frame(height: barH)

                            if item.costUsd > 0 {
                                VStack(spacing: 0.5) {
                                    if hOther > 0.5 { Rectangle().fill(otherCol).frame(height: hOther) }
                                    if hOc > 0.5 { Rectangle().fill(ocCol).frame(height: hOc) }
                                    if hCdx > 0.5 { Rectangle().fill(cdxCol).frame(height: hCdx) }
                                    if hAgy > 0.5 { Rectangle().fill(agyCol).frame(height: hAgy) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                        .strokeBorder(isHov ? tokens.primaryText.opacity(0.65) : Color.clear, lineWidth: 1)
                                )
                            }
                        }

                        Text(shortDayNum(item.day))
                            .font(.system(size: 9.5, weight: isHov ? .semibold : .regular).monospacedDigit())
                            .foregroundColor(isHov ? tokens.primaryText : tokens.tertiaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            hoveredDay = item
                        } else if hoveredDay == item {
                            hoveredDay = nil
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(cardSurface)
    }

    // MARK: - Top Models Leaderboard

    private func topModelsCard(models: [TopModel7d]) -> some View {
        let shown = Array(models.prefix(wide ? 8 : 5))
        let maxCost = max(0.01, shown.map(\.costUsd).max() ?? 1.0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("近 7 日主力模型排行")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(tokens.primaryText)
                Spacer()
                Text("按等效费用排序")
                    .font(.system(size: 10))
                    .foregroundColor(tokens.tertiaryText)
            }

            VStack(spacing: 7) {
                ForEach(shown) { m in
                    let col = tokens.providerColor(m.provider, remaining: nil)
                    let frac = max(0.04, min(1.0, m.costUsd / maxCost))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(shortProviderTag(m.provider))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(col)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(col.opacity(0.16)))

                            Text(cleanModelName(m.model))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(tokens.primaryText)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            Text(QPFormat.tokens(m.tokens))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)

                            Text(QPFormat.usd(m.costUsd))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundColor(tokens.primaryText)
                                .frame(width: 44, alignment: .trailing)
                        }

                        QuotaProgressBar(
                            fraction: frac,
                            paceMarker: nil,
                            fillColor: col.opacity(0.88),
                            trackColor: tokens.trackFill,
                            markerColor: .clear,
                            height: 3.5
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(cardSurface)
    }

    private func legendDot(_ label: String, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 9.5))
                .foregroundColor(tokens.tertiaryText)
        }
    }

    private func shortDayNum(_ ymd: String) -> String {
        let p = ymd.split(separator: "-")
        guard p.count == 3 else { return ymd }
        return "\(Int(p[1]) ?? 0)/\(Int(p[2]) ?? 0)"
    }

    private func shortProviderTag(_ id: String) -> String {
        switch id {
        case "antigravity": return "AGY"
        case "codex": return "CDX"
        case "opencode": return "OC"
        case "claude": return "CLD"
        default: return id.prefix(3).uppercased()
        }
    }

    private func cleanModelName(_ m: String) -> String {
        m.replacingOccurrences(of: "opencode-go/", with: "")
            .replacingOccurrences(of: "antigravity-", with: "")
    }
}
