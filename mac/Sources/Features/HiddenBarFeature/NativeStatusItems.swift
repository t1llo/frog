import AppKit

/// Watches the list of running applications, for an organizer that has to start once another one quits.
@MainActor
final class WorkspaceApplicationsWatcher: RunningApplicationsWatcher {
    private var observation: NSKeyValueObservation?

    func watch(_ changed: @escaping @MainActor () -> Void) {
        guard observation == nil else { return }
        observation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            // Decide after the workspace has finished updating its list.
            DispatchQueue.main.async { MainActor.assumeIsolated { changed() } }
        }
    }

    func stopWatching() {
        observation?.invalidate()
        observation = nil
    }
}

/// The helpers as real `NSStatusItem`s.
@MainActor
final class NativeHelperStatusItems: NSObject, HelperStatusItems, NSMenuDelegate {
    private var items: [HelperItem: NSStatusItem] = [:]
    private var expanded: Bool?
    private(set) var contextMenu = NSMenu()
    private var menuState: OrganizerMenuState?
    private var menuAction: (@MainActor (OrganizerMenuAction) -> Void)?

    func setMenuAction(_ action: @escaping @MainActor (OrganizerMenuAction) -> Void) { menuAction = action }

    func updateMenu(_ state: OrganizerMenuState) {
        guard menuState != state else { return }
        menuState = state
        items[.toggle]?.button?.toolTip = Self.arrowToolTip(expanded: state.expanded, issue: state.issue)
        contextMenu = makeMenu(state)
    }

    func makeMenu(_ state: OrganizerMenuState) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        if let issue = state.issue {
            // A menu does not wrap, so each sentence gets its own line.
            let sentences = issue.components(separatedBy: ". ")
            for (index, sentence) in sentences.enumerated() {
                let item = NSMenuItem(title: index < sentences.count - 1 ? sentence + "." : sentence, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }
        for (title, selector) in [(state.expanded ? "Hide menu bar icons" : "Show hidden icons", #selector(toggleFromMenu)),
                                  (state.arranging ? "Done arranging" : "Show all & arrange…", #selector(arrangeFromMenu))] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let autoHide = NSMenuItem(title: "Automatically hide icons", action: #selector(autoHideFromMenu), keyEquivalent: "")
        autoHide.target = self
        autoHide.state = state.autoHide ? .on : .off
        menu.addItem(autoHide)
        let settings = NSMenuItem(title: "Hidden bar settings…", action: #selector(settingsFromMenu), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { menuAction?(.tracking(true)) }
    func menuDidClose(_ menu: NSMenu) { menuAction?(.tracking(false)) }
    @objc func toggleFromMenu() { menuAction?(.toggle) }
    @objc func arrangeFromMenu() { menuAction?(.arrange) }
    @objc func autoHideFromMenu() { menuAction?(.autoHide) }
    @objc func settingsFromMenu() { menuAction?(.settings) }

    func install(_ role: HelperItem) {
        guard items[role] == nil else { return }
        let length = role.revealedLength(padding: MenuBarEnvironment.systemStatusItemPadding)
        let item = NSStatusBar.system.statusItem(withLength: length)
        item.autosaveName = role.autosaveName
        // Helpers may be rearranged, but not accidentally Command-dragged off the bar.
        item.behavior = []
        item.isVisible = true
        if let button = item.button {
            button.target = self
            button.action = role == .toggle ? #selector(clickedArrow) : #selector(clickedDivider)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            if role != .toggle {
                // NSStatusBarButton centres its image in a huge spacer. The mark is anchored to the trailing edge
                // instead, so the boundary stays next to the arrow.
                _ = HelperDividerView(button: button, isDouble: role == .permanentDivider, width: length)
            }
            let title = role == .toggle ? "Show or hide menu bar icons"
                : role == .divider ? "Frog hidden section divider" : "Frog always-hidden section divider"
            button.toolTip = title + ". Hold Command and drag to arrange."
            button.setAccessibilityLabel(title)
        }
        items[role] = item
        if role == .toggle { expanded = nil }
        setExpanded(expanded ?? true)
    }

    func remove(_ role: HelperItem) {
        guard let item = items.removeValue(forKey: role) else { return }
        // Keep the identity through removal. Detaching the autosave name first can leave the old status-item slot
        // orphaned in macOS's menu bar list. Installing again restores visibility without changing the saved order.
        NSStatusBar.system.removeStatusItem(item)
        if role == .toggle { expanded = nil }
        if items.isEmpty { menuState = nil; contextMenu = NSMenu() }
    }

    func setLength(_ length: CGFloat, for role: HelperItem) {
        guard let item = items[role], item.length != length else { return }
        item.length = length
    }

    func frame(of role: HelperItem) -> CGRect? { items[role]?.button?.window?.frame }

    func isVisible(_ role: HelperItem) -> Bool { items[role]?.isVisible ?? true }

    func setExpanded(_ expanded: Bool) {
        guard self.expanded != expanded, let button = items[.toggle]?.button else { return }
        self.expanded = expanded
        button.image = HelperMarks.arrowImage(expanded: expanded)
        button.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        button.toolTip = Self.arrowToolTip(expanded: expanded, issue: menuState?.issue)
    }

    /// While an arrangement problem keeps the icons shown, the arrow says so instead of offering to hide them.
    static func arrowToolTip(expanded: Bool, issue: String?) -> String {
        issue ?? (expanded ? "Hide menu bar icons" : "Show hidden icons") + ". Right-click for options; Option-click to arrange all icons."
    }

    private func showMenu(from role: HelperItem) {
        guard let button = items[role]?.button else { return }
        // Anchor to the visible trailing marker, also while its spacer is inflated.
        let marker = HelperItem.divider.revealedLength(padding: MenuBarEnvironment.systemStatusItemPadding)
        contextMenu.popUp(positioning: nil, at: NSPoint(x: button.bounds.maxX - marker, y: button.bounds.minY), in: button)
    }

    @objc private func clickedArrow() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { showMenu(from: .toggle) }
        else if event?.modifierFlags.contains(.option) == true { menuAction?(.arrange) }
        else { menuAction?(.toggle) }
    }

    @objc private func clickedDivider(_ sender: NSStatusBarButton) {
        let role = items.first { $0.value.button === sender }?.key ?? .divider
        showMenu(from: role)
    }
}
