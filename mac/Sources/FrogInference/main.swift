import Dispatch
import Foundation
import FrogCore
import FrogIntelligence
import Synchronization
import XPC

// The XPC service that loads and runs speech and language models outside the app (docs/rebuild/architecture.md,
// rule 5). launchd starts it on the app's first message. A crash here restarts the service, never Frog. When it holds
// no model and has nothing to do, it exits, so unloading gives every byte back; the next message starts it again.
let log = Log(category: "inference-service")
let name = Bundle.main.bundleIdentifier ?? InferenceService.serviceName()

/// Exits when the service has been idle (no model, no request, no generation) for a moment.
final class IdleExit: Sendable {
    private struct State {
        var generation = 0
        var pending = 0
    }

    private let state = Mutex(State())

    func beginMessage() {
        state.withLock {
            $0.generation += 1
            $0.pending += 1
        }
    }

    func endMessage() {
        state.withLock {
            $0.pending = max(0, $0.pending - 1)
        }
    }

    func schedule(_ responder: @escaping @Sendable () -> InferenceResponder?) {
        let mine = state.withLock { state -> Int in
            state.generation += 1
            return state.generation
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard state.withLock({ $0.generation == mine && $0.pending == 0 }),
                  let responder = responder(),
                  await responder.isIdle,
                  state.withLock({ $0.generation == mine && $0.pending == 0 }) else { return }
            log.info("Nothing loaded, exiting to give the memory back")
            exit(0)
        }
    }

    func touch() { state.withLock { $0.generation += 1 } }
}

let idle = IdleExit()

/// The app's open sessions. When the last one ends (Frog quit or crashed), the service exits with its models.
final class Sessions: Sendable {
    private let count = Mutex(0)
    func opened() { count.withLock { $0 += 1 } }
    func closed() {
        guard count.withLock({ $0 -= 1; return $0 }) <= 0 else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard self.count.withLock({ $0 }) <= 0 else { return }
            log.info("Frog closed its connection, exiting")
            exit(0)
        }
    }
}
let sessions = Sessions()
nonisolated(unsafe) var sharedResponder: InferenceResponder?
let responder = InferenceResponder(language: MLXRuntime(), speech: ParakeetRuntime(),
                                   onIdle: { idle.schedule { sharedResponder } })
sharedResponder = responder

/// macOS is short of memory: models go now instead of at the end of their idle time.
let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
pressure.setEventHandler {
    Task {
        log.info("Memory pressure: unloading models")
        _ = await responder.reply(to: InferenceRequest(.unload))
    }
}
pressure.activate()

/// An XPC message to answer later, from a task. The reply is safe from any thread.
struct PendingReply: @unchecked Sendable {
    let message: XPCReceivedMessage
    func send(_ reply: InferenceReply) { message.reply(reply) }
}

/// Serial queue handed to `XPCReceivedMessage.handoffReply(to:)`; replies are dispatched asynchronously from Swift tasks.
let replyQueue = DispatchQueue(label: "xyz.beffa.frog.inference.reply", qos: .userInitiated, attributes: .concurrent)

do {
    // TODO(switch-over): add `requirement: .isFromSameTeam()` once release builds are Developer ID signed; an ad-hoc
    // signed build has no team, and an embedded XPC service is only reachable from its own app anyway.
    let listener = try XPCListener(service: name) { request in
        sessions.opened()
        return request.accept(incomingMessageHandler: { (message: XPCReceivedMessage) -> (any Encodable)? in
            idle.touch()
            let decoded: InferenceRequest
            do {
                decoded = try message.decode(as: InferenceRequest.self)
            } catch {
                return InferenceReply(error: "FrogInference could not read the request. Update Frog.")
            }
            idle.beginMessage()
            let pending = PendingReply(message: message)
            // Hand off the reply so sync and async XPC messages stay open while model work runs on Swift concurrency.
            return message.handoffReply(to: replyQueue) {
                Task {
                    defer { idle.endMessage() }
                    pending.send(await responder.reply(to: decoded))
                }
            }
        }, cancellationHandler: { _ in sessions.closed() })
    }
    log.info("Listening as \(name)")
    withExtendedLifetime((listener, pressure)) { dispatchMain() }
} catch {
    log.fault("Could not listen as \(name): \(error)")
    exit(1)
}
