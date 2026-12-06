public import CoreGraphics
import Foundation
public import FrogPasteboard

/// What reading the selection through Accessibility found. `unavailable` means the app does not expose it (or
/// contradicts itself), so a caller that may copy can still try that; `empty` is a caret in a real text field.
public enum SelectionRead: Sendable {
    case selection(Selection)
    case empty
    case secure
    case tooLong(Int)
    case unavailable

    public var selection: Selection? {
        if case .selection(let selection) = self { return selection }
        return nil
    }

    /// The outcome without its text, for logs.
    public var kind: String {
        switch self {
        case .selection(let selection): "selection of \((selection.text as NSString).length) characters via \(selection.method)"
        case .empty: "empty"
        case .secure: "secure"
        case .tooLong(let length): "too long (\(length))"
        case .unavailable: "unavailable"
        }
    }
}

/// The decisions of a selection read, apart from the reads themselves.
public enum SelectionReadDecision {
    public enum Step: Equatable, Sendable { case secure, empty, tooLong(Int), readAttributes, tryMarkers }

    public static let secureSubrole = "AXSecureTextField"
    /// Roles where a zero-length range is a caret, so nothing is selected. Web areas and other views report a
    /// zero-length range while their selection lives in text markers.
    public static let caretRoles: Set<String> = ["AXTextArea", "AXTextField"]

    /// Before any text is fetched.
    public static func attributes(role: String?, subrole: String?, range: SelectionRange?, maxCharacters: Int?) -> Step {
        if subrole == secureSubrole { return .secure }
        guard let range, range.isValid else { return .tryMarkers }
        if range.length == 0 { return caretRoles.contains(role ?? "") ? .empty : .tryMarkers }
        if let maxCharacters, range.length > maxCharacters { return .tooLong(range.length) }
        return .readAttributes
    }

    /// After the marker text was read; nil when the selection is usable. A caret in a web area is not a selection
    /// Frog can tell is empty, so it is unavailable.
    public static func markers(textLength: Int?, maxCharacters: Int?) -> SelectionRead? {
        guard let textLength, textLength > 0 else { return .unavailable }
        if let maxCharacters, textLength > maxCharacters { return .tooLong(textLength) }
        return nil
    }

    /// Whether two reads of the same text agree, ignoring how lines end (apps mix `\r\n`, `\r` and `\n`).
    public static func agree(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    public static let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXWebArea"]
}

/// Reads another app's selection through Accessibility only. It never copies, never touches the clipboard and never
/// sends key events, so it can run without the person asking (the selection watcher). It never asks an app to change
/// how much it exposes: Chromium and Electron apps would then build their whole accessibility tree and stay slower
/// for as long as they run.
public struct SelectionReader: Sendable {
    public struct Options: Sendable, Equatable {
        public var maxCharacters: Int?
        /// Read the sentence or paragraph around the selection and the document address too.
        public var includeContext: Bool
        /// Treat an app whose selected text and selected range disagree (Notes with attachments, Word) as not
        /// exposing its selection, so a capture copies instead.
        public var strict: Bool

        public init(maxCharacters: Int? = nil, includeContext: Bool = false, strict: Bool = true) {
            self.maxCharacters = maxCharacters; self.includeContext = includeContext; self.strict = strict
        }
    }

    /// The most text read whole, in UTF-16 units.
    public static let valueReadLimit = 200_000
    /// How many parents up a web area holding the selection is looked for.
    static let webAreaDepth = 8

    private let ax: any SelectionAccessibility

    public init(ax: any SelectionAccessibility) { self.ax = ax }

