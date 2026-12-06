import AppKit
import FrogApps
import FrogCore
import FrogInput
import FrogKit
import SwiftUI

/// Shortcuts' settings page: the app shortcuts, the action shortcuts, what an app's key does when the app is
/// already in front, and the key that shows every Frog shortcut.
struct ShortcutsPage: View {
    let feature: ShortcutsFeature

    var body: some View {
        let settings = feature.settings
        let bindings = settings.value.bindings
        let apps = bindings.filter { $0.app != nil }
        let actions = bindings.filter { $0.app == nil }
        let input = feature.recorderInput
        FrogPage {
            if bindings.isEmpty {
                // Nothing yet: one quiet card with both ways to start, not two empty sections.
                FrogEmptyState(symbol: ShortcutsFeature.info.symbol, title: "No shortcuts yet",
                               message: "Give any app or action keys of its own, such as these.", tint: .blue) {
                    VStack(spacing: FrogStyle.space16) {
                        ShortcutExamples()
                        HStack(spacing: FrogStyle.space8) {
                            // Apps are what most people start with.
                            AddAppButton(feature: feature, primary: true)
                            AddActionButton(feature: feature, primary: false)
                        }
                    }
                }
                .frogCardSurface()
            } else {
                FrogSection("Apps", accessory: { AddAppButton(feature: feature, primary: false) }) {
                    if apps.isEmpty {
                        FrogRow("No app shortcuts yet", caption: "Open any app with keys of your own.")
                    }
                    ForEach(apps) { binding in BindingRow(feature: feature, binding: binding, input: input) }
                }
                FrogSection("Actions", accessory: { AddActionButton(feature: feature, primary: false) }) {
                    if actions.isEmpty {
                        FrogRow("No action shortcuts yet", caption: "Lock the screen, open the command bar or run any Frog action.")
                    }
                    ForEach(actions) { binding in BindingRow(feature: feature, binding: binding, input: input) }
                }
            }
            FrogSection("Options") {
                FrogRow("When the app is already in front",
                        caption: "Pressing an app's keys while you're in it") {
                    FrogDropdown(selection: Binding(get: { settings.value.whenAppIsFrontmost },
                                                    set: { settings.value.whenAppIsFrontmost = $0 }),
                                 options: FrontmostBehavior.allCases, title: \.title)
                }
                FrogRow("Show all shortcuts",
                        caption: feature.model.referenceProblem ?? "Hold these keys to see every Frog shortcut") {
                    if let input {
                        ShortcutRecorder(Binding(get: { settings.value.referenceShortcut },
                                                 set: { settings.value.setReferenceShortcut($0) }),
                                         for: ShortcutsFeature.referenceActionID, input: input)
                    }
                }
            }
        }
        .task { feature.loadApps() }
    }
}

/// One binding: its app's icon or its action's symbol, its name, a caption when something needs saying, its keys,
/// and a button to remove it.
private struct BindingRow: View {
    let feature: ShortcutsFeature
    let binding: ShortcutBinding
    let input: (any InputService)?

    var body: some View {
        let label = feature.label(of: binding)
        let caption = feature.caption(of: binding)
        let available = feature.state(of: binding) == .ready
        HStack(spacing: FrogStyle.space12) {
            BindingIcon(feature: feature, binding: binding, symbol: label.symbol)
                .opacity(available ? 1 : FrogStyle.disabledOpacity)
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                Text(label.title).font(FrogType.row).foregroundStyle(available ? FrogStyle.ink : FrogStyle.muted)
                    .lineLimit(1)
                if let caption {
                    Text(caption.text).font(FrogType.small)
                        .foregroundStyle(caption.warning ? FrogStyle.warning : FrogStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: FrogStyle.space12)
            HStack(spacing: FrogStyle.space6) {
                if let input {
                    ShortcutRecorder(Binding(get: { feature.settings.value.binding(binding.id)?.key },
                                             set: { feature.settings.value.setKey($0, for: binding.id) }),
                                     for: binding.inputID, input: input)
                }
                IconAction("Remove \(label.title)", symbol: "xmark") {
                    feature.settings.value.remove(binding.id)
                }
            }
            .fixedSize()
        }
        .padding(.vertical, FrogStyle.space6)
        .frame(minHeight: FrogStyle.rowHeight)
        .accessibilityElement(children: .contain)
    }
}

private struct BindingIcon: View {
    let feature: ShortcutsFeature
    let binding: ShortcutBinding
    let symbol: String

    var body: some View {
        if let app = binding.app {
            let path = app.path ?? feature.model.apps.first(where: { $0.bundleID == app.bundleID })?.url.path
            Group {
                if let path, let icon = feature.icons.image(for: path) {
                    Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                } else {
                    Image(systemName: "questionmark.app").frame(width: 20, height: 20).foregroundStyle(FrogStyle.muted)
                }
            }
            .accessibilityHidden(true)
            .task(id: path) {
                if let path { feature.icons.request(path) }
            }
        } else {
            FrogIconTile(symbol: symbol, tint: .blue, size: .sidebar)
        }
    }
}

/// What a shortcut can be, under the empty page's message: a few made-up ones as plain text with their caps, so
/// the page shows the result before anything is added without the examples reading as buttons.
private struct ShortcutExamples: View {
    private static let examples: [(title: String, keys: String)] = [
        ("Open Safari", "⌥S"), ("Open Terminal", "⌥T"), ("Lock screen", "⌃⌥L"),
    ]

