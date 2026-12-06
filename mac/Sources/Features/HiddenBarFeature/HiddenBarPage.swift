import AppKit
import FrogCore
import FrogInput
import FrogKit
import SwiftUI

/// Hidden bar's page: where things stand at the top, as a picture of the menu bar with the arrow's two actions, then
/// the settings for hiding.
struct HiddenBarPage: View {
    let model: HiddenBarModel
    @Bindable var settings: SettingsBox<HiddenBarSettings>
    let input: (any InputService)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FrogPage {
            FrogPageHeader("Hidden bar", subtitle: "Hold ⌘ and drag icons left of the divider to hide them.")
            MenuBarStatusCard(model: model, alwaysHidden: settings.value.alwaysHiddenSection) {
                model.organizer?.configure(enabled: true, settings: settings.value.normalized)
            }
            FrogSection("Hiding") {
                FrogRow("Show or hide icons") {
                    if let input {
                        ShortcutRecorder($settings.value.shortcut, for: HiddenBarFeature.ActionIDs.toggle, input: input)
                    }
                }
                if let error = model.shortcutError { FrogRowNote(error, tone: FrogStyle.warning) }
                // The delay gets its own row under the switch, shown only while it is on.
                FrogRow("Hide again automatically") {
                    Toggle("Hide again automatically", isOn: binding(\.autoHide, reveal: true)).labelsHidden()
                }
                if settings.value.autoHide {
                    FrogRow("Hide again after") {
                        FrogDropdown(selection: binding(\.autoHideSeconds),
                                     options: Set(HiddenBarSettings.delayChoices + [settings.value.autoHideSeconds]).sorted(),
                                     width: 140, title: Self.delayTitle)
                    }
                }
                FrogRow("Hide when Frog starts") {
                    Toggle("Hide when Frog starts", isOn: binding(\.startHidden)).labelsHidden()
                }
                FrogRow("Show on hover", caption: "Rest the pointer on the menu bar to show hidden icons.") {
                    Toggle("Show on hover", isOn: binding(\.showOnHover)).labelsHidden()
                }
                FrogRow("Always-hidden section", caption: "Icons left of a second divider stay hidden.") {
                    Toggle("Always-hidden section", isOn: binding(\.alwaysHiddenSection)).labelsHidden()
                }
            }
        }
    }

    static func delayTitle(_ seconds: Double) -> String {
        "\(seconds.formatted(.number.precision(.fractionLength(0...1)))) seconds"
    }

    private func binding<Value>(_ key: WritableKeyPath<HiddenBarSettings, Value>, reveal: Bool = false) -> Binding<Value> {
        Binding(get: { settings.value[keyPath: key] }, set: { value in
            withAnimation(reveal && !reduceMotion ? FrogMotion.reveal : nil) { settings.value[keyPath: key] = value }
        })
    }
}

/// Where Hidden bar stands, as a picture of the menu bar, and the two things the arrow does.
private struct MenuBarStatusCard: View {
    let model: HiddenBarModel
    let alwaysHidden: Bool
    let retry: () -> Void

    var body: some View {
        FrogSection("Menu bar") {
            VStack(alignment: .leading, spacing: FrogStyle.space10) {
                let organizer = model.organizer
                let expanded = organizer?.isExpanded ?? false
                let arranging = organizer?.isEditingArrangement ?? false
                MenuBarPicture(elements: model.liveElements ?? MenuBarArrangement.sample(alwaysHidden: alwaysHidden),
                               frogImages: model.frogItemImages, expanded: expanded, arranging: arranging)
                if let organizer {
                    HStack(spacing: FrogStyle.space8) {
                        Button(organizer.isExpanded ? "Hide icons" : "Show icons") { organizer.toggle() }
                        Button(organizer.isEditingArrangement ? "Done" : "Arrange…") {
                            organizer.setEditingArrangement(!organizer.isEditingArrangement)
                        }
                    }
                    .buttonStyle(.frog())
                    .disabled(!organizer.isInstalled)
                    if let issue = organizer.issue {
                        InlineIssue(message: issue)
                        if !organizer.isInstalled { Button("Retry", action: retry).buttonStyle(.frog()) }
                    }
                }
            }
            .padding(.vertical, FrogStyle.space10)
            .onChange(of: expandedKey) { model.refreshSoon() }
            // A closed, minimised or covered settings window keeps this page, so appearing and disappearing do not
            // say whether it can be seen. Out of sight it must not hold the icons open.
            .background(PageVisibility { visible in model.setPageVisible(visible) })
        }
    }

    private var expandedKey: [Bool] {
        [model.organizer?.isExpanded ?? false, model.organizer?.isEditingArrangement ?? false, alwaysHidden]
    }
}

