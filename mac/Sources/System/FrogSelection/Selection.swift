public import CoreGraphics
public import Foundation
public import FrogPasteboard

/// A range of text in UTF-16 units, as Accessibility counts it.
public struct SelectionRange: Sendable, Hashable, CustomStringConvertible {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public var end: Int { location + length }
    public var isValid: Bool { location >= 0 && length >= 0 }
    public var cfRange: CFRange { CFRange(location: location, length: length) }
    public init(_ range: CFRange) { self.init(location: range.location, length: range.length) }
    public var description: String { "\(location)+\(length)" }

    /// The part of `text` this range covers, or nil when it lies outside it.
    public func substring(of text: String) -> String? {
        let string = text as NSString
        guard isValid, location <= string.length, length <= string.length - location else { return nil }
        return string.substring(with: NSRange(location: location, length: length))
    }
}

/// The app a selection is in.
public struct SelectionApp: Sendable, Hashable {
    public var pid: pid_t
    public var bundleID: String?
    public var name: String?
    public var bundleURL: URL?
    /// How the app is built, which decides how text is copied, replaced and pasted (FrogPasteboard's families).
    public var family: AppFamily

    public init(pid: pid_t, bundleID: String?, name: String? = nil, bundleURL: URL? = nil, family: AppFamily = .native) {
        self.pid = pid; self.bundleID = bundleID; self.name = name; self.bundleURL = bundleURL; self.family = family
    }
}

/// Whether the selected text can be replaced.
public enum Editability: Sendable, Hashable {
    /// A text field, text area or editable web content.
    case editable
    /// Read-only text: a web page, a PDF, a terminal's scrollback, a label.
    case readOnly
    /// The app does not say (Chromium and Electron hide their fields; a selection read by copying). `replace` then
    /// checks for an enabled Edit ▸ Paste before pasting.
    case unknown
}

/// How a selection was read.
public enum SelectionMethod: Sendable, Hashable {
    /// The focused element's selected text and range.
    case accessibility
    /// A web view's selected text markers (Safari, Mail, WebKit views, Chromium with its accessibility on).
    case textMarkers
    /// ⌘C, with the clipboard put back right after.
    case copy
}

/// Tells two reads of the same selection apart from reads of different ones, without keeping the text.
public struct SelectionFingerprint: Hashable, Sendable {
    public var pid: pid_t
    /// The hash of the element that holds the selection, 0 for a copied selection.
    public var element: Int
    /// The selected range in UTF-16 units. Text-marker selections use the index the app gives for their first marker
    /// (0 without one) and the text's length.
    public var location: Int
    public var length: Int
    public var textHash: Int

    public init(pid: pid_t, element: Int, location: Int, length: Int, textHash: Int) {
        self.pid = pid; self.element = element; self.location = location; self.length = length; self.textHash = textHash
    }
}

/// An Accessibility element, opaque to everything above the reader. The live one wraps FrogAccessibility's `AXElement`;
/// tests wrap their own tokens.
public struct SelectionElement: Hashable, @unchecked Sendable, CustomStringConvertible {
    public let pid: pid_t
    let base: AnyHashable

    public init<Base: Hashable & Sendable>(_ base: Base, pid: pid_t) {
        self.base = AnyHashable(base)
        self.pid = pid
    }

    public func base<Base>(as type: Base.Type) -> Base? { base.base as? Base }
    public var description: String { "SelectionElement(pid: \(pid), \(base))" }
}

/// A text marker range, opaque (WebKit and Chromium hand them out; only they can read one).
public struct SelectionMarkerRange: @unchecked Sendable {
    let base: Any
    public init(_ base: Any) { self.base = base }
    public func base<Base>(as type: Base.Type) -> Base? { base as? Base }
}

/// The selected text in another app, with what is needed to place a panel next to it and to replace it.
public struct Selection: Sendable {
    public var text: String
    public var app: SelectionApp
    public var method: SelectionMethod
    /// The element that holds the selection: the focused text element, or the web area of a marker selection. For a
    /// copied selection, the focused element when the app shows one (to check it is still focused before replacing).
    public var element: SelectionElement?
    /// The selected range in `element`, for `.accessibility`.
    public var range: SelectionRange?
    /// The selected marker range in `element`, for `.textMarkers`.
    public var markerRange: SelectionMarkerRange?
    /// Where to place a panel, in Cocoa screen coordinates (origin bottom left of the primary display): the selection's
    /// rectangle, or its last character when the selection is taller than half its screen. Nil when the app does not
    /// say; open at the pointer then.
    public var bounds: CGRect?
    /// The last character's rectangle, Cocoa coordinates.
    public var endBounds: CGRect?
    public var editable: Editability
    /// The sentence or paragraph around the selection, at most 1,000 characters. Only when asked for.
    public var context: String?
    /// The document or page address, without query, fragment or credentials. Never send it to a model.
    public var address: String?
    /// Where a replacement is pasted: the app and its front window when the selection was read.
    public var target: PasteTarget
    public var fingerprint: SelectionFingerprint
    /// When it was read.
    public var date: Date

