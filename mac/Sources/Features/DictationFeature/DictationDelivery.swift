import Foundation
public import FrogPasteboard

/// Outcome of delivering a completed transcript.
public enum DictationDeliveryOutcome: Equatable, Sendable {
    /// Pasted into the captured target app (clipboard restored when requested).
    case pasted
    /// Placed onto the clipboard (copy output mode).
    case copied
    /// Paste was requested but could not complete; transcript stays on the clipboard with an explanation.
    case copiedFallback(reason: String)
}

/// Delivers a finished transcript through `FrogPasteboard` while guarding against stale or cancelled sessions
/// (ported from `native/FrogApp/Platform/DictationDelivery.swift`).
@MainActor
public enum DictationDelivery {
    public static func deliver(
        _ text: String,
        output: DictationSettings.TranscriptOutput,
        target: PasteTarget?,
        restoreClipboard: Bool,
        pasteboard: any PasteboardService,
        isCurrent: () -> Bool
    ) async throws -> DictationDeliveryOutcome {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }

        switch output {
        case .copy:
            try await pasteboard.write(.text(text), options: WriteOptions(history: .record))
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            return .copied

        case .paste:
            do {
                let options = PasteOptions(restore: restoreClipboard, history: .skip)
                _ = try await pasteboard.paste(.text(text), into: target, options: options)
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                return .pasted
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as PasteError {
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                if error == .writeFailed {
                    throw error
                }
                // `LivePasteboardService.paste` writes the text before trying to paste; if a paste error happens
                // after writing, the text stays on the clipboard and the notice tells the user.
                return .copiedFallback(reason: error.localizedDescription)
            } catch {
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                // Ensure the transcript is safely on the clipboard for any non-PasteError failure too.
                _ = try? await pasteboard.write(.text(text), options: WriteOptions(history: .record))
                return .copiedFallback(reason: "Copied to clipboard. \(error.localizedDescription)")
            }
        }
    }
}
