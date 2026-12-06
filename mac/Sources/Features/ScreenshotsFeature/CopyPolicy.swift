import Foundation
import FrogCapture

/// Which captures go on the clipboard. macOS reports a screenshot twice (from its temporary folder while the thumbnail
/// floats, then from the save folder); the person gets it once, the first time it is usable.
struct CopyPolicy {
    /// How long a name counts as copied: longer than any thumbnail floats.
    static let memory: TimeInterval = 120
    private var copied: [String: Date] = [:]

    /// Whether to copy `file` now; remembers it when so.
    mutating func shouldCopy(_ file: CapturedFile, settings: ScreenshotsSettings, now: Date) -> Bool {
        copied = copied.filter { now.timeIntervalSince($0.value) < Self.memory }
        switch file.kind {
        case .recording:
            guard settings.copyRecordings, !file.isTemporary else { return false }
        case .screenshot:
            // A file on the clipboard must exist where it points: wait for the saved copy.
            if settings.copyFile, file.isTemporary { return false }
        }
        guard copied[key(file)] == nil else { return false }
        copied[key(file)] = now
        return true
    }

    /// Forgets `file`, so the save folder's copy can try again after the temporary one failed.
    mutating func forget(_ file: CapturedFile) {
        copied[key(file)] = nil
    }

    private func key(_ file: CapturedFile) -> String { file.finalURL.path }
}
