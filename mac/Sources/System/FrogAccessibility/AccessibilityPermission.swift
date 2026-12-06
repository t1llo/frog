public import ApplicationServices
public import Foundation

/// Whether Frog may use Accessibility, and how to ask for it.
public enum AccessibilityPermission {
    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's prompt that sends the person to System Settings, once per launch at most (macOS decides).
    /// Returns whether Frog is trusted already.
    @discardableResult
    public static func requestWithPrompt() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// System Settings → Privacy & Security → Accessibility.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// The trust state now and each time it changes. macOS posts `com.apple.accessibility.api` when any app's
    /// Accessibility permission changes; the new state is readable a moment after.
    public static func changes() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            continuation.yield(isTrusted)
            let center = DistributedNotificationCenter.default()
            let token = center.addObserver(forName: NSNotification.Name("com.apple.accessibility.api"), object: nil,
                                           queue: nil) { _ in
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    continuation.yield(isTrusted)
                }
            }
            let observer = UncheckedToken(token)
            continuation.onTermination = { _ in DistributedNotificationCenter.default().removeObserver(observer.value) }
        }
    }
}

private struct UncheckedToken: @unchecked Sendable {
    let value: any NSObjectProtocol
    init(_ value: any NSObjectProtocol) { self.value = value }
}
