import FrogCore

/// LLM usage's choices, under `llm-usage` in settings.json. Where Claude Code's folder is and the Claude accounts'
/// labels are this Mac's own and stay out of it (`UsageLocalState`).
struct LLMUsageSettings: FeatureSettings {
    static let providers = ["Claude", "OpenAI"]
    static let ranges = ["24h", "7d", "30d"]
    static let metrics = TokenMetric.allCases.map(\.rawValue)
    static let loginSources = ClaudeLoginSource.allCases.map(\.rawValue)
    static let accountsViews = ["each", "combined"]
    static let accountsMenuBarWindows = ["session", "week"]
    static let menuBarStyles = UsageMenuBarStyle.allCases.map(\.rawValue)
    static let menuBarPalettes = UsageMenuBarPalette.allCases.map(\.rawValue)

    /// The provider the menu bar, popup and page show: "Claude" or "OpenAI".
    var provider = "Claude"
    /// The activity period: "24h", "7d" or "30d". OpenAI's account days come by the week and the month only.
    var range = "7d"
    /// The chart's metric: "API cost", "Input", "Output", "Cache write" or "Cache read".
    var metric = "API cost"
    /// Where Claude limits are read: "Automatic", "Claude Code", "Claude Desktop", "OpenCode" or "Pi".
    var loginSource = "Automatic"
    /// Shows each Claude account found on this Mac instead of one.
    var claudeAccounts = false
    /// "each" or "combined".
    var claudeAccountsView = "each"
    /// The window the menu bar shows per account: "session" or "week".
    var claudeAccountsMenuBar = "session"
    /// An item of its own in the menu bar.
    var menuBarItem = true
    /// How the menu bar item draws its limits: "numbers", "segments", "bars" or "columns".
    var menuBarStyle = "numbers"
    /// Its colours: "clean", "level" or "spectrum".
    var menuBarPalette = "clean"

    init() {}

    private enum CodingKeys: String, CodingKey {
        case provider, range, metric, loginSource, claudeAccounts, claudeAccountsView, claudeAccountsMenuBar
        case menuBarItem, menuBarStyle, menuBarPalette
    }

    /// Choices saved before a field existed, or of the wrong type, load with that field's default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? values.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        let defaults = Self()
        provider = read(.provider, defaults.provider)
        range = read(.range, defaults.range)
        metric = read(.metric, defaults.metric)
        loginSource = read(.loginSource, defaults.loginSource)
        claudeAccounts = read(.claudeAccounts, defaults.claudeAccounts)
        claudeAccountsView = read(.claudeAccountsView, defaults.claudeAccountsView)
        claudeAccountsMenuBar = read(.claudeAccountsMenuBar, defaults.claudeAccountsMenuBar)
        menuBarItem = read(.menuBarItem, defaults.menuBarItem)
        menuBarStyle = read(.menuBarStyle, defaults.menuBarStyle)
        menuBarPalette = read(.menuBarPalette, defaults.menuBarPalette)
        self = validated
    }

    /// Unknown values replaced by their defaults; OpenAI's 24 hours by 7 days.
    var validated: LLMUsageSettings {
        var next = self
        if !Self.providers.contains(next.provider) { next.provider = "Claude" }
        if !Self.ranges.contains(next.range) || (next.provider == "OpenAI" && next.range == "24h") { next.range = "7d" }
        if !Self.metrics.contains(next.metric) { next.metric = "API cost" }
        if !Self.loginSources.contains(next.loginSource) { next.loginSource = "Automatic" }
        if !Self.accountsViews.contains(next.claudeAccountsView) { next.claudeAccountsView = "each" }
        if !Self.accountsMenuBarWindows.contains(next.claudeAccountsMenuBar) { next.claudeAccountsMenuBar = "session" }
        if !Self.menuBarStyles.contains(next.menuBarStyle) { next.menuBarStyle = "numbers" }
        if !Self.menuBarPalettes.contains(next.menuBarPalette) { next.menuBarPalette = "clean" }
        return next
    }
}
