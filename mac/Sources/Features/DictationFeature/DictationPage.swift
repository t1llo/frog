import FrogCore
import FrogInput
import FrogIntelligence
import FrogKit
import FrogStorage
import SwiftUI

/// The simpler Dictation page (matching commit `3fc449f`): Transcription, After transcribing, Recording,
/// and Recent dictations from `RunHistoryStore`. Microphone changes are observed only while the page is shown.
struct DictationPage: View {
    let model: DictationModel
    let input: any InputService
    let speech: any SpeechService
    let languageModel: (any LanguageModelService)?
    let modelManager: ModelManager?

    @State private var speechAvailability: ModelAvailability = .available
    @State private var copiedRunID: UUID?
    @State private var confirmingClear = false

    var body: some View {
        @Bindable var settings = model.settings

        FrogPage {
            FrogPageHeader("Dictation", subtitle: "Press a shortcut, speak, and Frog types it") {
                recordButton
            }

            if case .unavailable(let reason) = speechAvailability {
                FrogCard {
                    HStack(spacing: FrogStyle.space10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(FrogStyle.warning)
                        Text(reason)
                            .font(FrogType.small)
                            .foregroundStyle(FrogStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if settings.value.trigger != .shortcut, input.status.permission == .missing {
                FrogCard {
                    HStack(spacing: FrogStyle.space10) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(FrogStyle.warning)
                        Text("Frog needs Accessibility access to hear modifier-key triggers.")
                            .font(FrogType.small)
                            .foregroundStyle(FrogStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: FrogStyle.space8)
                        Button("Grant access") { input.requestPermission() }
                            .buttonStyle(.frog())
                    }
                }
            }

            // Card 1: Transcription
            FrogSection("Transcription") {
                FrogRow("Trigger") {
                    FrogDropdown(
                        selection: $settings.value.trigger,
                        options: DictationSettings.TriggerKind.allCases,
                        width: 200,
                        title: \.title
                    )
                }

                if settings.value.trigger == .shortcut {
                    FrogRow("Shortcut") {
                        ShortcutRecorder($settings.value.shortcut, for: DictationFeature.toggleAction, input: input)
                    }
                    if let problem = model.shortcutProblem {
                        FrogRowNote(problem, tone: FrogStyle.warning)
                    }
                    FrogRow("Hold to talk", caption: "Records only while you hold the shortcut down") {
                        Toggle("Hold to talk", isOn: Binding(
                            get: { settings.value.recordingMode == .hold },
                            set: { settings.value.recordingMode = $0 ? .hold : .toggle }
                        )).labelsHidden()
                    }
                } else {
                    FrogRow(
                        settings.value.trigger == .holdModifier ? "Hold key" : "Double-tap key",
                        caption: settings.value.trigger == .holdModifier
                            ? "Hold the key on its own to speak, release to finish"
                            : "Tap the key twice quickly to start or stop"
                    ) {
                        FrogDropdown(
                            selection: $settings.value.modifierKey,
                            options: DictationSettings.ModifierKeyChoice.allCases,
                            width: 200,
                            title: \.title
                        )
                    }
                }

                speechModelRow(settings: $settings.value)

                if let modelManager {
                    FrogRow("Unload model", caption: "After the last dictation") {
                        FrogDropdown(
                            selected: modelManager.settings.value.effectiveSpeechUnloadDelay,
                            sections: [FrogDropdownSection(values: ModelsSettings.unloadDelayChoices)],
                            width: 180,
                            item: { FrogDropdownItem(ModelsSettings.delayTitle($0)) }
                        ) { seconds in
                            modelManager.setSpeechUnloadDelay(seconds)
                        }
                    }
                }

                FrogRow("Language") {
                    FrogDropdown(
                        selection: $settings.value.language,
                        options: availableLanguages(for: settings.value.model),
                        width: 180,
                        searchPrompt: "Find a language",
                        title: DictationSettings.languageName
                    )
                }
            }

            // Card 2: After transcribing
            FrogSection("After transcribing") {
                FrogRow("Output") {
                    FrogSegments(
                        DictationSettings.TranscriptOutput.allCases,
                        selection: $settings.value.output,
                        compact: true,
                        title: \.title
                    )
                }

                if settings.value.output == .paste {
                    FrogRow("Restore clipboard", caption: "Put your previous clipboard back after pasting") {
                        Toggle("Restore clipboard", isOn: $settings.value.restoreClipboard).labelsHidden()
                    }
                }

                if languageModel != nil {
                    FrogRow("Clean up transcript", caption: "Fix punctuation and recognition mistakes with a language model") {
                        Toggle("Clean up transcript", isOn: $settings.value.cleanupEnabled).labelsHidden()
                    }
                    if settings.value.cleanupEnabled, let modelManager {
                        cleanupModelRow(settings: $settings.value, manager: modelManager)
                    }
                }
            }

            // Card 3: Recording
            FrogSection("Recording") {
                FrogRow("Overlay", caption: "Minimal shows only the waveform") {
                    FrogDropdown(
                        selection: $settings.value.overlayStyle,
                        options: DictationSettings.OverlayStyle.allCases,
                        width: 180,
                        title: \.title,
                        symbol: \.symbol
                    )
                }

                FrogRow("Microphone") {
                    FrogDropdown(
                        selected: settings.value.microphoneUID,
                        sections: [FrogDropdownSection(values: [nil] + model.microphones.map(\.uid))],
                        width: 220,
                        searchPrompt: model.microphones.count > 6 ? "Find a microphone" : nil,
                        item: { uid in
                            let name = uid.flatMap { id in model.microphones.first { $0.uid == id }?.name } ?? "System default"
                            return FrogDropdownItem(name, symbol: uid == nil ? "mic" : "mic.fill")
                        }
                    ) { uid in
                        model.selectMicrophone(uid)
                    }
                }

                FrogRow("Mute Mac audio", caption: "Mutes sound output while recording") {
                    Toggle("Mute Mac audio", isOn: $settings.value.muteOutput).labelsHidden()
                }

                FrogRow("Cancel shortcut", caption: "Escape pressed twice always cancels") {
                    ShortcutRecorder($settings.value.cancelShortcut, for: DictationFeature.cancelShortcutAction, input: input)
                }
                if let problem = model.cancelShortcutProblem {
                    FrogRowNote(problem, tone: FrogStyle.warning)
                }
            }

            // Card 4: Recent dictations
            FrogSection("Recent dictations", count: model.historyLoaded && !model.recentRuns.isEmpty ? model.recentRuns.count : nil) {
                if !model.recentRuns.isEmpty {
                    Button("Clear") { confirmingClear = true }
                        .buttonStyle(.frog(.ghost))
                        .confirmationDialog("Clear dictation history?", isPresented: $confirmingClear) {
                            Button("Clear history", role: .destructive) { model.clearHistory() }
                        } message: {
                            Text("All saved dictation transcripts will be removed.")
                        }
                }
            } content: {
                if !model.historyLoaded {
                    FrogLoadingNote("Loading recent dictations…")
                } else if model.recentRuns.isEmpty {
                    FrogRowNote("No dictations yet")
                } else {
                    ForEach(model.recentRuns) { run in
                        historyRow(run)
                    }
                }
            }
        }
        .onAppear {
            model.refreshMicrophones()
            model.loadHistory()
        }
        .task {
            speechAvailability = await speech.availability(of: model.settings.value.model)
            for await _ in speech.microphoneChanges() {
                model.refreshMicrophones()
            }
        }
        .onChange(of: settings.value.model) { _, newModel in
            Task { speechAvailability = await speech.availability(of: newModel) }
        }
    }

    private var recordButton: some View {
        let recording = model.phase == .recording
        let finishing = model.phase.isFinishing || model.phase == .preparing
        return Button {
            model.toggle()
        } label: {
            Label(recording ? "Stop" : "Record", systemImage: recording ? "stop.fill" : "mic")
        }
        .buttonStyle(.frog(recording ? .primary : .secondary))
        .disabled(finishing || model.phase.isFailed)
    }

    @ViewBuilder
    private func speechModelRow(settings: Binding<DictationSettings>) -> some View {
        if let modelManager {
            let defaultResolved = speech.resolve(nil)
            let sections: [FrogDropdownSection<SpeechModelRef?>] =
                [FrogDropdownSection(values: [nil])] +
                modelManager.speechChoices.map { group in
                    FrogDropdownSection(group.source, values: group.models.map { Optional($0.ref) })
                }
            FrogRow("Speech model") {
                FrogDropdown(
                    selected: settings.wrappedValue.model,
                    sections: sections,
                    width: 240,
                    item: { choice in
                        if let ref = choice {
                            let resolved = modelManager.describe(ref)
                            return FrogDropdownItem(resolved.name, detail: resolved.source)
                        }
                        return FrogDropdownItem("Default (\(defaultResolved.name))")
                    }
                ) { choice in
                    settings.wrappedValue.model = choice
                }
            }
        } else {
            let resolved = speech.resolve(settings.wrappedValue.model)
            FrogRow("Speech model", caption: resolved.source) {
                Text(resolved.name)
                    .font(FrogType.body)
                    .foregroundStyle(FrogStyle.muted)
            }
        }
    }

    private func cleanupModelRow(settings: Binding<DictationSettings>, manager: ModelManager) -> some View {
        let sections: [FrogDropdownSection<LanguageModelRef?>] =
            [FrogDropdownSection(values: [nil])] +
            manager.languageChoices.map { group in
                FrogDropdownSection(group.source, values: group.models.map { Optional($0.ref) })
            }
        return FrogRow("Cleanup model") {
            FrogDropdown(
                selected: settings.wrappedValue.cleanupModel,
                sections: sections,
                width: 240,
                item: { choice in
                    if let ref = choice {
                        let resolved = manager.describe(ref)
                        return FrogDropdownItem(resolved.name, detail: resolved.source)
                    }
                    return FrogDropdownItem("Writing model (from Models)")
                }
            ) { choice in
                settings.wrappedValue.cleanupModel = choice
            }
        }
    }

    private func historyRow(_ run: RunRecord) -> some View {
        let title = run.output.isEmpty ? emptyRunTitle(run) : run.output
        let captionParts = [
            run.input.isEmpty ? nil : run.input,
            run.model.isEmpty ? nil : run.model,
            run.date.formatted(.relative(presentation: .named)),
        ].compactMap { $0 }

        return HStack(spacing: FrogStyle.space10) {
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                HStack(spacing: FrogStyle.space6) {
                    Text(title)
                        .font(FrogType.row)
                        .foregroundStyle(run.output.isEmpty ? FrogStyle.muted : FrogStyle.ink)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    if let badge = stateBadge(run) {
                        FrogBadge(badge.text, tone: badge.tone)
                    }
                }
                Text(captionParts.joined(separator: " · "))
                    .font(FrogType.small)
                    .foregroundStyle(FrogStyle.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: FrogStyle.space8)
            if !run.output.isEmpty {
                IconAction(
                    copiedRunID == run.id ? "Copied" : "Copy transcript",
                    symbol: copiedRunID == run.id ? "checkmark" : "doc.on.doc"
                ) {
                    model.copyRun(run)
                    copiedRunID = run.id
                    Task {
                        try? await Task.sleep(for: FrogMotion.confirmation)
                        if copiedRunID == run.id { copiedRunID = nil }
                    }
                }
            }
            IconAction("Delete dictation", symbol: "trash", destructive: true) {
                model.deleteRun(id: run.id)
            }
        }
        .padding(.vertical, FrogStyle.space6)
    }

    private func emptyRunTitle(_ run: RunRecord) -> String {
        if run.transcriptState == "failed" { return "Transcription failed" }
        if run.interruption != nil { return "Cancelled dictation" }
        return "Empty transcript"
    }

    private func stateBadge(_ run: RunRecord) -> (text: String, tone: FrogBadge.Tone)? {
        if run.transcriptState == "failed" { return ("Failed", .warning) }
        if run.interruption == "escape" || run.interruption == "cancelled" { return ("Cancelled", .neutral) }
        if run.transcriptState == "partial" { return ("Partial", .neutral) }
        return nil
    }

    private func availableLanguages(for ref: SpeechModelRef?) -> [String] {
        if case .local(let id) = speech.resolve(ref).ref, let local = LocalModel.find(id), local.englishOnly {
            return ["en"]
        }
        return DictationSettings.speechLanguages
    }
}
