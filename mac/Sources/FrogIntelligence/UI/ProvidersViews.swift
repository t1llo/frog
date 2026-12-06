import SwiftUI
import FrogKit

/// The connected providers, and the services to add with one click each.
struct ProvidersList: View {
    let manager: ModelManager
    let edit: (ProviderConfiguration) -> Void
    @State private var deleting: ProviderConfiguration?

    var body: some View {
        let providers = manager.providers
        VStack(alignment: .leading, spacing: FrogStyle.sectionSpacing) {
            if !providers.isEmpty {
                FrogSection("Connected", count: providers.count) {
                    ForEach(providers) { provider in
                        FrogRow(provider.name, caption: caption(provider), icon: {
                            FrogIconTile(symbol: provider.kind.symbol, tint: provider.kind.isLocalServer ? .green : .blue)
                        }) {
                            HStack(spacing: FrogStyle.space8) {
                                Button("Edit") { edit(provider) }
                                IconAction("Delete \(provider.name)", symbol: "trash", destructive: true) { deleting = provider }
                            }
                        }
                    }
                }
            }
            FrogSection(providers.isEmpty ? "Connect a provider" : "Add another",
                        footer: "Keys are kept in the Keychain. Text goes only to the provider of the model a feature uses.") {
                let connected = Set(providers.map(\.kind))
                ForEach(ProviderKind.allCases.filter { $0 == .compatible || !connected.contains($0) }) { kind in
                    FrogRow(kind.title, caption: kind.pitch, icon: {
                        FrogIconTile(symbol: kind.symbol, tint: kind.isLocalServer ? .green : .blue)
                    }) {
                        Button("Add") { edit(ProviderConfiguration(kind: kind)) }
                            .accessibilityLabel("Add \(kind.title)")
                    }
                }
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "provider")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete provider", role: .destructive) {
                guard let provider = deleting else { return }
                deleting = nil
                try? manager.delete(provider: provider.id)
            }
        } message: {
            Text("Its saved API key is removed too. Features that use its models go back to the default model.")
        }
    }

    private func caption(_ provider: ProviderConfiguration) -> String {
        var parts = ["\(provider.textModels.count) text model\(provider.textModels.count == 1 ? "" : "s")"]
        if !provider.speechModels.isEmpty, provider.kind != .gemini { parts.append("\(provider.speechModels.count) speech") }
        if provider.kind.requiresKey, !manager.hasKey(provider.id) { parts.append("No API key") }
        return parts.joined(separator: " · ")
    }
}

/// Edits one provider: its name, endpoint, key and models, with a Test button that sends a short request.
struct ProviderEditor: View {
    let manager: ModelManager
    @State var provider: ProviderConfiguration
    @State private var key = ""
    @State private var removeKey = false
    @State private var testing = false
    @State private var finding = false
    @State private var result: String?
    @State private var issue: String?
    @State private var newModel = ""
    @State private var newModelIsSpeech = false
    @State private var task: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(manager: ModelManager, provider: ProviderConfiguration) {
        self.manager = manager
        _provider = State(initialValue: provider)
    }