    public func read(app: SelectionApp, target: PasteTarget? = nil, screens: ScreenLayout,
                     options: Options = Options()) async -> SelectionRead {
        guard let focused = await ax.focusedElement(of: app.pid), focused.pid == app.pid else { return .unavailable }
        let pass = Pass(ax: ax, app: app, target: target, screens: screens, options: options)
        let range = await ax.selectedRange(of: focused)
        let step = SelectionReadDecision.attributes(role: await ax.role(of: focused), subrole: await ax.subrole(of: focused),
                                                    range: range, maxCharacters: options.maxCharacters)
        switch step {
        case .secure: return .secure
        case .empty: return .empty
        case .tooLong(let length): return .tooLong(length)
        case .tryMarkers: return await pass.markers(focused: focused)
        case .readAttributes:
            guard let range else { return .unavailable }
            switch await pass.attributes(focused, range: range) {
            case .found(let selection): return .selection(selection)
            case .inconsistent: return .unavailable
            // A range without readable text: a web view may still hold the selection in text markers.
            case .none: return await pass.markers(focused: focused)
            }
        }
    }

    /// Whether an element takes typing: a text field, text area, combo box or editable web content that is not a
    /// password field and not disabled.
    public static func isEditable(_ element: SelectionElement, ax: any SelectionAccessibility) async -> Bool {
        guard let role = await ax.role(of: element), SelectionReadDecision.editableRoles.contains(role),
              await ax.subrole(of: element) != SelectionReadDecision.secureSubrole,
              await ax.isEnabled(element) != false else { return false }
        if await ax.editableFlag(of: element) == true { return true }
        return await ax.isValueSettable(element)
    }
}

/// One read.
private struct Pass {
    enum Attributes { case found(Selection), inconsistent, none }

    let ax: any SelectionAccessibility
    let app: SelectionApp
    let target: PasteTarget?
    let screens: ScreenLayout
    let options: SelectionReader.Options

    // MARK: Path A: text attributes

    func attributes(_ element: SelectionElement, range: SelectionRange) async -> Attributes {
        let selected = await ax.selectedText(of: element)
        var text = selected.flatMap { $0.isEmpty ? nil : $0 }
        if text == nil || options.strict {
            let part = await ax.string(in: range, of: element)
            if let part, !part.isEmpty {
                if let text, !SelectionReadDecision.agree(text, part) { return .inconsistent }
                text = text ?? part
            } else if let count = await ax.characterCount(of: element), count <= SelectionReader.valueReadLimit,
                      let value = await ax.value(of: element) {
                // The whole value only when it is known to be small enough.
                let part = range.substring(of: value)
                if options.strict, let text {
                    guard let part, SelectionReadDecision.agree(text, part) else { return .inconsistent }
                }
                if text == nil { text = part.flatMap { $0.isEmpty ? nil : $0 } }
            }
        }
        guard let text else { return .none }
        let union = rect(await ax.bounds(of: range, in: element))
        let last = rect(await ax.bounds(of: SelectionRange(location: range.end - 1, length: 1), in: element))
        let context = options.includeContext ? await context(element, range: range) : nil
        return .found(make(text: text, union: union, last: last, context: context, holder: element,
                           editable: await SelectionReader.isEditable(element, ax: ax), method: .accessibility,
                           range: range, markers: nil, fingerprintLocation: range.location))
    }

    /// 1,500 units on either side, or the whole value when the app cannot give a part and the value is small enough.
    private func context(_ element: SelectionElement, range: SelectionRange) async -> String? {
        guard let count = await ax.characterCount(of: element) else { return nil }
        let span = ContextWindow.range(selection: range, count: count, margin: 1_500)
        var window: String?, start = span.location
        if span.length > 0, span.length <= SelectionReader.valueReadLimit {
            window = await ax.string(in: span, of: element)
        }
        if window == nil, count <= SelectionReader.valueReadLimit, let value = await ax.value(of: element) {
            window = value
            start = 0
        }
        guard let window, range.location >= start else { return nil }
        return SurroundingText.around(selection: NSRange(location: range.location - start, length: range.length),
                                      in: window)
    }

    // MARK: Path B: text markers (WebKit, and Chromium while a screen reader or another app turned its accessibility on)