private struct InlineIssue: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(FrogType.body).foregroundStyle(FrogStyle.ink)
            .fixedSize(horizontal: false, vertical: true).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FrogStyle.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: FrogStyle.cardRadius))
    }
}

// MARK: - The picture

/// The menu bar in small: the Apple menu leading, then the bar's items packed to the trailing edge with the menu bar's
/// even spacing, the hidden sections faded, and each section named under its own items, the arrow's state ("Hidden",
/// "Shown", "Arranging") under the icons it hides. The dividers and the arrow are the helpers' own marks.
struct MenuBarPicture: View {
    let elements: [PreviewElement]
    let frogImages: [NSImage]
    let expanded: Bool
    let arranging: Bool
    static let barHeight: CGFloat = 30
    static let itemSpacing: CGFloat = 14

    var body: some View {
        let shown = expanded || arranging
        MenuBarPictureLayout(barHeight: Self.barHeight, spacing: Self.itemSpacing, inset: FrogStyle.space12,
                             captionGap: FrogStyle.space4) {
            Image(systemName: "apple.logo").layoutValue(key: PictureRole.self, value: .leading)
            ForEach(Array(elements.enumerated()), id: \.offset) { _, element in
                item(element).opacity(faded(element.section, shown: shown) ? 0.35 : 1)
                    .layoutValue(key: PictureRole.self, value: .item(element.section))
            }
            if elements.contains(where: { $0.section == .alwaysHidden }) {
                Text("Always hidden").font(FrogType.label).foregroundStyle(FrogStyle.muted).fixedSize()
                    .layoutValue(key: PictureRole.self, value: .caption(.alwaysHidden))
            }
            Text(arranging ? "Arranging" : shown ? "Shown" : "Hidden").font(FrogType.label).foregroundStyle(FrogStyle.ink)
                .fixedSize()
                .layoutValue(key: PictureRole.self, value: .caption(.hidden))
        }
        .font(.system(size: 14)).foregroundStyle(FrogStyle.ink)
        .background(alignment: .top) {
            RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous).fill(FrogStyle.control)
                .frame(height: Self.barHeight)
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(arranging ? "Menu bar: arranging, every icon shown"
                            : shown ? "Menu bar: hidden icons shown" : "Menu bar: icons hidden")
    }

    private func faded(_ section: PreviewSection?, shown: Bool) -> Bool {
        switch section {
        case .alwaysHidden: !arranging
        case .hidden: !shown
        default: false
        }
    }

    @ViewBuilder private func item(_ element: PreviewElement) -> some View {
        switch element {
        case .divider: Image(nsImage: HelperMarks.dividerImage(double: false))
        case .doubleDivider: Image(nsImage: HelperMarks.dividerImage(double: true))
        case .arrow: Image(nsImage: HelperMarks.arrowImage(expanded: expanded))
        case .frogItem(let index, _):
            if frogImages.indices.contains(index) { Image(nsImage: frogImages[index]) }
        case .entry(let entry, _): EntryIcon(entry: entry)
        }
    }

    /// The menu bar's clock: "Sat Nov 7 13:40", without the "at" a date and time formatted together would add.
    static func clock(_ now: Date) -> String {
        [now.formatted(.dateTime.weekday(.abbreviated)), now.formatted(.dateTime.month(.abbreviated).day()),
         now.formatted(date: .omitted, time: .shortened)].joined(separator: " ")
    }
}

/// One item of another app: Apple's own by their symbol, the clock as text, anything else as its app's icon.
private struct EntryIcon: View {
    let entry: MenuBarEntry

    var body: some View {
        if entry.isClock {
            Text(MenuBarPicture.clock(Date())).font(FrogType.row).monospacedDigit()
        } else if entry.identifier == "sample.frog" {
            Image(nsImage: FrogMenuIcon.image).renderingMode(.template)
        } else if let symbol = Self.symbol(for: entry) {
            Image(systemName: symbol)
        } else if let icon = NSRunningApplication(processIdentifier: entry.pid)?.icon {
            Image(nsImage: icon).resizable().frame(width: 16, height: 16).saturation(0).help(entry.label ?? entry.appName)
        } else {
            Image(systemName: "app")
        }
    }

