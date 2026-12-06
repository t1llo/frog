import Foundation
public import FrogAccessibility
public import FrogPasteboard

/// Reads and replaces the selected text in any app. Writing and Explain use it; nothing else touches another app's
/// selection.
///
/// ```swift
/// let selection = try await service.capture(.standard)   // after the shortcut, before showing a panel
/// …
/// try await service.replace(selection, with: result)
/// ```
public protocol SelectionService: Sendable {
    /// Reads the selection of the app in front: Accessibility first, then (when `allowCopy`) ⌘C with the clipboard put
    /// back. Never reads a password field, never leaves the clipboard changed.
    func capture(_ options: CaptureOptions) async throws(SelectionError) -> Selection
    /// Reads the selection of the app in front through Accessibility only: no clipboard, no key events, no waiting for
    /// keys. For looking without being asked (a bubble, a preview).
    func read(maxCharacters: Int?) async -> SelectionRead
    /// Replaces `selection` with `text`: written through Accessibility where the app edits for real and read back,
    /// otherwise pasted with the app's strategy and the clipboard put back. Refuses when the selection changed since
    /// it was read. On `notEditable`, `selectionChanged` and `replaceUnverified` the text is left on the clipboard (the
    /// message says so); on `pasteFailed` FrogPasteboard leaves it there.
    @discardableResult
    func replace(_ selection: Selection, with text: String) async throws(SelectionError) -> ReplaceMethod
    /// Selections as the person makes them, in the app in front, read through Accessibility only. Watching runs only
    /// while a stream is iterated.
    func changes(_ options: SelectionWatcher.Options) -> AsyncStream<SelectionChange>
}

