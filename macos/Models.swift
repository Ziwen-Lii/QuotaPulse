import Cocoa
import SwiftUI

// ============================================================================
// Telemetry Data Models (Decodes ~/.cache/quotapulse/latest.json)
// ============================================================================

struct QuotaSnapshot: Codable {
    let schemaVersion: Int?
    let collectedAt: String
    let collectedEpochMs: Double
    let durationMs: Int?
    let recommendation: QuotaRecommendation?
    let providers: [ProviderQuota]
    let menuBarSummary: [MenuBarSummaryItem]
    let t3Summary: T3Summary?
    let historyTrend: [String: HistoryTrend]?
}

struct HistoryTrend: Codable {
    let points: [HistoryPoint]
    let recentBurnPct: Double?
    let spanHours: Double?
    let burnPctPerHour: Double?
    let etaHours: Double?
    let willHitBeforeReset: Bool?
    let sinceReset: Bool?
    let resetAtEpochMs: Double?
}

struct HistoryPoint: Codable {
    let t: Double
    let v: Double
}

struct QuotaRecommendation: Codable {
    let bestProviderId: String?
    let bestProviderName: String?
    let headline: String
    let caution: String?
}

struct MenuBarSummaryItem: Codable, Identifiable {
    let id: String
    let shortName: String
    let name: String
    let status: String
    let remainingPercent: Double?
    let usedPercent: Double?
    let secondaryRemainingPercent: Double?
    let secondaryUsedPercent: Double?
    let resetsAt: String?
}

struct ProviderQuota: Codable, Identifiable {
    let id: String
    let shortName: String
    let name: String
    let status: String
    let source: String
    let account: String?
    let plan: String?
    let headlineWindowId: String?
    let secondaryWindowId: String?
    let windows: [QuotaWindow]
    let extras: ProviderExtras?
    let t3Usage: ProviderT3Usage?
    let error: String?

    var headlineWindow: QuotaWindow? {
        if let hid = headlineWindowId, let w = windows.first(where: { $0.id == hid }) {
            return w
        }
        return windows.first
    }

    var secondaryWindow: QuotaWindow? {
        if let sid = secondaryWindowId {
            return windows.first(where: { $0.id == sid })
        }
        return windows.count > 1 ? windows[1] : nil
    }
}

struct QuotaWindow: Codable, Identifiable {
    let id: String
    let label: String
    let group: String?
    let windowMinutes: Int?
    let usedPercent: Double?
    let remainingPercent: Double?
    let resetsAt: String?
    let description: String?
    let pace: WindowPace?
}

struct WindowPace: Codable {
    let expectedUsedPercent: Double?
    let deltaPercent: Double?
    let willLastToReset: Bool?
    let stage: String?
    let etaSeconds: Int?
}

struct ProviderExtras: Codable {
    let resetCreditsCount: Int?
    let nextResetCreditExpiresAt: String?
    let cacheHitRate: Double?
    let todayTokens: Int?
    let weekTokens: Int?
    let topModels: [ModelTokenItem]?
}

struct ModelTokenItem: Codable, Identifiable {
    var id: String { model }
    let model: String
    let tokens: Int
}

struct ProviderT3Usage: Codable {
    let today: UsageBucketTotals?
    let last7d: UsageBucketTotals?
}

struct UsageBucketTotals: Codable {
    let tokens: Int
    let costUsd: Double
    let cacheSavingsUsd: Double
    let sessions: Int?
    let cacheHitRate: Double?
}

struct T3Summary: Codable {
    let available: Bool
    let readAt: String?
    let summaryReadAt: String?
    let dataFreshness: String?
    let rawAugmented: Bool?
    let rawAugmentedDays: [String]?
    let today: UsageBucketTotals
    let last7d: UsageBucketTotals
    let last30d: UsageBucketTotals?
    let cacheEfficiency7d: Double?
    let dailyTrend: [DailyTrendItem]?
    let dailyTrend30d: [DailyTrendItem]?
    let topModelsToday: [TopModel7d]?
    let topModels7d: [TopModel7d]?
    let topModels30d: [TopModel7d]?
    let heatmap: HeatmapData?
}

struct DailyTrendItem: Codable, Identifiable, Equatable {
    var id: String { day }
    let day: String
    let tokens: Int
    let costUsd: Double
    let antigravity: Double
    let codex: Double
    let opencode: Double
    let other: Double?
}

struct TopModel7d: Codable, Identifiable {
    var id: String { "\(provider):\(model)" }
    let provider: String
    let model: String
    let tokens: Int
    let costUsd: Double
}

// ============================================================================
// Multi-Agent Config Hub Models (Decodes ~/.cache/quotapulse/agents.json)
// ============================================================================

