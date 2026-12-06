import FrogCore
import FrogInput
import FrogIntelligence
import FrogKit
import SwiftUI

// MARK: Rule editor sheet

struct WritingRuleEditor: View {
    let model: WritingModel
    let onSaveCopy: (WritingRule) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rule: WritingRule
    @State private var issue: String?
    @State private var confirmingDelete = false

    init(model: WritingModel, rule: WritingRule, onSaveCopy: @escaping (WritingRule) -> Void) {
        self.model = model
        self.onSaveCopy = onSaveCopy
        _rule = State(initialValue: rule)
    }

    private var isExisting: Bool {
        model.rules.contains { $0.id == rule.id }
    }

    private var isValid: Bool {
        !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !rule.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var disabledReason: String? {
        if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Name the rule first"
        }
        if rule.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Add instructions first"
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FrogStyle.space12) {
                RuleIconTile(rule: rule, size: .list)
                FrogTextField("Name your rule", text: $rule.name)
                    .font(FrogType.title)
                if isExisting {
                    IconAction("Save as copy", symbol: "plus.square.on.square") {
                        let duplicate = rule.copy()
                        model.saveRule(duplicate)
                        onSaveCopy(duplicate)
                    }
                    .frogDisabled(disabledReason)
                }
                Toggle("Rule on", isOn: $rule.enabled)
                    .labelsHidden()
                    .toggleStyle(.frogSwitch)
            }
            .padding(FrogStyle.sheetPadding)

