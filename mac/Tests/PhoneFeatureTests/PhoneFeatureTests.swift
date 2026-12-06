import CryptoKit
import Foundation
import FrogCore
import FrogPasteboard
@testable import PhoneFeature
import Synchronization
import Testing

// MARK: - In-memory pipe for protocol and controller tests

@MainActor
private final class FakePipe: CompanionPipe {
    let transport: CompanionTransport
    let label = "fake"
    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var sent = Data()
    var closed = false

    init(transport: CompanionTransport = .tcp) { self.transport = transport }

    func start() {}
    func send(_ data: Data) { sent.append(data) }
    func close() {
        guard !closed else { return }
        closed = true
        onClose?()
    }

    func feed(_ data: Data) { onReceive?(data) }
}

private final class FakePasteboardService: PasteboardService {
    private struct State {
        var currentSnapshot: PasteboardSnapshot?
        var writes: [(content: PasteboardContent, options: WriteOptions)] = []
        var nextChangeCount = 100
        var continuations: [AsyncStream<PasteboardSnapshot>.Continuation] = []
    }

    private let state = Mutex(State())

    var writes: [(content: PasteboardContent, options: WriteOptions)] {
        state.withLock { $0.writes }
    }

    func changes() -> AsyncStream<PasteboardSnapshot> {
        AsyncStream { continuation in
            self.state.withLock { $0.continuations.append(continuation) }
        }
    }

    func emit(_ snapshot: PasteboardSnapshot) {
        let targets = state.withLock { s -> [AsyncStream<PasteboardSnapshot>.Continuation] in
            s.currentSnapshot = snapshot
            return s.continuations
        }
        for c in targets { c.yield(snapshot) }
    }

    func read() async -> PasteboardSnapshot? { state.withLock { $0.currentSnapshot } }
    func readContents() async -> PasteboardContents {
        state.withLock { $0.currentSnapshot?.content?.contents ?? PasteboardContents() }
    }

    func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int {
        state.withLock { s in
            s.writes.append((content, options))
            s.nextChangeCount += 1
            return s.nextChangeCount
        }
    }

    func captureTarget() async -> PasteTarget? { nil }
    func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport {
        throw PasteError.writeFailed
    }
    func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport {
        throw PasteError.writeFailed
    }
}

/// Simulates the Android companion client side of protocol v1 over a `FakePipe`.
@MainActor
private final class FakePhoneClient {
    let id = UUID()
    let name: String
    let secret: Data
    let pipe: FakePipe
    private var reader = CompanionFrameReader()
    private var sealer: CompanionFrameSealer?
    private var opener: CompanionFrameOpener?
    private var clientNonce = CompanionBytes.random(count: CompanionProtocol.nonceLength)
    private var serverHandshake: CompanionHandshake?

    init(name: String = "Pixel 9", secret: Data, transport: CompanionTransport = .tcp) {
        self.name = name
        self.secret = secret
        self.pipe = FakePipe(transport: transport)
    }

    func handshakeAndHello() throws -> CompanionMessage {
        let hello = CompanionHandshake(deviceID: id, nonce: clientNonce)
        pipe.feed(hello.encoded())
        reader.append(pipe.sent)
        pipe.sent = Data()
        let server = try #require(try reader.readHandshake())
        serverHandshake = server
        let keys = CompanionKeys.derive(secret: secret, clientNonce: clientNonce, serverNonce: server.nonce)
        var c2s = CompanionFrameSealer(key: keys.clientToServer)
        let s2c = CompanionFrameOpener(key: keys.serverToClient)
        pipe.feed(try c2s.seal(CompanionMessage.hello(name: name, platform: "android", version: 1).encoded()))
        sealer = c2s
        opener = s2c
        return try readNextMessage()
    }

    func send(_ message: CompanionMessage) throws {
        guard var sealer else { throw CompanionSession.Failure.notEstablished }
        let frame = try sealer.seal(message.encoded())
        self.sealer = sealer
        pipe.feed(frame)
    }

    func readNextMessage() throws -> CompanionMessage {
        if !pipe.sent.isEmpty {
            reader.append(pipe.sent)
            pipe.sent = Data()
        }
        guard var opener, let sealed = try reader.readSealedFrame() else {
            throw CompanionFrameError.decryptFailed
        }
        let plain = try opener.open(sealed)
        self.opener = opener
        return try CompanionMessage.decode(plain)
    }
}

// MARK: - Protocol & Crypto Tests

