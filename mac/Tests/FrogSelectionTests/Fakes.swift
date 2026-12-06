import CoreGraphics
import Foundation
import FrogPasteboard
@testable import FrogSelection
import Synchronization

/// One fake Accessibility element. Mutable so a test can play the app.
final class Node: Hashable, @unchecked Sendable {
    enum WriteBehavior { case edits, liesWithoutEditing, refuses, timesOut, mangles }

    var role: String?
    var subrole: String?
    var value: String?
    var range: SelectionRange?
    /// What `AXSelectedText` answers; by default the value's text at `range`.
    var selectedTextOverride: String?
    var answersSelectedText = true
    var answersStringForRange = true
    var answersCount = true
    var editable: Bool?
    var valueSettable = false
    var selectedTextSettable = false
    var enabled: Bool? = true
    var bounds: [SelectionRange: CGRect] = [:]
    var parent: Node?
    var write: WriteBehavior = .edits
    var url: URL?
    var document: URL?
    // Text markers.
    var markerText: String?
    var markerLength: Int?
    var markerIndex: Int?
    var markerBounds: CGRect?
    var markerLast: CGRect?
    var paragraph: String?

    init(role: String?, subrole: String? = nil) { self.role = role; self.subrole = subrole }

    static func == (left: Node, right: Node) -> Bool { left === right }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    var selectedText: String? {
        guard answersSelectedText else { return nil }
        if let selectedTextOverride { return selectedTextOverride }
        guard let value, let range else { return nil }
        return range.substring(of: value)
    }
}

/// The Accessibility of one fake app. Records every call by name.
final class FakeAX: SelectionAccessibility, @unchecked Sendable {
    let pid: pid_t
    var trusted = true
    var focused: Node?
    var window: Node?
    var pasteMenuEnabled = false
    private let lock = NSLock()
    private var _calls: [String] = []
    private(set) var writes: [String] = []

    init(pid: pid_t = 4242) { self.pid = pid }

    var calls: [String] { lock.withLock { _calls } }
    private func note(_ call: String) { lock.withLock { _calls.append(call) } }

    func wrap(_ node: Node?) -> SelectionElement? { node.map { SelectionElement($0, pid: pid) } }
    private func node(_ element: SelectionElement) -> Node { element.base(as: Node.self)! }

    @discardableResult
    func focus(_ node: Node) -> Node { focused = node; return node }

    var isTrusted: Bool { trusted }
    func focusedElement(of pid: pid_t) async -> SelectionElement? { note("focused"); return pid == self.pid ? wrap(focused) : nil }
    func focusedWindow(of pid: pid_t) async -> SelectionElement? { note("window"); return wrap(window) }
    func parent(of element: SelectionElement) async -> SelectionElement? { note("parent"); return wrap(node(element).parent) }
    func role(of element: SelectionElement) async -> String? { note("role"); return node(element).role }
    func subrole(of element: SelectionElement) async -> String? { note("subrole"); return node(element).subrole }
    func selectedText(of element: SelectionElement) async -> String? { note("selectedText"); return node(element).selectedText }
    func selectedRange(of element: SelectionElement) async -> SelectionRange? { note("range"); return node(element).range }
    func characterCount(of element: SelectionElement) async -> Int? {
        note("count")
        let node = node(element)
        return node.answersCount ? node.value.map { ($0 as NSString).length } : nil
    }
    func value(of element: SelectionElement) async -> String? { note("value"); return node(element).value }
    func string(in range: SelectionRange, of element: SelectionElement) async -> String? {
        note("substring")
        let node = node(element)
        guard node.answersStringForRange, let value = node.value else { return nil }
        return range.substring(of: value)
    }
    func bounds(of range: SelectionRange, in element: SelectionElement) async -> CGRect? { note("bounds"); return node(element).bounds[range] }
    func isEnabled(_ element: SelectionElement) async -> Bool? { node(element).enabled }
    func editableFlag(of element: SelectionElement) async -> Bool? { node(element).editable }
    func isValueSettable(_ element: SelectionElement) async -> Bool { node(element).valueSettable }
    func isSelectedTextSettable(_ element: SelectionElement) async -> Bool { node(element).selectedTextSettable }

