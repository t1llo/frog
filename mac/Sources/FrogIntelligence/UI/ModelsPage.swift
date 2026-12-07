public import SwiftUI
import AppKit
import FrogKit

/// The Models page of the settings window: which model each feature uses, the models on this Mac with their downloads,
/// the cloud and local-server providers with their keys, and how long models stay loaded.
public struct ModelsPage: View {
    @Bindable var manager: ModelManager
    @State private var tab: Tab = .models
    @State private var editing: ProviderConfiguration?
    @State private var deleting: LocalModel?
    @State private var information: LocalModel?

    enum Tab: String, CaseIterable { case models = "Models", providers = "Providers" }

    public init(manager: ModelManager) { self.manager = manager }

    public var body: some View {
        FrogPage {
            FrogPageHeader("Models", subtitle: "Which models Frog uses, on this Mac and in the cloud")
            VStack(alignment: .leading, spacing: FrogStyle.sectionSpacing) {
                FrogSegments(Tab.allCases, selection: $tab, width: 240) { $0.rawValue }
                switch tab {
                case .models:
                    choices
                    localModels
                    memory
                case .providers:
                    ProvidersList(manager: manager, edit: { editing = $0 })
                }
            }
        }
        .buttonStyle(.frog())
        .task {
            await manager.refreshSystemAvailability()
            manager.refreshInventory()
            await manager.refreshStatus()
        }
        .sheet(item: $editing) { provider in ProviderEditor(manager: manager, provider: provider) }
        .sheet(item: $information) { model in ModelInformation(model: model) }
        .confirmationDialog("Delete \(deleting?.name ?? "model")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete download", role: .destructive) {
                guard let model = deleting else { return }
                deleting = nil
                Task { await manager.delete(model.id) }
            }
        } message: {
            Text("Its \(deleting?.downloadSize ?? "") download is removed from this Mac. Features that use it go back to the default model.")
        }
    }

    // MARK: Choices

    private var choices: some View {
        FrogSection("Use") {
            ForEach([ModelUse.writing, .explain], id: \.self) { use in
                FrogRow(use.title, caption: use == .writing ? "Rewrites the selection" : "Answers about the selection") {
                    languageDropdown(use)
                }
            }
            FrogRow("Dictation", caption: "Turns speech into text") { speechDropdown }
            if let reason = systemAvailabilityReason {
                HStack(spacing: FrogStyle.space8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FrogStyle.warning)
                        .accessibilityHidden(true)
                    Text(reason)
                        .font(FrogType.small)
                        .foregroundStyle(FrogStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: FrogStyle.space8)
                    Button("Open System Settings") { openAppleIntelligenceSettings() }
                        .buttonStyle(.frog())
                        .fixedSize()
                }
                .padding(.vertical, FrogStyle.space8)
            }
        }
    }

    private var systemAvailabilityReason: String? {
        let reasons = [manager.systemLanguage.reason, manager.systemSpeech.reason].compactMap { $0 }
        return reasons.isEmpty ? nil : reasons.joined(separator: " ")
    }

    private func openAppleIntelligenceSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func languageDropdown(_ use: ModelUse) -> some View {
        let groups = manager.languageChoices
        let sections: [FrogDropdownSection<LanguageModelRef?>] = [FrogDropdownSection(values: [nil])]
            + groups.map { FrogDropdownSection($0.source, values: $0.models.map { Optional($0.ref) }) }
        return FrogDropdown(selected: manager.choice(for: use), sections: sections, width: 240, searchPrompt: "Search models",
                            item: { ref in
                                guard let ref else { return FrogDropdownItem("Default", detail: "Apple Intelligence when available") }
                                let resolved = manager.describe(ref)
                                return FrogDropdownItem(resolved.name, detail: resolved.source == resolved.name ? nil : resolved.source)
                            }, choose: { manager.setChoice($0, for: use) })
    }

    private var speechDropdown: some View {
        let groups = manager.speechChoices
        let sections: [FrogDropdownSection<SpeechModelRef?>] = [FrogDropdownSection(values: [nil])]
            + groups.map { FrogDropdownSection($0.source, values: $0.models.map { Optional($0.ref) }) }
        let names = Dictionary(groups.flatMap(\.models).map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        return FrogDropdown(selected: manager.settings.value.dictation, sections: sections, width: 240,
                            item: { ref in
                                guard let ref else { return FrogDropdownItem("Default", detail: "Apple speech recognition when available") }
                                guard let model = names[ref] else { return FrogDropdownItem("Unavailable model", detail: "Choose another") }
                                return FrogDropdownItem(model.name, detail: model.source == "Apple" ? nil : model.source)
                            }, choose: { manager.setDictationModel($0) })
    }

    // MARK: Local models

    private var localModels: some View {
        let visible = manager.visibleModels
        let downloaded = visible.filter { manager.installed.contains($0.id) }
        let available = visible.filter { !manager.installed.contains($0.id) }
        return VStack(alignment: .leading, spacing: FrogStyle.sectionSpacing) {
            if !downloaded.isEmpty {
                let total = downloaded.compactMap { manager.diskUse[$0.id] }.reduce(0, +)
                FrogSection("On this Mac", accessory: {
                    if total > 0 { Text(LocalModel.byteCount(total)).font(FrogType.small).foregroundStyle(FrogStyle.muted) }
                }) {
                    ForEach(downloaded) { modelRow($0) }
                }
            }
            if !available.isEmpty {
                let speech = available.filter { $0.kind == .speech }
                let language = available.filter { $0.kind == .language }
                FrogSection("Available models", count: available.count,
                            footer: "Models run in a separate process on this Mac. Nothing you write leaves it.") {
                    if !speech.isEmpty {
                        SectionCaption("Speech")
                            .padding(.top, FrogStyle.space8)
                        ForEach(speech) { modelRow($0) }
                    }
                    if !language.isEmpty {
                        SectionCaption("Language")
                            .padding(.top, FrogStyle.space8)
                        ForEach(language) { modelRow($0) }
                    }
                }
            }
        }
    }

    private func modelRow(_ model: LocalModel) -> some View {
        let state = manager.downloadState(model.id)
        return VStack(alignment: .leading, spacing: FrogStyle.space4) {
            FrogRow(model.name, caption: caption(model, state: state), icon: {
                FrogIconTile(symbol: model.kind == .speech ? "waveform" : "text.bubble", tint: model.kind == .speech ? .red : .purple)
            }) {
                HStack(spacing: FrogStyle.space8) {
                    if model.isRecommended, state != .installed { FrogBadge("Recommended", tone: .accent) }
                    switch state {
                    case .downloading(let progress):
                        FrogMeter(progress.fraction).frame(width: 70)
                        Button("Cancel") { manager.cancelDownload(model.id) }
                    case .installed:
                        IconMenu("Model actions") {
                            Button("Information") { information = model }
                            Button("Check files") { manager.checkFiles(model.id) }
                                .disabled(manager.checks[model.id] == .checking)
                            Button("Delete download…", role: .destructive) { deleting = model }
                        }
                    case .unfinished:
                        IconAction("Discard the partly downloaded files", symbol: "trash", destructive: true) {
                            manager.discardDownload(model.id)
                        }
                        Button("Resume") { manager.download(model.id) }
                    case .notDownloaded:
                        Button("Download") { manager.download(model.id) }
                    }
                }
            }
            if case .downloading(let progress) = state {
                FrogRowNote(progress.summary)
            }
            if let check = manager.checks[model.id] { fileCheck(check, model: model) }
            if let error = manager.errors[model.id] { FrogRowNote(error, tone: FrogStyle.warning) }
        }
        .help("\(model.runtimeName) · \(model.languages)")
    }

    private func caption(_ model: LocalModel, state: ModelManager.DownloadState) -> String {
        var parts: [String] = []
        if state == .installed {
            parts.append(model.kind == .speech ? "Speech" : "Language")
            parts.append(manager.diskUse[model.id].map(LocalModel.byteCount) ?? model.downloadSize)
            if manager.loaded.contains(model.id) { parts.append("In memory") }
        } else {
            parts.append(model.downloadSize)
            if state == .unfinished { parts.append("Partly downloaded") }
        }
        parts.append(model.summary)
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func fileCheck(_ state: ModelManager.CheckState, model: LocalModel) -> some View {
        switch state {
        case .checking:
            FrogLoadingNote("Checking files…")
        case .finished(let check) where check.passed:
            FrogRowNote(check.summary)
        case .finished(let check):
            HStack(alignment: .firstTextBaseline, spacing: FrogStyle.space8) {
                FrogRowNote(check.summary, tone: FrogStyle.warning)
                Spacer()
                Button("Repair") { Task { await manager.repair(model.id) } }
                    .help("Download the missing or damaged files again")
            }
        }
    }

    // MARK: Memory

    private var memory: some View {
        FrogSection("Memory", footer: "A loaded model answers at once; unloading gives its memory back to macOS.") {
            FrogRow("Unload speech model", caption: "After the last dictation") {
                FrogDropdown(selected: manager.settings.value.speechUnloadDelay, sections: [
                    FrogDropdownSection(values: [nil]),
                    FrogDropdownSection(values: ModelsSettings.unloadDelayChoices.map { Optional($0) }),
                ], width: 180, item: { seconds in
                    FrogDropdownItem(seconds.map(ModelsSettings.delayTitle) ?? "Like language models")
                }, choose: { manager.setSpeechUnloadDelay($0) })
            }
            FrogRow("Unload language models", caption: "After the last use") {
                FrogDropdown(selected: manager.settings.value.unloadDelay,
                             sections: [FrogDropdownSection(values: ModelsSettings.unloadDelayChoices)], width: 180,
                             item: { FrogDropdownItem(ModelsSettings.delayTitle($0)) },
                             choose: { manager.setUnloadDelay($0) })
            }
            FrogRow("In memory", caption: inMemory) {
                Button("Unload now") { Task { await manager.unloadAll() } }
                    .disabled(manager.loaded.isEmpty)
            }
        }
    }

    private var inMemory: String {
        guard !manager.loaded.isEmpty else { return "None" }
        let names = manager.loaded.map { LocalModel.find($0)?.name ?? $0 }.joined(separator: ", ")
        return manager.serviceMemory.map { "\(names) · \(LocalModel.byteCount(Int64($0)))" } ?? names
    }
}

/// What a local model is, where it comes from, and its license.
private struct ModelInformation: View {
    let model: LocalModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space16) {
            Text(model.name).font(FrogType.title)
            FrogSection {
                FrogRow("Runs with", caption: model.runtimeName)
                FrogRow("Languages", caption: model.languages)
                FrogRow("Download", caption: model.downloadSize)
                FrogRow("License", caption: model.license)
                FrogRow("Source", caption: model.repository) {
                    Link("Open", destination: model.sourceURL).buttonStyle(.frog())
                }
                FrogRow("Original model", caption: model.originalRepository)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.frog(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(FrogStyle.sheetPadding)
        .frame(width: 440)
    }
}