    private var isSaved: Bool { manager.providers.contains { $0.id == provider.id } }
    private var hasSavedKey: Bool { manager.hasKey(provider.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isSaved ? provider.name : "Add \(provider.kind.title)").font(FrogType.title)
                .padding([.horizontal, .top], FrogStyle.sheetPadding).padding(.bottom, FrogStyle.space12)
            ScrollView {
                VStack(alignment: .leading, spacing: FrogStyle.sectionSpacing) {
                    connection
                    models
                    test
                }
                .padding(.horizontal, FrogStyle.sheetPadding).padding(.bottom, FrogStyle.space8)
            }
            HStack(spacing: FrogStyle.space8) {
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(.frog(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(provider.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(FrogStyle.sheetPadding)
        }
        .frame(width: 540, height: 620)
        .buttonStyle(.frog())
        .onDisappear { task?.cancel(); key = "" }
        .onChange(of: provider) { result = nil }
        .onChange(of: key) { result = nil }
        .onChange(of: removeKey) { result = nil }
    }

    private var connection: some View {
        FrogSection("Connection") {
            LabeledField("Name") { FrogTextField("Name", text: $provider.name) }
            LabeledField("Endpoint") {
                HStack(spacing: FrogStyle.space8) {
                    FrogTextField("Endpoint", text: $provider.endpoint)
                    Button("Reset") { provider.endpoint = provider.kind.defaultEndpoint }
                        .disabled(provider.endpoint == provider.kind.defaultEndpoint)
                }
            }
            LabeledField(hasSavedKey ? "Replacement API key" : "API key") {
                SecureField(removeKey ? "The saved key will be removed" : hasSavedKey ? "Leave blank to keep the saved key"
                            : provider.kind.requiresKey ? "Paste your key" : "Optional", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .disabled(removeKey)
            }
            if hasSavedKey {
                FrogRow("Remove saved key") { Toggle("Remove saved key", isOn: $removeKey).labelsHidden() }
            }
            if provider.kind != .compatible {
                FrogRow(provider.kind.isLocalServer ? "Set up \(provider.kind.title)" : "Get an API key") {
                    Link("Open", destination: provider.kind.setupURL).buttonStyle(.frog())
                }
            }
        }
    }

    private var models: some View {
        FrogSection("Models", accessory: {
            if provider.kind.discoversModels {
                Button(finding ? "Finding…" : "Find models") { find() }.disabled(finding || testing)
            }
        }) {
            ForEach(provider.models, id: \.self) { model in
                FrogRow(model.name, caption: model.id == model.name ? (model.category == .speech ? "Speech" : nil)
                        : model.id + (model.category == .speech ? " · Speech" : "")) {
                    IconAction("Remove \(model.name)", symbol: "minus.circle") {
                        provider.models.removeAll { $0 == model }
                    }
                }
            }
            HStack(spacing: FrogStyle.space8) {
                FrogTextField("Model ID", text: $newModel)
                if provider.kind.supportsTranscription, provider.kind != .gemini {
                    Toggle("Speech", isOn: $newModelIsSpeech).toggleStyle(.frogCheckbox)
                }
                Button("Add") {
                    let id = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty, !provider.models.contains(where: { $0.id == id }) else { return }
                    provider.models.append(ProviderModel(id: id, category: newModelIsSpeech ? .speech : .text))
                    newModel = ""
                }.disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.vertical, FrogStyle.space6)
        }
    }

    private var test: some View {
        FrogSection("Test") {
            FrogRow("Connection test", caption: "Sends a short sample request with these settings") {
                HStack(spacing: FrogStyle.space8) {
                    if testing { FrogSpinner() }
                    Button(testing ? "Testing…" : "Test") { runTest() }.disabled(testing || finding)
                }
            }
            if let result { FrogRowNote(result, tone: FrogStyle.good) }
            if let issue { FrogRowNote(issue, tone: FrogStyle.warning) }
        }
    }

    private var typedKey: String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func runTest() {
        issue = nil
        result = nil
        testing = true
        let provider = provider, key = removeKey ? "" : typedKey
        task = Task {
            do { result = try await manager.test(provider, key: key) } catch is CancellationError {} catch { issue = error.localizedDescription }
            testing = false
        }
    }

    private func find() {
        issue = nil
        finding = true
        let provider = provider, key = removeKey ? "" : typedKey
        task = Task {
            do {
                let found = try await manager.discoverModels(provider, key: key)
                let known = Set(self.provider.models.map(\.id))
                self.provider.models += found.filter { !known.contains($0.id) }
                if found.isEmpty { issue = "The server lists no models. Download one in \(provider.kind.title) first." }
            } catch is CancellationError {
            } catch {
                issue = error.localizedDescription
            }
            finding = false
        }
    }

    private func save() {
        do {
            try manager.save(provider, key: removeKey ? "" : typedKey)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}
