import Foundation
import XCTest
@testable import FrogCore

/// What the session sends is collected; the test feeds bytes in.
@MainActor
final class MemoryCompanionPipe: CompanionPipe {
    let transport: CompanionTransport
    let label = "memory"
    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var sent = Data()
    var closed = false

    init(transport: CompanionTransport = .tcp) { self.transport = transport }
    func start() {}
    func send(_ data: Data) { sent.append(data) }
    func close() { closed = true; onClose?() }

    /// Feeds bytes a few at a time, like a slow Bluetooth link.
    func feed(_ data: Data, chunk: Int = 5) {
        var i = data.startIndex
        while i < data.endIndex {
            let end = min(i + chunk, data.endIndex)
            onReceive?(data[i..<end])
            i = end
        }
    }

    func takeSent() -> Data { defer { sent = Data() }; return sent }
}

@MainActor
final class RecordingCompanionDelegate: CompanionSessionDelegate {
    var candidates: [CompanionSecretCandidate] = []
    var acceptEstablishment = true
    var established: CompanionSecretCandidate?
    var refusedClients: [UUID] = []
    var clips: [CompanionClipHeader] = []
    var acks: [String] = []
    var unpaired = false
    var closed = false
    var seen = Set<String>()

    func session(_ session: CompanionSession, secretsForClient clientID: UUID) -> [CompanionSecretCandidate] { candidates }
    func session(_ session: CompanionSession, didRefuseUnknownClient clientID: UUID) { refusedClients.append(clientID) }
    func sessionDidEstablish(_ session: CompanionSession, using candidate: CompanionSecretCandidate) -> Bool {
        guard acceptEstablishment else { return false }
        established = candidate
        return true
    }
    func session(_ session: CompanionSession, didReceiveClip header: CompanionClipHeader, body: Data) -> CompanionReceiveResult {
        if !seen.insert(header.id).inserted { return .duplicate }
        clips.append(header)
        return .stored
    }
    func session(_ session: CompanionSession, didReceiveAck clipID: String) { acks.append(clipID) }
    func sessionDidReceiveUnpair(_ session: CompanionSession) { unpaired = true }
    func sessionDidClose(_ session: CompanionSession) { closed = true }
}

/// The phone's side of the protocol, written from docs/companion-protocol.md.
struct FakeCompanionClient {
    let id = UUID()
    let secret: Data
    let nonce = CompanionBytes.random(count: 32)
    var sealer: CompanionFrameSealer?
    var opener: CompanionFrameOpener?
    var reader = CompanionFrameReader()

    var handshake: CompanionHandshake { CompanionHandshake(deviceID: id, nonce: nonce) }

    mutating func receiveServerHandshake(_ bytes: Data, macID: UUID) throws {
        reader.append(bytes)
        let server = try XCTUnwrap(try reader.readHandshake())
        XCTAssertEqual(server.deviceID, macID)
        let keys = CompanionKeys.derive(secret: secret, clientNonce: nonce, serverNonce: server.nonce)
        sealer = CompanionFrameSealer(key: keys.clientToServer)
        opener = CompanionFrameOpener(key: keys.serverToClient)
    }

    mutating func frame(_ message: CompanionMessage) throws -> Data { try sealer!.seal(message.encoded()) }

    mutating func messages(_ bytes: Data) throws -> [CompanionMessage] {
        reader.append(bytes)
        var out: [CompanionMessage] = []
        while let sealed = try reader.readSealedFrame() { out.append(try CompanionMessage.decode(try opener!.open(sealed))) }
        return out
    }
}

@MainActor
final class CompanionSessionTests: XCTestCase {
    private let macID = UUID()
    private var now = Date(timeIntervalSince1970: 1_000)
    /// The app keeps its sessions; so does the test, since a pipe holds its session only weakly.
    private var sessions: [CompanionSession] = []

    private func makeSession(_ pipe: MemoryCompanionPipe, _ delegate: RecordingCompanionDelegate) -> CompanionSession {
        let session = CompanionSession(pipe: pipe, localID: macID, localName: "Test Mac",
                                       clock: { [unowned self] in self.now }, tickInterval: nil)
        session.delegate = delegate
        session.start()
        sessions.append(session)
        return session
    }

