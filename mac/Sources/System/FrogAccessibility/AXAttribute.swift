public import ApplicationServices
public import Foundation

/// A typed Accessibility attribute: its name, how its value is read and, when it can be set, how it is written.
/// The common ones are static members (`.title`, `.frame`'s parts `.position` and `.size`, `.windows`, ...); make
/// others with the `string`, `bool`, `element` ... factories.
public struct AXAttribute<Value: Sendable>: Sendable {
    public let name: String
    /// Decodes a raw value; the `Float` is the messaging timeout to give elements in it.
    let decode: @Sendable (CFTypeRef, Float) -> Value?
    let encode: (@Sendable (Value) -> CFTypeRef?)?

    public init(name: String, decode: @escaping @Sendable (CFTypeRef) -> Value?,
                encode: (@Sendable (Value) -> CFTypeRef?)? = nil) {
        self.name = name
        self.decode = { raw, _ in decode(raw) }
        self.encode = encode
    }

    init(name: String, decodeWithTimeout: @escaping @Sendable (CFTypeRef, Float) -> Value?,
         encode: (@Sendable (Value) -> CFTypeRef?)? = nil) {
        self.name = name
        self.decode = decodeWithTimeout
        self.encode = encode
    }
}

/// A typed parameterized attribute, such as the string for a range of text.
public struct AXParameterizedAttribute<Parameter: Sendable, Value: Sendable>: Sendable {
    public let name: String
    let parameter: @Sendable (Parameter) -> CFTypeRef?
    let decode: @Sendable (CFTypeRef, Float) -> Value?

    init(name: String, parameter: @escaping @Sendable (Parameter) -> CFTypeRef?,
         decode: @escaping @Sendable (CFTypeRef, Float) -> Value?) {
        self.name = name
        self.parameter = parameter
        self.decode = decode
    }
}

/// An action an element can perform, such as raising a window.
public struct AXAction: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let raise = AXAction(rawValue: kAXRaiseAction)
    public static let press = AXAction(rawValue: kAXPressAction)
    public static let showMenu = AXAction(rawValue: kAXShowMenuAction)
}

/// A notification an `AXObservation` can watch for.
public struct AXNotification: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    // On the application element.
    public static let windowCreated = AXNotification(rawValue: kAXWindowCreatedNotification)
    public static let focusedWindowChanged = AXNotification(rawValue: kAXFocusedWindowChangedNotification)
    public static let mainWindowChanged = AXNotification(rawValue: kAXMainWindowChangedNotification)
    public static let focusedUIElementChanged = AXNotification(rawValue: kAXFocusedUIElementChangedNotification)
    public static let applicationActivated = AXNotification(rawValue: kAXApplicationActivatedNotification)
    public static let applicationDeactivated = AXNotification(rawValue: kAXApplicationDeactivatedNotification)
    public static let applicationHidden = AXNotification(rawValue: kAXApplicationHiddenNotification)
    public static let applicationShown = AXNotification(rawValue: kAXApplicationShownNotification)
    // On a window (or any element).
    public static let elementDestroyed = AXNotification(rawValue: kAXUIElementDestroyedNotification)
    public static let windowMoved = AXNotification(rawValue: kAXWindowMovedNotification)
    public static let windowResized = AXNotification(rawValue: kAXWindowResizedNotification)
    public static let windowMiniaturized = AXNotification(rawValue: kAXWindowMiniaturizedNotification)
    public static let windowDeminiaturized = AXNotification(rawValue: kAXWindowDeminiaturizedNotification)
    public static let titleChanged = AXNotification(rawValue: kAXTitleChangedNotification)
    public static let selectedTextChanged = AXNotification(rawValue: kAXSelectedTextChangedNotification)
    public static let valueChanged = AXNotification(rawValue: kAXValueChangedNotification)
}

// MARK: - Factories