    func markers(focused: SelectionElement) async -> SelectionRead {
        guard let (holder, markerRange) = await selectedMarkers(from: focused) else { return .unavailable }
        // A long selection, such as a whole page, is not fetched just to be refused.
        if let max = options.maxCharacters, let length = await ax.markerLength(markerRange, in: holder), length > max {
            return .tooLong(length)
        }
        let text = await ax.markerString(markerRange, in: holder)
        if let decided = SelectionReadDecision.markers(textLength: text.map { ($0 as NSString).length },
                                                       maxCharacters: options.maxCharacters) {
            return decided
        }
        guard let text else { return .unavailable }
        // Where the selection starts, so the same word selected elsewhere on the page is another selection.
        let location = await ax.markerStartIndex(markerRange, in: holder) ?? 0
        let union = rect(await ax.markerBounds(markerRange, in: holder))
        // Without a last-character rectangle, the bottom right corner of the selection.
        let last = rect(await ax.markerLastCharacterBounds(markerRange, in: holder))
            ?? union.map { CGRect(x: $0.maxX, y: $0.minY, width: 0, height: 0) }
        let context = options.includeContext ? await markerContext(holder, range: markerRange, text: text) : nil
        return .selection(make(text: text, union: union, last: last, context: context, holder: holder,
                               editable: await SelectionReader.isEditable(focused, ax: ax), method: .textMarkers,
                               range: nil, markers: markerRange, fingerprintLocation: location))
    }

    /// The selected marker range of the focused element, or of its nearest web area within eight parents.
    private func selectedMarkers(from focused: SelectionElement) async -> (SelectionElement, SelectionMarkerRange)? {
        if let range = await ax.selectedMarkerRange(of: focused) { return (focused, range) }
        var current = focused
        for _ in 0..<SelectionReader.webAreaDepth {
            guard let parent = await ax.parent(of: current) else { return nil }
            if await ax.role(of: parent) == "AXWebArea" {
                return await ax.selectedMarkerRange(of: parent).map { (parent, $0) }
            }
            current = parent
        }
        return nil
    }

    private func markerContext(_ holder: SelectionElement, range: SelectionMarkerRange, text: String) async -> String? {
        guard let paragraph = await ax.markerParagraph(range, in: holder),
              (paragraph as NSString).length <= SelectionReader.valueReadLimit else { return nil }
        let found = (paragraph as NSString).range(of: text)
        guard found.location != NSNotFound else { return nil }
        return SurroundingText.around(selection: found, in: paragraph)
    }

    // MARK: Selection

    private func make(text: String, union: CGRect?, last: CGRect?, context: String?, holder: SelectionElement,
                      editable: Bool, method: SelectionMethod, range: SelectionRange?, markers: SelectionMarkerRange?,
                      fingerprintLocation: Int) -> Selection {
        let length = (text as NSString).length
        return Selection(
            text: text, app: app, method: method, element: holder, range: range, markerRange: markers,
            bounds: SelectionAnchor.choose(union: union, last: last, screenHeight: screens.height(showing: union)),
            endBounds: last, editable: editable ? .editable : .readOnly, context: context, address: nil,
            target: target,
            fingerprint: SelectionFingerprint(pid: app.pid, element: holder.hashValue, location: fingerprintLocation,
                                              length: range?.length ?? length, textHash: text.hashValue))
    }

    private func rect(_ axRect: CGRect?) -> CGRect? {
        axRect.flatMap { AXGeometry.cocoaRect($0, screens: screens) }
    }
}

extension SelectionReader {
    /// The focused window's document, else the address of the web area around `element`.
    public func address(of element: SelectionElement?, pid: pid_t) async -> String? {
        if let window = await ax.focusedWindow(of: pid), let document = await ax.url("AXDocument", of: window),
           let address = SourceAddress.clean(document) {
            return address
        }
        var current = element
        for _ in 0...Self.webAreaDepth {
            guard let candidate = current else { return nil }
            if await ax.role(of: candidate) == "AXWebArea" {
                return await ax.url("AXURL", of: candidate).flatMap(SourceAddress.clean)
            }
            current = await ax.parent(of: candidate)
        }
        return nil
    }
}
