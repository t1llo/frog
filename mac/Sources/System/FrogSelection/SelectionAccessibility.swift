public import CoreGraphics
public import Foundation
public import FrogAccessibility
import ApplicationServices

/// The Accessibility calls reading and replacing a selection makes. Each answers nil (or false) when the app does not
/// say, does not answer in time, or was skipped as unresponsive: a selection read never throws for one missing value.
/// The live one runs every call on FrogAccessibility's thread with its timeout; tests hand out their own elements.
public protocol SelectionAccessibility: Sendable {
    var isTrusted: Bool { get }
    func focusedElement(of pid: pid_t) async -> SelectionElement?
    func focusedWindow(of pid: pid_t) async -> SelectionElement?
    func parent(of element: SelectionElement) async -> SelectionElement?
    func role(of element: SelectionElement) async -> String?
    func subrole(of element: SelectionElement) async -> String?
    func selectedText(of element: SelectionElement) async -> String?
    func selectedRange(of element: SelectionElement) async -> SelectionRange?
    func characterCount(of element: SelectionElement) async -> Int?
    /// The whole value. Callers read it only when `characterCount` says it is small.
    func value(of element: SelectionElement) async -> String?
    func string(in range: SelectionRange, of element: SelectionElement) async -> String?
    /// Accessibility coordinates (origin top left of the primary display).
    func bounds(of range: SelectionRange, in element: SelectionElement) async -> CGRect?
    func isEnabled(_ element: SelectionElement) async -> Bool?
    /// The `AXEditable` flag, which web content and some fields set.
    func editableFlag(of element: SelectionElement) async -> Bool?
    func isValueSettable(_ element: SelectionElement) async -> Bool
    func isSelectedTextSettable(_ element: SelectionElement) async -> Bool
    /// Writes `AXSelectedText`. `.written` only says the app reported success, which Chromium does without editing:
    /// read back.
    func setSelectedText(_ text: String, of element: SelectionElement) async -> WriteOutcome
    /// `AXDocument` of a window, `AXURL` of a web area.
    func url(_ attribute: String, of element: SelectionElement) async -> URL?