struct AgentHubSnapshot: Codable {
    let scannedAt: String
    let durationMs: Int?
    let systemProxy: String?
    let agents: [AgentInfo]
    let mcpServers: [UnifiedMCPServer]
    let skills: [SkillEntry]
    let skillCounts: SkillCounts
    let tunnels: [TunnelService]
}

struct AgentInfo: Codable, Identifiable {
    let id: String
    let name: String
    let installed: Bool
    let binaryPath: String?
    let configPath: String?
    let activeModel: String?
    let reasoningEffort: String?
    let providerLabel: String?
    let endpoint: String?
    let endpointStatus: String
    let latencyMs: Int?
    let viaProxy: Bool?
    let mcpCount: Int
    let skillCount: Int
    let pluginCount: Int
    let profiles: [AgentProfile]
    let modelChoices: [String]
    let effortChoices: [String]
}

struct AgentProfile: Codable, Identifiable {
    let id: String
    let name: String
    let host: String?
    let model: String?
    let category: String?
    let isCurrent: Bool
    let hasKey: Bool
}

struct MCPAgentState: Codable, Identifiable {
    var id: String { agent }
    let agent: String
    let enabled: Bool
    let toggleable: Bool
}

struct UnifiedMCPServer: Codable, Identifiable {
    let id: String
    let name: String
    let transport: String
    let target: String
    let agents: [String]
    let agentStates: [MCPAgentState]?
    let enabled: Bool
    let opencodeToggleable: Bool
    let opencodeEnabled: Bool
}

struct SkillEntry: Codable, Identifiable {
    let id: String
    let name: String
    let source: String
    let path: String
    let skillFile: String
    let description: String
}

struct SkillCounts: Codable {
    let total: Int
    let shared: Int
    let codex: Int
    let claude: Int
    let opencode: Int
}

struct TunnelService: Codable, Identifiable {
    var id: String { label }
    let label: String
    let shortName: String
    let plistPath: String
    let loaded: Bool
    let running: Bool
    let pid: Int?
    let port: Int?
    let portOpen: Bool?
}

struct ExtraProviderSpec: Identifiable {
    let id: String
    let shortName: String
    let name: String
    let subtitle: String

    static let catalog: [ExtraProviderSpec] = [
        ExtraProviderSpec(id: "claude", shortName: "CLD", name: "Claude Code", subtitle: "Anthropic 5h / 周额度"),
        ExtraProviderSpec(id: "cursor", shortName: "CUR", name: "Cursor", subtitle: "IDE 月度请求与用量"),
        ExtraProviderSpec(id: "copilot", shortName: "CPL", name: "GitHub Copilot", subtitle: "Premium 请求配额"),
        ExtraProviderSpec(id: "gemini", shortName: "GEM", name: "Gemini CLI", subtitle: "Google CLI 额度"),
        ExtraProviderSpec(id: "workbuddy", shortName: "WB", name: "WorkBuddy", subtitle: "WorkBuddy 本地额度"),
        ExtraProviderSpec(id: "kimi", shortName: "KMI", name: "Kimi", subtitle: "Moonshot / Kimi 套餐"),
        ExtraProviderSpec(id: "deepseek", shortName: "DS", name: "DeepSeek", subtitle: "DeepSeek API 余额"),
        ExtraProviderSpec(id: "minimax", shortName: "MMX", name: "MiniMax", subtitle: "MiniMax Token 计划"),
        ExtraProviderSpec(id: "openrouter", shortName: "OR", name: "OpenRouter", subtitle: "OpenRouter 信用额度"),
        ExtraProviderSpec(id: "grok", shortName: "GRK", name: "Grok / xAI", subtitle: "xAI 订阅额度"),
        ExtraProviderSpec(id: "mimo", shortName: "MIM", name: "Xiaomi MiMo", subtitle: "MiMo Token 套餐"),
        ExtraProviderSpec(id: "zai", shortName: "ZAI", name: "智谱 Z.AI", subtitle: "GLM Coding Plan 额度"),
    ]
}

enum PopoverTab: String, CaseIterable, Identifiable {
    case quota = "quota"
    case analytics = "analytics"
    case agents = "agents"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .quota: return "额度"
        case .analytics: return "分析"
        case .agents: return "Agents"
        }
    }
}

