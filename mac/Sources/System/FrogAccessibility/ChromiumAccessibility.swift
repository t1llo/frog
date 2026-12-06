public import Foundation

/// What Frog knows about Chromium and Electron apps and Accessibility.
///
/// - Chromium and Electron apps hide their text fields and selection from Accessibility unless switched to the mode a
///   screen reader uses (`AXManualAccessibility` or `AXEnhancedUserInterface` set on the app). In that mode the app
///   keeps its whole accessibility tree up to date and stays slower until it quits. **Frog never switches it on.**
/// - Frog 1.0.31 to 1.0.33 did switch it on; `LiveAccessibilityService.resetAccessibilityMode(pid:)` switches it off
///   again. Run it once for the Chromium apps still running (`isBuiltOnChromium`), unless VoiceOver is on, and not
///   for editors built on VS Code, which were never switched.
/// - With `AXEnhancedUserInterface` on (set by VoiceOver or other assistive apps), those apps animate window changes
///   and settle at another size than the one written. `setFrame` switches it off for the move and back on after.
/// - Chromium reports writes to `AXSelectedText` as successful without editing: replace text by pasting instead.
public enum ChromiumAccessibility {
    /// Built on Chromium (Chrome, Edge, Brave, Arc, Electron apps): a framework in the bundle has Chromium's helper apps.
    public static func isBuiltOnChromium(bundleURL: URL) -> Bool {
        let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        return names.contains { name in
            name.hasSuffix(".framework")
                && FileManager.default.fileExists(
                    atPath: frameworks.appendingPathComponent(name).appendingPathComponent("Versions/Current/Helpers").path)
        }
    }

    /// Ships VS Code's product file: VS Code and the editors built on it.
    public static func isBuiltOnVSCode(bundleURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("Contents/Resources/app/product.json").path)
    }

    /// VS Code and editors built on it, by bundle id, for those `isBuiltOnVSCode` misses.
    public static let codeEditors: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
    ]

    /// Whether the one-time reset applies to an app: built on Chromium and not a code editor.
    public static func needsReset(bundleURL: URL, bundleID: String?) -> Bool {
        isBuiltOnChromium(bundleURL: bundleURL) && !isBuiltOnVSCode(bundleURL: bundleURL)
            && !(bundleID.map(codeEditors.contains) ?? false)
    }
}