    // Text markers (WebKit, and Chromium while its accessibility is on).
    func selectedMarkerRange(of element: SelectionElement) async -> SelectionMarkerRange?
    func markerLength(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> Int?
    func markerString(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> String?
    func markerBounds(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> CGRect?
    /// The index of the range's first marker in the holder's text.
    func markerStartIndex(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> Int?
    /// The rectangle of the range's last character.
    func markerLastCharacterBounds(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> CGRect?
    /// The paragraph where the range starts.
    func markerParagraph(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> String?

    /// The app's menu bar has an enabled ⌘V item (Edit ▸ Paste): the app offers to paste where its focus is.
    func pasteCommandEnabled(pid: pid_t) async -> Bool
}

/// How an Accessibility write went.
public enum WriteOutcome: Sendable, Equatable {
    case written
    case refused
    /// The app did not answer in time; it may still carry the write out.
    case timedOut
}

/// The live calls, on FrogAccessibility's own thread and timeout. Elements wrap `AXElement`, markers `AXOpaqueValue`.
public struct LiveSelectionAccessibility: SelectionAccessibility {
    private let ax: any AccessibilityService

    public init(ax: any AccessibilityService) { self.ax = ax }

    public var isTrusted: Bool { ax.isTrusted }

    private func wrap(_ element: AXElement?) -> SelectionElement? { element.map { SelectionElement($0, pid: $0.pid) } }
    private func unwrap(_ element: SelectionElement) -> AXElement? { element.base(as: AXElement.self) }
    private func marker(_ range: SelectionMarkerRange) -> AXOpaqueValue? { range.base(as: AXOpaqueValue.self) }

    private func get<Value>(_ attribute: AXAttribute<Value>, _ element: SelectionElement) async -> Value? {
        guard let raw = unwrap(element) else { return nil }
        return try? await ax.read(attribute, of: raw)
    }

    private func get<Parameter, Value>(_ attribute: AXParameterizedAttribute<Parameter, Value>, _ parameter: Parameter,
                                       _ element: SelectionElement) async -> Value? {
        guard let raw = unwrap(element) else { return nil }
        return try? await ax.read(attribute, parameter, of: raw)
    }

    public func focusedElement(of pid: pid_t) async -> SelectionElement? {
        wrap(try? await ax.read(.focusedUIElement, of: ax.application(pid)))
    }

    public func focusedWindow(of pid: pid_t) async -> SelectionElement? {
        wrap((try? await ax.focusedWindow(of: pid)) ?? nil)
    }

    public func parent(of element: SelectionElement) async -> SelectionElement? { wrap(await get(.parent, element)) }
    public func role(of element: SelectionElement) async -> String? { await get(.role, element) }
    public func subrole(of element: SelectionElement) async -> String? { await get(.subrole, element) }
    public func selectedText(of element: SelectionElement) async -> String? { await get(.selectedText, element) }

    public func selectedRange(of element: SelectionElement) async -> SelectionRange? {
        await get(.selectedTextRange, element).map(SelectionRange.init)
    }

    public func characterCount(of element: SelectionElement) async -> Int? { await get(.numberOfCharacters, element) }
    public func value(of element: SelectionElement) async -> String? { await get(.stringValue, element) }

    public func string(in range: SelectionRange, of element: SelectionElement) async -> String? {
        await get(.stringForRange, range.cfRange, element)
    }

    public func bounds(of range: SelectionRange, in element: SelectionElement) async -> CGRect? {
        await get(.boundsForRange, range.cfRange, element)
    }

    public func isEnabled(_ element: SelectionElement) async -> Bool? { await get(.enabled, element) }
    public func editableFlag(of element: SelectionElement) async -> Bool? { await get(.editable, element) }

    public func isValueSettable(_ element: SelectionElement) async -> Bool {
        guard let raw = unwrap(element) else { return false }
        return (try? await ax.isSettable(.stringValue, of: raw)) ?? false
    }

    public func isSelectedTextSettable(_ element: SelectionElement) async -> Bool {
        guard let raw = unwrap(element) else { return false }
        return (try? await ax.isSettable(.selectedText, of: raw)) ?? false
    }

    public func setSelectedText(_ text: String, of element: SelectionElement) async -> WriteOutcome {
        guard let raw = unwrap(element) else { return .refused }
        do throws(AccessibilityError) {
            try await ax.write(.selectedText, text, of: raw)
            return .written
        } catch {
            if case .timedOut = error { return .timedOut }
            return .refused
        }
    }

    public func url(_ attribute: String, of element: SelectionElement) async -> URL? { await get(.url(attribute), element) }

    // MARK: Text markers

    public func selectedMarkerRange(of element: SelectionElement) async -> SelectionMarkerRange? {
        await get(.selectedTextMarkerRange, element).map(SelectionMarkerRange.init)
    }

    private func markerRead<Value: Sendable>(_ name: String, _ range: SelectionMarkerRange, _ holder: SelectionElement,
                                             _ decode: @escaping @Sendable (AXOpaqueValue) -> Value?) async -> Value? {
        guard let value = marker(range) else { return nil }
        return await get(.marker(name, decode: decode), value, holder)
    }

    public func markerLength(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> Int? {
        await markerRead("AXLengthForTextMarkerRange", range, holder) { $0.number }
    }

    public func markerString(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> String? {
        await markerRead("AXStringForTextMarkerRange", range, holder) { $0.string }
    }

    public func markerBounds(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> CGRect? {
        await markerRead("AXBoundsForTextMarkerRange", range, holder) { $0.rect }
    }

    // Chromium answers neither range-end attribute, so the range is split in Frog first; WebKit answers both.
    private func start(of range: SelectionMarkerRange, in holder: SelectionElement) async -> AXOpaqueValue? {
        guard let value = marker(range) else { return nil }
        if let ends = value.markerRangeEnds { return ends.start }
        return await get(.marker("AXStartTextMarkerForTextMarkerRange", decode: { $0 }), value, holder)
    }

    private func end(of range: SelectionMarkerRange, in holder: SelectionElement) async -> AXOpaqueValue? {
        guard let value = marker(range) else { return nil }
        if let ends = value.markerRangeEnds { return ends.end }
        return await get(.marker("AXEndTextMarkerForTextMarkerRange", decode: { $0 }), value, holder)
    }

    public func markerStartIndex(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> Int? {
        guard let start = await start(of: range, in: holder) else { return nil }
        return await get(.marker("AXIndexForTextMarker", decode: { $0.number }), start, holder)
    }

    public func markerLastCharacterBounds(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> CGRect? {
        guard let end = await end(of: range, in: holder),
              let previous = await get(.marker("AXPreviousTextMarkerForTextMarker", decode: { $0 }), end, holder),
              let last = await get(.markers("AXTextMarkerRangeForUnorderedTextMarkers", decode: { $0 }),
                                   [previous, end], holder) else { return nil }
        return await get(.marker("AXBoundsForTextMarkerRange", decode: { $0.rect }), last, holder)
    }

    public func markerParagraph(_ range: SelectionMarkerRange, in holder: SelectionElement) async -> String? {
        guard let start = await start(of: range, in: holder),
              let paragraph = await get(.marker("AXParagraphTextMarkerRangeForTextMarker", decode: { $0 }), start, holder)
        else { return nil }
        return await get(.marker("AXStringForTextMarkerRange", decode: { $0.string }), paragraph, holder)
    }

    // MARK: Menu

    /// Walks the menu bar for an enabled ⌘V item: the menus most likely to hold Paste (the third and fourth, Edit in
    /// nearly every app) first, at most `budget` reads.
    public func pasteCommandEnabled(pid: pid_t) async -> Bool {
        guard let bar = try? await ax.read(.element(kAXMenuBarAttribute), of: ax.application(pid)),
              let titles = try? await ax.read(.children, of: bar) else { return false }
        var budget = 400
        for index in MenuOrder.indices(count: titles.count) {
            guard budget > 0 else { return false }
            budget -= 1
            guard let menus = try? await ax.read(.children, of: titles[index]) else { continue }
            for menu in menus {
                budget -= 1
                guard let items = try? await ax.read(.children, of: menu) else { continue }
                for item in items {
                    guard budget > 0 else { return false }
                    budget -= 2
                    guard let key = try? await ax.read(.string(kAXMenuItemCmdCharAttribute), of: item),
                          key.lowercased() == "v",
                          (try? await ax.read(.integer(kAXMenuItemCmdModifiersAttribute), of: item)) == 0 else { continue }
                    return (try? await ax.read(.enabled, of: item)) == true
                }
            }
        }
        return false
    }
}

/// The order the menu walk visits top-level menus in.
enum MenuOrder {
    /// The Edit menu is the third (after Apple and the app menu) in nearly every app, the fourth in some.
    static func indices(count: Int) -> [Int] {
        let preferred = [2, 3].filter { $0 < count }
        return preferred + (0..<count).filter { !preferred.contains($0) }
    }
}
