import AppKit
import FrogCore
import FrogInput
import FrogIntelligence
import FrogKit
import FrogStorage
public import SwiftUI
import UniformTypeIdentifiers

/// The Writing settings page: rules list, selection bubble settings, feedback/history preferences, and recent runs.
public struct WritingPage: View {
    @Bindable var model: WritingModel
    @State private var editingRule: WritingRule?
    @State private var tryingRule: WritingRule?
    @State private var confirmingClearHistory = false
    @State private var copiedRecordID: UUID?

    public init(model: WritingModel) {
        self.model = model
    }

    public var body: some View {
        FrogPage {
            FrogPageHeader("Writing", subtitle: "Rewrite selected text with your rules") {
                IconMenu("Add from template", symbol: "sparkles", bordered: true) {
                    Section("Starter templates") {
                        ForEach(WritingRule.templates) { template in
                            Button(template.name) {
                                var fresh = template
                                fresh.id = UUID()
                                editingRule = fresh
                            }
                        }
                    }
                    Section {
                        Button("Restore default rules") {
                            model.resetDefaultRules()
                        }
                    }
                }
                FrogAddButton("Add rule") {
                    editingRule = WritingRule()
                }
                .keyboardShortcut("n", modifiers: .command)
            }

            if case .failed(let ruleName, let message) = model.lastOutcome {
                failureBanner(ruleName: ruleName, message: message)
            }

            rulesSection
            bubbleSection
            preferencesSection
            historySection
        }
        .buttonStyle(.frog())
        .task {
            await model.refreshHistory()
        }
        .sheet(item: $editingRule) { rule in
            WritingRuleEditor(model: model, rule: rule) { copy in
                editingRule = copy
            }
            .id(rule.id)
        }
        .sheet(item: $tryingRule) { rule in
            WritingTryView(model: model, rule: rule)
        }
        .confirmationDialog(
            "Clear writing history?",
            isPresented: $confirmingClearHistory,
            titleVisibility: .visible
        ) {
            Button("Clear history", role: .destructive) {
                Task { await model.clearHistory() }
            }
        } message: {
            Text("Saved writing runs will be removed. Your clipboard history is kept.")
        }
    }

    // MARK: Failure banner

    private func failureBanner(ruleName: String?, message: String) -> some View {
        HStack(spacing: FrogStyle.space12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(FrogStyle.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                Text(ruleName.map { "\($0) could not finish" } ?? "Writing could not finish")
                    .font(FrogType.section)
                    .foregroundStyle(FrogStyle.ink)
                Text(message)
                    .font(FrogType.small)
                    .foregroundStyle(FrogStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: FrogStyle.space8)
            if let result = model.lastResult, !result.isEmpty {
                Button("Copy result") {
                    model.copyLastResult()
                }
                .buttonStyle(.frog(.primary))
            }
            IconAction("Dismiss", symbol: "xmark") {
                model.dismissOutcome()
            }
        }
        .padding(.horizontal, FrogStyle.rowInset)
        .padding(.vertical, FrogStyle.space12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: FrogStyle.cardRadius, style: .continuous)
                .fill(FrogStyle.warning.opacity(0.12))
        )
    }

    // MARK: Rules section

    @ViewBuilder
    private var rulesSection: some View {
        let rules = model.rules
        if rules.isEmpty {
            FrogEmptyState(
                symbol: WritingFeature.info.symbol,
                title: "No rules yet",
                message: "Add a rule to rewrite, fix grammar, or translate selected text in any app.",
                tint: .green
            ) {
                HStack(spacing: FrogStyle.space8) {
                    Button("Add rule") { editingRule = WritingRule() }
                        .buttonStyle(.frog(.primary))
                    Button("Restore defaults") { model.resetDefaultRules() }
                        .buttonStyle(.frog())
                }
            }
        } else {
            FrogSection("Rules", count: rules.count) {
                ForEach(rules) { rule in
                    WritingRuleRow(
                        rule: rule,
                        caption: model.caption(for: rule),
                        issue: model.shortcutIssues[rule.id],
                        canTry: rule.enabled && !model.isProcessing,
                        input: model.input,
                        edit: { editingRule = rule },
                        tryIt: { tryingRule = rule },
                        duplicate: { model.duplicateRule(id: rule.id) },
                        delete: { model.deleteRule(id: rule.id) },
                        setEnabled: { model.setRuleEnabled($0, id: rule.id) },
                        setShortcut: { model.setRuleShortcut($0, id: rule.id) }
                    )
                }
            }
        }
    }

