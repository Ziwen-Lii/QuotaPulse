import Cocoa
import SwiftUI
import UserNotifications

// ============================================================================
// Borderless Floating Desktop Panel with Native Right-Click Context Menu
// ============================================================================

final class DesktopWidgetPanel: NSPanel {
    var onRightClick: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func rightMouseDown(with event: NSEvent) {
        if let handler = onRightClick {
            handler(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

// ============================================================================
// Main Native AppKit + SwiftUI App Delegate
// ============================================================================

final class QuotaPulseAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let store = QuotaStore()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var popoverHost: NSHostingController<PopoverRootView>?

    private var widgetPanel: DesktopWidgetPanel?
    private var widgetVisual: NSVisualEffectView?
    private var widgetHost: NSHostingView<DesktopWidgetRootView>?

    private var commandCenterWindow: NSWindow?
    private var commandCenterHost: NSHostingController<CommandCenterRootView>?

    private var refreshTimer: Timer?
    private var tickTimer: Timer?
    private var wakeDebounceWork: DispatchWorkItem?
    private var extraProvidersDebounce: DispatchWorkItem?
    private var lastCollectedEpochMs: Double = 0
    private var lastAutoResetRefreshAt: Date = .distantPast
    private var isSystemAsleep: Bool = false
    private var pendingRefreshAfterCurrent: Bool = false
    private var pendingRefreshUserInitiated: Bool = false
    private var lastMenuBarSignature: String = ""

    private let collectorLock = NSLock()
    private var activeCollectorProcess: Process?
    private var notifiedAlertKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "qp2.notifiedAlerts") ?? [])
    private var notificationsAuthorized: Bool = false

    private var resourcesRoot: URL {
        if let res = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: res.appendingPathComponent("collector/quota_collector.py").path) {
            return res
        }
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        return exeDir.deletingLastPathComponent()
    }

    private var collectorScriptPath: String {
        resourcesRoot.appendingPathComponent("collector/quota_collector.py").path
    }

    private var agentHubScriptPath: String {
        resourcesRoot.appendingPathComponent("collector/agent_hub.py").path
    }