enum CommandCenterSection: String, CaseIterable, Identifiable {
    case quota = "quota"
    case analytics = "analytics"
    case agents = "agents"
    case mcpSkills = "mcp-skills"
    case settings = "settings"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .quota: return "实时额度"
        case .analytics: return "用量分析"
        case .agents: return "Agent 配置"
        case .mcpSkills: return "MCP & Skills"
        case .settings: return "外观与接入"
        }
    }
    var symbol: String {
        switch self {
        case .quota: return "gauge.with.dots.needle.67percent"
        case .analytics: return "chart.bar.xaxis"
        case .agents: return "cpu"
        case .mcpSkills: return "puzzlepiece.extension"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct HeatmapData: Codable {
    let weeks: Int
    let days: [HeatmapDay]
    let activeDays: Int
    let currentStreak: Int
    let longestStreak: Int
    let totalTokens: Int
    let totalCostUsd: Double
}

struct HeatmapDay: Codable, Identifiable, Equatable {
    var id: String { day }
    let day: String
    let weekday: Int // 0=Sun..6=Sat
    let isFuture: Bool
    let tokens: Int
    let costUsd: Double
    let sessions: Int
    let antigravityTokens: Int
    let antigravityCost: Double
    let codexTokens: Int
    let codexCost: Double
    let opencodeTokens: Int
    let opencodeCost: Double
    let levels: HeatmapLevels

    func level(filter: HeatmapFilter, metric: HeatmapMetric) -> Int {
        if isFuture { return -1 }
        switch (filter, metric) {
        case (.all, .tokens): return levels.allTokens
        case (.all, .cost): return levels.allCost
        case (.antigravity, .tokens): return levels.antigravityTokens
        case (.antigravity, .cost): return levels.antigravityCost
        case (.codex, .tokens): return levels.codexTokens
        case (.codex, .cost): return levels.codexCost
        case (.opencode, .tokens): return levels.opencodeTokens
        case (.opencode, .cost): return levels.opencodeCost
        }
    }

    func valueTokens(filter: HeatmapFilter) -> Int {
        switch filter {
        case .all: return tokens
        case .antigravity: return antigravityTokens
        case .codex: return codexTokens
        case .opencode: return opencodeTokens
        }
    }

    func valueCost(filter: HeatmapFilter) -> Double {
        switch filter {
        case .all: return costUsd
        case .antigravity: return antigravityCost
        case .codex: return codexCost
        case .opencode: return opencodeCost
        }
    }
}

struct HeatmapLevels: Codable, Equatable {
    let allTokens: Int
    let allCost: Int
    let antigravityTokens: Int
    let antigravityCost: Int
    let codexTokens: Int
    let codexCost: Int
    let opencodeTokens: Int
    let opencodeCost: Int
}

// ============================================================================
// Appearance, Palette & Layout Enums (Native macOS Craft)
// ============================================================================

enum AppAppearanceStyle: String, CaseIterable, Identifiable {
    case liquidGlass = "liquid-glass"
    case graphite = "graphite"
    case alabaster = "alabaster"
    case githubDark = "github-dark"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .liquidGlass: return "液态玻璃"
        case .graphite: return "石墨极简"
        case .alabaster: return "纸白静谧"
        case .githubDark: return "GitHub 深色"
        }
    }

    var subtitle: String {
        switch self {
        case .liquidGlass: return "跟随系统浅/深 · 通透毛玻璃"
        case .graphite: return "Raycast 质感 · 哑光深灰"
        case .alabaster: return "Things 3 质感 · 柔白浅色"
        case .githubDark: return "经典 #0D1117 · 开发者暗色"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .liquidGlass: return nil // Follows macOS system appearance automatically
        case .graphite, .githubDark: return .dark
        case .alabaster: return .light
        }
    }

    var swatchColors: (Color, Color) {
        switch self {
        case .liquidGlass: return (Color(red: 0.24, green: 0.30, blue: 0.42), Color(red: 0.56, green: 0.72, blue: 0.96))
        case .graphite: return (Color(red: 0.10, green: 0.105, blue: 0.12), Color(red: 0.44, green: 0.46, blue: 0.52))
        case .alabaster: return (Color(red: 0.96, green: 0.955, blue: 0.94), Color(red: 0.22, green: 0.22, blue: 0.24))
        case .githubDark: return (Color(red: 0.05, green: 0.067, blue: 0.09), Color(red: 0.22, green: 0.83, blue: 0.33))
        }
    }
}