struct CompanionProtocolTests {
    @Test func handshakeRoundTripsAndRejectsBadMagic() throws {
        let id = UUID()
        let h = CompanionHandshake.random(deviceID: id)
        let encoded = h.encoded()
        #expect(encoded.count == CompanionProtocol.handshakeLength)
        let decoded = try CompanionHandshake.decode(encoded)
        #expect(decoded == h)

        var bad = encoded
        bad[0] = 0x00
        #expect(throws: CompanionHandshake.DecodeError.wrongMagic) {
            _ = try CompanionHandshake.decode(bad)
        }
    }

    @Test func pairingURLRoundTrips() throws {
        let macID = UUID()
        let secret = CompanionBytes.random(count: CompanionProtocol.secretLength)
        let url = CompanionPairingURL(macID: macID, macName: "Tillo's MacBook Pro", secret: secret,
                                      port: 47321, hosts: ["192.168.1.10", "10.0.0.5"])
        let parsed = try #require(CompanionPairingURL(string: url.string))
        #expect(parsed == url)
    }

    @Test func messageRoundTripsAcrossAllTypes() throws {
        let clip = CompanionClipHeader(id: UUID().companionString, kind: .file, mime: "text/plain", name: "hello.txt", size: 5)
        let messages: [CompanionMessage] = [
            .hello(name: "Mac", platform: "macos", version: 1),
            .clip(clip, body: Data("hello".utf8)),
            .ack(id: clip.id),
            .ping,
            .pong,
            .unpair,
        ]
        for msg in messages {
            #expect(try CompanionMessage.decode(msg.encoded()) == msg)
        }
    }

    @Test func fileSaverSanitizesAndAvoidsOverwriting() throws {
        #expect(CompanionFileSaver.sanitized("../etc/passwd") == "-etc-passwd")
        #expect(CompanionFileSaver.sanitized("...") == "Phone file")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-saver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try CompanionFileSaver.save(Data("a".utf8), suggestedName: "note.txt", in: dir)
        let second = try CompanionFileSaver.save(Data("b".utf8), suggestedName: "note.txt", in: dir)
        #expect(first.lastPathComponent == "note.txt")
        #expect(second.lastPathComponent == "note 2.txt")
    }
}

// MARK: - Controller & Feature Tests

@MainActor
struct PhoneFeatureTests {
    private func makeHarness() -> (controller: PhoneController, pasteboard: FakePasteboardService, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-test-\(UUID().uuidString)")
        let store = PhonePairingStore(fileURL: PhonePairingStore.defaultFile(in: dir), secrets: InMemoryPhoneSecretStore())
        let pasteboard = FakePasteboardService()
        let downloads = dir.appendingPathComponent("Downloads", isDirectory: true)
        let controller = PhoneController(store: store, pasteboard: pasteboard, downloads: downloads,
                                         macName: "Test Mac", startsTransports: false, postsNotifications: false)
        return (controller, pasteboard, dir)
    }

    @Test func pairsOverQRCodeSendsAndReceivesClipsAndPreventsEcho() async throws {
        let (controller, pasteboard, dir) = makeHarness()
        defer { try? FileManager.default.removeItem(at: dir) }
        controller.start()
        defer { controller.stop() }

        controller.beginPairing()
        let pairing = try #require(controller.pairing)
        let client = FakePhoneClient(name: "OPPO Find X9", secret: pairing.secret)
        controller.accept(client.pipe)

        let serverHello = try client.handshakeAndHello()
        #expect(serverHello == .hello(name: "Test Mac", platform: "macos", version: 1))
        #expect(controller.phones.count == 1)
        #expect(controller.phones[0].name == "OPPO Find X9")
        #expect(controller.overall == .wifi)

        // Mac -> Phone send + ack
        let outcome = controller.send(text: "hello from mac")
        #expect(outcome == "Sent to your phone.")
        let received = try client.readNextMessage()
        guard case let .clip(header, body) = received else {
            Issue.record("Expected clip message")
            return
        }
        #expect(String(decoding: body, as: UTF8.self) == "hello from mac")
        try client.send(.ack(id: header.id))
        #expect(controller.recents.first?.status == .delivered)

        // Phone -> Mac text goes to clipboard and is acked, and its changeCount is not echoed back
        let incomingID = UUID().companionString
        let incomingBody = Data("hello from phone".utf8)
        let incomingHeader = CompanionClipHeader(id: incomingID, kind: .text, mime: "text/plain", size: incomingBody.count)
        try client.send(.clip(incomingHeader, body: incomingBody))
        try await Task.sleep(for: .milliseconds(50))

        #expect(pasteboard.writes.count == 1)
        #expect(pasteboard.writes[0].content == .text("hello from phone"))
        #expect(pasteboard.writes[0].options.history == .record)
        let ack = try client.readNextMessage()
        #expect(ack == .ack(id: incomingID))

        // Emitting the pasteboard change from that exact write must NOT echo back to the phone
        let writtenCount = 101
        await controller.handlePasteboardChange(PasteboardSnapshot(changeCount: writtenCount, kind: .text, text: "hello from phone"))
        #expect(client.pipe.sent.isEmpty)
    }

    @Test func secretsAreNeverSentToPhone() async throws {
        let (controller, _, dir) = makeHarness()
        defer { try? FileManager.default.removeItem(at: dir) }
        controller.start()
        defer { controller.stop() }

        let syntheticKey = ["sk", "ant", "api03", String(repeating: "a", count: 40)].joined(separator: "-")
        let result = controller.send(text: syntheticKey)
        #expect(result == "Frog does not send passwords and keys.")
    }

    @Test func startStopCycleRegistersAndRemovesActions() async {
        let services = Services()
        services.register((any PasteboardService).self, FakePasteboardService())
        let actions = ActionRegistry()
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let context = FeatureContext(id: PhoneFeature.info.id, services: services, actions: actions, settingsStore: settings)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-feature-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PhonePairingStore(fileURL: PhonePairingStore.defaultFile(in: dir), secrets: InMemoryPhoneSecretStore())
        let feature = PhoneFeature(context: context, pairings: store, downloads: dir, startsTransports: false, postsNotifications: false)

        await feature.start()
        #expect(actions.action("phone.send") != nil)
        #expect(actions.action("phone.pair") != nil)

        await feature.stop()
        #expect(actions.action("phone.send") == nil)
        #expect(actions.action("phone.pair") == nil)
    }
}
