// LLM usage's page: the plan limits, the token activity, the Claude accounts and the menu bar item.
import AppKit
import FrogKit
import SwiftUI

struct UsagePage: View {
    let model: LLMUsageModel

    var body: some View {
        let provider = model.preferences.provider
        FrogPage {
            FrogPageHeader("LLM usage", subtitle: "Plan limits and token use of your coding tools") {
                IconAction("Refresh", symbol: "arrow.clockwise", bordered: true) { model.refresh() }
                    .help("Read the plan limits and logs again")
            }
            // Which service the page shows: both names in sight, so the choice explains itself.
            FrogSegments(model.providers, selected: provider, title: { $0 }) { model.selectProvider($0) }
                .accessibilityLabel("Provider")
            if provider == Provider.claude.rawValue, model.accountsNoticeVisible { UsageAccountsNotice(model: model) }
            if model.shownAccounts().isEmpty {
                UsageLimitsSection(model: model)
            } else {
                FrogSection("Limits") { UsageAccountsLimits(model: model).padding(.vertical, 10) }
            }
            UsageActivitySection(model: model)
            UsageHistorySections(model: model)
            if provider == Provider.claude.rawValue { UsageClaudeSection(model: model) }
            FrogSection("Menu bar") {
                FrogRow("Show in the menu bar", caption: "The session and week, or the period’s API estimate") {
                    Toggle("Show in the menu bar", isOn: Binding(get: { model.preferences.menuBarItem },
                                                                 set: { on in model.update { $0.menuBarItem = on } }))
                        .labelsHidden()
                }
                if model.preferences.menuBarItem {
                    UsageMenuBarStyleGallery(
                        style: UsageMenuBarStyle(choice: model.preferences.menuBarStyle),
                        palette: UsageMenuBarPalette(choice: model.preferences.menuBarPalette),
                        render: { Self.menuBarPreview($0, $1, dark: $2) },
                        chooseStyle: { style in model.update { $0.menuBarStyle = style.rawValue } },
                        choosePalette: { palette in model.update { $0.menuBarPalette = palette.rawValue } })
                }
            }
        }
        // The settings window keeps this page after it is closed or minimised, so its window says whether anyone sees it.
        .background(UsageWindowVisibility { model.setPresented($0, for: .page) })
    }

    /// Sample readings for comparing styles in the gallery.
    static let menuBarSample = UsageReadoutFace(provider: Provider.claude.rawValue, windows: [
        UsageWindow(id: "five_hour", title: "Session", percentage: 37, resetsAt: nil, duration: 5 * 3600),
        UsageWindow(id: "seven_day", title: "Week", percentage: 81, resetsAt: nil, duration: 7 * 86_400),
    ])

    static func menuBarPreview(_ style: UsageMenuBarStyle, _ palette: UsageMenuBarPalette, dark: Bool) -> NSImage {
        var face = menuBarSample
        face.style = style
        face.palette = palette
        face.dark = palette != .clean && dark
        return UsageReadout.image(face)
    }
}

// MARK: Limits

/// The one account's or provider's plan windows, with where they came from beside the title.
private struct UsageLimitsSection: View {
    let model: LLMUsageModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let now = UsageClock.now
            let provider = model.preferences.provider
            let windows = model.windows(provider: provider, now: now)
            let status = model.status(provider: provider)
            FrogSection("Limits") {
                HStack(spacing: 6) {
                    if let source = model.planSource(provider: provider), let updated = model.planUpdatedAt(provider: provider) {
                        Text("\(source) · \(usageAge(updated, now: now))")
                            .help(updated.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let plan = model.planName(provider: provider) { UsagePlanBadge(plan: plan) }
                }.help(provider == Provider.claude.rawValue ? model.accountLabel ?? "" : "")
            } content: {
                let normal = status == LLMUsageModel.newestCodex
                if windows.isEmpty {
                    FrogRowNote(normal ? "No current reading" : status).textSelection(.enabled)
                } else {
                    UsageWindowGrid(windows: windows, now: now).padding(.vertical, 10)
                }
                let redundantUpdated = model.planUpdatedAt(provider: provider) != nil && status.hasPrefix("Updated ")
                if !normal, !windows.isEmpty, status != LLMUsageModel.notReading, !redundantUpdated {
                    FrogRowNote(status).textSelection(.enabled)
                }
                if provider == Provider.claude.rawValue, model.needsClaudeSignIn {
                    FrogRow("Claude Code login") {
                        Button(model.checkingClaudeSignIn ? "Checking…" : "Sign in…") { ClaudeSignIn.start(model) }
                            .buttonStyle(.frog()).disabled(model.checkingClaudeSignIn)
                    }
                }
                if let extra = model.extraUsage(provider: provider) {
                    FrogRow("Extra usage") {
                        Text(extra.used + (extra.limit.map { " of \($0)" } ?? "")).font(FrogType.small).monospacedDigit()
                            .foregroundStyle(extra.fraction.map { $0 >= 0.8 ? FrogStyle.level($0, warning: 0.8, critical: 0.95) : FrogStyle.muted } ?? FrogStyle.muted)
                    }
                } else if let credits = model.credits(provider: provider) {
                    FrogRow("Credits") { Text(credits).font(FrogType.small).foregroundStyle(FrogStyle.muted) }
                }
            }
        }
    }
}