    func setSelectedText(_ text: String, of element: SelectionElement) async -> WriteOutcome {
        note("write")
        lock.withLock { writes.append(text) }
        let node = node(element)
        switch node.write {
        case .refuses: return .refused
        case .timesOut: return .timedOut
        case .liesWithoutEditing: return .written
        case .edits, .mangles:
            guard let value = node.value, let range = node.range else { return .refused }
            let inserted = node.write == .mangles ? text.uppercased() + "!" : text
            node.value = (value as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length),
                                                                 with: inserted)
            node.range = SelectionRange(location: range.location + (inserted as NSString).length, length: 0)
            node.selectedTextOverride = nil
            return .written
        }
    }

    func url(_ attribute: String, of element: SelectionElement) async -> URL? {
        attribute == "AXDocument" ? node(element).document : node(element).url
    }

    func selectedMarkerRange(of element: SelectionElement) async -> SelectionMarkerRange? {
        note("markers")
        return node(element).markerText == nil ? nil : SelectionMarkerRange("range")
    }
    func markerLength(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> Int? {
        note("markerLength")
        return node(holder).markerLength ?? node(holder).markerText.map { ($0 as NSString).length }
    }
    func markerString(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> String? {
        note("markerString"); return node(holder).markerText
    }
    func markerBounds(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> CGRect? { node(holder).markerBounds }
    func markerStartIndex(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> Int? { node(holder).markerIndex }
    func markerLastCharacterBounds(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> CGRect? {
        node(holder).markerLast
    }
    func markerParagraph(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> String? { node(holder).paragraph }
    func pasteCommandEnabled(pid: pid_t) async -> Bool { note("menu"); return pasteMenuEnabled }
}

/// The Mac around the fake app.
final class FakeSystem: SelectionSystem, @unchecked Sendable {
    var front: SelectionApp?
    /// Answers to `modifiersHeld`, one per call; then false.
    var heldAnswers: [Bool] = []
    var gestureAnswers: [Bool] = []
    var secureInput = false
    var counters: [UInt32] = [0, 0, 0, 0, 0, 0]
    var layout = ScreenLayout(frames: [CGRect(x: 0, y: 0, width: 1440, height: 900)], primaryHeight: 900)
    let ownPID: pid_t = 1
    private let lock = NSLock()

    init(front: SelectionApp? = SelectionApp(pid: 4242, bundleID: "com.example.editor", name: "Editor")) { self.front = front }

    func frontmostApp() async -> SelectionApp? { lock.withLock { front } }
    func frontWindowID(pid: pid_t) -> UInt32? { 7 }
    func modifiersHeld() -> Bool { lock.withLock { heldAnswers.isEmpty ? false : heldAnswers.removeFirst() } }
    func selectionGestureInProgress() -> Bool { lock.withLock { gestureAnswers.isEmpty ? false : gestureAnswers.removeFirst() } }
    func secureInputEnabled() -> Bool { secureInput }
    func inputCounters() -> [UInt32] { lock.withLock { counters } }
    func screens() -> ScreenLayout { layout }
    func typeSomething() { lock.withLock { counters[0] += 1 } }
}

/// A clipboard and an app answering Copy. `tick()` (called by the injected sleep) moves time on by one poll.
final class FakeClipboard: SelectionClipboard, @unchecked Sendable {
    enum CopyAnswer {
        /// The app copies this text after `polls` ticks (0: at once).
        case text(String, after: Int = 0, extra: [(String, Data)] = [])
        /// The app clears the clipboard, and writes the text later.
        case clearsThenText(String, after: Int)
        /// Something without text, such as an image (optionally arriving after `after` polls).
        case noText(after: Int = 0)
        case nothing
        case fails(PasteError)
    }

    private let lock = NSLock()
    private var contents: PasteboardContents
    private(set) var count = 10
    var answer: CopyAnswer = .nothing
    /// A paste's restore still waiting, with the person's clipboard.
    var pendingOriginal: PasteboardContents?
    private(set) var restores: [(contents: PasteboardContents, ifCount: Int, done: Bool)] = []
    private(set) var copies: [PasteTarget] = []
    private(set) var pastes: [(text: String, target: PasteTarget)] = []
    private(set) var left: [String] = []
    private(set) var historyPaused = 0
    private(set) var historyResumed = 0
    var pasteError: PasteError?
    /// Runs when Copy is sent, and when the copied text is read.
    var onCopy: (@Sendable () -> Void)?
    var onTextRead: (@Sendable () -> Void)?
    private var scheduled: [(tick: Int, action: () -> Void)] = []
    private var ticks = 0

    init(text: String = "person's clipboard") {
        contents = PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data(text.utf8))])])
    }

    var current: PasteboardContents { lock.withLock { contents } }
    var changeCount: Int { lock.withLock { count } }

    /// What another app copying does.
    func copy(_ text: String, extra: [(String, Data)] = []) {
        lock.withLock {
            contents = PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data(text.utf8))] + extra)])
            count += 1
        }
    }

    func tick() {
        let due: [() -> Void] = lock.withLock {
            ticks += 1
            let due = scheduled.filter { $0.tick <= ticks }.map(\.action)
            scheduled.removeAll { $0.tick <= ticks }
            return due
        }
        due.forEach { $0() }
    }

    private func at(_ polls: Int, _ action: @escaping () -> Void) {
        if polls == 0 { action() } else { lock.withLock { scheduled.append((ticks + polls, action)) } }
    }

    func text() -> String? {
        let text = lock.withLock {
            contents.items.first?.data[PasteboardType.string].flatMap { String(data: $0, encoding: .utf8) }
        }
        if let onTextRead { self.onTextRead = nil; onTextRead() }
        return text
    }
    func types() -> Set<String> { lock.withLock { contents.allTypes } }
    func data(_ type: String) -> Data? { lock.withLock { contents.items.first?.data[type] } }

    func takeOriginal() async -> PasteboardContents? {
        await takeOriginalSnapshot()?.contents
    }

    func takeOriginalSnapshot() async -> SavedClipboard? {
        lock.withLock {
            if let pendingOriginal {
                self.pendingOriginal = nil
                return SavedClipboard(contents: pendingOriginal, fromPendingRestore: true)
            }
            return SavedClipboard(contents: contents, fromPendingRestore: false)
        }
    }

    func restore(_ original: PasteboardContents, ifChangeCount changeCount: Int) async -> Bool {
        lock.withLock {
            let done = count == changeCount
            if done { contents = original; count += 1 }
            restores.append((original, changeCount, done))
            return done
        }
    }

    func pauseHistory() async { lock.withLock { historyPaused += 1 } }
    func resumeHistory() async { lock.withLock { historyResumed += 1 } }

    func sendCopy(to target: PasteTarget) async throws(PasteError) {
        lock.withLock { copies.append(target) }
        onCopy?()
        switch answer {
        case .text(let text, let after, let extra): at(after) { self.copy(text, extra: extra) }
        case .clearsThenText(let text, let after):
            lock.withLock { contents = PasteboardContents(); count += 1 }
            at(after) { self.copy(text) }
        case .noText(let after):
            at(after) {
                self.lock.withLock {
                    self.contents = PasteboardContents(items: [PasteboardItem([(PasteboardType.png, Data([1, 2, 3]))])])
                    self.count += 1
                }
            }
        case .nothing: break
        case .fails(let error): throw error
        }
    }

    func paste(_ text: String, into target: PasteTarget) async throws(PasteError) -> AppFamily {
        lock.withLock { pastes.append((text, target)) }
        if let pasteError { throw pasteError }
        return .native
    }

    func leave(_ text: String) async {
        lock.withLock {
            left.append(text)
            contents = WriteOptions(history: .record).marked(PasteboardContent.text(text).contents)
            count += 1
        }
    }
}

