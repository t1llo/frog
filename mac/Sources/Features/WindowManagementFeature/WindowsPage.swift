import AppKit
import ApplicationServices
import FrogCore
import FrogInput
import FrogKit
import FrogWindows
import SwiftUI

/// The Windows page: layout shortcuts grouped as the cheat sheet groups them, then snapping, panels and tiling.
struct WindowsPage: View {
    let feature: WindowManagementFeature
    @State private var trusted = true

    private var settings: SettingsBox<WindowsSettings> { feature.settings }
    private var model: WindowsModel { feature.model }

    var body: some View {
        FrogPage {
            FrogPageHeader("Windows", subtitle: "Snap and tile windows with keys") {
                Button("Suggested shortcuts") { feature.useSuggestedShortcuts() }
                    .buttonStyle(.frog())
                    .help("Gives every layout without a shortcut one with ⌃⌥, where it is free")
            }
            if !trusted {
                FrogSection {
                    FrogRow("Windows needs Accessibility", caption: "Allow it to move and resize windows") {
                        Button("Allow") {
                            let prompt = "AXTrustedCheckOptionPrompt" as CFString
                            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
                            NSWorkspace.shared.open(Self.accessibilitySettings)
                        }
                        .buttonStyle(.frog(.primary))
                    }
                }
            }
            if let problem = model.lastProblem {
                FrogSection { FrogRowNote(problem, tone: FrogStyle.warning) }
            }
            layouts
            snap
            panels
            tiling
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        trusted = AXIsProcessTrusted()
        let macOS = MacWindowManagerSettings.read()
        if model.macOS != macOS { model.macOS = macOS }
    }

    // MARK: Sections

    private var layouts: some View {
        let assigned = settings.value.shortcuts.count
        return FrogSection("Layouts", accessory: {
            Text(verbatim: "\(assigned) of \(WindowAction.allCases.count) set").monospacedDigit()
        }) {
            if let suggestion = model.suggestion { FrogRowNote(suggestion) }
            ForEach(WindowLayoutGroups.page, id: \.title) { group in
                VStack(alignment: .leading, spacing: 0) {
                    Text(group.title).font(FrogType.label).foregroundStyle(FrogStyle.muted)
                        .padding(.top, FrogStyle.space10)
                    ForEach(group.actions, id: \.self) { action in
                        LayoutShortcutRow(action: action, feature: feature)
                    }
                }
            }
        }
    }

    private var snap: some View {
        let value = settings.value
        return FrogSection("Snap") {
            FrogRow("Drag to screen edges", caption: "Drop a window on a screen edge or corner to snap it") {
                Toggle("Drag to screen edges", isOn: binding(\.dragToSnap)).labelsHidden()
            }
            FrogRow("Restore size when dragged away", caption: value.dragToSnap ? nil : "Works with Drag to screen edges") {
                Toggle("Restore size when dragged away", isOn: binding(\.restoreOnDrag)).labelsHidden()
            }
            .disabled(!value.dragToSnap)
            FrogRow("Zones while holding Shift") {
                FrogDropdown(selected: value.zoneOverlay ? Optional(value.zones) : nil,
                             sections: [FrogDropdownSection(values: [nil] + ZoneGrid.allCases.map(Optional.some))], width: 180,
                             item: { FrogDropdownItem($0?.title ?? "Off") }) { zones in
                    var next = settings.value
                    next.zoneOverlay = zones != nil
                    if let zones { next.zones = zones }
                    settings.value = next
                }
            }
            if let note = nativeTilingNote {
                FrogRow(note) {
                    Button("Open Desktop & Dock") { NSWorkspace.shared.open(MacWindowManagerSettings.settingsURL) }
                        .buttonStyle(.frog())
                }
            }
        }
    }

    private var panels: some View {
        let value = settings.value
        return FrogSection("Panels") {
            FrogRow("Layout picker", caption: "Every layout as a picture") {
                HStack(spacing: FrogStyle.space10) {
                    commandRecorder(.layoutPicker).disabled(!value.layoutPicker)
                    Toggle("Layout picker", isOn: binding(\.layoutPicker)).labelsHidden()
                }
            }
            FrogRow("Cheat sheet", caption: "Hold to see every window shortcut") { commandRecorder(.cheatSheet) }
        }
    }

    private var tiling: some View {
        let value = settings.value
        return FrogSection("Tiling") {
            FrogRow("Gap between windows") {
                FrogDropdown(selected: value.clampedGap, sections: [FrogDropdownSection(values: Self.gapChoices(including: value.clampedGap))],
                             width: 180, item: { FrogDropdownItem("\($0) pt") }) { gap in settings.value.gap = gap }
            }
            FrogRow("Cycle sizes when pressed again", caption: "½, ⅔ and ⅓") {
                Toggle("Cycle sizes when pressed again", isOn: binding(\.cycleSizes)).labelsHidden()
            }
            FrogRow("Thirds top to bottom on tall displays") {
                Toggle("Thirds top to bottom on tall displays", isOn: binding(\.portraitThirds)).labelsHidden()
            }
            FrogRow("Leave room for Stage Manager", caption: model.macOS.stageManager ? "Stage Manager is on" : nil) {
                Toggle("Leave room for Stage Manager", isOn: binding(\.respectStageManager)).labelsHidden()
            }
        }
    }

    // MARK: Pieces

    static let accessibilitySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// The gaps the menu offers, with the saved one when it is not among them.
    static func gapChoices(including current: Int) -> [Int] {
        Set([0, 2, 4, 6, 8, 10, 12, 16, 20, 24, 32, 40, current]).filter { WindowsSettings.gapRange.contains($0) }.sorted()
    }

    /// Why Frog's edges, or its top edge, are paused; nil while they are not.
    private var nativeTilingNote: String? {
        let value = settings.value
        guard value.watchesDrags else { return nil }
        if model.macOS.edgeTiling {
            return value.zoneOverlay ? "macOS tiles at the edges: hold Shift for Frog's zones" : "macOS tiles at the edges, so Frog's are paused"
        }
        if model.macOS.topEdgeTiling { return "macOS fills the screen at the top edge" }
        return nil
    }

    private func binding(_ field: WritableKeyPath<WindowsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings.value[keyPath: field] }, set: { settings.value[keyPath: field] = $0 })
    }

    @ViewBuilder
    private func commandRecorder(_ command: WindowCommand) -> some View {
        let field: WritableKeyPath<WindowsSettings, KeyCombo?> = command == .layoutPicker ? \.layoutPickerShortcut : \.cheatSheetShortcut
        VStack(alignment: .trailing, spacing: FrogStyle.space4) {
            if let input = feature.inputService {
                ShortcutRecorder(Binding(get: { settings.value[keyPath: field] }, set: { settings.value[keyPath: field] = $0 }),
                                 for: command.actionID, input: input)
            }
            if let problem = model.shortcutProblems[command.actionID] {
                Text(problem).font(FrogType.caption).foregroundStyle(FrogStyle.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One layout: its picture, its name and its shortcut.
private struct LayoutShortcutRow: View {
    let action: WindowAction
    let feature: WindowManagementFeature

    var body: some View {
        let problem = feature.model.shortcutProblems[action.actionID]
        HStack(spacing: FrogStyle.space10) {
            WindowLayoutGlyph(action: action, size: CGSize(width: 28, height: 18)).frame(width: 28, height: 22)
            Text(action.title).font(FrogType.body).foregroundStyle(FrogStyle.ink).lineLimit(1)
            if let problem {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(FrogStyle.warning)
                    .help(problem).accessibilityLabel(problem)
            }
            Spacer(minLength: FrogStyle.space12)
            if let input = feature.inputService {
                ShortcutRecorder(Binding(get: { feature.settings.value.shortcuts[action] },
                                         set: { feature.settings.value.shortcuts[action] = $0 }),
                                 for: action.actionID, input: input)
            }
        }
        .frame(maxWidth: .infinity, minHeight: FrogStyle.rowHeight)
    }
}