// MARK: Activity

/// Token activity over the chosen period: the total, the chart, the totals by kind, models and sources.
private struct UsageActivitySection: View {
    let model: LLMUsageModel
    var body: some View {
        let settings = model.preferences
        let chart = model.chart(provider: settings.provider, range: settings.range, metric: settings.metric)
        FrogSection("Activity") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    UsageActivityTotal(model: model, chart: chart, page: true)
                    Spacer(minLength: FrogStyle.space12)
                    FrogSegments(model.ranges, selected: settings.range, title: usageRangeTitle) { range in
                        model.update { $0.range = range }
                    }.accessibilityLabel("Activity period")
                }
                UsageActivityChart(model: model, chart: chart, compact: false)
            }.padding(.vertical, 10)
            if model.loaded, chart.hasActivity { UsageTokenTotals(model: model, chart: chart).padding(.bottom, 10) }
            UsageActivityNotes(model: model, chart: chart, compact: false)
            if settings.provider == Provider.openai.rawValue, !model.hasAccountActivity {
                FrogRowNote("Showing this Mac’s logs. Account activity is unavailable.")
            }
        }
        if model.loaded, chart.hasActivity, !chart.models.isEmpty {
            FrogSection("Models") {
                ForEach(chart.models) { row in
                    FrogRow(row.name) { Text(model.format(row.value, metric: settings.metric)).monospacedDigit() }.help(row.name)
                }
            }
        }
        if model.loaded, !chart.sources.isEmpty {
            FrogSection("Sources") {
                ForEach(chart.sources) { source in
                    FrogRow(source.name) { Text(model.format(source.value, metric: settings.metric)).monospacedDigit() }
                }
            }
        }
    }
}

/// The period's tokens by kind; choosing one makes it the chart's metric.
private struct UsageTokenTotals: View {
    let model: LLMUsageModel
    let chart: UsageChart
    var body: some View {
        HStack(spacing: FrogStyle.space4) {
            UsageTokenTotal(title: "Total tokens", value: model.format(chart.totalTokens, metric: TokenMetric.input.rawValue), choosable: false)
                .help("Uncached input, cache reads, cache writes and output.")
            ForEach(chart.totals) { total in
                let chosen = total.name == model.preferences.metric
                let title = total.name == TokenMetric.cost.rawValue ? "API estimate" : total.label
                Button {
                    model.update { $0.metric = total.name }
                } label: {
                    UsageTokenTotal(title: title, value: model.format(total.value, metric: total.name), chosen: chosen)
                }
                .buttonStyle(.plain)
                .help(chosen ? "" : "Show \(total.name == TokenMetric.cost.rawValue ? "the API estimate" : total.label.lowercased()) in the chart")
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }.padding(.horizontal, -FrogStyle.rowPadding)
    }
}

private struct UsageTokenTotal: View {
    let title: String
    let value: String
    var choosable = true
    var chosen = false
    @State private var hovering = false
    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            HStack(spacing: 5) {
                if chosen { Circle().fill(FrogStyle.series).frame(width: 6, height: 6) }
                Text(title).font(FrogType.small).foregroundStyle(chosen ? FrogStyle.ink : FrogStyle.muted).lineLimit(1)
            }
            Text(value).font(UsageFont.figure).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, FrogStyle.rowPadding).padding(.vertical, FrogStyle.space6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .frogRowHighlight(hovering: hovering && choosable && !chosen, selected: chosen)
        .onHover { hovering = $0 }
    }
}

