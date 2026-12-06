public import FrogCore

/// The store's names for FrogCore's secret detection (`SecretMarkers`, `SecretText`), shared with FrogPasteboard.
public enum ClipboardSecrecy {
    public static var markerTypes: Set<String> { SecretMarkers.types }
    public static func isMarkedSecret(_ types: some Sequence<String>) -> Bool { SecretMarkers.isMarkedSecret(types) }
}

public typealias ClipboardSecret = SecretText