enum AXConvert {
    static func axValue<T: BitwiseCopyable>(_ raw: CFTypeRef, _ type: AXValueType, empty: T) -> T? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var result = empty
        guard AXValueGetType(value) == type, AXValueGetValue(value, type, &result) else { return nil }
        return result
    }

    static func make<T: BitwiseCopyable>(_ value: T, _ type: AXValueType) -> CFTypeRef? {
        var value = value
        return AXValueCreate(type, &value)
    }

    static func element(_ raw: CFTypeRef, timeout: Float) -> AXElement? {
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return AXElement(raw as! AXUIElement, timeout: timeout)
    }

    /// The error a multi-attribute read puts in place of a value it could not read, if `raw` is one.
    static func embeddedError(_ raw: CFTypeRef) -> AXError? {
        axValue(raw, .axError, empty: AXError.success)
    }
}

extension AXAttribute where Value == String {
    public static func string(_ name: String) -> Self {
        Self(name: name, decode: { $0 as? String }, encode: { $0 as CFString })
    }
    public static var role: Self { .string(kAXRoleAttribute) }
    public static var subrole: Self { .string(kAXSubroleAttribute) }
    public static var title: Self { .string(kAXTitleAttribute) }
    public static var identifier: Self { .string(kAXIdentifierAttribute) }
    public static var roleDescription: Self { .string(kAXRoleDescriptionAttribute) }
    /// The selected text. Writing it replaces the selection, where the app supports that (Chromium reports success
    /// without editing: check, or paste instead).
    public static var selectedText: Self { .string(kAXSelectedTextAttribute) }
    /// A text element's whole value. Read only for short text: it can be a whole document.
    public static var stringValue: Self { .string(kAXValueAttribute) }
}

extension AXAttribute where Value == Bool {
    public static func bool(_ name: String) -> Self {
        Self(name: name, decode: { ($0 as? NSNumber)?.boolValue }, encode: { $0 ? kCFBooleanTrue : kCFBooleanFalse })
    }
    public static var focused: Self { .bool(kAXFocusedAttribute) }
    public static var main: Self { .bool(kAXMainAttribute) }
    public static var minimized: Self { .bool(kAXMinimizedAttribute) }
    public static var fullScreen: Self { .bool("AXFullScreen") }
    public static var frontmost: Self { .bool(kAXFrontmostAttribute) }
    public static var hidden: Self { .bool(kAXHiddenAttribute) }
    public static var enabled: Self { .bool(kAXEnabledAttribute) }
    public static var editable: Self { .bool("AXEditable") }
    /// Set by assistive apps (VoiceOver, some window managers). Chromium and Electron apps then build their whole
    /// accessibility tree, run slower and animate window changes. See `ChromiumAccessibility`.
    public static var enhancedUserInterface: Self { .bool("AXEnhancedUserInterface") }
    /// Electron's own switch for the same full accessibility tree. See `ChromiumAccessibility`.
    public static var manualAccessibility: Self { .bool("AXManualAccessibility") }
}

extension AXAttribute where Value == Int {
    public static func integer(_ name: String) -> Self {
        Self(name: name, decode: { ($0 as? NSNumber)?.intValue }, encode: { NSNumber(value: $0) })
    }
    public static var numberOfCharacters: Self { .integer(kAXNumberOfCharactersAttribute) }
}

extension AXAttribute where Value == CGPoint {
    public static var position: Self {
        Self(name: kAXPositionAttribute, decode: { AXConvert.axValue($0, .cgPoint, empty: CGPoint.zero) },
             encode: { AXConvert.make($0, .cgPoint) })
    }
}

extension AXAttribute where Value == CGSize {
    public static var size: Self {
        Self(name: kAXSizeAttribute, decode: { AXConvert.axValue($0, .cgSize, empty: CGSize.zero) },
             encode: { AXConvert.make($0, .cgSize) })
    }
}

extension AXAttribute where Value == CFRange {
    public static var selectedTextRange: Self {
        Self(name: kAXSelectedTextRangeAttribute, decode: { AXConvert.axValue($0, .cfRange, empty: CFRange()) },
             encode: { AXConvert.make($0, .cfRange) })
    }
}

extension AXAttribute where Value == URL {
    public static func url(_ name: String) -> Self {
        Self(name: name, decode: { raw in
            if CFGetTypeID(raw) == CFURLGetTypeID() { return (raw as! CFURL) as URL }
            return (raw as? String).flatMap { URL(string: $0) }
        })
    }
    /// The file a document window shows.
    public static var document: Self { .url(kAXDocumentAttribute) }
    /// The page a web area shows.
    public static var webURL: Self { .url("AXURL") }
}