    private func connect(secret: Data, candidates: [CompanionSecretCandidate], transport: CompanionTransport = .tcp)
        throws -> (CompanionSession, MemoryCompanionPipe, RecordingCompanionDelegate, FakeCompanionClient) {
        let pipe = MemoryCompanionPipe(transport: transport)
        let delegate = RecordingCompanionDelegate()
        delegate.candidates = candidates
        let session = makeSession(pipe, delegate)
        var client = FakeCompanionClient(secret: secret)
        pipe.feed(client.handshake.encoded())
        let serverHandshake = pipe.takeSent()
        XCTAssertEqual(serverHandshake.count, 52)
        try client.receiveServerHandshake(serverHandshake, macID: macID)
        pipe.feed(try client.frame(.hello(name: "Test phone", platform: "android", version: 1)))
        return (session, pipe, delegate, client)
    }

    func testHandshakeHelloClipAckPing() throws {
        let secret = CompanionBytes.random(count: 32)
        var (session, pipe, delegate, client) = try connect(secret: secret, candidates: [.init(secret: secret, isPending: false)])
        XCTAssertTrue(session.isEstablished)
        XCTAssertEqual(session.peerName, "Test phone")
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.hello(name: "Test Mac", platform: "macos", version: 1)])

        let body = Data("hi".utf8)
        let clip = CompanionClipHeader(id: "c1", kind: .text, mime: "text/plain", size: 2)
        pipe.feed(try client.frame(.clip(clip, body: body)))
        pipe.feed(try client.frame(.clip(clip, body: body)))
        pipe.feed(try client.frame(.ping))
        XCTAssertEqual(delegate.clips.map(\.id), ["c1"], "A duplicate is dropped")
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.ack(id: "c1"), .ack(id: "c1"), .pong], "and still acknowledged")

        try session.send(.clip(CompanionClipHeader(id: "m1", kind: .text, mime: "text/plain", size: 1), body: Data("x".utf8)))
        pipe.feed(try client.frame(.ack(id: "m1")))
        XCTAssertEqual(delegate.acks, ["m1"])
        XCTAssertEqual(try client.messages(pipe.takeSent()).count, 1)
        session.close(reason: "test")
    }

    func testPendingSecretIsTriedAfterStoredOne() throws {
        let stale = CompanionBytes.random(count: 32)
        let pending = CompanionBytes.random(count: 32)
        let (session, _, delegate, _) = try connect(secret: pending, candidates: [
            .init(secret: stale, isPending: false), .init(secret: pending, isPending: true),
        ])
        XCTAssertTrue(session.isEstablished)
        XCTAssertEqual(delegate.established?.isPending, true)
        session.close(reason: "test")
    }

    func testUnknownClientIsDisconnected() {
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        _ = makeSession(pipe, delegate)
        pipe.feed(CompanionHandshake.random(deviceID: UUID()).encoded())
        XCTAssertTrue(pipe.sent.isEmpty)
        XCTAssertTrue(pipe.closed)
        XCTAssertTrue(delegate.closed)
    }

    func testWrongSecretCloses() throws {
        let (session, pipe, delegate, _) = try connect(secret: CompanionBytes.random(count: 32),
                                                       candidates: [.init(secret: CompanionBytes.random(count: 32), isPending: false)])
        XCTAssertFalse(session.isEstablished)
        XCTAssertTrue(pipe.closed && delegate.closed)
    }

    func testFirstFrameMustBeHello() throws {
        let secret = CompanionBytes.random(count: 32)
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        delegate.candidates = [.init(secret: secret, isPending: false)]
        _ = makeSession(pipe, delegate)
        var client = FakeCompanionClient(secret: secret)
        pipe.feed(client.handshake.encoded())
        try client.receiveServerHandshake(pipe.takeSent(), macID: macID)
        pipe.feed(try client.frame(.ping))
        XCTAssertTrue(pipe.closed)
    }

    func testOversizedBluetoothClipIsNotAcked() throws {
        let secret = CompanionBytes.random(count: 32)
        var (session, pipe, delegate, client) = try connect(secret: secret, candidates: [.init(secret: secret, isPending: false)], transport: .bluetooth)
        _ = pipe.takeSent()
        let big = Data(count: CompanionProtocol.maxClipBluetooth + 1)
        pipe.feed(try client.frame(.clip(CompanionClipHeader(id: "big", kind: .file, mime: "application/octet-stream", name: "b", size: big.count), body: big)), chunk: 4096)
        XCTAssertTrue(delegate.clips.isEmpty)
        XCTAssertTrue(pipe.sent.isEmpty)
        XCTAssertTrue(session.isEstablished)
        session.close(reason: "test")
    }

    func testUnpairForgetsAndCloses() throws {
        let secret = CompanionBytes.random(count: 32)
        var (_, pipe, delegate, client) = try connect(secret: secret, candidates: [.init(secret: secret, isPending: false)])
        pipe.feed(try client.frame(.unpair))
        XCTAssertTrue(delegate.unpaired)
        XCTAssertTrue(pipe.closed && delegate.closed)
    }

    func testPingsWhenIdleAndClosesAfterSilence() throws {
        let secret = CompanionBytes.random(count: 32)
        var (session, pipe, delegate, client) = try connect(secret: secret, candidates: [.init(secret: secret, isPending: false)])
        XCTAssertEqual(try client.messages(pipe.takeSent()).count, 1, "The Mac's hello")
        now += 14
        session.tick()
        XCTAssertTrue(pipe.sent.isEmpty, "No ping before 15 s on TCP")
        now += 1
        session.tick()
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.ping])
        now += 45
        session.tick()
        XCTAssertTrue(pipe.closed && delegate.closed, "Closed after 60 s without receiving anything")
    }

    func testHandshakeDeadlineClosesAfter15Seconds() {
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        let session = makeSession(pipe, delegate)
        now += 14
        session.tick()
        XCTAssertFalse(pipe.closed)
        now += 1
        session.tick()
        XCTAssertTrue(pipe.closed && delegate.closed)
    }

    func testOversizedHelloFrameIsRefusedBeforeBuffering() throws {
        let secret = CompanionBytes.random(count: 32)
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        delegate.candidates = [.init(secret: secret, isPending: false)]
        _ = makeSession(pipe, delegate)
        let client = FakeCompanionClient(secret: secret)
        pipe.feed(client.handshake.encoded())
        _ = pipe.takeSent()
        pipe.feed(CompanionBytes.bigEndian(UInt32(CompanionProtocol.maxHelloSealedLength + 1)), chunk: 4)
        XCTAssertTrue(pipe.closed && delegate.closed)
    }

    func testRefusedEstablishmentNeverSendsServerHello() throws {
        let secret = CompanionBytes.random(count: 32)
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        delegate.candidates = [.init(secret: secret, isPending: true)]
        delegate.acceptEstablishment = false
        let session = makeSession(pipe, delegate)
        var client = FakeCompanionClient(secret: secret)
        pipe.feed(client.handshake.encoded())
        try client.receiveServerHandshake(pipe.takeSent(), macID: macID)
        pipe.feed(try client.frame(.hello(name: "Test phone", platform: "android", version: 1)))
        XCTAssertTrue(pipe.sent.isEmpty, "Server must not send hello when establishment is refused")
        XCTAssertTrue(pipe.closed && session.isClosed && delegate.closed)
    }

    func testUnknownClientNotifiesDelegate() {
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        let stranger = UUID()
        _ = makeSession(pipe, delegate)
        pipe.feed(CompanionHandshake.random(deviceID: stranger).encoded())
        XCTAssertEqual(delegate.refusedClients, [stranger])
        XCTAssertTrue(pipe.sent.isEmpty && pipe.closed)
    }

    /// Replays the exact shared test-vector transcript from `t1llo/frog-connect/protocol/test-vectors.json`
    /// byte for byte, proving normal Frog speaks the identical wire protocol as Frog Companion on Android.
    func testMatchesSharedAndroidProtocolTranscript() throws {
        let serverID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        let pipe = MemoryCompanionPipe()
        let delegate = RecordingCompanionDelegate()
        delegate.candidates = [.init(secret: CompanionVector.secret, isPending: false)]
        let session = CompanionSession(pipe: pipe, localID: serverID, localName: "Test Mac",
                                       clock: { [unowned self] in self.now },
                                       randomNonce: { CompanionVector.serverNonce },
                                       tickInterval: nil)
        session.delegate = delegate
        session.start()
        sessions.append(session)

        let clientHandshake = try XCTUnwrap(CompanionBytes.data(hex: "46524731000000000000400080000000000000c1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        let expectedServerHandshake = "4652473100000000000040008000000000000001bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        pipe.feed(clientHandshake, chunk: 13)
        XCTAssertEqual(CompanionBytes.hex(pipe.takeSent()), expectedServerHandshake)

        let phoneHello = try XCTUnwrap(CompanionBytes.data(hex: "00000059a19c536a891251aad8d438e524c1a6c551fd07781c17f07f8d71b3d71e70eed2869b16e32e62ff51c1ccb7d319916faad045721e8894f8942411baa39e6056de6542d0d877c96438390d90848c9fd2761a9a35f74c16ae0e95"))
        let expectedMacHello = "000000559c1cc4d9146a3db41fe870de1c5cb539eb772c512b2a6b6ac760de66e07b46856bbaa0b85ac5d066fda33490fa16cebb9ef0a2570077e16dc91dd26ef482bb89c01066cb01ea3421930c5e67375a939befe22134f0"
        pipe.feed(phoneHello, chunk: 17)
        XCTAssertTrue(session.isEstablished)
        XCTAssertEqual(session.peerName, "Test phone")
        XCTAssertEqual(session.peerPlatform, "android")
        XCTAssertEqual(CompanionBytes.hex(pipe.takeSent()), expectedMacHello)

        let phoneTextClip = try XCTUnwrap(CompanionBytes.data(hex: "00000085440234b154d1116a66164ee27c6d2e800b6fefb1151ba40f1c1b0074a52b9661a87346876f8b7e9ff2ad8aafb2be0e7783699d2f077d6dde981f74240b208709274e10e1b0bc5c73d31b9826601056619555d5f20451bc4d903f8d5303e6100b4e36aa0acfdaf27caf73bfd4d14823b5e4f3cc245ce77c7ace475778ea6090ea5f796cfdd4"))
        let expectedMacAck = "0000004e0c33d846e14faa1d86cb1415e964e07a59f3cfc301d88ec9710daccb5c6ccf6a62380dee7816a2bea311da54b4e1c3b2ba6b363af37889982068f5a93a595076c9f059a0817f41f99a63b3528722"
        pipe.feed(phoneTextClip, chunk: 19)
        XCTAssertEqual(delegate.clips.map(\.id), ["00000000-0000-4000-8000-000000000002"])
        XCTAssertEqual(CompanionBytes.hex(pipe.takeSent()), expectedMacAck)

        let fileHeader = CompanionClipHeader(id: "00000000-0000-4000-8000-000000000003", kind: .file,
                                             mime: "application/pdf", name: "Report Q3.pdf", size: 3)
        let expectedMacFile = "00000099bceaf2ba01f837d45f0619eaff2365ef0ca22cabe77e67f8cfef62c8a4650a4c12767239d4f083118aa5a60bd8b8d15eec52de33cc3f870566a12ecc5c1f68437a5da579986de3eb21810643e0fd8bff468b820e66aba11e322562293c3affd5dd9a9e8e3abaa34abad98cf34cf477b36288370685b84e44f2882147a33e7fd7a2e512f872f10d300e99917739fe55637ddb5e51f4e98dfcdf"
        try session.send(.clip(fileHeader, body: Data([1, 2, 3])))
        XCTAssertEqual(CompanionBytes.hex(pipe.takeSent()), expectedMacFile)
        session.close(reason: "test")
    }
}
