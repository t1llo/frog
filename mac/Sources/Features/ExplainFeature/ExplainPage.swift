import FrogCore
import FrogInput
import FrogIntelligence
import FrogKit
import SwiftUI

/// The Explain settings page: shortcut, context & style instructions, model override, panel dismissal preferences,
/// and searchable recent Explain history.
struct ExplainPage: View {
    let feature: ExplainFeature
    let input: any InputService
    let languageModel: any LanguageModelService
    let modelManager: ModelManager?

    @State private var search = ""
    @State private var expandedID: UUID?
    @State private var copiedHistoryID: UUID?
    @State private var confirmingClear = false

    private var settings: ExplainSettings { feature.settings.value }
    private var controller: ExplainController { feature.controller }

    var body: some View {
        FrogPage {
            FrogPageHeader("Explain", subtitle: "Select text, press the shortcut, read the answer")
            askingSection
            answersSection
            historySection
        }
        .buttonStyle(.frog())
        .task {
            controller.loadHistory()
        }
        .confirmationDialog("Clear Explain history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                controller.clearHistory()
            }
        } message: {
            Text("Past explanations and their follow-ups will be removed. Writing and Dictation history stay untouched.")
        }
    }

    // MARK: Asking

    private var askingSection: some View {
        FrogSection("Asking") {
            FrogRow("Shortcut", caption: "Select text in any app, then press it") {
                ShortcutRecorder(binding(\.shortcut), for: ExplainFeature.selectionAction, input: input)
            }
            if let problem = controller.shortcutProblem {
                FrogRowNote(problem, tone: FrogStyle.warning)
            }
            FrogRow("Surrounding text", caption: "Also sends the sentence or paragraph around the selection") {
                Toggle("Surrounding text", isOn: binding(\.includeContext)).labelsHidden()
            }
            FrogRow("Style", caption: settings.style.summary) {
                FrogDropdown(selection: binding(\.style), options: ExplainStyle.allCases, width: 180) { $0.title }
            }
            if settings.style == .custom {
                customInstructionsEditor
            }
        }
    }

    private var customInstructionsEditor: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space8) {
            HStack {
                Text("Custom instructions")
                    .font(FrogType.small)
                    .foregroundStyle(FrogStyle.muted)
                Spacer()
                Button("Reset to default") {
                    feature.settings.value.customInstructions = ExplainStyle.conciseInstructions
                }
                .buttonStyle(.frog(.ghost, small: true))
            }
            TextEditor(text: binding(\.customInstructions))
                .font(FrogType.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 84, maxHeight: 140)
                .padding(FrogStyle.space6)
                .frogControlSurface(height: nil)
                .accessibilityLabel("Custom instructions")
        }
        .padding(.vertical, FrogStyle.space6)
    }

    // MARK: Answers

    private var answersSection: some View {
        FrogSection("Answers") {
            if let modelManager {
                FrogRow("Model", caption: modelCaption(for: modelManager)) {
                    modelDropdown(manager: modelManager)
                }
            } else {
                let resolved = languageModel.resolve(settings.model, use: .explain)
                FrogRow("Model", caption: AnswerPrompt.modelLabel(name: resolved.name, source: resolved.source))
            }
            FrogRow("Keep panel open by default", caption: "Pin new answers until you close them directly") {
                Toggle("Keep panel open by default", isOn: binding(\.pinPanelByDefault)).labelsHidden()
            }
            FrogRow("Close when clicking outside", caption: "Dismiss unpinned answers on a click elsewhere") {
                Toggle("Close when clicking outside", isOn: binding(\.dismissOnClickOutside)).labelsHidden()
            }
            FrogRow("Close when switching apps", caption: "Dismiss unpinned answers when another app comes forward") {
                Toggle("Close when switching apps", isOn: binding(\.dismissOnAppSwitch)).labelsHidden()
            }
        }
    }

    private func modelCaption(for manager: ModelManager) -> String {
        if let override = settings.model {
            let resolved = manager.describe(override)
            return "Override: \(AnswerPrompt.modelLabel(name: resolved.name, source: resolved.source))"
        }
        let resolved = languageModel.resolve(nil, use: .explain)
        return "Follows Models page (\(AnswerPrompt.modelLabel(name: resolved.name, source: resolved.source)))"
    }

    private func modelDropdown(manager: ModelManager) -> some View {
        let groups = manager.languageChoices
        let sections: [FrogDropdownSection<LanguageModelRef?>] = [FrogDropdownSection(values: [nil])]
            + groups.map { FrogDropdownSection($0.source, values: $0.models.map { Optional($0.ref) }) }
        return FrogDropdown(
            selected: settings.model,
            sections: sections,
            width: 220,
            searchPrompt: "Search models",
            item: { ref in
                guard let ref else {
                    return FrogDropdownItem("Default", detail: "Use the Explain model chosen in Models")
                }
                let resolved = manager.describe(ref)
                return FrogDropdownItem(resolved.name, detail: resolved.source == resolved.name ? nil : resolved.source)
            },
            choose: { ref in
                feature.settings.value.model = ref
            }
        )
    }

    // MARK: History

    private var filteredHistory: [ExplainHistoryItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return controller.history }
        return controller.history.filter { item in
            item.selection.localizedStandardContains(query)
                || item.answer.localizedStandardContains(query)
                || (item.details.application?.localizedStandardContains(query) ?? false)
                || item.details.followUps.contains {
                    $0.question.localizedStandardContains(query) || $0.answer.localizedStandardContains(query)
                }
        }
    }

    private var historySection: some View {
        let items = filteredHistory
        return FrogSection("History", count: controller.history.isEmpty ? nil : controller.history.count, accessory: {
            if !controller.history.isEmpty {
                Button("Clear") { confirmingClear = true }
                    .buttonStyle(.frog(.ghost, small: true))
            }
        }) {
            FrogRow("Save history", caption: "Keep past explanations and follow-ups on this Mac") {
                Toggle("Save history", isOn: binding(\.saveHistory)).labelsHidden()
            }
            if controller.history.count > 3 {
                FrogSearchField("Search explanations", text: $search, compact: true)
                    .padding(.vertical, FrogStyle.space4)
            }
            if !controller.historyLoaded {
                FrogLoadingNote("Loading history…")
            } else if let historyError = controller.historyError, controller.history.isEmpty {
                FrogRowNote(historyError, tone: FrogStyle.warning)
            } else if items.isEmpty {
                FrogRowNote(controller.history.isEmpty
                            ? "No explanations yet. Select text in any app and trigger Explain."
                            : "No matching explanations.")
            } else {
                ForEach(items) { item in
                    historyRow(item)
                }
            }
        }
    }

    private func historyRow(_ item: ExplainHistoryItem) -> some View {
        let expanded = expandedID == item.id
        return VStack(alignment: .leading, spacing: FrogStyle.space6) {
            HStack(alignment: .top, spacing: FrogStyle.space8) {
                Button {
                    withAnimation(FrogMotion.reveal) {
                        expandedID = expanded ? nil : item.id
                    }
                } label: {
                    VStack(alignment: .leading, spacing: FrogStyle.space2) {
                        HStack(spacing: FrogStyle.space6) {
                            Text(item.selection.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(FrogType.bodyMedium)
                                .foregroundStyle(FrogStyle.ink)
                                .lineLimit(1)
                            if !item.details.followUps.isEmpty {
                                let count = item.details.followUps.count
                                FrogBadge(count == 1 ? "1 follow-up" : "\(count) follow-ups")
                            }
                        }
                        if !expanded {
                            Text(item.answer)
                                .font(FrogType.small)
                                .foregroundStyle(FrogStyle.muted)
                                .lineLimit(2)
                        }
                        Text(metadataLine(for: item))
                            .font(FrogType.caption)
                            .foregroundStyle(FrogStyle.muted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: FrogStyle.space2) {
                    IconAction(
                        copiedHistoryID == item.id ? "Copied" : "Copy answer",
                        symbol: copiedHistoryID == item.id ? "checkmark" : "doc.on.doc"
                    ) {
                        copyHistoryItem(item)
                    }
                    IconAction("Delete", symbol: "trash", destructive: true) {
                        if expandedID == item.id { expandedID = nil }
                        controller.deleteHistoryItem(item.id)
                    }
                }
            }

            if expanded {
                VStack(alignment: .leading, spacing: FrogStyle.space8) {
                    if let initial = item.details.initialQuestion, !initial.isEmpty {
                        Text(initial).font(FrogType.label).foregroundStyle(FrogStyle.muted)
                    }
                    AnswerMarkdownView(text: item.answer)
                        .font(FrogType.body)
                        .textSelection(.enabled)
                    ForEach(Array(item.details.followUps.enumerated()), id: \.offset) { _, turn in
                        Text(turn.question)
                            .font(FrogType.label)
                            .foregroundStyle(FrogStyle.muted)
                            .padding(.top, FrogStyle.space4)
                        AnswerMarkdownView(text: turn.answer)
                            .font(FrogType.body)
                            .textSelection(.enabled)
                    }
                    if let source = item.details.source, !source.isEmpty {
                        Text(source)
                            .font(FrogType.caption)
                            .foregroundStyle(FrogStyle.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.top, FrogStyle.space4)
                .padding(.bottom, FrogStyle.space4)
            }
        }
        .padding(.vertical, FrogStyle.space6)
    }

    private func metadataLine(for item: ExplainHistoryItem) -> String {
        var parts = [item.date.formatted(date: .abbreviated, time: .shortened)]
        if let app = item.details.application, !app.isEmpty { parts.append(app) }
        if !item.modelLabel.isEmpty { parts.append(item.modelLabel) }
        return parts.joined(separator: " · ")
    }

    private func copyHistoryItem(_ item: ExplainHistoryItem) {
        controller.copyTextToPasteboard(item.formattedTranscript)
        copiedHistoryID = item.id
        Task {
            try? await Task.sleep(for: FrogMotion.confirmation)
            if copiedHistoryID == item.id { copiedHistoryID = nil }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ExplainSettings, Value>) -> Binding<Value> {
        Binding(
            get: { feature.settings.value[keyPath: keyPath] },
            set: { feature.settings.value[keyPath: keyPath] = $0 }
        )
    }
}