enum HeatmapPalette: String, CaseIterable, Identifiable {
    case githubGreen = "github-green"
    case oceanBlue = "ocean-blue"
    case violet = "violet"
    case amber = "amber"
    case monochrome = "monochrome"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .githubGreen: return "GitHub 绿"
        case .oceanBlue: return "冰川蓝"
        case .violet: return "紫罗兰"
        case .amber: return "暖琥珀"
        case .monochrome: return "极简单色"
        }
    }

    func color(for level: Int, isDark: Bool) -> Color {
        if level <= 0 {
            return isDark ? Color.white.opacity(0.065) : Color.black.opacity(0.06)
        }
        switch self {
        case .githubGreen:
            if isDark {
                switch level {
                case 1: return Color(red: 0.055, green: 0.267, blue: 0.161) // #0e4429
                case 2: return Color(red: 0.000, green: 0.427, blue: 0.196) // #006d32
                case 3: return Color(red: 0.149, green: 0.651, blue: 0.255) // #26a641
                default: return Color(red: 0.224, green: 0.827, blue: 0.325) // #39d353
                }
            } else {
                switch level {
                case 1: return Color(red: 0.608, green: 0.914, blue: 0.659) // #9be9a8
                case 2: return Color(red: 0.251, green: 0.769, blue: 0.388) // #40c463
                case 3: return Color(red: 0.188, green: 0.631, blue: 0.306) // #30a14e
                default: return Color(red: 0.129, green: 0.431, blue: 0.224) // #216e39
                }
            }
        case .oceanBlue:
            let opacities: [Double] = isDark ? [0.28, 0.48, 0.72, 0.96] : [0.26, 0.48, 0.72, 0.95]
            let base = isDark ? Color(red: 0.25, green: 0.72, blue: 0.98) : Color(red: 0.04, green: 0.45, blue: 0.86)
            return base.opacity(opacities[min(3, level - 1)])
        case .violet:
            let opacities: [Double] = isDark ? [0.28, 0.50, 0.74, 0.98] : [0.25, 0.48, 0.72, 0.94]
            let base = isDark ? Color(red: 0.58, green: 0.50, blue: 0.99) : Color(red: 0.38, green: 0.27, blue: 0.86)
            return base.opacity(opacities[min(3, level - 1)])
        case .amber:
            let opacities: [Double] = isDark ? [0.28, 0.50, 0.74, 0.96] : [0.28, 0.50, 0.75, 0.96]
            let base = isDark ? Color(red: 0.96, green: 0.66, blue: 0.18) : Color(red: 0.82, green: 0.44, blue: 0.06)
            return base.opacity(opacities[min(3, level - 1)])
        case .monochrome:
            let opacities: [Double] = isDark ? [0.22, 0.42, 0.66, 0.92] : [0.20, 0.40, 0.64, 0.88]
            let base = isDark ? Color.white : Color.black
            return base.opacity(opacities[min(3, level - 1)])
        }
    }
}

enum MenuBarFormat: String, CaseIterable, Identifiable {
    case monochrome = "monochrome"
    case tintedBars = "tinted-bars"
    case compactText = "compact-text"
    case iconOnly = "icon-only"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .monochrome: return "原生单色"
        case .tintedBars: return "彩色微条"
        case .compactText: return "紧凑数值"
        case .iconOnly: return "仅图标"
        }
    }
}

enum WidgetLayoutMode: String, CaseIterable, Identifiable {
    case medium = "medium"
    case pill = "pill"
    case large = "large"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .medium: return "标准卡片（额度 + 热力图）"
        case .pill: return "极简灵动条"
        case .large: return "全景热力卡"
        }
    }
    var shortTitle: String {
        switch self {
        case .medium: return "标准卡"
        case .pill: return "灵动条"
        case .large: return "全景卡"
        }
    }
    var size: NSSize {
        switch self {
        case .medium: return NSSize(width: 338, height: 248)
        case .pill: return NSSize(width: 392, height: 36)
        case .large: return NSSize(width: 358, height: 366)
        }
    }
}

enum HeatmapFilter: String, CaseIterable, Identifiable {
    case all = "all"
    case antigravity = "antigravity"
    case codex = "codex"
    case opencode = "opencode"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全部"
        case .antigravity: return "AGY"
        case .codex: return "Codex"
        case .opencode: return "OC"
        }
    }
}

enum HeatmapMetric: String, CaseIterable, Identifiable {
    case tokens = "tokens"
    case cost = "cost"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .tokens: return "Tokens"
        case .cost: return "金额 $"
        }
    }
}

// ============================================================================
// Surface Palette Helper (Harmonized for Native macOS Light & Dark)
// ============================================================================

struct SurfaceTokens {
    let style: AppAppearanceStyle
    let isDark: Bool

    var canvasOverlay: Color {
        switch style {
        case .liquidGlass:
            return isDark ? Color.black.opacity(0.18) : Color.white.opacity(0.28)
        case .graphite:
            return Color(red: 0.098, green: 0.102, blue: 0.118) // #191A1E
        case .alabaster:
            return Color(red: 0.968, green: 0.964, blue: 0.952) // #F7F6F3
        case .githubDark:
            return Color(red: 0.051, green: 0.067, blue: 0.090) // #0D1117
        }
    }

    var groupFill: Color {
        switch style {
        case .liquidGlass:
            return isDark ? Color.white.opacity(0.065) : Color.white.opacity(0.55)
        case .graphite:
            return Color.white.opacity(0.045)
        case .alabaster:
            return Color.white.opacity(0.86)
        case .githubDark:
            return Color(red: 0.086, green: 0.106, blue: 0.133) // #161B22
        }
    }