    static func symbol(for entry: MenuBarEntry) -> String? {
        guard let identifier = entry.identifier else { return nil }
        if identifier.hasPrefix("sample.") { return String(identifier.dropFirst("sample.".count)) }
        guard identifier.hasPrefix("com.apple.menuextra.") else { return nil }
        let name = identifier.dropFirst("com.apple.menuextra.".count)
        return [
            "wifi": "wifi", "battery": "battery.100percent", "bluetooth": "bluetooth", "sound": "speaker.wave.2.fill",
            "controlcenter": "switch.2", "bentobox": "switch.2", "focusmode": "moon.fill", "focus": "moon.fill",
            "siri": "siri", "spotlight": "magnifyingglass",
            "display": "sun.max.fill", "airdrop": "airplayaudio", "screenmirroring": "rectangle.on.rectangle",
            "nowplaying": "play.fill", "now-playing": "play.fill", "keyboardbrightness": "light.max",
            "textinput": "keyboard", "timemachine": "clock.arrow.circlepath", "vpn": "network.badge.shield.half.filled",
            "user": "person.crop.circle", "accessibility": "accessibility", "weather": "cloud.sun.fill",
            "stagemanager": "squares.leading.rectangle",
        ][String(name)] ?? "circle.grid.2x2"
    }
}

/// What a subview of the picture is.
enum PictureRoleValue: Equatable {
    case leading
    case item(PreviewSection?)
    case caption(PreviewSection)
}

struct PictureRole: LayoutValueKey {
    static let defaultValue = PictureRoleValue.item(nil)
}

/// Lays the picture out as the menu bar does: the leading item at the start, the rest packed against the trailing
/// edge (what doesn't fit is left out, as the bar leaves out what the app's menus cover), and each section's name
/// centred under its items, below the bar.
struct MenuBarPictureLayout: Layout {
    var barHeight: CGFloat
    var spacing: CGFloat
    var inset: CGFloat
    var captionGap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let captionHeight = subviews.filter { if case .caption = $0[PictureRole.self] { true } else { false } }
            .map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? 600, height: barHeight + captionGap + captionHeight + FrogStyle.space4)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let barMid = bounds.minY + barHeight / 2
        let away = CGPoint(x: bounds.minX - 10_000, y: bounds.minY)
        var leadingEnd = bounds.minX + inset
        var items: [(Subviews.Element, PreviewSection?)] = []
        var captions: [(Subviews.Element, PreviewSection)] = []
        for view in subviews {
            switch view[PictureRole.self] {
            case .leading:
                let size = view.sizeThatFits(.unspecified)
                view.place(at: CGPoint(x: leadingEnd, y: barMid), anchor: .leading, proposal: ProposedViewSize(size))
                leadingEnd += size.width
            case .item(let section): items.append((view, section))
            case .caption(let section): captions.append((view, section))
            }
        }
        let widths = items.map { $0.0.sizeThatFits(.unspecified).width }
        let placement = PreviewLayout.pack(widths: widths, available: bounds.width - inset, spacing: spacing,
                                           leadingReserve: leadingEnd - bounds.minX + spacing * 2)
        for (index, (view, _)) in items.enumerated() {
            if let origin = placement.origins[index] {
                view.place(at: CGPoint(x: bounds.minX + origin, y: barMid), anchor: .leading, proposal: .unspecified)
            } else {
                view.place(at: away, proposal: .unspecified)
            }
        }
        let centres = PreviewLayout.sectionCentres(sections: items.map(\.1), widths: widths, placement: placement)
        for (view, section) in captions {
            guard let centre = centres[section] else { view.place(at: away, proposal: .unspecified); continue }
            let width = view.sizeThatFits(.unspecified).width
            let x = min(max(bounds.minX + centre, bounds.minX + width / 2), bounds.maxX - width / 2)
            view.place(at: CGPoint(x: x, y: bounds.minY + barHeight + captionGap), anchor: .top, proposal: .unspecified)
        }
    }
}

// MARK: - Visibility

/// Reports whether the page's window can be seen: on screen, not minimised, not covered. Calls back on the next turn
/// of the run loop, never while SwiftUI builds or takes down the view.
struct PageVisibility: NSViewRepresentable {
    let changed: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView { VisibilityView(changed: changed) }
    func updateNSView(_ view: VisibilityView, context: Context) { view.changed = changed }
    static func dismantleNSView(_ view: VisibilityView, coordinator: ()) { view.stop() }

    final class VisibilityView: NSView {
        var changed: @MainActor (Bool) -> Void
        private var observers: [any NSObjectProtocol] = []
        private var last: Bool?

        init(changed: @escaping @MainActor (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { deliver(false); return }
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.deliver(!closing && self.isWindowVisible)
                    }
                })
            }
            deliver(isWindowVisible)
        }

        private var isWindowVisible: Bool {
            guard let window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }

        func deliver(_ visible: Bool) {
            guard last != visible else { return }
            last = visible
            let callback = changed
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard visible ? (self?.last == true) : (self == nil || self?.last == false) else { return }
                    callback(visible)
                }
            }
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        /// SwiftUI is taking the view down: the page is hidden from the next turn of the run loop.
        func stop() {
            removeObservers()
            let wasVisible = last == true
            last = false
            guard wasVisible else { return }
            let callback = changed
            DispatchQueue.main.async { MainActor.assumeIsolated { callback(false) } }
        }

        isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
