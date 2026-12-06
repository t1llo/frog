import AppKit
import FrogCore
import FrogInput
import FrogKit
import FrogWindows
import SwiftUI

/// The Window switcher page: its shortcut, what stops it when something does, which windows it lists, when the
/// panel shows, the keys it answers to, and a preview of the panel.
struct WindowSwitcherPage: View {
    @Bindable var settings: SettingsBox<WindowSwitcherSettings>
    let input: any InputService
    let model: SwitcherModel?

    var body: some View {
        FrogPage {
            FrogSection("Keys") {
                FrogRow("Shortcut", caption: "Hold its modifiers to keep switching; add Shift to go back") {
                    HStack(spacing: FrogStyle.space8) {
                        ShortcutRecorder($settings.value.shortcut, for: WindowSwitcherFeature.switchAction, input: input)
                        if settings.value.shortcut != WindowSwitcherSettings.defaultShortcut {
                            Button("Use ⌘Tab") { settings.value.shortcut = WindowSwitcherSettings.defaultShortcut }
                                .buttonStyle(.frog(small: true))
                        }
                    }
                }
                ForEach(notes, id: \.self) { note in FrogRowNote(note, tone: FrogStyle.warning) }
                if input.status.permission == .missing {
                    FrogRow("Accessibility", caption: "Needed to read and switch windows") {
                        Button("Allow") { input.requestPermission() }.buttonStyle(.frog(small: true))
                    }
                }
                SwitcherKeysGrid()
            }
            FrogSection("Windows", footer: "The window in front is always listed first.") {
                FrogRow("Minimized windows") {
                    Toggle("Minimized windows", isOn: $settings.value.includeMinimized).labelsHidden()
                }
                FrogRow("Windows on other Desktops") {
                    Toggle("Windows on other Desktops", isOn: $settings.value.includeOtherSpaces).labelsHidden()
                }
                FrogRow("Windows of hidden apps") {
                    Toggle("Windows of hidden apps", isOn: $settings.value.includeHiddenApps).labelsHidden()
                }
            }
            FrogSection("Panel") {
                FrogRow("Show after", caption: "A quicker press switches to the last window without showing the list") {
                    FrogDropdown(selection: $settings.value.showDelayMilliseconds, options: delayOptions, width: 160) { value in
                        value == 0 ? "Immediately" : "\(value) ms"
                    }
                }
            }
            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                FrogSectionHeader("Preview")
                SwitcherPreview()
            }
        }
    }

    private var delayOptions: [Int] {
        let standard = [0, 80, 150, 250, 400]
        let current = settings.value.showDelayMilliseconds
        return standard.contains(current) ? standard : (standard + [current]).sorted()
    }

    /// What stops the switcher or stopped the last switch, in words.
    private var notes: [String] {
        var notes: [String] = []
        if let chord = settings.value.shortcut {
            if !WindowSwitcherSettings.isUsableChord(chord) {
                notes.append("Use Command, Option or Control with this key, so the switcher knows when you let go.")
            } else {
                let backwards = KeyCombo(keyCode: chord.keyCode, modifiers: chord.modifiers.union(.shift))
                let otherOwner = [chord, backwards].compactMap { input.owner(of: $0) }
                    .first { $0 != WindowSwitcherFeature.switchAction }
                if let otherOwner {
                    notes.append("Another Frog shortcut (\(otherOwner)) uses \(KeyNames.text(chord)). The switcher takes it while it is on.")
                }
            }
        } else {
            notes.append("No shortcut: the switcher opens only from Show window list in the command bar or Shortcuts.")
        }
        if let secure = input.status.secureInput {
            notes.append("Paused while \(secure.holderName ?? "another app") asks for a password.")
        }
        if let problem = model?.problem { notes.append(problem) }
        return notes
    }
}

/// The keys the open panel answers to, two to a line as a cheat sheet sets them.
private struct SwitcherKeysGrid: View {
    private static let keys: [(title: String, keys: [String])] = [
        ("Next or previous window", ["↑", "↓"]),
        ("Go back one window", ["⇧"]),
        ("Search windows", ["A–Z"]),
        ("Delete a typed letter", ["⌫"]),
        ("Switch to the window", ["↩"]),
        ("Close without switching", ["esc"]),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: FrogStyle.space16 + FrogStyle.space8), GridItem(.flexible())],
                  alignment: .leading, spacing: 0) {
            ForEach(Self.keys, id: \.title) { key in
                HStack(spacing: FrogStyle.space8) {
                    Text(key.title).font(FrogType.body).foregroundStyle(FrogStyle.ink).lineLimit(1)
                    Spacer(minLength: FrogStyle.space8)
                    KeyCaps(keys: key.keys)
                }
                .frame(height: FrogStyle.menuRowHeight + FrogStyle.space4)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, FrogStyle.space6)
    }
}

/// The real panel with a few sample windows of apps every Mac has. It only shows what the switcher looks like; it
/// takes no clicks.
private struct SwitcherPreview: View {
    @State private var model = SwitcherPreview.sample()
    @State private var icons: AppIconCache = SwitcherPreview.iconCache()

    var body: some View {
        SwitcherPanelView(model: model, interactive: false, width: 560)
            .frame(height: SwitcherLayout.size(rowCount: model.rows.count).height)
            .allowsHitTesting(false)
            .padding(.vertical, FrogStyle.space16 + FrogStyle.space8)
            .frame(maxWidth: .infinity)
            .frogCardSurface()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview of the window switcher")
            .onAppear {
                icons.request(Self.apps.map(\.pid)) { [model] loaded in model.icons = loaded }
            }
    }

    private static let apps: [(pid: pid_t, name: String, title: String, path: String, minimized: Bool)] = [
        (1, "Notes", "Weekend plans", "/System/Applications/Notes.app", false),
        (2, "Maps", "Lisbon", "/System/Applications/Maps.app", false),
        (3, "Finder", "Downloads", "/System/Library/CoreServices/Finder.app", false),
        (4, "Terminal", "~ — zsh", "/System/Applications/Utilities/Terminal.app", true),
    ]

    private static func sample() -> SwitcherModel {
        let model = SwitcherModel()
        model.rows = apps.map {
            SwitcherRow(id: WindowID(rawValue: UInt64($0.pid)), pid: $0.pid, title: $0.title, appName: $0.name,
                        isMinimized: $0.minimized)
        }
        model.selected = model.rows.dropFirst().first?.id
        return model
    }

    /// Icons read off the main actor, from the apps' bundles (symlinks resolved, so no alias arrow).
    private static func iconCache() -> AppIconCache {
        let paths = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, $0.path) })
        return AppIconCache(pointSize: 28, limit: 8) { pid in
            guard let path = paths[pid], FileManager.default.fileExists(atPath: path) else { return nil }
            return NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        }
    }
}