    var hairline: Color {
        switch style {
        case .liquidGlass:
            return isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.085)
        case .graphite:
            return Color.white.opacity(0.08)
        case .alabaster:
            return Color.black.opacity(0.08)
        case .githubDark:
            return Color(red: 0.188, green: 0.212, blue: 0.239) // #30363D
        }
    }

    var outerBorder: Color {
        switch style {
        case .liquidGlass:
            return isDark ? Color.white.opacity(0.20) : Color.white.opacity(0.65)
        case .graphite:
            return Color.white.opacity(0.11)
        case .alabaster:
            return Color.black.opacity(0.10)
        case .githubDark:
            return Color(red: 0.188, green: 0.212, blue: 0.239)
        }
    }

    var primaryText: Color {
        isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.88)
    }

    var secondaryText: Color {
        isDark ? Color.white.opacity(0.58) : Color.black.opacity(0.54)
    }

    var tertiaryText: Color {
        isDark ? Color.white.opacity(0.38) : Color.black.opacity(0.36)
    }

    var trackFill: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    var pillFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)
    }

    var pillActiveFill: Color {
        isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.11)
    }

    func providerColor(_ id: String, remaining: Double?) -> Color {
        if let r = remaining {
            if r <= 12 { return Color(red: 0.96, green: 0.34, blue: 0.38) }
            if r <= 25 { return Color(red: 0.94, green: 0.62, blue: 0.16) }
        }
        if style == .githubDark {
            switch id {
            case "antigravity": return Color(red: 0.345, green: 0.651, blue: 1.0) // #58A6FF
            case "codex": return Color(red: 0.737, green: 0.549, blue: 1.0) // #BC8CFF
            case "opencode": return Color(red: 0.247, green: 0.725, blue: 0.314) // #3FB950
            case "claude": return Color(red: 0.94, green: 0.56, blue: 0.34)
            case "cursor": return Color(red: 0.30, green: 0.82, blue: 0.88)
            case "copilot": return Color(red: 0.45, green: 0.68, blue: 0.98)
            default: return Color(red: 0.92, green: 0.72, blue: 0.28)
            }
        }
        switch id {
        case "antigravity": return isDark ? Color(red: 0.28, green: 0.74, blue: 0.98) : Color(red: 0.04, green: 0.48, blue: 0.88)
        case "codex": return isDark ? Color(red: 0.56, green: 0.52, blue: 0.99) : Color(red: 0.37, green: 0.28, blue: 0.86)
        case "opencode": return isDark ? Color(red: 0.22, green: 0.81, blue: 0.56) : Color(red: 0.12, green: 0.58, blue: 0.36)
        case "claude": return isDark ? Color(red: 0.93, green: 0.54, blue: 0.32) : Color(red: 0.80, green: 0.36, blue: 0.14)
        case "cursor": return isDark ? Color(red: 0.24, green: 0.80, blue: 0.86) : Color(red: 0.06, green: 0.54, blue: 0.62)
        case "copilot": return isDark ? Color(red: 0.42, green: 0.66, blue: 0.98) : Color(red: 0.16, green: 0.42, blue: 0.84)
        default: return isDark ? Color(red: 0.92, green: 0.68, blue: 0.26) : Color(red: 0.72, green: 0.44, blue: 0.06)
        }
    }
}

// ============================================================================
// Formatting Helpers
// ============================================================================

enum QPFormat {
    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseISO(_ str: String?) -> Date? {
        guard let s = str, !s.isEmpty else { return nil }
        return isoBasic.date(from: s) ?? isoWithFrac.date(from: s)
    }

    static func countdown(_ iso: String?, now: Date = Date()) -> String {
        guard let target = parseISO(iso) else { return "满额" }
        let sec = Int(target.timeIntervalSince(now))
        if sec <= -300 { return "待刷新" }
        if sec <= 0 { return "即将重置" }
        let d = sec / 86400
        let h = (sec % 86400) / 3600
        let m = (sec % 3600) / 60
        if d > 0 { return "\(d)天\(h)时" }
        if h > 0 { return "\(h)时\(m)分" }
        return "\(max(1, m))分"
    }

    static func resetDescription(_ iso: String?, now: Date = Date()) -> String {
        guard let target = parseISO(iso) else { return "满额" }
        let sec = Int(target.timeIntervalSince(now))
        if sec <= -300 { return "已过重置时间" }
        if sec <= 0 { return "即将重置" }
        return "\(countdown(iso, now: now))后重置"
    }