    private var cacheFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/quotapulse/latest.json")
    }

    private var agentsCacheFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/quotapulse/agents.json")
    }

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Optional headless preview-render mode for automated Retina visual QA
        if let idx = CommandLine.arguments.firstIndex(of: "--render-preview"),
           idx + 1 < CommandLine.arguments.count {
            let outDir = CommandLine.arguments[idx + 1]
            loadCachedSnapshot()
            renderVerificationPreviews(to: outDir)
            NSApp.terminate(nil)
            return
        }

        // Single-instance replacement (tie-break by launchDate + PID to prevent simultaneous mutual-kill)
        let me = NSRunningApplication.current
        let myLaunch = me.launchDate ?? Date()
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "local.t3.quotapulse")
            .filter { $0 != me && !$0.isTerminated }
        for app in others {
            let otherLaunch = app.launchDate ?? .distantPast
            let dt = myLaunch.timeIntervalSince(otherLaunch)
            if dt > 0.5 || (abs(dt) <= 0.5 && me.processIdentifier > app.processIdentifier) {
                app.terminate()
            } else {
                NSApp.terminate(nil)
                return
            }
        }

        NSApp.setActivationPolicy(.accessory)

        wireStoreCallbacks()
        setupStatusItem()
        setupPopover()
        loadCachedSnapshot()
        renderMenuBar()

        if store.widgetVisible {
            syncDesktopWidget()
        }

        triggerRefreshIfStale(maxAgeSec: 25, userInitiated: false)
        rescheduleRefreshTimer()
        updateTickTimerState()
        requestNotificationPermissionIfNeeded()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleSystemThemeChange),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(handleSystemSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleSystemSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleSystemWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleSystemWake), name: NSWorkspace.didWakeNotification, object: nil)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        wakeDebounceWork?.cancel()
        extraProvidersDebounce?.cancel()
        refreshTimer?.invalidate()
        tickTimer?.invalidate()
        terminateActiveCollector()
    }

    @objc private func handleSystemThemeChange() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.renderMenuBar()
            self?.applyVisualMaterial()
        }
    }

    @objc private func handleSystemSleep() {
        isSystemAsleep = true
        wakeDebounceWork?.cancel()
        extraProvidersDebounce?.cancel()
        refreshTimer?.invalidate()
        refreshTimer = nil
        tickTimer?.invalidate()
        tickTimer = nil
    }

    @objc private func handleSystemWake() {
        isSystemAsleep = false
        rescheduleRefreshTimer()
        updateTickTimerState()
        wakeDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.triggerRefreshIfStale(maxAgeSec: 45, userInitiated: false)
        }
        wakeDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    @objc private func handleScreenParametersChanged() {
        guard let panel = widgetPanel, store.widgetVisible else { return }
        let safeOrigin = clampedWidgetOrigin(panel.frame.origin, size: panel.frame.size)
        if safeOrigin != panel.frame.origin {
            panel.setFrameOrigin(safeOrigin)
            store.savedWidgetOrigin = safeOrigin
        }
    }

    private func updateTickTimerState() {
        let hasOpenWindow = commandCenterWindow?.isVisible == true
        let needsTick = !isSystemAsleep && (store.isPopoverOpen || hasOpenWindow || (store.widgetVisible && store.widgetLayout == .large))
        if needsTick {
            if tickTimer == nil {
                let t = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.store.nowTick = Date()
                    self.checkWindowResetAutoRefresh()
                }
                t.tolerance = 5.0
                tickTimer = t
            }
        } else {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    private func wireStoreCallbacks() {
        store.onAppearanceChanged = { [weak self] in
            self?.applyVisualMaterial()
            self?.renderMenuBar()
        }
        store.onMenuBarChanged = { [weak self] in
            self?.renderMenuBar()
        }
        store.onWidgetChanged = { [weak self] in
            self?.syncDesktopWidget()
            self?.updateTickTimerState()
        }
        store.onScheduleChanged = { [weak self] in
            self?.rescheduleRefreshTimer()
        }
        store.onLaunchAtLoginChanged = { [weak self] enabled in
            self?.setLaunchAtLogin(enabled)
        }
        store.onExtraProvidersChanged = { [weak self] in
            guard let self = self else { return }
            self.renderMenuBar()
            self.syncDesktopWidgetIfVisible()
            self.extraProvidersDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.triggerLiveRefresh(userInitiated: true)
            }
            self.extraProvidersDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
        store.onRequestRefresh = { [weak self] in
            self?.triggerLiveRefresh(userInitiated: true)
        }
        store.onRequestQuit = {
            NSApp.terminate(nil)
        }
        store.onRequestWidgetContextMenu = { [weak self] in
            guard let self = self, let panel = self.widgetPanel else { return }
            let menu = self.buildNativeContextMenu()
            let loc = panel.mouseLocationOutsideOfEventStream
            if let contentView = panel.contentView {
                menu.popUp(positioning: nil, at: loc, in: contentView)
            }
        }
        store.onRequestResetWidgetPosition = { [weak self] in
            self?.resetWidgetPosition()
        }
        store.onRequestCopySummary = { [weak self] in
            self?.copyQuotaSummaryToClipboard()
        }
        store.onRequestOpenCommandCenter = { [weak self] section in
            self?.openCommandCenter(section: section)
        }
        store.onRequestOpenPopover = { [weak self] in
            guard let self = self, let btn = self.statusItem?.button else { return }
            if self.popover?.isShown != true {
                self.togglePopover(btn)
            }
        }
        store.onRequestScanAgents = { [weak self] ping in
            self?.scanAgents(ping: ping)
        }
        store.onSetCodexModel = { [weak self] model in
            self?.mutateAgentConfig(args: ["--set-codex-model", model], successMsg: "Codex 模型已切至 \(model)")
        }
        store.onSetCodexEffort = { [weak self] effort in
            self?.mutateAgentConfig(args: ["--set-codex-effort", effort], successMsg: "Codex 推理强度已设为 \(effort)")
        }
        store.onSetClaudeModel = { [weak self] model in
            self?.mutateAgentConfig(args: ["--set-claude-model", model], successMsg: "Claude 模型已切至 \(model)")
        }
        store.onApplyClaudeProfile = { [weak self] pid in
            self?.mutateAgentConfig(args: ["--apply-claude-profile", pid], successMsg: "已切换 Claude Code 配置档")
        }
        store.onApplyCodexProfile = { [weak self] pid in
            self?.mutateAgentConfig(args: ["--apply-codex-profile", pid], successMsg: "已切换 Codex 配置档")
        }
        store.onToggleOpenCodeMCP = { [weak self] name, enabled in
            self?.mutateAgentConfig(args: ["--toggle-opencode-mcp", name, enabled ? "true" : "false"], successMsg: "OpenCode MCP \(name) 已\(enabled ? "启用" : "停用")")
        }
        store.onToggleMCP = { [weak self] agent, name, enabled in
            self?.mutateAgentConfig(args: ["--toggle-mcp", agent, name, enabled ? "true" : "false"], successMsg: "\(agent) MCP \(name) 已\(enabled ? "启用" : "停用")")
        }
        store.onControlTunnel = { [weak self] label, action in
            let verb = action == "stop" ? "停止" : "启动"
            self?.mutateAgentConfig(args: ["--tunnel-action", label, action], successMsg: "已\(verb)本地服务")
        }
        store.onTestNotification = { [weak self] in
            self?.postSystemNotification(
                id: "test.\(Int(Date().timeIntervalSince1970))",
                title: "QuotaPulse 通知测试正常",
                body: "当任意平台低于 ≤\(self?.store.lowQuotaThreshold ?? 15)% 或重置券临期时将及时提醒。"
            )
            self?.store.showToast("已发送测试系统通知")
        }
        store.onOpenPath = { path, reveal in
            let url = URL(fileURLWithPath: path)
            if reveal {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Menu Bar (Monochrome Apple-Native Default!)

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem?.button {
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.toolTip = "QuotaPulse — 左键查看实时额度与热力图，右键打开快捷菜单"
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            if popover?.isShown == true {
                popover?.performClose(sender)
            }
            let menu = buildNativeContextMenu()
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            togglePopover(sender)
        }
    }

    private func isMenuBarDark() -> Bool {
        if let btn = statusItem?.button {
            return btn.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return true
    }

    private func renderMenuBar() {
        guard let btn = statusItem?.button else { return }
        let items = store.visibleMenuSummary
        let dark = isMenuBarDark()
        let valSig = items.map { m -> String in
            let v = store.showRemaining ? m.remainingPercent : m.usedPercent
            let s = v.map { "\(Int(round($0)))" } ?? "--"
            return "\(m.id):\(s)"
        }.joined(separator: ",")
        let sig = "\(store.menuBarFormat.rawValue)|\(store.showRemaining)|\(dark)|\(valSig)"
        if sig == lastMenuBarSignature {
            return
        }
        lastMenuBarSignature = sig

        if store.menuBarFormat == .iconOnly || items.isEmpty {
            btn.title = ""
            btn.image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "QuotaPulse")
            btn.image?.isTemplate = true
            return
        }

        if store.menuBarFormat == .compactText {
            let text = items.map { m -> String in
                let v = store.showRemaining ? m.remainingPercent : m.usedPercent
                let s = v.map { "\(Int(round($0)))%" } ?? "--"
                return "\(m.shortName) \(s)"
            }.joined(separator: " · ")
            btn.image = nil
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            btn.attributedTitle = NSAttributedString(string: text, attributes: [.font: font])
            return
        }

        btn.title = ""
        btn.image = drawMenuBarImage(items: items, monochrome: store.menuBarFormat == .monochrome)
    }

    private func drawMenuBarImage(items: [MenuBarSummaryItem], monochrome: Bool) -> NSImage {
        let dark = isMenuBarDark()
        let fg = monochrome ? NSColor.labelColor : (dark ? NSColor(white: 0.96, alpha: 0.94) : NSColor(white: 0.12, alpha: 0.92))
        let sub = monochrome ? NSColor.labelColor.withAlphaComponent(0.62) : (dark ? NSColor(white: 0.72, alpha: 0.88) : NSColor(white: 0.36, alpha: 0.88))
        let track = monochrome ? NSColor.labelColor.withAlphaComponent(0.22) : (dark ? NSColor(white: 1.0, alpha: 0.22) : NSColor(white: 0.0, alpha: 0.15))

        let gap: CGFloat = 6.0
        let widths: [CGFloat] = items.map { m in
            let tag = QPFormat.menuBarTag(for: m)
            return tag.count > 1 ? 47.0 : 41.0
        }
        let totalW = widths.reduce(0, +) + CGFloat(max(0, items.count - 1)) * gap + 4.0
        let height: CGFloat = 20.0

        let img = NSImage(size: NSSize(width: totalW, height: height), flipped: false) { _ in
            let numFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            let tagFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)

            var x: CGFloat = 2.0
            for (idx, m) in items.enumerated() {
                let raw = self.store.showRemaining ? m.remainingPercent : m.usedPercent
                let pct = max(0, min(100, raw ?? 0))
                let pctStr = raw.map { "\(Int(round($0)))" } ?? "--"
                let tagChar = QPFormat.menuBarTag(for: m)

                // Crisp vertical micro meter bar
                let barRect = NSRect(x: x + 1, y: 4.0, width: 3.2, height: 12.0)
                track.setFill()
                NSBezierPath(roundedRect: barRect, xRadius: 1.6, yRadius: 1.6).fill()

                let fillH = max(2.0, CGFloat(pct / 100.0) * barRect.height)
                let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: barRect.width, height: fillH)
                if monochrome {
                    fg.setFill()
                } else {
                    self.tintedBarNSColor(id: m.id, remaining: m.remainingPercent).setFill()
                }
                NSBezierPath(roundedRect: fillRect, xRadius: 1.6, yRadius: 1.6).fill()

                NSAttributedString(string: tagChar, attributes: [.font: tagFont, .foregroundColor: sub])
                    .draw(at: NSPoint(x: x + 6.5, y: 5.0))
                let numOffsetX: CGFloat = tagChar.count > 1 ? 21.0 : 15.0
                NSAttributedString(string: pctStr, attributes: [.font: numFont, .foregroundColor: fg])
                    .draw(at: NSPoint(x: x + numOffsetX, y: 3.6))

                x += widths[idx] + gap
            }
            return true
        }
        img.isTemplate = monochrome
        return img
    }

    private func tintedBarNSColor(id: String, remaining: Double?) -> NSColor {
        if let r = remaining {
            if r <= 12 { return NSColor(calibratedRed: 0.96, green: 0.34, blue: 0.38, alpha: 1.0) }
            if r <= 25 { return NSColor(calibratedRed: 0.94, green: 0.62, blue: 0.16, alpha: 1.0) }
        }
        switch id {
        case "antigravity": return NSColor(calibratedRed: 0.28, green: 0.74, blue: 0.98, alpha: 1.0)
        case "codex": return NSColor(calibratedRed: 0.56, green: 0.52, blue: 0.99, alpha: 1.0)
        case "opencode": return NSColor(calibratedRed: 0.22, green: 0.81, blue: 0.56, alpha: 1.0)
        case "claude": return NSColor(calibratedRed: 0.93, green: 0.54, blue: 0.32, alpha: 1.0)
        default: return NSColor(calibratedRed: 0.92, green: 0.68, blue: 0.26, alpha: 1.0)
        }
    }

    // MARK: - Native Popover

    private func setupPopover() {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let host = NSHostingController(rootView: PopoverRootView(store: store))
        host.sizingOptions = .preferredContentSize

        popoverHost = host
        pop.contentViewController = host
        popover = pop
        applyVisualMaterial()
    }

    func popoverDidClose(_ notification: Notification) {
        store.isPopoverOpen = false
        updateTickTimerState()
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        guard let pop = popover else { return }
        if pop.isShown {
            pop.performClose(sender)
        } else {
            store.showSettings = false
            store.nowTick = Date()
            store.isPopoverOpen = true
            updateTickTimerState()
            NSApp.activate(ignoringOtherApps: true)
            pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            triggerRefreshIfStale(maxAgeSec: 45, userInitiated: true)
        }
    }

    // MARK: - Detached Command Center Window (Created on demand, freed on close!)

    private func openCommandCenter(section: CommandCenterSection = .quota) {
        popover?.performClose(nil)
        store.commandCenterSection = section
        if section == .agents || section == .mcpSkills {
            if store.agentHub == nil { scanAgents(ping: false) }
        }

        if let win = commandCenterWindow {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            updateTickTimerState()
            return
        }

        let host = NSHostingController(rootView: CommandCenterRootView(store: store))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 610),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "QuotaPulse · AI 指挥中心"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.minSize = NSSize(width: 720, height: 500)
        win.contentViewController = host
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false

        self.commandCenterHost = host
        self.commandCenterWindow = win
        applyVisualMaterial()

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        updateTickTimerState()
    }

    func windowWillClose(_ notification: Notification) {
        if let win = commandCenterWindow, (notification.object as? NSWindow) == win {
            commandCenterWindow = nil
            commandCenterHost = nil
            updateTickTimerState()
        }
    }

    // MARK: - Native Floating Desktop Widget

    private func defaultWidgetOrigin(for size: NSSize) -> NSPoint {
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            return NSPoint(x: vf.maxX - size.width - 20, y: vf.maxY - size.height - 20)
        }
        return NSPoint(x: 920, y: 580)
    }

    private func clampedWidgetOrigin(_ proposed: NSPoint, size: NSSize) -> NSPoint {
        let rect = NSRect(origin: proposed, size: size)
        for screen in NSScreen.screens {
            let vf = screen.visibleFrame
            let inter = vf.intersection(rect)
            if !inter.isNull && inter.width >= min(80, size.width * 0.5) && inter.height >= min(24, size.height * 0.5) {
                let x = max(vf.minX + 6, min(vf.maxX - size.width - 6, proposed.x))
                let y = max(vf.minY + 6, min(vf.maxY - size.height - 6, proposed.y))
                return NSPoint(x: x, y: y)
            }
        }
        return defaultWidgetOrigin(for: size)
    }

    private func currentWidgetSize() -> NSSize {
        let cap = store.widgetLayout == .pill ? 5 : 4
        let count = max(1, min(cap, store.visibleProviders.count))
        return DesktopWidgetRootView.panelSize(for: store.widgetLayout, providerCount: count)
    }

    private func syncDesktopWidgetIfVisible() {
        if store.widgetVisible {
            syncDesktopWidget()
        }
    }

    private func resetWidgetPosition() {
        let size = currentWidgetSize()
        let origin = defaultWidgetOrigin(for: size)
        store.savedWidgetOrigin = origin
        if let panel = widgetPanel {
            panel.setFrameOrigin(origin)
            if !store.widgetVisible {
                store.widgetVisible = true
            }
        }
    }

    private func syncDesktopWidget() {
        if !store.widgetVisible {
            widgetVisual?.state = .inactive
            widgetPanel?.orderOut(nil)
            return
        }

        let targetSize = currentWidgetSize()
        if let panel = widgetPanel {
            widgetVisual?.state = .active
            updateWidgetGeometry(panel: panel, size: targetSize)
            updateWidgetLevel(panel: panel)
            applyVisualMaterial()
            panel.orderFront(nil)
            return
        }

        let rawOrigin = store.savedWidgetOrigin ?? defaultWidgetOrigin(for: targetSize)
        let origin = clampedWidgetOrigin(rawOrigin, size: targetSize)

        let panel = DesktopWidgetPanel(
            contentRect: NSRect(origin: origin, size: targetSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.onRightClick = { [weak self] event in
            guard let self = self, let view = panel.contentView else { return }
            let menu = self.buildNativeContextMenu()
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }

        let visual = NSVisualEffectView(frame: NSRect(origin: .zero, size: targetSize))
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.masksToBounds = true
        visual.autoresizingMask = [.width, .height]

        let host = NSHostingView(rootView: DesktopWidgetRootView(store: store))
        host.frame = visual.bounds
        host.autoresizingMask = [.width, .height]
        visual.addSubview(host)

        panel.contentView = visual
        self.widgetPanel = panel
        self.widgetVisual = visual
        self.widgetHost = host

        applyVisualMaterial()
        updateWidgetLevel(panel: panel)
        panel.orderFront(nil)
    }

    private func updateWidgetGeometry(panel: NSPanel, size: NSSize) {
        var frame = panel.frame
        let topY = frame.maxY
        let rightX = frame.maxX
        frame.size = size
        frame.origin.y = topY - size.height
        frame.origin.x = rightX - size.width
        panel.setFrame(frame, display: true, animate: true)
    }

    private func updateWidgetLevel(panel: NSPanel) {
        if store.widgetAlwaysOnTop {
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            let desktopLevel = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
            panel.level = NSWindow.Level(rawValue: desktopLevel)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        }
    }

    private func applyVisualMaterial() {
        let radius: CGFloat = (store.widgetLayout == .pill) ? 18 : 20
        widgetVisual?.layer?.cornerRadius = radius

        switch store.style {
        case .liquidGlass:
            widgetVisual?.material = .hudWindow
            widgetVisual?.appearance = nil
            popover?.appearance = nil
            commandCenterWindow?.appearance = nil
        case .graphite, .githubDark:
            widgetVisual?.material = .popover
            widgetVisual?.appearance = NSAppearance(named: .darkAqua)
            popover?.appearance = NSAppearance(named: .darkAqua)
            commandCenterWindow?.appearance = NSAppearance(named: .darkAqua)
        case .alabaster:
            widgetVisual?.material = .sidebar
            widgetVisual?.appearance = NSAppearance(named: .aqua)
            popover?.appearance = NSAppearance(named: .aqua)
            commandCenterWindow?.appearance = NSAppearance(named: .aqua)
        }
    }

    func windowDidMove(_ notification: Notification) {
        if let panel = widgetPanel, (notification.object as? NSWindow) == panel {
            store.savedWidgetOrigin = panel.frame.origin
        }
    }

    // MARK: - Native Right-Click Context Menu

    private func buildNativeContextMenu() -> NSMenu {
        let menu = NSMenu()

        // Summary header
        let suffix = store.showRemaining ? "剩余" : "已用"
        let summaryParts = store.visibleMenuSummary.map { m -> String in
            let v = store.showRemaining ? m.remainingPercent : m.usedPercent
            return "\(m.shortName) \(v.map { "\(Int(round($0)))%" } ?? "--")"
        }
        let header = NSMenuItem(
            title: summaryParts.isEmpty ? "QuotaPulse" : "\(summaryParts.joined(separator: " · ")) (\(suffix))",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        addItem(menu, title: "打开 AI 指挥中心窗口", action: #selector(ctxOpenCommandCenter), key: "o")
        addItem(menu, title: "打开偏好设置…", action: #selector(ctxOpenSettings), key: ",")
        addItem(menu, title: store.isRefreshing ? "正在刷新..." : "立即刷新", action: #selector(ctxRefresh), key: "r")
        addItem(menu, title: "复制当前额度摘要", action: #selector(ctxCopySummary), key: "c")
        addItem(menu, title: store.widgetVisible ? "隐藏桌面小组件" : "显示桌面小组件", action: #selector(ctxToggleWidget), key: "d")
        if store.widgetVisible {
            addItem(menu, title: "重置桌面组件位置", action: #selector(ctxResetWidgetPos), key: "")
        }

        // Widget Size submenu
        let sizeItem = NSMenuItem(title: "桌面组件形态", action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        for lay in WidgetLayoutMode.allCases {
            let it = NSMenuItem(title: lay.title, action: #selector(ctxSelectWidgetLayout(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = lay.rawValue
            it.state = (store.widgetVisible && store.widgetLayout == lay) ? .on : .off
            sizeMenu.addItem(it)
        }
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        let pinItem = addItem(
            menu,
            title: store.widgetAlwaysOnTop ? "置顶于应用之上" : "贴于桌面层（像系统小组件）",
            action: #selector(ctxTogglePin),
            key: ""
        )
        pinItem.state = store.widgetAlwaysOnTop ? .on : .off

        menu.addItem(.separator())

        // Style submenu
        let styleItem = NSMenuItem(title: "外观风格", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        for st in AppAppearanceStyle.allCases {
            let it = NSMenuItem(title: "\(st.title) — \(st.subtitle)", action: #selector(ctxSelectStyle(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = st.rawValue
            it.state = (store.style == st) ? .on : .off
            styleMenu.addItem(it)
        }
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        // Heatmap palette submenu
        let palItem = NSMenuItem(title: "热力图配色", action: nil, keyEquivalent: "")
        let palMenu = NSMenu()
        for pal in HeatmapPalette.allCases {
            let it = NSMenuItem(title: pal.title, action: #selector(ctxSelectPalette(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = pal.rawValue
            it.state = (store.heatmapPalette == pal) ? .on : .off
            palMenu.addItem(it)
        }
        palItem.submenu = palMenu
        menu.addItem(palItem)

        // Menu bar format submenu
        let mbItem = NSMenuItem(title: "顶栏显示样式", action: nil, keyEquivalent: "")
        let mbMenu = NSMenu()
        for fmt in MenuBarFormat.allCases {
            let it = NSMenuItem(title: fmt.title, action: #selector(ctxSelectMenuBar(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = fmt.rawValue
            it.state = (store.menuBarFormat == fmt) ? .on : .off
            mbMenu.addItem(it)
        }
        mbItem.submenu = mbMenu
        menu.addItem(mbItem)

        addItem(menu, title: store.showRemaining ? "切换为显示【已用比例】" : "切换为显示【剩余额度】", action: #selector(ctxToggleMetric), key: "")

        menu.addItem(.separator())
        addItem(menu, title: "退出 QuotaPulse", action: #selector(ctxQuit), key: "q")
        return menu
    }

    @discardableResult
    private func addItem(_ menu: NSMenu, title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func ctxOpenCommandCenter() { openCommandCenter(section: .quota) }
    @objc private func ctxOpenSettings() {
        guard let btn = statusItem?.button, let pop = popover else { return }
        store.showSettings = true
        if !pop.isShown {
            store.nowTick = Date()
            store.isPopoverOpen = true
            updateTickTimerState()
            NSApp.activate(ignoringOtherApps: true)
            pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
            triggerRefreshIfStale(maxAgeSec: 45, userInitiated: true)
        }
    }
    @objc private func ctxRefresh() { triggerLiveRefresh(userInitiated: true) }
    @objc private func ctxCopySummary() { copyQuotaSummaryToClipboard() }
    @objc private func ctxToggleWidget() { store.widgetVisible.toggle() }
    @objc private func ctxResetWidgetPos() { resetWidgetPosition() }
    @objc private func ctxTogglePin() { store.widgetAlwaysOnTop.toggle() }
    @objc private func ctxToggleMetric() { store.showRemaining.toggle() }
    @objc private func ctxQuit() { NSApp.terminate(nil) }
    @objc private func ctxSelectWidgetLayout(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let lay = WidgetLayoutMode(rawValue: raw) {
            store.widgetLayout = lay
            store.widgetVisible = true
        }
    }
    @objc private func ctxSelectStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let st = AppAppearanceStyle(rawValue: raw) {
            store.style = st
        }
    }
    @objc private func ctxSelectPalette(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let pal = HeatmapPalette(rawValue: raw) {
            store.heatmapPalette = pal
        }
    }
    @objc private func ctxSelectMenuBar(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let fmt = MenuBarFormat(rawValue: raw) {
            store.menuBarFormat = fmt
        }
    }

    // MARK: - Clipboard, LaunchAgent & Low-Quota Alerts

    private func copyQuotaSummaryToClipboard() {
        let text = QPFormat.clipboardSummary(snapshot: store.snapshot, showRemaining: store.showRemaining, now: Date())
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        store.lastCopyNotice = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.store.lastCopyNotice = false
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let agentDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let plistURL = agentDir.appendingPathComponent("local.t3.quotapulse.plist")
        let appExePath: String
        let standardPath = "/Applications/QuotaPulse.app/Contents/MacOS/QuotaPulse"
        if FileManager.default.isExecutableFile(atPath: standardPath) {
            appExePath = standardPath
        } else {
            appExePath = Bundle.main.executablePath ?? standardPath
        }

        if enabled {
            try? FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>local.t3.quotapulse</string>
                <key>ProgramArguments</key>
                <array>
                    <string>\(appExePath)</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>KeepAlive</key>
                <false/>
            </dict>
            </plist>
            """
            try? plist.write(to: plistURL, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: plistURL)
        }
    }

    private func requestNotificationPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.notificationsAuthorized = granted
            }
        }
    }

    private func checkAndSendAlerts(for snap: QuotaSnapshot) {
        guard store.lowQuotaAlertsEnabled, Bundle.main.bundleIdentifier != nil else { return }
        let now = Date()
        var newlyNotified = false
        let threshold = Double(store.lowQuotaThreshold)

        for p in snap.providers where !store.hiddenProviders.contains(p.id) {
            if let head = p.headlineWindow, let rem = head.remainingPercent, rem <= threshold {
                let tier = rem <= 5.0 ? "crit" : "low\(store.lowQuotaThreshold)"
                let resetKey = head.resetsAt ?? "none"
                let key = "quota|\(p.id)|\(head.id)|\(resetKey)|\(tier)"
                if !notifiedAlertKeys.contains(key) {
                    let title = rem <= 5.0 ? "\(p.name) 额度即将耗尽" : "\(p.name) 额度偏低"
                    let rst = QPFormat.resetDescription(head.resetsAt, now: now)
                    let body = "\(head.label)仅剩 \(Int(round(rem)))%（\(rst)）"
                    postSystemNotification(id: key, title: title, body: body)
                    notifiedAlertKeys.insert(key)
                    newlyNotified = true
                }
            }

            if p.id == "codex",
               let cnt = p.extras?.resetCreditsCount, cnt > 0,
               let expISO = p.extras?.nextResetCreditExpiresAt,
               let hrs = QPFormat.hoursUntil(expISO, now: now),
               hrs > 0, hrs <= 12.0 {
                let key = "credit|codex|\(expISO)"
                if !notifiedAlertKeys.contains(key) {
                    postSystemNotification(
                        id: key,
                        title: "Codex 免费重置券即将过期",
                        body: "还有 \(cnt) 次免费重置可用，最近一张将于 \(Int(ceil(hrs))) 小时后过期。"
                    )
                    notifiedAlertKeys.insert(key)
                    newlyNotified = true
                }
            }
        }

        if newlyNotified {
            if notifiedAlertKeys.count > 80 {
                notifiedAlertKeys = Set(Array(notifiedAlertKeys).suffix(50))
            }
            UserDefaults.standard.set(Array(notifiedAlertKeys), forKey: "qp2.notifiedAlerts")
        }
    }

    private func postSystemNotification(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func checkWindowResetAutoRefresh() {
        guard !store.isRefreshing, lastCollectedEpochMs > 0 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoResetRefreshAt) > 90 else { return }
        let lastCollectedDate = Date(timeIntervalSince1970: lastCollectedEpochMs / 1000.0)
        for p in store.visibleProviders {
            for w in [p.headlineWindow, p.secondaryWindow].compactMap({ $0 }) {
                if let resetDate = QPFormat.parseISO(w.resetsAt),
                   resetDate > lastCollectedDate,
                   resetDate <= now {
                    lastAutoResetRefreshAt = now
                    triggerLiveRefresh(userInitiated: false)
                    return
                }
            }
        }
    }

    // MARK: - Multi-Agent Config Hub (Lazy Scan + Atomic Safe Mutations)

    private func loadCachedAgentHub() {
        guard let data = try? Data(contentsOf: agentsCacheFileURL),
              let snap = try? JSONDecoder().decode(AgentHubSnapshot.self, from: data) else { return }
        store.agentHub = snap
    }

    private func scanAgents(ping: Bool) {
        if store.agentHub == nil {
            loadCachedAgentHub()
        }
        guard !store.isScanningAgents else { return }
        store.isScanningAgents = true
        let scriptPath = agentHubScriptPath
        let args = ping ? [scriptPath, "--scan", "--ping"] : [scriptPath, "--scan"]

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            let pyExe = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
                .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
            proc.executableURL = URL(fileURLWithPath: pyExe)
            proc.arguments = args
            var env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" + (env["PATH"].map { ":\($0)" } ?? "")
            proc.environment = env
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            var decoded: AgentHubSnapshot? = nil
            // Watchdog: never leave a hung scan process keeping the spinner alive forever
            let watchdog = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20.0, execute: watchdog)
            do {
                try proc.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 && !data.isEmpty {
                    decoded = try? JSONDecoder().decode(AgentHubSnapshot.self, from: data)
                }
            } catch {}
            watchdog.cancel()
            try? outPipe.fileHandleForReading.close()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.store.isScanningAgents = false
                if let snap = decoded {
                    self.store.agentHub = snap
                    if ping {
                        self.store.showToast("已完成端口延迟探测")
                    }
                } else {
                    self.store.showToast("Agent 扫描超时或失败，已保留上次结果")
                }
            }
        }
    }

    private var isMutatingAgentConfig: Bool = false

    private func mutateAgentConfig(args: [String], successMsg: String) {
        guard !isMutatingAgentConfig else {
            store.showToast("上一个配置写入仍在进行中，请稍候")
            return
        }
        isMutatingAgentConfig = true
        let scriptPath = agentHubScriptPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            let pyExe = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
                .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
            proc.executableURL = URL(fileURLWithPath: pyExe)
            proc.arguments = [scriptPath] + args
            var env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" + (env["PATH"].map { ":\($0)" } ?? "")
            proc.environment = env
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            var ok = false
            var errorHint: String? = nil
            let watchdog = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15.0, execute: watchdog)
            do {
                try proc.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                ok = (proc.terminationStatus == 0)
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if ok == false, let err = obj["error"] as? String, !err.isEmpty {
                        errorHint = err
                    }
                }
            } catch {
                errorHint = "无法启动配置脚本"
            }
            watchdog.cancel()
            try? outPipe.fileHandleForReading.close()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isMutatingAgentConfig = false
                if ok {
                    self.store.showToast(successMsg)
                    self.scanAgents(ping: false)
                } else {
                    self.store.showToast(errorHint.map { "配置更新失败：\($0)" } ?? "配置更新失败，请检查文件权限")
                }
            }
        }
    }

    // MARK: - Data Loading & Background Refresh

    private func loadCachedSnapshot() {
        guard let data = try? Data(contentsOf: cacheFileURL) else { return }
        applySnapshotData(data, checkAlerts: false)
    }

    private func rescheduleRefreshTimer() {
        refreshTimer?.invalidate()
        guard !isSystemAsleep else { return }
        let interval = TimeInterval(max(60, store.refreshIntervalSec))
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.triggerLiveRefresh(userInitiated: false)
        }
        t.tolerance = min(30.0, interval * 0.15)
        refreshTimer = t
    }

    private func triggerRefreshIfStale(maxAgeSec: Double, userInitiated: Bool = false) {
        let ageSec = Date().timeIntervalSince1970 - (lastCollectedEpochMs / 1000.0)
        if ageSec > maxAgeSec {
            triggerLiveRefresh(userInitiated: userInitiated)
        }
    }

    private func terminateActiveCollector() {
        collectorLock.lock()
        let proc = activeCollectorProcess
        activeCollectorProcess = nil
        collectorLock.unlock()
        if let p = proc, p.isRunning {
            p.terminate()
        }
    }

    private func triggerLiveRefresh(userInitiated: Bool = false) {
        if store.isRefreshing {
            pendingRefreshAfterCurrent = true
            if userInitiated {
                pendingRefreshUserInitiated = true
            }
            return
        }
        store.isRefreshing = true
        pendingRefreshAfterCurrent = false
        pendingRefreshUserInitiated = false
        let scriptPath = collectorScriptPath
        let hiddenList = store.hiddenProviders.sorted().joined(separator: ",")
        let extraList = store.enabledExtraProviders.sorted().joined(separator: ",")
        let qos: DispatchQoS.QoSClass = userInitiated ? .userInitiated : .utility

        DispatchQueue.global(qos: qos).async { [weak self] in
            let proc = Process()
            let pyExe = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
                .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
            proc.executableURL = URL(fileURLWithPath: pyExe)

            var args = [scriptPath]
            if !hiddenList.isEmpty {
                args.append(contentsOf: ["--skip-providers", hiddenList])
            }
            if !extraList.isEmpty {
                args.append(contentsOf: ["--extra-providers", extraList])
            }
            if !userInitiated {
                args.append("--background")
            }
            proc.arguments = args

            var env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" + (env["PATH"].map { ":\($0)" } ?? "")
            proc.environment = env

            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice

            self?.collectorLock.lock()
            self?.activeCollectorProcess = proc
            self?.collectorLock.unlock()

            let watchdog = DispatchWorkItem {
                if proc.isRunning {
                    proc.terminate()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 38.0, execute: watchdog)

            var resultData: Data? = nil
            do {
                try proc.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 && !data.isEmpty {
                    resultData = data
                }
            } catch {}

            watchdog.cancel()
            try? outPipe.fileHandleForReading.close()
            self?.collectorLock.lock()
            if self?.activeCollectorProcess === proc {
                self?.activeCollectorProcess = nil
            }
            self?.collectorLock.unlock()

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.store.isRefreshing = false
                if let d = resultData {
                    self.applySnapshotData(d, checkAlerts: true)
                }
                if self.pendingRefreshAfterCurrent {
                    let ui = self.pendingRefreshUserInitiated
                    self.pendingRefreshAfterCurrent = false
                    self.pendingRefreshUserInitiated = false
                    self.triggerLiveRefresh(userInitiated: ui)
                }
            }
        }
    }

    private func applySnapshotData(_ data: Data, checkAlerts: Bool = false) {
        guard let snap = try? JSONDecoder().decode(QuotaSnapshot.self, from: data) else { return }
        lastCollectedEpochMs = snap.collectedEpochMs
        store.snapshot = snap
        store.nowTick = Date()
        renderMenuBar()
        syncDesktopWidgetIfVisible()
        if checkAlerts {
            checkAndSendAlerts(for: snap)
        }
    }

    // MARK: - Automated Retina Visual QA Snapshot Renderer (--render-preview)

    @MainActor
    private func renderVerificationPreviews(to outDirPath: String) {
        let outDir = URL(fileURLWithPath: outDirPath)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func snapshotView<V: View>(_ view: V, name: String, bg: Color, dark: Bool) {
            let wrapped = view
                .background(bg)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(18)
                .background(
                    LinearGradient(
                        colors: dark
                            ? [Color(red: 0.08, green: 0.11, blue: 0.18), Color(red: 0.14, green: 0.12, blue: 0.22)]
                            : [Color(red: 0.86, green: 0.89, blue: 0.94), Color(red: 0.92, green: 0.90, blue: 0.87)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .environment(\.colorScheme, dark ? .dark : .light)

            let renderer = ImageRenderer(content: wrapped)
            renderer.scale = 2.0
            if let nsImg = renderer.nsImage,
               let tiff = nsImg.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: outDir.appendingPathComponent("\(name).png"))
            }
        }

        QuotaStore.isPreviewing = true
        loadCachedAgentHub()

        // Deterministic visual QA state — never persisted to UserDefaults
        store.style = .liquidGlass
        store.heatmapPalette = .githubGreen
        store.heatmapFilter = .all
        store.heatmapMetric = .tokens
        store.showRemaining = true
        store.showHeatmapInPopover = true
        store.hiddenProviders = []
        store.showSettings = false
        store.activeTab = .quota
        store.expandedProviderID = nil
        let popBg = Color(red: 0.14, green: 0.16, blue: 0.22).opacity(0.72)

        // 1. Popover — Quota Tab (with Smart Routing Advisor + Heatmap)
        snapshotView(PopoverRootView(store: store), name: "01_popover_quota_v3", bg: popBg, dark: true)

        // 2. Popover — Analytics Tab (live KPI + 7d Stacked Chart + Top Models)
        store.activeTab = .analytics
        snapshotView(PopoverRootView(store: store), name: "02_popover_analytics_v3", bg: popBg, dark: true)

        // 3. Popover — Multi-Agent Hub Tab (Codex / Claude / T3 / OpenCode)
        store.activeTab = .agents
        snapshotView(PopoverRootView(store: store), name: "03_popover_agents_v3", bg: popBg, dark: true)

        // 4. Command Center Window — Analytics Wide
        store.commandCenterSection = .analytics
        snapshotView(CommandCenterRootView(store: store, disableScrollForSnapshot: true).frame(width: 820, height: 1120), name: "04_command_center_analytics", bg: Color(red: 0.10, green: 0.12, blue: 0.16), dark: true)

        // 5. Command Center Window — Quota Wide (2-column Pro Grid)
        store.commandCenterSection = .quota
        snapshotView(CommandCenterRootView(store: store, disableScrollForSnapshot: true).frame(width: 820, height: 840), name: "05_command_center_quota", bg: Color(red: 0.10, green: 0.12, blue: 0.16), dark: true)

        // 6. Command Center Window — Agents & Proxy Health
        store.commandCenterSection = .agents
        snapshotView(CommandCenterRootView(store: store, disableScrollForSnapshot: true).frame(width: 820, height: 1020), name: "06_command_center_agents", bg: Color(red: 0.10, green: 0.12, blue: 0.16), dark: true)

        // 7. Command Center Window — Unified MCP & Skills
        store.commandCenterSection = .mcpSkills
        snapshotView(CommandCenterRootView(store: store, disableScrollForSnapshot: true).frame(width: 820, height: 820), name: "07_command_center_mcp_skills", bg: Color(red: 0.10, green: 0.12, blue: 0.16), dark: true)

        // 8. Popover — Settings Drawer
        store.activeTab = .quota
        store.showSettings = true
        snapshotView(PopoverRootView(store: store), name: "08_popover_settings", bg: popBg, dark: true)

        // 9. Popover — Expanded Provider with 24h Sparkline (Codex)
        store.showSettings = false
        store.activeTab = .quota
        store.expandedProviderID = "codex"
        snapshotView(PopoverRootView(store: store), name: "09_popover_expanded_trend", bg: popBg, dark: true)

        // 10. Popover — Expanded OpenCode with burn-rate ETA warning
        store.expandedProviderID = "opencode"
        snapshotView(PopoverRootView(store: store), name: "10_popover_expanded_opencode", bg: popBg, dark: true)
        store.expandedProviderID = nil

        // 11. Light Mode (Alabaster) Popover QA
        store.style = .alabaster
        snapshotView(PopoverRootView(store: store), name: "11_popover_alabaster", bg: Color(red: 0.968, green: 0.964, blue: 0.952), dark: false)

        // 12. Desktop Widgets (Medium / Pill / Large)
        store.style = .liquidGlass
        store.widgetLayout = .medium
        snapshotView(DesktopWidgetRootView(store: store), name: "12_widget_medium", bg: popBg, dark: true)

        store.widgetLayout = .pill
        snapshotView(DesktopWidgetRootView(store: store), name: "13_widget_pill", bg: popBg, dark: true)

        store.widgetLayout = .large
        snapshotView(DesktopWidgetRootView(store: store), name: "14_widget_large", bg: popBg, dark: true)
        store.widgetLayout = .medium
    }
}

// ============================================================================
// Entrypoint
// ============================================================================

@main
enum QuotaPulseMain {
    private static let sharedDelegate = QuotaPulseAppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = sharedDelegate
        app.run()
    }
}
