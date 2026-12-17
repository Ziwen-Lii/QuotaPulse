import SwiftUI

// ============================================================================
// Native macOS Desktop Widget (Apple WidgetKit Proportions — 3 Morphable Sizes)
// Zero permanent clutter buttons; right-click or hover top-right ••• for menu.
// ============================================================================

struct DesktopWidgetRootView: View {
    @ObservedObject var store: QuotaStore
    @Environment(\.colorScheme) private var systemScheme
    @State private var isHovered = false

    private var effectiveDark: Bool {
        if let pref = store.style.preferredColorScheme {
            return pref == .dark
        }
        return systemScheme == .dark
    }

    private var tokens: SurfaceTokens {
        SurfaceTokens(style: store.style, isDark: effectiveDark)
    }

    private var cornerRadius: CGFloat {
        store.widgetLayout == .pill ? 18 : 20
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tokens.canvasOverlay.opacity(store.widgetOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(tokens.outerBorder, lineWidth: 0.75)
                )

            Group {
                switch store.widgetLayout {
                case .pill:
                    pillBody
                case .medium:
                    mediumWidgetBody
                case .large:
                    largeWidgetBody
                }
            }

            // Discreet hover-only quick menu button (never clutters resting state)
            if store.widgetLayout != .pill {
                Button {
                    store.onRequestWidgetContextMenu?()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.secondaryText)
                        .frame(width: 24, height: 18)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.pillFill)
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
                .padding(.trailing, 12)
                .opacity(isHovered ? 0.92 : 0.0)
                .animation(.easeOut(duration: 0.16), value: isHovered)
                .help("右键或点击切换大小、风格与层级")
            }
        }
        .frame(width: store.widgetLayout.size.width, height: store.widgetLayout.size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onHover { isHovered = $0 }
        .preferredColorScheme(store.style.preferredColorScheme)
    }

    // MARK: - 1. Floating Dynamic Capsule (Pill Strip)

    private var pillBody: some View {
        HStack(spacing: 11) {
            let providers = store.visibleProviders
            ForEach(Array(providers.enumerated()), id: \.element.id) { idx, p in
                if idx > 0 {
                    Rectangle()
                        .fill(tokens.hairline)
                        .frame(width: 0.75, height: 14)
                }
                let head = p.headlineWindow
                let val = store.metricValue(head)
                let col = tokens.providerColor(p.id, remaining: head?.remainingPercent)
                HStack(spacing: 6) {
                    Circle()
                        .fill(col)
                        .frame(width: 6, height: 6)
                    Text(p.shortName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.secondaryText)
                        .fixedSize()
                    Text(val.map { "\(Int(round($0)))%" } ?? "--")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(tokens.primaryText)
                        .fixedSize()
                    QuotaProgressBar(
                        fraction: (val ?? 0) / 100.0,
                        paceMarker: nil,
                        fillColor: col,
                        trackColor: tokens.trackFill,
                        markerColor: .clear,
                        height: 4
                    )
                    .frame(width: 28)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 2. Medium Widget (Apple 4x2 Proportion: Live Quotas + Compact GitHub Heatmap)

    private var mediumWidgetBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Compact live meters (1 clean row per provider)
            VStack(spacing: 7) {
                ForEach(store.visibleProviders) { p in
                    let head = p.headlineWindow
                    let val = store.metricValue(head)
                    let col = tokens.providerColor(p.id, remaining: head?.remainingPercent)
                    HStack(spacing: 8) {
                        Circle()
                            .fill(col)
                            .frame(width: 6.5, height: 6.5)

                        Text(p.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(tokens.primaryText)
                            .frame(width: 86, alignment: .leading)
                            .lineLimit(1)

                        QuotaProgressBar(
                            fraction: (val ?? 0) / 100.0,
                            paceMarker: head?.pace?.expectedUsedPercent.map { (store.showRemaining ? (100.0 - $0) : $0) / 100.0 },
                            fillColor: col,
                            trackColor: tokens.trackFill,
                            markerColor: tokens.primaryText.opacity(0.65),
                            height: 4.5
                        )

                        Text(val.map { "\(Int(round($0)))%" } ?? "--")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundColor(tokens.primaryText)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)

            // Compact 17-week GitHub Contribution Heatmap
            GitHubHeatmapView(
                store: store,
                tokens: tokens,
                weeksToShow: 17,
                cellSize: 14,
                cellSpacing: 4,
                compact: true
            )
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 3. Large Widget (Full Live Quotas + Interactive GitHub Heatmap)

    private var largeWidgetBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 8) {
                ForEach(store.visibleProviders) { p in
                    let head = p.headlineWindow
                    let val = store.metricValue(head)
                    let col = tokens.providerColor(p.id, remaining: head?.remainingPercent)
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle()
                                .fill(col)
                                .frame(width: 6.5, height: 6.5)
                            Text(p.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(tokens.primaryText)
                            if let head = head {
                                Text("· \(QPFormat.countdown(head.resetsAt, now: store.nowTick))")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundColor(tokens.tertiaryText)
                            }
                            Spacer()
                            Text(val.map { "\(Int(round($0)))%" } ?? "--")
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                .foregroundColor(tokens.primaryText)
                        }
                        QuotaProgressBar(
                            fraction: (val ?? 0) / 100.0,
                            paceMarker: head?.pace?.expectedUsedPercent.map { (store.showRemaining ? (100.0 - $0) : $0) / 100.0 },
                            fillColor: col,
                            trackColor: tokens.trackFill,
                            markerColor: tokens.primaryText.opacity(0.65),
                            height: 4.5
                        )
                    }
                }
            }

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)

            GitHubHeatmapView(
                store: store,
                tokens: tokens,
                weeksToShow: 17,
                cellSize: 13.5,
                cellSpacing: 3.5,
                compact: false
            )
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
