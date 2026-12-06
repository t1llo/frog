import Foundation
import Synchronization
import XPC

/// A connection to the FrogInference XPC service over `XPCSession`.
///
/// Why `XPCSession` and not `NSXPCConnection`: on macOS 26 the session is Sendable and sends Codable values, so the
/// protocol is a pair of plain structs (`InferenceRequest` / `InferenceReply`) that Swift 6 checks end to end, with no
/// `@objc` protocol, `NSSecureCoding` classes or non-Sendable proxy objects to wrap.
final class XPCInferenceTransport: InferenceTransport {
    /// Set once the session is cancelled. A class, because the cancellation handler captures it before `self` exists.
    private final class Flag: Sendable {
        let cancelled = Mutex(false)
    }

    private let session: XPCSession
    private let flag = Flag()

    init(serviceName: String) throws {
        let flag = self.flag
        // The handler runs when the service is gone for good (invalidated) or we cancel; the client then reconnects.
        session = try XPCSession(xpcService: serviceName, cancellationHandler: { _ in
            flag.cancelled.withLock { $0 = true }
        })
    }

    var isConnected: Bool { !flag.cancelled.withLock { $0 } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<InferenceReply, any Error>) in
            do {
                try session.send(request) { (result: Result<InferenceReply, any Error>) in
                    continuation.resume(with: result.mapError { InferenceError.connectionFailed(String(describing: $0)) })
                }
            } catch {
                continuation.resume(throwing: InferenceError.connectionFailed(String(describing: error)))
            }
        }
    }

    func close() {
        let wasConnected = flag.cancelled.withLock { cancelled in
            defer { cancelled = true }
            return !cancelled
        }
        if wasConnected { session.cancel(reason: "Frog closed the connection") }
    }

    deinit {
        close()
    }
}
