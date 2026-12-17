import AppKit
import SwiftUI

// ============================================================================
// Native NSMenu-backed Picker Button (crisp checkmarks, reliable in popovers,
// and renders properly inside headless ImageRenderer snapshots — unlike
// SwiftUI's `Menu` which degrades to a placeholder glyph when offscreen)
// ============================================================================

final class QPMenuAnchorBox {
    weak var view: NSView?
}

struct QPMenuAnchorView: NSViewRepresentable {
    let box: QPMenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        box.view = v
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

final class QPMenuTarget: NSObject {
    var handlers: [() -> Void] = []

    @objc func fire(_ sender: NSMenuItem) {
        let idx = sender.tag
        if idx >= 0 && idx < handlers.count {
            handlers[idx]()
        }
    }
}

struct NativeMenuButton<Label: View>: View {
    let items: [(title: String, checked: Bool, action: () -> Void)]
    @ViewBuilder let label: () -> Label

    @State private var anchor = QPMenuAnchorBox()
    @State private var target = QPMenuTarget()

    var body: some View {
        Button(action: showMenu) {
            label()
        }
        .buttonStyle(.plain)
        .background(
            QPMenuAnchorView(box: anchor)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
        )
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        target.handlers = items.map { $0.action }
        for (idx, item) in items.enumerated() {
            let mi = NSMenuItem(title: item.title, action: #selector(QPMenuTarget.fire(_:)), keyEquivalent: "")
            mi.target = target
            mi.tag = idx
            mi.state = item.checked ? .on : .off
            mi.isEnabled = true
            menu.addItem(mi)
        }
        if let ev = NSApp.currentEvent, ev.type == .leftMouseUp || ev.type == .leftMouseDown {
            NSMenu.popUpContextMenu(menu, with: ev, for: view)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
        }
    }
}

// ============================================================================
// Multi-Agent Config, Profile Switcher, MCP & Skills Hub (Surpassing CC-Switch)
// ============================================================================

struct AgentHubView: View {
    @ObservedObject var store: QuotaStore
    let tokens: SurfaceTokens
    let wide: Bool
    var showOnlyMcpSkills: Bool = false

    @State private var expandedAgentID: String? = "codex"
    @State private var searchText: String = ""
    @State private var subSection: Int = 0 // 0=Agents, 1=MCP, 2=Skills (popover only)
    @State private var skillSourceFilter: String = "全部"

    private var hub: AgentHubSnapshot? { store.agentHub }