    static func clipboardSummary(snapshot: QuotaSnapshot?, showRemaining: Bool, now: Date = Date()) -> String {
        guard let snap = snapshot else { return "QuotaPulse: 暂无数据" }
        var lines: [String] = ["QuotaPulse 实时额度 (\(relativeSync(snap.collectedEpochMs, now: now)))"]
        let modeLabel = showRemaining ? "剩余" : "已用"
        for p in snap.providers {
            guard let head = p.headlineWindow else { continue }
            let v = showRemaining ? head.remainingPercent : head.usedPercent
            let pct = v.map { "\(Int(round($0)))%" } ?? "--"
            let rst = resetDescription(head.resetsAt, now: now)
            lines.append("• \(p.name): \(modeLabel) \(pct) (\(head.label) · \(rst))")
        }
        if let t3 = snap.t3Summary, t3.available {
            lines.append("• 今日 \(tokens(t3.today.tokens)) / \(usd(t3.today.costUsd)) · 7日 \(usd(t3.last7d.costUsd)) (缓存节省 \(usd(t3.last7d.cacheSavingsUsd)))")
        }
        return lines.joined(separator: "\n")
    }

    static func relativeSync(_ epochMs: Double?, now: Date = Date()) -> String {
        guard let ms = epochMs, ms > 0 else { return "等待同步" }
        let sec = max(0, Int(now.timeIntervalSince1970 - ms / 1000.0))
        if sec < 15 { return "刚刚更新" }
        if sec < 60 { return "\(sec)秒前" }
        let min = sec / 60
        if min < 60 { return "\(min)分钟前" }
        return "\(min / 60)小时前"
    }

    static func tokens(_ n: Int) -> String {
        if n <= 0 { return "0" }
        let d = Double(n)
        if d >= 1_000_000_000 { return String(format: "%.2fB", d / 1_000_000_000) }
        if d >= 1_000_000 { return String(format: "%.1fM", d / 1_000_000) }
        if d >= 1_000 { return String(format: "%.1fk", d / 1_000) }
        return "\(n)"
    }

    static func usd(_ v: Double) -> String {
        if v >= 1000 { return String(format: "$%.1fk", v / 1000.0) }
        if v >= 100 { return String(format: "$%.0f", v) }
        if v >= 10 { return String(format: "$%.1f", v) }
        return String(format: "$%.2f", v)
    }

    static func shortDate(_ ymd: String) -> String {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return ymd }
        return "\(m)月\(d)日"
    }

    static func monthLabel(_ ymd: String) -> String {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]) else { return "" }
        return "\(m)月"
    }

    static func hoursUntil(_ iso: String?, now: Date = Date()) -> Double? {
        guard let target = parseISO(iso) else { return nil }
        return target.timeIntervalSince(now) / 3600.0
    }

    /// Distinct 1–2 char menu bar badge so Codex (C) and Claude (CL) or Gemini (GM) and Grok (GK) never collide.
    static func menuBarTag(for item: MenuBarSummaryItem) -> String {
        switch item.id {
        case "antigravity": return "A"
        case "codex": return "C"
        case "opencode": return "O"
        case "claude": return "CL"
        case "cursor": return "CU"
        case "copilot": return "CP"
        case "gemini": return "GM"
        case "workbuddy": return "WB"
        case "kimi": return "KM"
        case "deepseek": return "DS"
        case "minimax": return "MM"
        case "openrouter": return "OR"
        case "grok": return "GK"
        case "mimo": return "MI"
        case "zai": return "ZA"
        default: return String(item.shortName.prefix(2)).uppercased()
        }
    }

    /// Masks an email address for screenshots/previews (never used for the live user view).
    static func maskEmail(_ raw: String) -> String {
        guard let at = raw.firstIndex(of: "@") else {
            return raw.count > 4 ? String(raw.prefix(2)) + "••••" : "••••••"
        }
        let name = raw[..<at]
        let domain = raw[at...]
        let prefix = name.prefix(2)
        return "\(prefix)••••\(domain)"
    }
}

// ============================================================================
// Scoped Ticker (Prevents 30s countdown updates from re-rendering charts/heatmaps)
// ============================================================================

final class QuotaClock: ObservableObject {
    @Published var now: Date = Date()
}

// ============================================================================
// Central Observable Store
// ============================================================================

final class QuotaStore: ObservableObject {
    /// Set while running headless `--render-preview` snapshots so visual QA never
    /// mutates the user's persisted preferences or triggers app side effects.
    static var isPreviewing: Bool = false

    private let defaults = UserDefaults.standard
    let clock = QuotaClock()