extension AXAttribute where Value == AXElement {
    public static func element(_ name: String) -> Self {
        Self(name: name, decodeWithTimeout: { AXConvert.element($0, timeout: $1) }, encode: { $0.raw })
    }
    public static var focusedWindow: Self { .element(kAXFocusedWindowAttribute) }
    public static var mainWindow: Self { .element(kAXMainWindowAttribute) }
    public static var focusedUIElement: Self { .element(kAXFocusedUIElementAttribute) }
    /// On the system-wide element: the app with keyboard focus.
    public static var focusedApplication: Self { .element(kAXFocusedApplicationAttribute) }
    public static var parent: Self { .element(kAXParentAttribute) }
    public static var window: Self { .element(kAXWindowAttribute) }
}

extension AXAttribute where Value == [AXElement] {
    public static func elements(_ name: String) -> Self {
        Self(name: name, decodeWithTimeout: { raw, timeout in
            guard let array = raw as? [AnyObject] else { return nil }
            return array.compactMap { AXConvert.element($0, timeout: timeout) }
        })
    }
    public static var windows: Self { .elements(kAXWindowsAttribute) }
    public static var children: Self { .elements(kAXChildrenAttribute) }
}

extension AXAttribute where Value == AXOpaqueValue {
    /// Any value, untyped: a text marker range, say.
    public static func opaque(_ name: String) -> Self {
        Self(name: name, decode: { AXOpaqueValue($0) }, encode: { $0.raw })
    }
    public static var selectedTextMarkerRange: Self { .opaque("AXSelectedTextMarkerRange") }
}

extension AXParameterizedAttribute where Parameter == CFRange, Value == String {
    /// Only the given part of an element's text, so a long document is never read whole.
    public static var stringForRange: Self {
        Self(name: kAXStringForRangeParameterizedAttribute, parameter: { AXConvert.make($0, .cfRange) },
             decode: { raw, _ in raw as? String })
    }
}

extension AXParameterizedAttribute where Parameter == CFRange, Value == CGRect {
    /// The rectangle of a range of text, in Accessibility coordinates (origin top left of the primary display).
    public static var boundsForRange: Self {
        Self(name: kAXBoundsForRangeParameterizedAttribute, parameter: { AXConvert.make($0, .cfRange) },
             decode: { raw, _ in AXConvert.axValue(raw, .cgRect, empty: CGRect.zero) })
    }
}

extension AXParameterizedAttribute where Parameter == AXOpaqueValue {
    /// A parameterized attribute that takes a text marker or marker range, such as
    /// `AXStringForTextMarkerRange` or `AXBoundsForTextMarkerRange`.
    public static func marker(_ name: String, decode: @escaping @Sendable (AXOpaqueValue) -> Value?) -> Self {
        Self(name: name, parameter: { $0.raw }, decode: { raw, _ in decode(AXOpaqueValue(raw)) })
    }
}

extension AXOpaqueValue {
    public var string: String? { raw as? String }
    public var number: Int? { (raw as? NSNumber)?.intValue }
    public var rect: CGRect? { AXConvert.axValue(raw, .cgRect, empty: CGRect.zero) }
}

extension AXParameterizedAttribute where Parameter == [AXOpaqueValue] {
    /// A parameterized attribute that takes several markers, such as `AXTextMarkerRangeForUnorderedTextMarkers`.
    public static func markers(_ name: String, decode: @escaping @Sendable (AXOpaqueValue) -> Value?) -> Self {
        Self(name: name, parameter: { $0.map(\.raw) as CFArray }, decode: { raw, _ in decode(AXOpaqueValue(raw)) })
    }
}

extension AXOpaqueValue {
    /// The start and end markers of a text marker range. A local call: nothing is sent to the app.
    public var markerRangeEnds: (start: AXOpaqueValue, end: AXOpaqueValue)? {
        guard CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() else { return nil }
        let range = raw as! AXTextMarkerRange
        return (AXOpaqueValue(AXTextMarkerRangeCopyStartMarker(range)), AXOpaqueValue(AXTextMarkerRangeCopyEndMarker(range)))
    }

    public var isTextMarkerRange: Bool { CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() }
}