// MARK: Lifetime and plan history

private struct UsageHistorySections: View {
    let model: LLMUsageModel
    var body: some View {
        if let lifetime = model.lifetime(provider: model.preferences.provider) {
            FrogSection(lifetime.title) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                    ForEach(lifetime.statistics) { statistic in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(statistic.name).font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                            Text(statistic.value).font(UsageFont.figure).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.vertical, 10)
            }.help([lifetime.detail, lifetime.note].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        if model.preferences.provider == Provider.openai.rawValue, !model.planHistory.isEmpty {
            FrogSection("Recent plan usage") {
                if let updated = model.planHistoryUpdatedAt {
                    Text(updated.formatted(date: .abbreviated, time: .shortened))
                        .help("A daily report over all devices; it can lag the live limits.")
                }
            } content: {
                ForEach(model.planHistory.prefix(5)) { period in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(period.start.formatted(date: .abbreviated, time: .omitted)) – \(period.end.formatted(date: .abbreviated, time: .omitted))")
                            Spacer()
                            Text(String(format: "%.1f%%", period.used)).monospacedDigit()
                        }.font(FrogType.small)
                        FrogMeter(period.used / 100, tint: FrogStyle.accent)
                        ForEach(Array(period.byModel.prefix(4).enumerated()), id: \.offset) { _, row in
                            HStack {
                                Text(row.name)
                                Spacer()
                                Text(String(format: "%.1f%%", row.value)).monospacedDigit()
                            }.font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                        }
                    }.padding(.vertical, 8)
                }
            }
        }
    }
}

// MARK: Claude

/// Where Claude limits are read: one login, or each account Frog found on this Mac.
private struct UsageClaudeSection: View {
    let model: LLMUsageModel
    @State private var liveSetup: UsageAccountSummary?

    var body: some View {
        let preferences = model.preferences
        let accounts = model.claudeAccountsEnabled ? model.accounts() : []
        FrogSection("Claude") {
            if model.claudeAccountsEnabled {
                FrogAddButton("Add folder") { addFolder() }
                    .help("A Claude app data folder or a Claude Code folder Frog did not find")
            }
        } content: {
            // Offered once two accounts are found, and kept while on, so it can be turned on after Not now.
            if preferences.claudeAccounts || model.detectedAccountCount >= 2 {
                FrogRow("Each account", caption: "Live readings need a Claude Code sign-in per account") {
                    Toggle("Each account", isOn: Binding(get: { model.preferences.claudeAccounts },
                                                         set: { on in model.update { $0.claudeAccounts = on } }))
                        .labelsHidden()
                }
            }
            if model.claudeAccountsEnabled {
                if accounts.isEmpty {
                    FrogRowNote(model.searchingClaudeAccounts ? "Looking for Claude accounts…" : "No Claude account found")
                }
                ForEach(accounts) { account in
                    UsageAccountSettingsRow(model: model, account: account) { liveSetup = account }.padding(.vertical, 8)
                }
                // One account is shown as always, so the choices only matter from two on.
                if accounts.count >= 2 {
                    FrogRow("Show limits") {
                        FrogDropdown(selected: preferences.claudeAccountsView, sections: [FrogDropdownSection(values: LLMUsageSettings.accountsViews)],
                                     width: 150, item: { FrogDropdownItem($0 == "combined" ? "Combined" : "Each account") }) { view in
                            model.update { $0.claudeAccountsView = view }
                        }
                    }.help(preferences.claudeAccountsView == "combined"
                           ? "One value per limit over the included accounts, weighted by plan size when every plan is known" : "")
                    if preferences.claudeAccountsView == "each", accounts.filter(\.included).count >= 2 {
                        FrogRow("Menu bar shows") {
                            FrogDropdown(selected: preferences.claudeAccountsMenuBar,
                                         sections: [FrogDropdownSection(values: LLMUsageSettings.accountsMenuBarWindows)],
                                         width: 150, item: { FrogDropdownItem($0 == "week" ? "Week" : "Session") }) { window in
                                model.update { $0.claudeAccountsMenuBar = window }
                            }
                        }
                    }
                }
            } else {
                FrogRow("Login", caption: "Where Claude plan limits are read from") {
                    FrogDropdown(selected: model.loginSource, sections: [FrogDropdownSection(values: LLMUsageSettings.loginSources)],
                                 width: 150, item: { FrogDropdownItem($0) }) { source in
                        model.update { $0.loginSource = source }
                    }.accessibilityLabel("Claude login source")
                }
                FrogRow("Claude Code folder") {
                    Button(model.claudeConfigDirectory.lastPathComponent + "…") { chooseClaudeFolder() }
                        .buttonStyle(.frog()).help(model.claudeConfigDirectory.path)
                }
            }
        }
        .alert(liveSetup.map { ClaudeSignIn.liveSetupTitle($0.label) } ?? "",
               isPresented: Binding(get: { liveSetup != nil }, set: { if !$0 { liveSetup = nil } }), presenting: liveSetup) { account in
            Button("Open Terminal") { ClaudeSignIn.startLiveSetup(model, account: account.id) }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text(ClaudeSignIn.liveSetupMessage(account.label))
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Add"
        panel.message = "Choose a Claude app data folder or a Claude Code folder."
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            model.addClaudeAccountFolder(folder)
        }
    }