    public init(text: String, app: SelectionApp, method: SelectionMethod, element: SelectionElement? = nil,
                range: SelectionRange? = nil, markerRange: SelectionMarkerRange? = nil, bounds: CGRect? = nil,
                endBounds: CGRect? = nil, editable: Editability = .unknown, context: String? = nil,
                address: String? = nil, target: PasteTarget? = nil, fingerprint: SelectionFingerprint? = nil,
                date: Date = Date()) {
        self.text = text; self.app = app; self.method = method; self.element = element; self.range = range
        self.markerRange = markerRange; self.bounds = bounds; self.endBounds = endBounds; self.editable = editable
        self.context = context; self.address = address
        self.target = target ?? PasteTarget(pid: app.pid, bundleID: app.bundleID, name: app.name, bundleURL: app.bundleURL)
        self.fingerprint = fingerprint ?? SelectionFingerprint(
            pid: app.pid, element: element?.hashValue ?? 0, location: range?.location ?? 0,
            length: range?.length ?? (text as NSString).length, textHash: text.hashValue)
        self.date = date
    }

    /// Where a bubble goes: a zero-width line at the right edge of the last character, as tall as the whole selection,
    /// so it opens below the selection or above all of it, never over its earlier lines. Nil without the last character.
    public var bubbleAnchor: CGRect? { SelectionAnchor.end(endBounds, selection: bounds) }
}

/// What capturing does.
public struct CaptureOptions: Sendable, Equatable {
    /// Fall back to ⌘C when Accessibility cannot read the selection. The clipboard is put back right after.
    public var allowCopy: Bool
    /// Also read the sentence or paragraph around the selection (Explain).
    public var includeContext: Bool
    /// Refuse longer selections (UTF-16 units) before their text is fetched. Nil: no limit.
    public var maxCharacters: Int?
    /// Wait (up to 2 s) for the person to let go of the shortcut's modifier keys first.
    public var waitForShortcutRelease: Bool

    public init(allowCopy: Bool = true, includeContext: Bool = false, maxCharacters: Int? = nil,
                waitForShortcutRelease: Bool = true) {
        self.allowCopy = allowCopy; self.includeContext = includeContext; self.maxCharacters = maxCharacters
        self.waitForShortcutRelease = waitForShortcutRelease
    }

    public static let standard = CaptureOptions()
}

/// How a replacement went in.
public enum ReplaceMethod: Sendable, Equatable {
    /// Written through Accessibility (`AXSelectedText`) and read back.
    case accessibility
    /// Pasted with this app family's strategy; the clipboard is put back once the app has read it.
    case paste(AppFamily)
    /// The new text was the selected text already: nothing was written.
    case unchanged
}

/// Why Frog could not read or replace the selection. Every message is a sentence to show as it is.
public enum SelectionError: Error, Equatable, Sendable, LocalizedError {
    case notTrusted
    /// No other app in front (or Frog itself is).
    case noApp
    case modifiersHeld
    /// Another app came forward while reading.
    case appChanged
    /// The focused field is a password field, or the copied text was marked secret. Never read.
    case secureField
    /// A caret in a text field: nothing selected.
    case noSelection
    case tooLong(Int)
    /// The app does not show its selection to Accessibility, and copying was not allowed.
    case unreadable
    /// ⌘C changed nothing.
    case nothingCopied
    /// ⌘C put something on the clipboard, but no text.
    case copiedNoText
    case copyFailed(PasteError)
    /// The selection cannot be replaced (read-only text). The result is on the clipboard.
    case notEditable
    /// The selection changed, or its app or window did, since it was read. The result is on the clipboard.
    case selectionChanged
    /// The app took the new text but it could not be read back as written. The result is on the clipboard.
    case replaceUnverified
    /// Pasting failed; the message says the result is on the clipboard.
    case pasteFailed(PasteError)
    /// Nothing to paste in place of the selection.
    case emptyResult

    public var errorDescription: String? {
        switch self {
        case .notTrusted: "Allow Frog in System Settings › Privacy & Security › Accessibility, then try again."
        case .noApp: "Select text in another app first."
        case .modifiersHeld: "Release the shortcut keys before Frog reads the selection, then try again."
        case .appChanged: "The app in front changed while Frog read the selection. Try again."
        case .secureField: "Frog does not read password fields."
        case .noSelection: "Select some text first, then try again."
        case .tooLong(let length): "The selection is too long (\(length) characters). Select less text."
        case .unreadable: "Frog can't see the selection in this app."
        case .nothingCopied: "The app did not copy a selection. Select text first, then try again."
        case .copiedNoText: "Copy did not return any text. Select text and try again."
        case .copyFailed(let error):
            switch error {
            case .secureInput: "A password prompt has secure keyboard entry on, so Frog cannot copy the selection."
            case .notTrusted: "Allow Frog in System Settings › Privacy & Security › Accessibility, then try again."
            case .passwordField: "Frog does not read password fields."
            case .modifiersHeld: "Release the shortcut keys before Frog reads the selection, then try again."
            case .targetChanged, .activationFailed: "The app in front changed while Frog read the selection. Try again."
            default: "Frog could not copy the selection. Try again."
            }
        case .notEditable: "This text can't be changed here. The result is copied; paste it where you want it."
        case .selectionChanged: "The selection changed. The result is copied; paste it where you want it."
        case .replaceUnverified: "Frog could not check that the text was replaced. The result is copied."
        case .pasteFailed(let error): error.errorDescription
        case .emptyResult: "The result is empty, so the selection was left as it is."
        }
    }
}