    // MARK: Selection bubble section

    private var bubbleSection: some View {
        let bubble = model.settings.value.bubble
        return FrogSection("Selection bubble") {
            FrogRow("Show after selecting text", caption: "Offers your writing rules beside the selection") {
                Toggle("Show after selecting text", isOn: Binding(
                    get: { model.settings.value.bubble.enabled },
                    set: { model.settings.value.bubble.enabled = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.frogSwitch)
            }
            if bubble.enabled {
                FrogRow("Longest selection", caption: "Longer selections do not show the bubble") {
                    let choices = Set(BubbleSettings.characterChoices + [bubble.maxCharacters]).sorted()
                    FrogDropdown(
                        selection: Binding(
                            get: { model.settings.value.bubble.maxCharacters },
                            set: { model.settings.value.bubble.maxCharacters = BubbleSettings.clamp($0) }
                        ),
                        options: choices,
                        width: 170,
                        title: { "\($0.formatted()) characters" }
                    )
                }
                FrogRow("Never show in", caption: excludedAppsCaption(bubble.excludedApps)) {
                    IconMenu("Change excluded apps", symbol: "plus") {
                        Section("Add") {
                            Button("Choose an App…") { chooseExcludedApp() }
                            ForEach(runningApps(excluding: bubble.excludedApps), id: \.id) { app in
                                Button(app.name) { model.addExcludedApp(app.id) }
                            }
                        }
                        if !bubble.excludedApps.isEmpty {
                            Section("Remove") {
                                ForEach(bubble.excludedApps, id: \.self) { id in
                                    Button(Self.displayName(for: id)) {
                                        model.removeExcludedApp(id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Preferences section

    private var preferencesSection: some View {
        FrogSection("Feedback & History") {
            FrogRow("Show progress indicator", caption: "Displays a small status pill while a rule runs") {
                Toggle("Show progress indicator", isOn: Binding(
                    get: { model.settings.value.showIndicator },
                    set: { model.settings.value.showIndicator = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.frogSwitch)
            }
            FrogRow("Save run history", caption: "Keeps recent rewrites so you can review or copy them") {
                Toggle("Save run history", isOn: Binding(
                    get: { model.settings.value.recordHistory },
                    set: { model.settings.value.recordHistory = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.frogSwitch)
            }
        }
    }

    // MARK: Recent history section

    @ViewBuilder
    private var historySection: some View {
        FrogSection("Recent history", count: model.history.count, accessory: {
            if !model.history.isEmpty {
                Button("Clear") { confirmingClearHistory = true }
                    .buttonStyle(.frog(.ghost))
            }
        }) {
            if model.historyUnavailable {
                FrogRowNote("Run history is temporarily unavailable.", tone: FrogStyle.warning)
            } else if model.history.isEmpty {
                FrogRowNote("Runs will appear here after you trigger a writing rule.")
            } else {
                ForEach(model.history.prefix(20)) { record in
                    WritingHistoryRow(
                        record: record,
                        copied: copiedRecordID == record.id,
                        copy: {
                            model.copyHistoryOutput(record)
                            copiedRecordID = record.id
                            let id = record.id
                            Task {
                                try? await Task.sleep(for: FrogMotion.confirmation)
                                if copiedRecordID == id { copiedRecordID = nil }
                            }
                        },
                        delete: {
                            Task { await model.deleteHistory(id: record.id) }
                        }
                    )
                }
            }
        }
    }

    // MARK: Excluded app helpers

    private func excludedAppsCaption(_ bundleIDs: [String]) -> String {
        let names = bundleIDs.map(Self.displayName(for:)).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        guard !names.isEmpty else { return "No excluded apps" }
        if names.count <= 3 {
            return names.formatted(.list(type: .and))
        }
        return names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
    }

    private func runningApps(excluding excluded: [String]) -> [(id: String, name: String)] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set(excluded)
        return NSWorkspace.shared.runningApplications.compactMap { app -> (id: String, name: String)? in
            guard app.activationPolicy == .regular,
                  let id = app.bundleIdentifier,
                  id != own,
                  seen.insert(id).inserted else { return nil }
            return (id, app.localizedName ?? id)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func chooseExcludedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        model.addExcludedApp(bundleID)
    }

    private static let knownAppNames: [String: String] = [
        "com.1password.1password": "1Password",
        "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden",
        "com.apple.keychainaccess": "Keychain Access",
        "com.apple.Passwords": "Passwords",
    ]

    private static func displayName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        return knownAppNames[bundleID] ?? bundleID
    }
}

// MARK: Rule row

private struct WritingRuleRow: View {
    let rule: WritingRule
    let caption: String
    let issue: String?
    let canTry: Bool
    let input: any InputService
    let edit: () -> Void
    let tryIt: () -> Void
    let duplicate: () -> Void
    let delete: () -> Void
    let setEnabled: (Bool) -> Void
    let setShortcut: (KeyCombo?) -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FrogRow(rule.name, caption: caption, icon: {
                RuleIconTile(rule: rule)
            }) {
                HStack(spacing: FrogStyle.space8) {
                    HStack(spacing: FrogStyle.space4) {
                        Button("Try") { tryIt() }
                            .buttonStyle(.frog())
                            .disabled(!canTry)
                            .accessibilityLabel("Try \(rule.name)")
                        IconAction("Edit \(rule.name)", symbol: "pencil", action: edit)
                    }
                    .opacity(hovering ? 1 : 0)
                    .animation(hovering ? nil : FrogMotion.hoverOut, value: hovering)

                    ShortcutRecorder(
                        Binding(get: { rule.shortcut }, set: { setShortcut($0) }),
                        for: rule.actionID,
                        input: input
                    )

                    Toggle("Enable \(rule.name)", isOn: Binding(get: { rule.enabled }, set: { setEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.frogSwitch)
                }
            }
            if let issue {
                FrogRowNote(issue, tone: FrogStyle.warning)
            }
        }
        .padding(.horizontal, FrogStyle.space8)
        .contentShape(Rectangle())
        .frogRowHighlight(hovering: hovering)
        .padding(.horizontal, -FrogStyle.space8)
        .onHover { hovering = $0 }
        .onTapGesture { edit() }
        .contextMenu {
            Button("Edit…", systemImage: "pencil", action: edit)
            Button("Try…", systemImage: "play", action: tryIt).disabled(!canTry)
            Button("Duplicate", systemImage: "plus.square.on.square", action: duplicate)
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive, action: delete)
        }
        .accessibilityAction(named: Text("Edit"), edit)
        .accessibilityAction(named: Text("Try")) { if canTry { tryIt() } }
    }
}

// MARK: History row

private struct WritingHistoryRow: View {
    let record: RunRecord
    let copied: Bool
    let copy: () -> Void
    let delete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: FrogStyle.space12) {
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                HStack(spacing: FrogStyle.space6) {
                    Text(record.action)
                        .font(FrogType.bodyMedium)
                        .foregroundStyle(FrogStyle.ink)
                        .lineLimit(1)
                    if let interruption = record.interruption, !interruption.isEmpty {
                        FrogBadge(interruption.capitalized, tone: .warning)
                    } else if !record.model.isEmpty {
                        FrogBadge(record.model, tone: .neutral)
                    }
                    Spacer(minLength: FrogStyle.space4)
                    Text(record.date, style: .relative)
                        .font(FrogType.caption)
                        .foregroundStyle(FrogStyle.muted)
                }
                let preview = record.output.isEmpty ? record.input : record.output
                if !preview.isEmpty {
                    Text(preview.replacingOccurrences(of: "\n", with: " "))
                        .font(FrogType.small)
                        .foregroundStyle(FrogStyle.muted)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            HStack(spacing: FrogStyle.space4) {
                IconAction(copied ? "Copied" : "Copy result", symbol: copied ? "checkmark" : "doc.on.doc", action: copy)
                IconAction("Delete entry", symbol: "trash", destructive: true, action: delete)
            }
            .opacity(hovering || copied ? 1 : 0.6)
        }
        .padding(.vertical, FrogStyle.space6)
        .padding(.horizontal, FrogStyle.space8)
        .frogRowHighlight(hovering: hovering)
        .padding(.horizontal, -FrogStyle.space8)
        .onHover { hovering = $0 }
    }
}
