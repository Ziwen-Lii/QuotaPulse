import SwiftUI

// ============================================================================
// Detached Native macOS Command Center Window (780 x 560, Resizable, Zero Idle RAM)
// Completely released on close; unifies Quotas, Analytics, Agents, MCP & Settings.
// ============================================================================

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
                        Text("AI 指挥中心 · v3.0")
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.tertiaryText)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 36)
                .padding(.bottom, 10)

                ForEach(CommandCenterSection.allCases) { sec in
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
                        VStack(alignment: .leading, spacing: 1) {
                            Text(store.isRefreshing ? "正在同步..." : QPFormat.relativeSync(store.snapshot?.collectedEpochMs, now: store.nowTick))
                                .font(.system(size: 10))
                                .foregroundColor(tokens.tertiaryText)
                            Text("已接入 \(store.visibleProviders.count) 个平台")
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.tertiaryText)
                        }
                        Spacer()
                        QuietIconButton(
                            symbol: "arrow.clockwise",
                            tokens: tokens,
                            active: false,
                            spinning: store.isRefreshing,
                            helpText: "刷新实时额度"
                        ) {
                            store.onRequestRefresh?()
                        }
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

    private var quotaWideView: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let rec = store.snapshot?.recommendation {
                SmartAdvisorBanner(rec: rec, tokens: tokens)
            }

            VStack(spacing: 0) {
                let providers = store.visibleProviders
                ForEach(Array(providers.enumerated()), id: \.element.id) { idx, prov in
                    if idx > 0 {
                        Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, 14)
                    }
                    ProviderRowView(
                        provider: prov,
                        store: store,
                        tokens: tokens,
                        isExpanded: store.expandedProviderID == prov.id
                    ) {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            store.expandedProviderID = (store.expandedProviderID == prov.id) ? nil : prov.id
                        }
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tokens.groupFill)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5))
            )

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
}
