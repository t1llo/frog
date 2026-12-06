import Foundation
public import FrogPasteboard

/// How a replacement goes in: written through Accessibility, or pasted.
///
/// Accessibility (`AXSelectedText`) is used only where it is known to edit for real: a native app's own text field or
/// text area, outside web content, whose selected text is settable. It leaves the clipboard alone and needs no
/// activation. Everything else is pasted, which every app handles as typing (undo included):
/// - Chromium and Electron report `AXSelectedText` writes as done without editing.
/// - Java apps and terminals: their Accessibility does not edit what you see.
/// - Web text fields (Safari, Mail's compose window, any web view): pages that track their fields' values themselves
///   (React and friends) put the old text back after a write they did not see typed.
/// - Microsoft Office, LibreOffice and iWork draw their own text; their Accessibility writes are unreliable.
/// - A selection read through text markers or by copying has no range to write to.
/// The write is read back; when the app did not change anything, the replacement is pasted instead.
public enum ReplacePlan {
    public enum Route: Sendable, Equatable { case accessibility, paste }

    /// Apps whose Accessibility writes are not trusted, by bundle id prefix.
    public static let pasteOnlyPrefixes = [
        "com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint", "com.microsoft.Outlook",
        "com.microsoft.onenote", "org.libreoffice", "org.openoffice", "com.apple.iWork.", "com.apple.Pages",
        "com.apple.Keynote", "com.apple.Numbers",
    ]
    /// Roles a write to `AXSelectedText` edits.
    public static let writableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// Everything known before asking the element anything.
    public static func mayWrite(method: SelectionMethod, family: AppFamily, bundleID: String?, hasRange: Bool) -> Bool {
        guard method == .accessibility, hasRange, family == .native else { return false }
        if let bundleID, pasteOnlyPrefixes.contains(where: { bundleID.hasPrefix($0) }) { return false }
        return true
    }

    public static func route(method: SelectionMethod, family: AppFamily, bundleID: String?, hasRange: Bool, role: String?,
                             insideWebArea: Bool, selectedTextSettable: Bool) -> Route {
        guard mayWrite(method: method, family: family, bundleID: bundleID, hasRange: hasRange),
              let role, writableRoles.contains(role), !insideWebArea, selectedTextSettable else { return .paste }
        return .accessibility
    }
}

/// What reading back an Accessibility write found.
public enum ReplaceVerification {
    public enum Verdict: Sendable, Equatable {
        /// The new text is in place.
        case replaced
        /// The app changed nothing: paste instead.
        case unchanged
        /// Something changed, but not as written. Pasting now could insert the text twice.
        case unclear
    }

    /// - Parameters:
    ///   - range: The selection that was replaced.
    ///   - countBefore, countAfter: The element's character count before and after the write, when it says.
    ///   - textAtNew: The element's text at `range.location` with the new text's length, after the write.
    ///   - textAtOld: The element's text at `range`, after the write.
    ///   - selectionAfter: The selected range after the write.
    public static func verdict(original: String, replacement: String, range: SelectionRange, countBefore: Int?,
                               countAfter: Int?, textAtNew: String?, textAtOld: String?,
                               selectionAfter: SelectionRange?) -> Verdict {
        let newLength = (replacement as NSString).length
        let expected = countBefore.map { $0 - range.length + newLength }
        let countMatches = expected != nil && countAfter == expected
        let countUnchanged = countBefore != nil && countAfter == countBefore
        let newInPlace = textAtNew.map { SelectionReadDecision.agree($0, replacement) } ?? false
        let oldInPlace = textAtOld.map { SelectionReadDecision.agree($0, original) } ?? false
        let selectionKept = selectionAfter == range

        // Same length both ways: the count says nothing, the text does.
        if newLength == range.length {
            if newInPlace && !oldInPlace { return .replaced }
            if oldInPlace && !newInPlace { return .unchanged }
            return .unclear
        }
        if newInPlace && (countMatches || (countAfter == nil && !selectionKept)) { return .replaced }
        if oldInPlace && (countUnchanged || (countAfter == nil && selectionKept)) { return .unchanged }
        return .unclear
    }
}