/// The live service. Build one in the composition root over the registered Accessibility and pasteboard services.
/// Captures and replaces run one at a time on this actor (they share the clipboard), never on the main actor.
public actor LiveSelectionService: SelectionService {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let ax: any SelectionAccessibility
    private let clipboard: any SelectionClipboard
    private let system: any SelectionSystem
    private let reader: SelectionReader
    private let copier: SelectionCopier
    private let events: (any SelectionEventSource)?
    private let sleep: Sleep
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// The live parts over FrogAccessibility and FrogPasteboard.
    public init(accessibility: any AccessibilityService, pasteboard: any PasteboardService) {
        let ax = LiveSelectionAccessibility(ax: accessibility)
        self.init(ax: ax, clipboard: LiveSelectionClipboard(service: pasteboard), system: LiveSelectionSystem(),
                  events: AXSelectionEventSource(accessibility: accessibility))
    }

    /// Every part given, for tests.
    public init(ax: any SelectionAccessibility, clipboard: any SelectionClipboard, system: any SelectionSystem,
                events: (any SelectionEventSource)? = nil, copyTiming: SelectionCopier.Timing = .init(),
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.ax = ax
        self.clipboard = clipboard
        self.system = system
        self.reader = SelectionReader(ax: ax)
        self.copier = SelectionCopier(clipboard: clipboard, system: system, timing: copyTiming, sleep: sleep)
        self.events = events
        self.sleep = sleep
    }

    /// The shortcut's keys get this long to be let go: 80 × 25 ms.
    static let releaseChecks = 80
    static let releasePoll: Duration = .milliseconds(25)

    // MARK: Serialization

    private func beginExclusive() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func endExclusive() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            busy = false
        }
    }

    // MARK: Capture

    public func capture(_ options: CaptureOptions) async throws(SelectionError) -> Selection {
        await beginExclusive()
        defer { endExclusive() }
        guard ax.isTrusted else { throw .notTrusted }
        guard let app = await system.frontmostApp(), app.pid != system.ownPID else { throw .noApp }
        if let bundleID = app.bundleID, PasteboardType.passwordManagers.contains(bundleID) { throw .secureField }
        // A Carbon hot key's release can arrive while ⌘, ⌥ or ⌃ is still down; a copy would become another shortcut.
        if options.waitForShortcutRelease { try await waitForRelease() }
        guard await system.frontmostApp()?.pid == app.pid else { throw .appChanged }
        let target = PasteTarget(pid: app.pid, bundleID: app.bundleID, name: app.name, bundleURL: app.bundleURL,
                                 windowID: system.frontWindowID(pid: app.pid))
        let read = await reader.read(app: app, target: target, screens: system.screens(),
                                     options: .init(maxCharacters: options.maxCharacters,
                                                    includeContext: options.includeContext, strict: true))
        switch read {
        case .selection(var selection):
            if options.includeContext { selection.address = await reader.address(of: selection.element, pid: app.pid) }
            return selection
        case .secure: throw .secureField
        case .empty: throw .noSelection
        case .tooLong(let length): throw .tooLong(length)
        case .unavailable:
            guard options.allowCopy else { throw .unreadable }
        }
        return try await captureByCopying(app: app, target: target, options: options)
    }

    private func captureByCopying(app: SelectionApp, target: PasteTarget,
                                  options: CaptureOptions) async throws(SelectionError) -> Selection {
        let text = try await copier.copy(from: target)
        let length = (text as NSString).length
        if let max = options.maxCharacters, length > max { throw .tooLong(length) }
        guard await system.frontmostApp()?.pid == app.pid else { throw .appChanged }
        let focused = await ax.focusedElement(of: app.pid)
        let editable: Editability
        if let focused, await SelectionReader.isEditable(focused, ax: ax) {
            editable = .editable
        } else if app.family == .terminal {
            // A terminal's selection is its scrollback; pasting would type at the prompt instead.
            editable = .readOnly
        } else {
            editable = .unknown
        }
        var selection = Selection(text: text, app: app, method: .copy, element: focused, editable: editable,
                                  target: target)
        if options.includeContext { selection.address = await reader.address(of: focused, pid: app.pid) }
        return selection
    }

    private func waitForRelease() async throws(SelectionError) {
        for _ in 0..<Self.releaseChecks {
            if !system.modifiersHeld() { return }
            do { try await sleep(Self.releasePoll) } catch { throw .modifiersHeld }
        }
        throw .modifiersHeld
    }

    // MARK: Read

    public func read(maxCharacters: Int?) async -> SelectionRead {
        guard ax.isTrusted, let app = await system.frontmostApp(), app.pid != system.ownPID else { return .unavailable }
        if let bundleID = app.bundleID, PasteboardType.passwordManagers.contains(bundleID) { return .secure }
        return await reader.read(app: app, screens: system.screens(),
                                 options: .init(maxCharacters: maxCharacters, includeContext: false, strict: false))
    }

    // MARK: Replace

    @discardableResult
    public func replace(_ selection: Selection, with text: String) async throws(SelectionError) -> ReplaceMethod {
        await beginExclusive()
        defer { endExclusive() }
        do {
            return try await replaceOrThrow(selection, with: text)
        } catch {
            switch error {
            case .notEditable, .selectionChanged, .replaceUnverified:
                await copier.cancelLateCopyWatch()
                await clipboard.leave(text)
            default: break
            }
            throw error
        }
    }

    private func replaceOrThrow(_ selection: Selection, with text: String) async throws(SelectionError) -> ReplaceMethod {
        guard !text.isEmpty else { throw .emptyResult }
        guard ax.isTrusted else { throw .notTrusted }
        guard selection.editable != .readOnly else { throw .notEditable }
        if text == selection.text { return .unchanged }
        try await checkUnchanged(selection)
        if await route(for: selection) == .accessibility, let element = selection.element, let range = selection.range {
            switch await write(text, over: selection.text, in: element, range: range) {
            case .replaced: return .accessibility
            case .unclear: throw .replaceUnverified
            case .unchanged: break
            }
        }
        if selection.editable == .unknown, !(await canPaste(selection)) { throw .notEditable }
        await copier.cancelLateCopyWatch()
        do {
            return .paste(try await clipboard.paste(text, into: selection.target))
        } catch {
            throw .pasteFailed(error)
        }
    }

    /// The selection must be the one that was read: same element, same range, same text. A copied selection is
    /// copied again and compared, right before the paste (window identity alone does not prove the selection).
    private func checkUnchanged(_ selection: Selection) async throws(SelectionError) {
        let pid = selection.app.pid
        switch selection.method {
        case .accessibility:
            guard let element = selection.element, let range = selection.range,
                  await ax.focusedElement(of: pid) == element,
                  await ax.selectedRange(of: element) == range else { throw .selectionChanged }
            var current = await ax.selectedText(of: element)
            if current == nil { current = await ax.string(in: range, of: element) }
            guard let current, SelectionReadDecision.agree(current, selection.text) else { throw .selectionChanged }
        case .textMarkers:
            guard let holder = selection.element, let markers = await ax.selectedMarkerRange(of: holder),
                  let current = await ax.markerString(markers, in: holder),
                  SelectionReadDecision.agree(current, selection.text),
                  await ax.markerStartIndex(markers, in: holder) ?? 0 == selection.fingerprint.location
            else { throw .selectionChanged }
        case .copy:
            if let element = selection.element, await ax.focusedElement(of: pid) != element { throw .selectionChanged }
            let current: String
            do {
                current = try await copier.copy(from: selection.target)
            } catch {
                if case .copyFailed(.notTrusted) = error { throw .notTrusted }
                throw .selectionChanged
            }
            guard SelectionReadDecision.agree(current, selection.text) else { throw .selectionChanged }
        }
    }

    private func route(for selection: Selection) async -> ReplacePlan.Route {
        guard ReplacePlan.mayWrite(method: selection.method, family: selection.app.family,
                                   bundleID: selection.app.bundleID, hasRange: selection.range != nil),
              let element = selection.element else { return .paste }
        let role = await ax.role(of: element)
        guard let role, ReplacePlan.writableRoles.contains(role) else { return .paste }
        return ReplacePlan.route(method: selection.method, family: selection.app.family, bundleID: selection.app.bundleID,
                                 hasRange: true, role: role, insideWebArea: await isInsideWebArea(element),
                                 selectedTextSettable: await ax.isSelectedTextSettable(element))
    }

    private func isInsideWebArea(_ element: SelectionElement) async -> Bool {
        var current = element
        for _ in 0..<12 {
            guard let parent = await ax.parent(of: current), let role = await ax.role(of: parent) else { return false }
            if role == "AXWebArea" { return true }
            if role == "AXWindow" || role == "AXApplication" { return false }
            current = parent
        }
        return false
    }

    private func write(_ text: String, over original: String, in element: SelectionElement,
                       range: SelectionRange) async -> ReplaceVerification.Verdict {
        let countBefore = await ax.characterCount(of: element)
        let reported = await ax.setSelectedText(text, of: element)
        let countAfter = await ax.characterCount(of: element)
        let newRange = SelectionRange(location: range.location, length: (text as NSString).length)
        let verdict = ReplaceVerification.verdict(
            original: original, replacement: text, range: range, countBefore: countBefore, countAfter: countAfter,
            textAtNew: await readText(in: newRange, of: element, count: countAfter),
            textAtOld: await readText(in: range, of: element, count: countAfter),
            selectionAfter: await ax.selectedRange(of: element))
        // An app that did not answer in time may still edit later: pasting now could insert the text twice.
        if reported == .timedOut, verdict == .unchanged { return .unclear }
        return verdict
    }

    private func readText(in range: SelectionRange, of element: SelectionElement, count: Int?) async -> String? {
        if let part = await ax.string(in: range, of: element) { return part }
        guard let count, count <= SelectionReader.valueReadLimit, let value = await ax.value(of: element) else { return nil }
        return range.substring(of: value)
    }

    /// For a selection whose editability the app did not say: the focused element takes typing, or the app's Edit ▸
    /// Paste is enabled.
    private func canPaste(_ selection: Selection) async -> Bool {
        if let focused = await ax.focusedElement(of: selection.app.pid),
           await SelectionReader.isEditable(focused, ax: ax) { return true }
        return await ax.pasteCommandEnabled(pid: selection.app.pid)
    }

    // MARK: Watching

    public nonisolated func changes(_ options: SelectionWatcher.Options) -> AsyncStream<SelectionChange> {
        guard let events else { return AsyncStream { $0.finish() } }
        let watcher = SelectionWatcher(events: events, reader: SelectionReader(ax: ax), ax: ax, system: system,
                                       options: options, sleep: sleep)
        return watcher.changes()
    }
}