            ScrollView {
                VStack(alignment: .leading, spacing: FrogStyle.sectionSpacing) {
                    FrogSection("Instructions") {
                        ZStack(alignment: .topLeading) {
                            Text(rule.instructions.isEmpty ? " \n \n " : rule.instructions + "\n ")
                                .font(FrogType.body)
                                .padding(.horizontal, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden()
                                .accessibilityHidden(true)
                            TextEditor(text: $rule.instructions)
                                .font(FrogType.body)
                                .scrollContentBackground(.hidden)
                                .accessibilityLabel("Instructions")
                            if rule.instructions.isEmpty {
                                Text("Tell the model what to do with the selected text, such as “Fix spelling and grammar. Keep my wording.”")
                                    .font(FrogType.body)
                                    .foregroundStyle(FrogStyle.placeholder)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 60, maxHeight: 180)
                        .padding(.vertical, FrogStyle.space8)

                        FrogRow("Target language", caption: "Optional; fills {{language}} in instructions") {
                            FrogTextField("e.g. English, German", text: $rule.targetLanguage)
                                .frame(width: 180)
                                .padding(.horizontal, FrogStyle.space8)
                                .padding(.vertical, FrogStyle.space4)
                                .frogControlSurface(height: FrogStyle.compactHeight)
                        }
                    }

                    FrogSection("Starts from") {
                        FrogRow("Shortcut") {
                            ShortcutRecorder($rule.shortcut, for: rule.actionID, input: model.input)
                        }
                        FrogRow("Selection bubble") {
                            Toggle("Selection bubble", isOn: $rule.showsInBubble)
                                .labelsHidden()
                                .toggleStyle(.frogSwitch)
                        }
                        FrogRow("Command bar") {
                            Toggle("Command bar", isOn: $rule.showsInCommandBar)
                                .labelsHidden()
                                .toggleStyle(.frogSwitch)
                        }
                    }

                    FrogSection("Then") {
                        FrogRow("Result") {
                            FrogSegments(WritingOutput.allCases, selection: $rule.output, compact: true) { $0.title }
                        }
                        FrogRow("Model", caption: "Overrides the default Writing model when chosen") {
                            WritingModelPicker(selection: $rule.model, model: model)
                        }
                    }

                    FrogSection("Appearance") {
                        FrogRow("Icon") {
                            FrogDropdown(
                                selection: $rule.symbol,
                                options: [nil] + RuleAppearance.curatedSymbols.map(Optional.some),
                                width: 180,
                                title: { $0 ?? "Automatic" },
                                symbol: { $0 ?? rule.resolvedSymbol }
                            )
                        }
                        FrogRow("Colour") {
                            FrogDropdown(
                                selection: $rule.tint,
                                options: [nil] + RuleTint.allCases.map(Optional.some),
                                width: 180,
                                title: { $0?.title ?? "Automatic" }
                            )
                        }
                    }
                }
                .padding(.horizontal, FrogStyle.sheetPadding)
                .padding(.bottom, FrogStyle.space12)
            }
            .frame(maxHeight: 520)

            if let issue {
                FrogRowNote(issue, tone: FrogStyle.warning)
                    .padding(.horizontal, FrogStyle.sheetPadding)
            }

            HStack {
                if isExisting {
                    Button("Delete", role: .destructive) {
                        confirmingDelete = true
                    }
                    .buttonStyle(.frog(.destructive))
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.frog())
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.frog(.primary))
                    .keyboardShortcut(.defaultAction)
                    .frogDisabled(disabledReason)
            }
            .padding(FrogStyle.sheetPadding)
        }
        .frame(width: 540)
        .foregroundStyle(FrogStyle.ink)
        .frogSurface(.window)
        .confirmationDialog("Delete this rule?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete rule", role: .destructive) {
                model.deleteRule(id: rule.id)
                dismiss()
            }
        }
    }

    private func save() {
        do {
            _ = try rule.expandedInstructions()
            rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
            model.saveRule(rule)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}

// MARK: Per-rule model picker

struct WritingModelPicker: View {
    @Binding var selection: LanguageModelRef?
    let model: WritingModel

    var body: some View {
        let sections = buildSections()
        FrogDropdown(
            selected: selection,
            sections: sections,
            width: 220,
            searchPrompt: "Search models",
            item: describe(_:),
            choose: { selection = $0 }
        )
    }

    private func buildSections() -> [FrogDropdownSection<LanguageModelRef?>] {
        var sections: [FrogDropdownSection<LanguageModelRef?>] = [
            FrogDropdownSection(values: [nil]),
        ]
        if let manager = model.modelManager {
            for group in manager.languageChoices {
                sections.append(
                    FrogDropdownSection(group.source, values: group.models.map { Optional($0.ref) })
                )
            }
        } else {
            sections.append(FrogDropdownSection("Apple", values: [.system]))
        }
        return sections
    }

    private func describe(_ ref: LanguageModelRef?) -> FrogDropdownItem {
        guard let ref else {
            let resolved = model.resolvedModel(for: WritingRule())
            return FrogDropdownItem("Default", detail: "Follows Models (\(resolved.name))")
        }
        if let manager = model.modelManager {
            let resolved = manager.describe(ref)
            return FrogDropdownItem(
                resolved.name,
                detail: resolved.source == resolved.name ? nil : resolved.source,
                symbol: symbol(for: ref)
            )
        }
        let label = model.modelLabel(for: ref)
        return FrogDropdownItem(label, symbol: symbol(for: ref))
    }

    private func symbol(for ref: LanguageModelRef) -> String {
        switch ref {
        case .system: "apple.intelligence"
        case .local: "cpu"
        case .provider: "cloud"
        }
    }
}

// MARK: Try rule sheet

struct WritingTryView: View {
    let model: WritingModel
    @Environment(\.dismiss) private var dismiss
    @State private var rule: WritingRule
    @State private var input = ""
    @State private var output = ""
    @State private var issue: String?
    @State private var runTask: Task<Void, Never>?
    @State private var copied = false

    init(model: WritingModel, rule: WritingRule) {
        self.model = model
        _rule = State(initialValue: rule)
    }

    private var hasText: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space16) {
            FrogPageHeader("Try \(rule.name)") {
                WritingModelPicker(
                    selection: Binding(
                        get: { rule.model },
                        set: { newModel in
                            rule.model = newModel
                            model.saveRule(rule)
                        }
                    ),
                    model: model
                )
            }
            .environment(\.frogToolbarTitle, false)

            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                FrogSectionHeader("Text")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $input)
                        .font(FrogType.body)
                        .scrollContentBackground(.hidden)
                        .disabled(runTask != nil)
                        .accessibilityLabel("Text to try")
                    if input.isEmpty {
                        Text("Type or paste text to try this rule on")
                            .font(FrogType.body)
                            .foregroundStyle(FrogStyle.placeholder)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, FrogStyle.rowInset)
                .padding(.vertical, FrogStyle.space10)
                .frame(height: 120)
                .frogCardSurface()
            }

            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                FrogSectionHeader("Result") {
                    if !output.isEmpty {
                        Button(copied ? "Copied" : "Copy") {
                            model.copyText(output)
                            copied = true
                            Task {
                                try? await Task.sleep(for: FrogMotion.confirmation)
                                copied = false
                            }
                        }
                        .buttonStyle(.frog(.ghost))
                    }
                }
                Group {
                    if let issue {
                        FrogRowNote(issue, tone: FrogStyle.warning)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if runTask != nil {
                        FrogLoadingNote("Running…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if output.isEmpty {
                        Text("The result shows here. Nothing is pasted or copied.")
                            .font(FrogType.body)
                            .foregroundStyle(FrogStyle.placeholder)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        ScrollView {
                            Text(output)
                                .font(FrogType.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, FrogStyle.rowInset)
                .padding(.vertical, FrogStyle.space10)
                .frame(height: 120)
                .frogCardSurface()
            }

            HStack {
                Spacer()
                if runTask != nil {
                    Button("Stop") {
                        runTask?.cancel()
                    }
                    .buttonStyle(.frog())
                    .keyboardShortcut(.cancelAction)
                } else {
                    Button("Done") { dismiss() }
                        .buttonStyle(.frog())
                        .keyboardShortcut(.cancelAction)
                }
                Button("Run") { run() }
                    .buttonStyle(.frog(.primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .frogDisabled(runTask != nil ? "Running…" : (!hasText ? "Enter some text first" : nil))
            }
        }
        .padding(FrogStyle.sheetPadding)
        .frame(width: 540)
        .foregroundStyle(FrogStyle.ink)
        .frogSurface(.window)
        .onDisappear { runTask?.cancel() }
    }

    private func run() {
        issue = nil
        output = ""
        let text = input
        let currentRule = rule
        runTask = Task {
            do {
                output = try await model.tryRule(currentRule, text: text)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    issue = error.localizedDescription
                }
            }
            runTask = nil
        }
    }
}