    var body: some View {
        VStack(alignment: .leading, spacing: wide ? 12 : 9) {
            if showOnlyMcpSkills {
                mcpAndSkillsWideBody
            } else if wide {
                agentsWideBody
            } else {
                popoverCompactBody
            }
        }
        .onAppear {
            if store.agentHub == nil && !store.isScanningAgents {
                store.onRequestScanAgents?(false)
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

    // MARK: - Compact Popover Layout (Clean 3-pill sub-switch)

    private var popoverCompactBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    subTabBtn("配置", idx: 0)
                    subTabBtn("MCP (\(hub?.mcpServers.count ?? 0))", idx: 1)
                    subTabBtn("Skills (\(hub?.skillCounts.total ?? 0))", idx: 2)
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tokens.pillFill))

                Spacer()

                Button {
                    store.onRequestScanAgents?(true)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10))
                        Text(store.isScanningAgents ? "检测中" : "测速")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(tokens.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tokens.pillFill))
                }
                .buttonStyle(.plain)
                .help("重新扫描本地 Agent 配置并探测端口延迟")
            }

            if let hub = hub {
                if subSection == 0 {
                    VStack(spacing: 0) {
                        ForEach(Array(hub.agents.enumerated()), id: \.element.id) { idx, ag in
                            if idx > 0 {
                                Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, 12)
                            }
                            agentRow(ag)
                        }
                    }
                    .background(cardSurface)

                    // Compact Local Tunnels Strip
                    let activeTunnels = hub.tunnels.filter { $0.port != nil || $0.running }
                    if !activeTunnels.isEmpty {
                        tunnelsStrip(activeTunnels)
                    }
                } else if subSection == 1 {
                    mcpListView(hub.mcpServers, maxHeight: 310)
                } else {
                    skillsListView(hub.skills, maxHeight: 310)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在扫描 Codex / Claude / T3 / OpenCode 配置...")
                        .font(.system(size: 11.5))
                        .foregroundColor(tokens.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(cardSurface)
            }
        }
    }

    // MARK: - Wide Command Center: Agents & Tunnels

    private var agentsWideBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("多 Agent 配置中心")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(tokens.primaryText)
                        if let sp = hub?.systemProxy, !sp.isEmpty {
                            Text("系统代理 \(sp)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundColor(tokens.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(tokens.pillFill))
                        }
                    }
                    Text("热切换 Codex / Claude 模型与 CC-Switch 线路，管理全平台 MCP、Skills 与本地隧道，自动备份原子写入")
                        .font(.system(size: 11))
                        .foregroundColor(tokens.secondaryText)
                }
                Spacer()
                Button {
                    store.onRequestScanAgents?(true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.horizontal.circle")
                            .font(.system(size: 11.5))
                        Text(store.isScanningAgents ? "扫描与测速中..." : "重新扫描并测速")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(tokens.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.pillFill))
                }
                .buttonStyle(.plain)
            }

            if let hub = hub {
                VStack(spacing: 0) {
                    ForEach(Array(hub.agents.enumerated()), id: \.element.id) { idx, ag in
                        if idx > 0 {
                            Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, 14)
                        }
                        agentRow(ag, alwaysShowInlineControls: true)
                    }
                }
                .background(cardSurface)

                if !hub.tunnels.isEmpty {
                    tunnelsGrid(hub.tunnels)
                }
            } else {
                ProgressView("正在读取本地 Agent 配置...").padding(24)
            }
        }
    }

    // MARK: - Wide Command Center: Unified MCP & Skills

    private var mcpAndSkillsWideBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MCP 服务与 Skills 资产总览")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(tokens.primaryText)
                    if let sc = hub?.skillCounts {
                        Text("共发现 \(hub?.mcpServers.count ?? 0) 个 MCP 服务 · \(sc.total) 个 Skills（Shared \(sc.shared) / Codex \(sc.codex) / Claude \(sc.claude) / OC \(sc.opencode)）")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.secondaryText)
                    }
                }
                Spacer()
                if !QuotaStore.isPreviewing {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.tertiaryText)
                        TextField("筛选 MCP 或 Skill...", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .frame(width: 160)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.pillFill))
                }
            }

            if let hub = hub {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("MCP Servers")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(tokens.secondaryText)
                        mcpListView(hub.mcpServers, maxHeight: 410)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Installed Skills")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(tokens.secondaryText)
                        skillsListView(hub.skills, maxHeight: 410)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                ProgressView("正在索引 MCP 与 Skills...").padding(24)
            }
        }
    }

    // MARK: - Single Agent Row with Safe Inline Switchers

    private func agentRow(_ ag: AgentInfo, alwaysShowInlineControls: Bool = false) -> some View {
        let expanded = alwaysShowInlineControls || expandedAgentID == ag.id
        let dotColor = endpointColor(ag.endpointStatus, installed: ag.installed)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if !alwaysShowInlineControls {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                        expandedAgentID = (expandedAgentID == ag.id) ? nil : ag.id
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(ag.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(tokens.primaryText)

                            if let eff = ag.reasoningEffort, !eff.isEmpty {
                                Text(eff.uppercased())
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(tokens.providerColor("codex", remaining: nil))
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(tokens.providerColor("codex", remaining: nil).opacity(0.16)))
                            }

                            if ag.endpointStatus == "offline" {
                                Text("本地代理离线")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                            } else if ag.endpointStatus == "timeout" {
                                Text("直连超时")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundColor(tokens.secondaryText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(tokens.pillFill))
                            } else if let ms = ag.latencyMs {
                                Text(ag.viaProxy == true ? "\(ms)ms · 代理" : "\(ms)ms")
                                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                                    .foregroundColor(.green)
                            }
                        }

                        HStack(spacing: 6) {
                            if let m = ag.activeModel, !m.isEmpty {
                                Text(m)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(tokens.secondaryText)
                                    .lineLimit(1)
                            }
                            if let ep = ag.endpoint {
                                Text("· \(shortHost(ep))")
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.tertiaryText)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        if ag.mcpCount > 0 {
                            miniPill("MCP \(ag.mcpCount)")
                        }
                        if ag.skillCount > 0 && wide {
                            miniPill("Skills \(ag.skillCount)")
                        }
                        if !alwaysShowInlineControls {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(tokens.tertiaryText)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    // Codex inline controls: Reasoning Effort + Model Switcher
                    if ag.id == "codex" {
                        HStack(spacing: 6) {
                            Text("推理强度")
                                .font(.system(size: 10.5))
                                .foregroundColor(tokens.secondaryText)
                            Spacer()
                            HStack(spacing: 2) {
                                ForEach(ag.effortChoices, id: \.self) { eff in
                                    let active = ag.reasoningEffort?.lowercased() == eff
                                    Button {
                                        store.onSetCodexEffort?(eff)
                                    } label: {
                                        Text(eff == "medium" ? "med" : eff)
                                            .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                                            .foregroundColor(active ? tokens.primaryText : tokens.secondaryText)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(active ? tokens.pillActiveFill : Color.clear))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tokens.pillFill))
                        }

                        HStack(spacing: 6) {
                            Text("默认模型")
                                .font(.system(size: 10.5))
                                .foregroundColor(tokens.secondaryText)
                            Spacer()
                            NativeMenuButton(items: ag.modelChoices.map { mdl in
                                (title: mdl, checked: ag.activeModel == mdl, action: { store.onSetCodexModel?(mdl) })
                            }) {
                                HStack(spacing: 4) {
                                    Text(ag.activeModel ?? "选择模型")
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 8.5))
                                }
                                .foregroundColor(tokens.primaryText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tokens.pillFill))
                            }
                        }

                        if !ag.profiles.isEmpty {
                            HStack(spacing: 6) {
                                Text("CC-Switch 线路")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(tokens.secondaryText)
                                Spacer()
                                NativeMenuButton(items: ag.profiles.map { prof in
                                    let hostSub = prof.host.map { " (\($0.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")))" } ?? ""
                                    return (title: "\(prof.name)\(hostSub)", checked: prof.isCurrent, action: { store.onApplyCodexProfile?(prof.id) })
                                }) {
                                    HStack(spacing: 4) {
                                        Text(ag.providerLabel ?? "选择配置档")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.system(size: 8.5))
                                    }
                                    .foregroundColor(tokens.primaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tokens.pillFill))
                                }
                            }
                        }
                    }

                    // Claude Code inline controls: CC-Switch Profile + Model Switcher
                    if ag.id == "claude" {
                        if !ag.profiles.isEmpty {
                            HStack(spacing: 6) {
                                Text("CC-Switch 线路")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(tokens.secondaryText)
                                Spacer()
                                NativeMenuButton(items: ag.profiles.map { prof in
                                    let hostSub = prof.host.map { " (\($0.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")))" } ?? ""
                                    return (title: "\(prof.name)\(hostSub)", checked: prof.isCurrent, action: { store.onApplyClaudeProfile?(prof.id) })
                                }) {
                                    HStack(spacing: 4) {
                                        Text(ag.providerLabel ?? "切换配置档")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.system(size: 8.5))
                                    }
                                    .foregroundColor(tokens.primaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tokens.pillFill))
                                }
                            }
                        }

                        if !ag.modelChoices.isEmpty {
                            HStack(spacing: 6) {
                                Text("默认模型")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(tokens.secondaryText)
                                Spacer()
                                NativeMenuButton(items: ag.modelChoices.map { mdl in
                                    (title: mdl, checked: ag.activeModel == mdl, action: { store.onSetClaudeModel?(mdl) })
                                }) {
                                    HStack(spacing: 4) {
                                        Text(ag.activeModel ?? "选择模型")
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.system(size: 8.5))
                                    }
                                    .foregroundColor(tokens.primaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tokens.pillFill))
                                }
                            }
                        }
                    }

                    // Footer quick file actions
                    HStack(spacing: 8) {
                        if let pl = ag.providerLabel, ag.id == "t3code" || ag.id == "opencode" {
                            Text(pl)
                                .font(.system(size: 10))
                                .foregroundColor(tokens.tertiaryText)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let cfg = ag.configPath {
                            Button {
                                store.onOpenPath?(cfg, false)
                            } label: {
                                Label("编辑配置", systemImage: "doc.text")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(tokens.secondaryText)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(tokens.pillFill))
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.onOpenPath?(cfg, true)
                            } label: {
                                Image(systemName: "folder")
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.secondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(tokens.pillFill))
                            }
                            .buttonStyle(.plain)
                            .help("在 Finder 中定位")
                        }
                    }
                }
                .padding(.horizontal, 13)
                .padding(.bottom, 10)
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Unified MCP List

    @ViewBuilder
    private func listContainer<Content: View>(maxHeight: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        if QuotaStore.isPreviewing {
            // Headless ImageRenderer does not rasterize ScrollView contents reliably
            content()
                .background(cardSurface)
        } else {
            ScrollView { content() }
                .frame(maxHeight: maxHeight)
                .background(cardSurface)
        }
    }

    private func mcpListView(_ items: [UnifiedMCPServer], maxHeight: CGFloat) -> some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? items : items.filter {
            $0.name.lowercased().contains(q) || $0.target.lowercased().contains(q) || $0.agents.joined(separator: " ").lowercased().contains(q)
        }

        return listContainer(maxHeight: maxHeight) {
            VStack(spacing: 0) {
                ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, mcp in
                    if idx > 0 {
                        Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, 12)
                    }
                    HStack(spacing: 8) {
                        Circle()
                            .fill(mcp.enabled ? Color.green : tokens.tertiaryText.opacity(0.45))
                            .frame(width: 6, height: 6)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(mcp.name)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(tokens.primaryText)
                                    .lineLimit(1)
                                Text(mcp.transport)
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundColor(tokens.tertiaryText)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(tokens.pillFill))
                            }
                            if !mcp.target.isEmpty {
                                Text(mcp.target)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.tertiaryText)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)

                        let states = mcp.agentStates ?? mcp.agents.map {
                            MCPAgentState(agent: $0, enabled: mcp.enabled, toggleable: $0 == "OpenCode" && mcp.opencodeToggleable)
                        }
                        HStack(spacing: 4) {
                            if states.count == 1, let st = states.first {
                                miniPill(st.agent)
                                if st.toggleable && !QuotaStore.isPreviewing {
                                    Toggle("", isOn: Binding(
                                        get: { st.enabled },
                                        set: { store.onToggleMCP?(st.agent, mcp.name, $0) }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .help("切换 \(st.agent) 中该 MCP 的启用状态")
                                }
                            } else {
                                ForEach(states) { st in
                                    if st.toggleable && !QuotaStore.isPreviewing {
                                        Button {
                                            store.onToggleMCP?(st.agent, mcp.name, !st.enabled)
                                        } label: {
                                            HStack(spacing: 3) {
                                                Circle()
                                                    .fill(st.enabled ? Color.green : tokens.tertiaryText.opacity(0.4))
                                                    .frame(width: 4.5, height: 4.5)
                                                Text(st.agent)
                                                    .font(.system(size: 9, weight: .medium))
                                                    .foregroundColor(st.enabled ? tokens.primaryText : tokens.tertiaryText)
                                            }
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(st.enabled ? tokens.pillActiveFill : tokens.pillFill))
                                        }
                                        .buttonStyle(.plain)
                                        .help("点击切换 \(st.agent) 中的 \(mcp.name)")
                                    } else {
                                        miniPill(st.agent)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: - Unified Skills List

    private func skillsListView(_ skills: [SkillEntry], maxHeight: CGFloat) -> some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = skills.filter { sk in
            let srcMatch = skillSourceFilter == "全部" || sk.source.lowercased() == skillSourceFilter.lowercased()
            let txtMatch = q.isEmpty || sk.name.lowercased().contains(q) || sk.description.lowercased().contains(q) || sk.source.lowercased().contains(q)
            return srcMatch && txtMatch
        }
        let cap = QuotaStore.isPreviewing ? 16 : 80

        return VStack(spacing: 6) {
            if !QuotaStore.isPreviewing {
                HStack(spacing: 4) {
                    ForEach(["全部", "Shared", "Codex", "Claude", "OpenCode"], id: \.self) { src in
                        let active = skillSourceFilter == src
                        Button {
                            skillSourceFilter = src
                        } label: {
                            Text(src == "OpenCode" ? "OC" : src)
                                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                                .foregroundColor(active ? tokens.primaryText : tokens.secondaryText)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2.5)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(active ? tokens.pillActiveFill : tokens.pillFill.opacity(0.65)))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }

            if !wide && !QuotaStore.isPreviewing {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundColor(tokens.tertiaryText)
                    TextField("搜索 \(filtered.count) 个本地 Skills...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.pillFill))
            }

            listContainer(maxHeight: maxHeight) {
                VStack(spacing: 0) {
                    ForEach(Array(filtered.prefix(cap).enumerated()), id: \.element.id) { idx, sk in
                        if idx > 0 {
                            Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.leading, 12)
                        }
                        Button {
                            store.onOpenPath?(sk.skillFile, false)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(sk.name)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(tokens.primaryText)
                                            .lineLimit(1)
                                        miniPill(sk.source)
                                    }
                                    if !sk.description.isEmpty {
                                        Text(sk.description)
                                            .font(.system(size: 9.5))
                                            .foregroundColor(tokens.tertiaryText)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.tertiaryText)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Local Proxy & Tunnel Monitor

    private func tunnelsStrip(_ tunnels: [TunnelService]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本地代理 / 守护服务")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(tokens.tertiaryText)
                .padding(.horizontal, 2)

            VStack(spacing: 5) {
                ForEach(tunnels.prefix(4)) { t in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(t.running ? Color.green : tokens.tertiaryText.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(t.shortName)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(tokens.primaryText)
                            .lineLimit(1)
                        if let port = t.port {
                            Text(":\(String(port))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(tokens.tertiaryText)
                        }
                        Spacer()
                        Text(t.running ? "运行中" : "未启动")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(t.running ? .green : tokens.tertiaryText)
                        if !t.label.lowercased().contains("quotapulse") && !QuotaStore.isPreviewing {
                            Button {
                                store.onControlTunnel?(t.label, t.running ? "stop" : "start")
                            } label: {
                                Image(systemName: t.running ? "stop.fill" : "play.fill")
                                    .font(.system(size: 8))
                                    .foregroundColor(tokens.secondaryText)
                                    .frame(width: 18, height: 18)
                                    .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(tokens.pillFill))
                            }
                            .buttonStyle(.plain)
                            .help(t.running ? "停止服务" : "启动服务")
                        }
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(cardSurface)
        }
    }

    private func tunnelsGrid(_ tunnels: [TunnelService]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("本地 AI 代理与 LaunchAgents")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(tokens.secondaryText)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(tunnels) { t in
                    HStack(spacing: 7) {
                        Circle()
                            .fill(t.running ? Color.green : tokens.tertiaryText.opacity(0.4))
                            .frame(width: 6.5, height: 6.5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.shortName)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(tokens.primaryText)
                                .lineLimit(1)
                            Text(t.port.map { "127.0.0.1:\(String($0))" } ?? (t.pid.map { "PID \(String($0))" } ?? "LaunchAgent"))
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundColor(tokens.tertiaryText)
                        }
                        Spacer()
                        Text(t.running ? "UP" : "OFF")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(t.running ? .green : tokens.tertiaryText)
                        if !t.label.lowercased().contains("quotapulse") && !QuotaStore.isPreviewing {
                            Button {
                                store.onControlTunnel?(t.label, t.running ? "stop" : "start")
                            } label: {
                                Image(systemName: t.running ? "stop.fill" : "play.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(tokens.secondaryText)
                                    .frame(width: 20, height: 20)
                                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tokens.pillFill))
                            }
                            .buttonStyle(.plain)
                            .help(t.running ? "停止 \(t.shortName)" : "启动 \(t.shortName)")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(cardSurface)
                }
            }
        }
    }

    // MARK: - Helpers

    private func subTabBtn(_ title: String, idx: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) { subSection = idx }
        } label: {
            Text(title)
                .font(.system(size: 10, weight: subSection == idx ? .semibold : .regular))
                .foregroundColor(subSection == idx ? tokens.primaryText : tokens.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(subSection == idx ? tokens.pillActiveFill : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private func miniPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundColor(tokens.secondaryText)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(tokens.pillFill))
    }

    private func endpointColor(_ status: String, installed: Bool) -> Color {
        if !installed { return tokens.tertiaryText }
        switch status {
        case "online": return .green
        case "offline": return .orange
        default: return tokens.providerColor("antigravity", remaining: nil)
        }
    }

    private func shortHost(_ url: String) -> String {
        url.replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }
}