    var body: some View {
        HStack(spacing: FrogStyle.space16 + FrogStyle.space8) {
            ForEach(Self.examples, id: \.title) { example in
                HStack(spacing: FrogStyle.space6) {
                    Text(example.title).font(FrogType.body).foregroundStyle(FrogStyle.muted)
                    KeyCaps(example.keys)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The add button of a section or of the empty page: a pill with a plus and a chevron, opening a searchable list.
private struct AddLabel: View {
    let title: String
    var body: some View {
        HStack(spacing: FrogStyle.space4) {
            Image(systemName: "plus").font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).accessibilityHidden(true)
        }
    }
}

/// Installed apps, with their icons, searchable.
private struct AddAppButton: View {
    let feature: ShortcutsFeature
    let primary: Bool
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { AddLabel(title: "Add app") }
            .buttonStyle(.frog(primary ? .primary : .secondary))
            .accessibilityLabel("Add app")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                AppPickerList(feature: feature) { app in
                    showing = false
                    let target = AppTarget(bundleID: app.bundleID, path: app.url.path, name: app.name)
                    feature.settings.value.add(.app(target))
                } dismiss: { showing = false }
            }
    }
}

/// Every action on the shortcut surface, grouped by the feature that offers it.
private struct AddActionButton: View {
    let feature: ShortcutsFeature
    let primary: Bool
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { AddLabel(title: "Add action") }
            .buttonStyle(.frog(primary ? .primary : .secondary))
            .accessibilityLabel("Add action")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                let registry = feature.context.actions
                let groups = ActionCatalog.groups(registry, own: ShortcutsFeature.info.id, info: feature.featureInfo)
                let bound = Set(feature.settings.value.bindings.compactMap(\.actionID))
                FrogDropdownList(sections: groups.map { FrogDropdownSection($0.name, values: $0.actions.map { ActionID?.some($0) }) },
                                 selected: ActionID?.none,
                                 item: { id in
                                     guard let id, let action = registry.action(id) else { return FrogDropdownItem("") }
                                     return FrogDropdownItem(action.title, detail: action.subtitle, symbol: action.symbol,
                                                             badge: bound.contains(id) ? "Added" : nil)
                                 },
                                 searchPrompt: "Search actions", width: 320) { id in
                    showing = false
                    if let id { feature.settings.value.add(.action(id)) }
                } dismiss: { showing = false }
            }
    }
}

/// The app list in the add popover: a search field and the installed apps, each with its icon. Arrow keys move,
/// Return adds, Escape closes.
private struct AppPickerList: View {
    let feature: ShortcutsFeature
    let choose: (AppInfo) -> Void
    let dismiss: () -> Void
    @State private var query = ""
    @State private var highlighted: AppInfo.ID?
    @FocusState private var focused: Bool

    private var visible: [AppInfo] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let apps = feature.model.apps
        guard !query.isEmpty else { return apps }
        return apps.filter { $0.name.localizedStandardContains(query) || ($0.bundleID ?? "").localizedStandardContains(query) }
    }

    var body: some View {
        let apps = visible
        let bound = Set(feature.settings.value.bindings.compactMap { $0.app?.path })
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                FrogSearchField("Search apps", text: $query, focus: $focused)
                    .padding([.horizontal, .top], FrogStyle.space6).padding(.bottom, FrogStyle.space2)
                    .onSubmit { if let app = apps.first(where: { $0.id == highlighted }) ?? apps.first { choose(app) } }
                    .onChange(of: query) { _, _ in highlighted = visible.first?.id }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if !feature.model.appsLoaded {
                            FrogLoadingNote("Looking for apps…").padding(FrogStyle.space10)
                        } else if apps.isEmpty {
                            Text(feature.model.apps.isEmpty ? "No apps found." : "No matches.")
                                .font(FrogType.small).foregroundStyle(FrogStyle.muted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(FrogStyle.space10)
                        }
                        ForEach(apps) { app in
                            AppPickerRow(app: app, icons: feature.icons,
                                         highlighted: app.id == highlighted, added: bound.contains(app.url.path)) {
                                choose(app)
                            }
                            .id(app.id)
                            .onHover { if $0 { highlighted = app.id } }
                        }
                    }
                    .padding(FrogStyle.space6)
                }
                .frame(height: 300)
            }
            .onKeyPress(.downArrow) { move(apps, by: 1, proxy); return .handled }
            .onKeyPress(.upArrow) { move(apps, by: -1, proxy); return .handled }
            .onKeyPress(.escape) { dismiss(); return .handled }
            .onAppear { focused = true }
            .frame(width: 320)
            .foregroundStyle(FrogStyle.ink)
        }
        .frogSurface(.popover)
        .environment(\.frogKeyboardSurface, true)
    }

    private func move(_ apps: [AppInfo], by step: Int, _ proxy: ScrollViewProxy) {
        highlighted = FrogListNavigation(values: apps.map(\.id)).next(after: highlighted, by: step)
        if let highlighted { proxy.scrollTo(highlighted) }
    }
}

private struct AppPickerRow: View {
    let app: AppInfo
    let icons: ShortcutIconCache
    let highlighted: Bool
    let added: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space8) {
                Group {
                    if let icon = icons.image(for: app.url.path) {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "app").foregroundStyle(FrogStyle.muted)
                    }
                }
                .frame(width: 16, height: 16).accessibilityHidden(true)
                .task(id: app.url.path) { icons.request(app.url.path) }
                Text(app.name).font(FrogType.body).lineLimit(1)
                if added { FrogBadge("Added") }
                Spacer(minLength: FrogStyle.space8)
            }
            .padding(.horizontal, FrogStyle.space8)
            .frame(minHeight: FrogStyle.controlHeight)
            .frogRowHighlight(hovering: highlighted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
