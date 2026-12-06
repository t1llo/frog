import AppKit
import FrogCore
import FrogInput
import FrogKit
import SwiftUI
import UniformTypeIdentifiers

/// The Clipboard page: the shortcut, how much history is kept and for how long, which kinds of copies, and the apps
/// whose copies are never kept.
struct ClipboardPage: View {
    let feature: ClipboardFeature
    let input: any InputService
    @State private var confirmingClear = false

    var body: some View {
        @Bindable var settings = feature.settings
        let model = feature.model
        FrogPage {
            FrogPageHeader("Clipboard", subtitle: "Passwords and keys are never kept") {
                Button("Clear history") { confirmingClear = true }
                    .buttonStyle(.frog(.destructive))
                    .disabled(model.total == 0)
                    .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
                        Button("Clear history", role: .destructive) { Task { await model.clear() } }
                    } message: {
                        Text("Every item except the pinned ones is removed.")
                    }
            }

            FrogSection("Shortcut") {
                FrogRow("Open clipboard history", caption: "↩ pastes, ⇧↩ pastes as plain text, ⌘P pins, ⌘1 to ⌘9 paste a row") {
                    ShortcutRecorder($settings.value.shortcut, for: ClipboardFeature.openAction, input: input)
                }
                if let problem = model.shortcutProblem { FrogRowNote(problem, tone: FrogStyle.warning) }
            }

            FrogSection("History", count: model.isLoaded ? model.total : nil,
                        footer: "Pinned items stay until you unpin them, whatever these limits.") {
                FrogRow("Keep") {
                    FrogDropdown(selected: settings.value.maxItems,
                                 sections: [FrogDropdownSection(values: Self.itemChoices(with: settings.value.maxItems))],
                                 width: 140, item: { FrogDropdownItem("\($0.formatted()) items") }) { settings.value.maxItems = $0 }
                }
                FrogRow("For") {
                    FrogDropdown(selection: $settings.value.keepFor, options: ClipboardSettings.KeepFor.allCases,
                                 width: 140, title: \.title)
                }
            }

            FrogSection("What to keep") {
                FrogRow("Text", caption: "Formatting included") { Toggle("Text", isOn: $settings.value.keepText).labelsHidden() }
                FrogRow("Links") { Toggle("Links", isOn: $settings.value.keepLinks).labelsHidden() }
                FrogRow("Images") { Toggle("Images", isOn: $settings.value.keepImages).labelsHidden() }
                FrogRow("Files", caption: "Files copied in Finder") { Toggle("Files", isOn: $settings.value.keepFiles).labelsHidden() }
            }

            FrogSection("Ignored apps", footer: "Copies made in these apps are never kept. Password managers' never are.") {
                ForEach(settings.value.ignoredApps) { app in
                    FrogRow(app.name, caption: app.bundleID, icon: {
                        AppIconView(bundleID: app.bundleID, icons: feature.icons, size: 20)
                    }) {
                        IconAction("Remove \(app.name)", symbol: "minus.circle", destructive: true) {
                            settings.value.ignoredApps.removeAll { $0.bundleID == app.bundleID }
                        }
                    }
                }
                if settings.value.ignoredApps.isEmpty { FrogRowNote("No apps ignored") }
                HStack {
                    FrogAddButton("Add app") { if let app = Self.chooseApp() { add(app, to: &settings.value) } }
                    Spacer()
                }
                .padding(.vertical, FrogStyle.space8)
            }
        }
    }

    private func add(_ app: ClipboardSettings.IgnoredApp, to settings: inout ClipboardSettings) {
        guard !settings.ignoredApps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        settings.ignoredApps.append(app)
        settings.ignoredApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The counts on offer, with one set by hand that is not among them.
    static func itemChoices(with current: Int) -> [Int] {
        let choices = ClipboardSettings.itemChoices
        return choices.contains(current) ? choices : (choices + [current]).sorted()
    }

    /// Asks for an app in /Applications.
    static func chooseApp() -> ClipboardSettings.IgnoredApp? {
        let panel = NSOpenPanel()
        panel.title = "Choose an app to ignore"
        panel.prompt = "Ignore"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier else { return nil }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        return ClipboardSettings.IgnoredApp(bundleID: bundleID, name: name)
    }
}