    @Published var snapshot: QuotaSnapshot?
    @Published var agentHub: AgentHubSnapshot?
    @Published var isRefreshing: Bool = false
    @Published var isScanningAgents: Bool = false
    @Published var isPopoverOpen: Bool = false
    var nowTick: Date {
        get { clock.now }
        set { clock.now = newValue }
    }
    @Published var activeTab: PopoverTab = .quota {
        didSet {
            if activeTab == .agents && agentHub == nil {
                onRequestScanAgents?(false)
            }
        }
    }
    @Published var commandCenterSection: CommandCenterSection = .quota {
        didSet {
            if (commandCenterSection == .agents || commandCenterSection == .mcpSkills) && agentHub == nil {
                onRequestScanAgents?(false)
            }
        }
    }
    @Published var showSettings: Bool = false
    @Published var expandedProviderID: String? = nil
    @Published var lastCopyNotice: Bool = false
    @Published var toastMessage: String? = nil

    // User preferences (never persisted while rendering headless previews)
    @Published var style: AppAppearanceStyle {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(style.rawValue, forKey: "qp2.style")
            onAppearanceChanged?()
        }
    }
    @Published var heatmapPalette: HeatmapPalette {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(heatmapPalette.rawValue, forKey: "qp2.hmPalette")
        }
    }
    @Published var heatmapFilter: HeatmapFilter {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(heatmapFilter.rawValue, forKey: "qp2.hmFilter")
        }
    }
    @Published var heatmapMetric: HeatmapMetric {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(heatmapMetric.rawValue, forKey: "qp2.hmMetric")
        }
    }
    @Published var showRemaining: Bool {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(showRemaining, forKey: "qp2.showRemaining")
            onMenuBarChanged?()
        }
    }
    @Published var menuBarFormat: MenuBarFormat {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(menuBarFormat.rawValue, forKey: "qp2.menuBarFormat")
            onMenuBarChanged?()
        }
    }
    @Published var widgetVisible: Bool {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(widgetVisible, forKey: "qp2.widgetVisible")
            onWidgetChanged?()
        }
    }
    @Published var widgetLayout: WidgetLayoutMode {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(widgetLayout.rawValue, forKey: "qp2.widgetLayout")
            onWidgetChanged?()
        }
    }
    @Published var widgetAlwaysOnTop: Bool {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(widgetAlwaysOnTop, forKey: "qp2.alwaysOnTop")
            onWidgetChanged?()
        }
    }
    @Published var widgetOpacity: Double {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(widgetOpacity, forKey: "qp2.widgetOpacity")
        }
    }
    @Published var showHeatmapInPopover: Bool {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(showHeatmapInPopover, forKey: "qp2.showHeatmapInPopover")
        }
    }
    @Published var refreshIntervalSec: Int {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(refreshIntervalSec, forKey: "qp2.refreshSec")
            onScheduleChanged?()
        }
    }
    @Published var lowQuotaAlertsEnabled: Bool {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(lowQuotaAlertsEnabled, forKey: "qp2.lowQuotaAlerts")
        }
    }
    @Published var lowQuotaThreshold: Int {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(lowQuotaThreshold, forKey: "qp3.lowQuotaThreshold")
        }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            onLaunchAtLoginChanged?(launchAtLogin)
        }
    }
    @Published var hiddenProviders: Set<String> {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(Array(hiddenProviders), forKey: "qp2.hiddenProviders")
            onMenuBarChanged?()
        }
    }
    @Published var enabledExtraProviders: Set<String> {
        didSet {
            guard !QuotaStore.isPreviewing else { return }
            defaults.set(Array(enabledExtraProviders), forKey: "qp3.extraProviders")
            onExtraProvidersChanged?()
        }
    }

    var onAppearanceChanged: (() -> Void)?
    var onMenuBarChanged: (() -> Void)?
    var onWidgetChanged: (() -> Void)?
    var onScheduleChanged: (() -> Void)?
    var onLaunchAtLoginChanged: ((Bool) -> Void)?
    var onExtraProvidersChanged: (() -> Void)?
    var onRequestRefresh: (() -> Void)?
    var onRequestQuit: (() -> Void)?
    var onRequestWidgetContextMenu: (() -> Void)?
    var onRequestResetWidgetPosition: (() -> Void)?
    var onRequestCopySummary: (() -> Void)?
    var onRequestOpenCommandCenter: ((CommandCenterSection) -> Void)?
    var onRequestOpenPopover: (() -> Void)?
    var onRequestScanAgents: ((Bool) -> Void)?
    var onSetCodexModel: ((String) -> Void)?
    var onSetCodexEffort: ((String) -> Void)?
    var onSetClaudeModel: ((String) -> Void)?
    var onApplyClaudeProfile: ((String) -> Void)?
    var onApplyCodexProfile: ((String) -> Void)?
    var onToggleOpenCodeMCP: ((String, Bool) -> Void)?
    var onToggleMCP: ((String, String, Bool) -> Void)?
    var onControlTunnel: ((String, String) -> Void)?
    var onTestNotification: (() -> Void)?
    var onOpenPath: ((String, Bool) -> Void)? // (path, revealInFinder)

    init() {
        self.style = AppAppearanceStyle(rawValue: defaults.string(forKey: "qp2.style") ?? "") ?? .liquidGlass
        self.heatmapPalette = HeatmapPalette(rawValue: defaults.string(forKey: "qp2.hmPalette") ?? "") ?? .githubGreen
        self.heatmapFilter = HeatmapFilter(rawValue: defaults.string(forKey: "qp2.hmFilter") ?? "") ?? .all
        self.heatmapMetric = HeatmapMetric(rawValue: defaults.string(forKey: "qp2.hmMetric") ?? "") ?? .tokens
        self.showRemaining = defaults.object(forKey: "qp2.showRemaining") == nil ? true : defaults.bool(forKey: "qp2.showRemaining")
        self.menuBarFormat = MenuBarFormat(rawValue: defaults.string(forKey: "qp2.menuBarFormat") ?? "") ?? .monochrome
        self.widgetVisible = defaults.object(forKey: "qp2.widgetVisible") == nil ? true : defaults.bool(forKey: "qp2.widgetVisible")
        self.widgetLayout = WidgetLayoutMode(rawValue: defaults.string(forKey: "qp2.widgetLayout") ?? "") ?? .medium
        self.widgetAlwaysOnTop = defaults.object(forKey: "qp2.alwaysOnTop") == nil ? false : defaults.bool(forKey: "qp2.alwaysOnTop")
        let op = defaults.double(forKey: "qp2.widgetOpacity")
        self.widgetOpacity = op >= 0.5 ? op : 0.94
        self.showHeatmapInPopover = defaults.object(forKey: "qp2.showHeatmapInPopover") == nil ? true : defaults.bool(forKey: "qp2.showHeatmapInPopover")
        let sec = defaults.integer(forKey: "qp2.refreshSec")
        self.refreshIntervalSec = sec >= 60 ? sec : 180
        self.lowQuotaAlertsEnabled = defaults.object(forKey: "qp2.lowQuotaAlerts") == nil ? true : defaults.bool(forKey: "qp2.lowQuotaAlerts")
        let thresh = defaults.integer(forKey: "qp3.lowQuotaThreshold")
        self.lowQuotaThreshold = (5...35).contains(thresh) ? thresh : 15
        let agentPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.t3.quotapulse.plist").path
        self.launchAtLogin = FileManager.default.fileExists(atPath: agentPath)
        self.hiddenProviders = Set(defaults.stringArray(forKey: "qp2.hiddenProviders") ?? [])
        self.enabledExtraProviders = Set(defaults.stringArray(forKey: "qp3.extraProviders") ?? [])
    }

    func toggleExtraProvider(_ id: String) {
        if enabledExtraProviders.contains(id) {
            enabledExtraProviders.remove(id)
        } else {
            enabledExtraProviders.insert(id)
        }
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            if self?.toastMessage == msg {
                self?.toastMessage = nil
            }
        }
    }

    private static let coreProviderIDs: Set<String> = ["antigravity", "codex", "opencode"]

    private func isProviderVisible(_ id: String) -> Bool {
        if hiddenProviders.contains(id) { return false }
        return QuotaStore.coreProviderIDs.contains(id) || enabledExtraProviders.contains(id)
    }

    var visibleProviders: [ProviderQuota] {
        (snapshot?.providers ?? []).filter { isProviderVisible($0.id) }
    }

    var visibleMenuSummary: [MenuBarSummaryItem] {
        (snapshot?.menuBarSummary ?? []).filter { isProviderVisible($0.id) }
    }

    func toggleProviderVisibility(_ id: String) {
        if hiddenProviders.contains(id) {
            hiddenProviders.remove(id)
            if let p = snapshot?.providers.first(where: { $0.id == id }), p.status == "paused" || p.windows.isEmpty {
                onRequestRefresh?()
            }
        } else if visibleProviders.count > 1 {
            hiddenProviders.insert(id)
        }
    }

    func metricValue(_ win: QuotaWindow?) -> Double? {
        guard let w = win else { return nil }
        return showRemaining ? w.remainingPercent : w.usedPercent
    }

    var savedWidgetOrigin: NSPoint? {
        get {
            guard defaults.object(forKey: "qp2.wx") != nil else { return nil }
            return NSPoint(x: defaults.double(forKey: "qp2.wx"), y: defaults.double(forKey: "qp2.wy"))
        }
        set {
            if let p = newValue {
                defaults.set(Double(p.x), forKey: "qp2.wx")
                defaults.set(Double(p.y), forKey: "qp2.wy")
            }
        }
    }
}