    private func chooseClaudeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = model.claudeConfigDirectory
        panel.message = "Choose the Claude Code folder for the plan login and lifetime stats."
        panel.begin { response in
            guard response == .OK, let directory = panel.url else { return }
            model.selectClaudeConfigDirectory(directory)
        }
    }
}

/// One account on the page. Its login's e-mail address shows only on hover, so a screenshot of the page shows labels.
private struct UsageAccountSettingsRow: View {
    let model: LLMUsageModel
    let account: UsageAccountSummary
    let setUpLiveReadings: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                UsageAccountLabelField(label: account.label) { model.renameAccount(account.id, to: $0) }
                if let plan = account.plan { UsagePlanBadge(plan: plan) }
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(reading(at: UsageClock.now)).font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
                        .help(account.age?.formatted(date: .abbreviated, time: .shortened) ?? "")
                }
                Spacer(minLength: 8)
                Toggle("Include", isOn: Binding(get: { account.included }, set: { model.setAccountIncluded(account.id, $0) }))
                    .labelsHidden().toggleStyle(.frogSwitch)
                    .help("Counts in the menu bar and in combined limits")
            }
            HStack(spacing: 6) {
                ForEach(account.sources, id: \.self) { source in
                    Text(source).font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(FrogStyle.control, in: RoundedRectangle(cornerRadius: FrogStyle.smallRadius))
                        .help(source)
                }
                if let note = account.mergedNote {
                    Image(systemName: "link").font(FrogType.caption).foregroundStyle(FrogStyle.muted).help(note).accessibilityLabel(note)
                }
            }
            if let warning = account.warning {
                Label { Text(warning) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(FrogStyle.warning) }
                    .font(FrogType.caption).foregroundStyle(FrogStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
            if account.needsLiveSetup {
                Button("Set up live readings…", action: setUpLiveReadings).buttonStyle(.frog())
                    .help("Signs Claude Code in as \(account.label), so Frog can check its limits with Anthropic")
            } else if account.needsSignIn {
                Button(account.checkingSignIn ? "Checking the login…" : "Sign in to Claude Code…") { ClaudeSignIn.start(model, account: account.id) }
                    .buttonStyle(.frog()).disabled(account.checkingSignIn)
                    .help("Opens Terminal to sign in to Claude Code as \(account.label), in this account’s own Claude Code folder")
            }
        }.help(model.accountLogin(for: account.id) ?? "")
    }

    /// "3 min ago · Claude app", "No reading yet".
    private func reading(at now: Date) -> String {
        guard let age = account.age else { return "No reading yet" }
        return [usageAge(age, now: now), account.readingSource].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Renames on Return or when the field loses focus; the model trims, shortens and keeps labels unique.
private struct UsageAccountLabelField: View {
    let label: String
    let rename: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        FrogTextField("Label", text: $text)
            .font(FrogType.label)
            .padding(.horizontal, 8).frame(width: 120)
            .frogControlSurface(height: FrogStyle.compactHeight)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, focused in if !focused { commit() } }
            .onChange(of: label) { _, label in text = label }
            .onAppear { text = label }
            .accessibilityLabel("Account label").help("Rename this account; an empty label returns to the default")
    }

    private func commit() {
        guard text != label else { return }
        rename(text)
        text = label
    }
}
