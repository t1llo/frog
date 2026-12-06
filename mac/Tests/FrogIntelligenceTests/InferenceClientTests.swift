import Foundation
import Synchronization
import Testing
@testable import FrogIntelligence

// The inference client's connection logic, with a fake transport instead of XPC.

/// A transport whose behavior a test scripts per call.
final class FakeTransport: InferenceTransport {
    enum Behavior: Sendable {
        case answer
        case hang
        case fail
        case error(String)
    }

    private struct State {
        var connected = true
        var closed = false
        var sent: [InferenceRequest.Command] = []
    }

    let behavior: Behavior
    private let state = Mutex(State())

    init(_ behavior: Behavior) { self.behavior = behavior }

    var isConnected: Bool { state.withLock { $0.connected } }
    var closed: Bool { state.withLock { $0.closed } }
    var sent: [InferenceRequest.Command] { state.withLock { $0.sent } }

    /// What the XPC session's cancellation handler does when the service dies between calls.
    func invalidate() { state.withLock { $0.connected = false } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        state.withLock { $0.sent.append(request.command) }
        switch behavior {
        case .answer:
            return InferenceResponder(version: "test").reply(to: request)
        case .hang:
            // Ignores cancellation, like an XPC reply that never comes.
            try? await Task.sleep(for: .seconds(30))
            return InferenceReply()
        case .fail:
            invalidate()
            throw InferenceError.connectionFailed("interrupted")
        case .error(let message):
            return InferenceReply(error: message)
        }
    }

    func close() { state.withLock { $0.closed = true; $0.connected = false } }
}

/// Hands out the scripted transports in order, one per connection.
final class FakeConnector: Sendable {
    private let queue: Mutex<[FakeTransport]>
    private let made = Mutex<[FakeTransport]>([])

    init(_ transports: [FakeTransport]) { queue = Mutex(transports) }

    var transports: [FakeTransport] { made.withLock { $0 } }

    func connect() throws -> any InferenceTransport {
        let next = queue.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let next else { throw InferenceError.connectionFailed("no service") }
        made.withLock { $0.append(next) }
        return next
    }
}

func client(_ connector: FakeConnector, timeout: Duration = .seconds(2)) -> InferenceClient {
    InferenceClient(timeout: timeout) { try connector.connect() }
}

struct InferenceClientTests {
    @Test func connectsLazilyAndReusesTheConnection() async throws {
        let connector = FakeConnector([FakeTransport(.answer), FakeTransport(.answer)])
        let client = client(connector)
        #expect(await client.connections == 0)
        try await client.ping()
        let status = try await client.status()
        #expect(status.processID == ProcessInfo.processInfo.processIdentifier)
        #expect(status.version == "test")
        #expect(await client.connections == 1)
        #expect(connector.transports[0].sent == [.ping, .status])
    }

    @Test func reconnectsAfterTheServiceWasInvalidatedBetweenCalls() async throws {
        let connector = FakeConnector([FakeTransport(.answer), FakeTransport(.answer)])
        let client = client(connector)
        try await client.ping()
        connector.transports[0].invalidate()
        try await client.ping()
        #expect(await client.connections == 2)
        #expect(connector.transports[0].closed)
    }

    @Test func retriesOnceOnANewConnectionWhenTheServiceCrashesMidCall() async throws {
        let connector = FakeConnector([FakeTransport(.fail), FakeTransport(.answer)])
        let client = client(connector)
        try await client.ping()
        #expect(await client.connections == 2)
        #expect(connector.transports[1].sent == [.ping])
    }

    @Test func givesUpAfterOneRetry() async {
        let connector = FakeConnector([FakeTransport(.fail), FakeTransport(.fail), FakeTransport(.answer)])
        let client = client(connector)
        await #expect(throws: InferenceError.connectionFailed("interrupted")) { try await client.ping() }
        // The next call starts over on a fresh connection.
        _ = try? await client.ping()
        #expect(await client.connections == 3)
    }

    @Test func requestsThatAreNotSafeToRepeatAreNotRetried() async {
        let connector = FakeConnector([FakeTransport(.fail), FakeTransport(.answer)])
        let client = client(connector)
        await #expect(throws: InferenceError.self) {
            try await client.call(.status, timeout: .seconds(1), retry: false)
        }
        #expect(await client.connections == 1)
    }

    @Test func timesOutAHungServiceAndReconnectsOnTheNextCall() async throws {
        let connector = FakeConnector([FakeTransport(.hang), FakeTransport(.answer)])
        let client = client(connector, timeout: .milliseconds(100))
        let clock = ContinuousClock(), start = clock.now
        await #expect(throws: InferenceError.timedOut) { try await client.ping() }
        #expect(clock.now - start < .seconds(2), "The timeout must not wait for the hung reply.")
        #expect(connector.transports[0].closed)
        try await client.ping()
        #expect(await client.connections == 2)
    }

    @Test func aServiceErrorKeepsTheConnection() async {
        let connector = FakeConnector([FakeTransport(.error("no model")), FakeTransport(.answer)])
        let client = client(connector)
        await #expect(throws: InferenceError.service("no model")) { try await client.ping() }
        await #expect(throws: InferenceError.service("no model")) { try await client.ping() }
        #expect(await client.connections == 1)
    }

    @Test func aServiceThatCannotBeReachedThrows() async {
        let client = client(FakeConnector([]))
        await #expect(throws: InferenceError.connectionFailed("no service")) { try await client.ping() }
    }

    @Test func cancellingTheCallerEndsAHungCall() async {
        let connector = FakeConnector([FakeTransport(.hang)])
        let client = client(connector, timeout: .seconds(20))
        let task = Task { try await client.ping() }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
    }

    @Test func messagesRoundTripThroughCodable() throws {
        let reply = InferenceResponder(version: "7").reply(to: .status)
        let decoded = try JSONDecoder().decode(InferenceReply.self, from: JSONEncoder().encode(reply))
        #expect(decoded == reply)
        #expect(InferenceService.serviceName(appBundleIdentifier: "xyz.beffa.frog.next") == "xyz.beffa.frog.next.inference")
    }
}