/// Sleeps that end when the test says so, and end at once (throwing) when their task is cancelled.
final class ManualSleeper: Sendable {
    private let waiting = Mutex<[UUID: CheckedContinuation<Void, any Error>]>([:])

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                waiting.withLock { waiting in
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { waiting[id] = continuation }
                }
            }
        } onCancel: {
            waiting.withLock { $0.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    var count: Int { waiting.withLock { $0.count } }

    /// Ends every sleep waiting now.
    func advance() {
        let all = waiting.withLock { waiting in
            defer { waiting.removeAll() }
            return Array(waiting.values)
        }
        all.forEach { $0.resume() }
    }

    /// Waits (really, briefly) until `count` sleeps wait.
    func waitFor(_ count: Int, file: StaticString = #filePath) async {
        for _ in 0..<2_000 {
            if self.count >= count { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// Signals a test sends by hand.
final class FakeEvents: SelectionEventSource, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncStream<SelectionSignal>.Continuation] = []
    private(set) var terminated = 0

    func signals() -> AsyncStream<SelectionSignal> {
        let (stream, continuation) = AsyncStream.makeStream(of: SelectionSignal.self)
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.terminated += 1 } }
        lock.withLock { continuations.append(continuation) }
        return stream
    }

    var subscribers: Int { lock.withLock { continuations.count } }
    func send(_ signal: SelectionSignal) { lock.withLock { continuations }.forEach { $0.yield(signal) } }
}

/// A native text field holding `value` with `selected` selected.
func textField(_ value: String, selected: String, role: String = "AXTextField") -> Node {
    let node = Node(role: role)
    node.value = value
    let location = (value as NSString).range(of: selected).location
    node.range = SelectionRange(location: location, length: (selected as NSString).length)
    node.editable = true
    node.valueSettable = true
    node.selectedTextSettable = true
    return node
}
