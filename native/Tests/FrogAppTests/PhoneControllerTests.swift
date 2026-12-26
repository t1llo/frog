import AppKit
import CoreBluetooth
import FrogCore
import Network
import XCTest
@testable import FrogApp

/// A pipe the test drives: what Frog sends is collected, the test feeds the phone's bytes.
@MainActor
private final class TestPipe: CompanionPipe {
    let transport: CompanionTransport
    let label = "test"
    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var sent = Data()
    var closed = false
    init(_ transport: CompanionTransport = .tcp) { self.transport = transport }
    func start() {}
    func send(_ data: Data) { sent.append(data) }
    func close() { closed = true; onClose?() }
    func feed(_ data: Data) { onReceive?(data) }
    func takeSent() -> Data { defer { sent = Data() }; return sent }
}

/// The phone's side, from docs/companion-protocol.md.
private struct TestPhone {
    var id = UUID()
    let secret: Data
    let nonce = CompanionBytes.random(count: 32)
    var sealer: CompanionFrameSealer?
    var opener: CompanionFrameOpener?
    var reader = CompanionFrameReader()

    @MainActor mutating func connect(_ pipe: TestPipe) throws {
        pipe.feed(CompanionHandshake(deviceID: id, nonce: nonce).encoded())
        reader.append(pipe.takeSent())
        let server = try XCTUnwrap(try reader.readHandshake())
        let keys = CompanionKeys.derive(secret: secret, clientNonce: nonce, serverNonce: server.nonce)
        sealer = CompanionFrameSealer(key: keys.clientToServer)
        opener = CompanionFrameOpener(key: keys.serverToClient)
        pipe.feed(try frame(.hello(name: "Test phone", platform: "android", version: 1)))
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
final class PhoneControllerTests: XCTestCase {
    private var directory: URL!
    private var pasteboard: NSPasteboard!
    private var history: ClipboardHistoryStore!
    private var phone: PhoneController!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("frog-phone-\(UUID().uuidString)", isDirectory: true)
        pasteboard = NSPasteboard.withUniqueName()
        history = ClipboardHistoryStore(pasteboard: pasteboard, gate: ClipboardHistoryCaptureGate())
        let store = PhonePairingStore(fileURL: PhonePairingStore.defaultFile(in: directory), secrets: InMemoryPhoneSecretStore())
        phone = PhoneController(store: store, clipboard: history, downloads: directory.appendingPathComponent("Downloads"),
                                macName: "Test Mac", startsTransports: false)
        phone.start()
    }

    override func tearDown() async throws {
        phone.stop()
        history.configure(enabled: false)
        history.configure(forwardingCopies: false)
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Pairs a phone with the QR code's secret and returns it connected.
    private func pairedPhone() throws -> (TestPhone, TestPipe) {
        phone.beginPairing()
        let url = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(phone.pairing?.url)))
        XCTAssertEqual(url.macID, phone.store.macID)
        XCTAssertEqual(url.macName, "Test Mac")
        let pipe = TestPipe()
        phone.accept(pipe)
        var client = TestPhone(secret: url.secret)
        try client.connect(pipe)
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.hello(name: "Test Mac", platform: "macos", version: 1)])
        return (client, pipe)
    }

    func testPairingStoresThePhoneAndShowsSuccess() throws {
        _ = try pairedPhone()
        XCTAssertEqual(phone.phones.map(\.name), ["Test phone"])
        XCTAssertEqual(phone.pairing?.pairedPhoneName, "Test phone")
        XCTAssertEqual(phone.overall, .wifi)
        XCTAssertEqual(phone.statusText, "Connected")
    }

    func testUnknownPhoneIsRefusedWithoutAPairingCode() throws {
        let pipe = TestPipe()
        phone.accept(pipe)
        pipe.feed(CompanionHandshake.random(deviceID: UUID()).encoded())
        XCTAssertTrue(pipe.closed)
        XCTAssertTrue(phone.phones.isEmpty)
    }

    func testReceivedTextGoesOnTheClipboardAndIsNotSentBack() async throws {
        var (client, pipe) = try pairedPhone()
        history.configure(enabled: true, automaticallyPoll: false)
        history.configure(forwardingCopies: true, automaticallyPoll: false)
        var forwarded: [ClipboardCopy] = []
        history.onCopy = { forwarded.append($0) }

        let body = Data("Fixture from the phone".utf8)
        pipe.feed(try client.frame(.clip(CompanionClipHeader(id: "clip-1", kind: .text, mime: "text/plain", size: body.count), body: body)))
        XCTAssertEqual(pasteboard.string(forType: .string), "Fixture from the phone")
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.ack(id: "clip-1")])
        XCTAssertEqual(history.entries.first?.text, "Fixture from the phone", "Received text joins the history")
        await history.poll()
        XCTAssertTrue(forwarded.isEmpty, "Frog's own write is not a new copy")
        XCTAssertEqual(phone.recents.first?.direction, .received)
    }

    func testReceivedFileIsSavedToDownloads() throws {
        var (client, pipe) = try pairedPhone()
        let body = Data([1, 2, 3])
        pipe.feed(try client.frame(.clip(CompanionClipHeader(id: "file-1", kind: .file, mime: "application/octet-stream", name: "../notes.bin", size: 3), body: body)))
        let saved = directory.appendingPathComponent("Downloads/-notes.bin")
        XCTAssertEqual(try Data(contentsOf: saved), body)
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.ack(id: "file-1")])
        XCTAssertEqual(phone.recents.first?.fileURL?.lastPathComponent, "-notes.bin")
    }

    func testCopiesGoToTheConnectedPhoneUntilAcknowledged() throws {
        var (client, pipe) = try pairedPhone()
        phone.clipboardDidCopy(.text("Fixture copy"))
        let messages = try client.messages(pipe.takeSent())
        guard case let .clip(header, body)? = messages.first else { return XCTFail("Expected a clip, got \(messages)") }
        XCTAssertEqual(String(data: body, encoding: .utf8), "Fixture copy")
        XCTAssertEqual(phone.recents.first?.status, .sending)
        pipe.feed(try client.frame(.ack(id: header.id)))
        XCTAssertEqual(phone.recents.first?.status, .delivered)

        phone.autoSend = false
        phone.clipboardDidCopy(.text("Not sent"))
        XCTAssertTrue(pipe.sent.isEmpty, "Auto-send off sends nothing")
    }

    func testUnacknowledgedClipIsSentAgainOnReconnect() throws {
        var (client, pipe) = try pairedPhone()
        phone.clipboardDidCopy(.text("Fixture again"))
        _ = try client.messages(pipe.takeSent())
        pipe.close()
        XCTAssertEqual(phone.overall, .offline)

        let second = TestPipe()
        phone.accept(second)
        // The same phone comes back with the secret it stored.
        var again = TestPhone(id: client.id, secret: client.secret)
        try again.connect(second)
        let messages = try again.messages(second.takeSent())
        XCTAssertEqual(messages.count, 2, "Its hello, then the clip again: \(messages)")
        guard case let .clip(_, body)? = messages.last else { return XCTFail("Expected the clip again") }
        XCTAssertEqual(String(data: body, encoding: .utf8), "Fixture again")
    }

    func testLargeClipWaitsForWiFiOnBluetooth() throws {
        phone.beginPairing()
        let url = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(phone.pairing?.url)))
        let pipe = TestPipe(.bluetooth)
        phone.accept(pipe)
        var client = TestPhone(secret: url.secret)
        try client.connect(pipe)
        _ = try client.messages(pipe.takeSent())
        XCTAssertEqual(phone.overall, .bluetooth)
        phone.clipboardDidCopy(.image(Data(count: CompanionProtocol.maxClipBluetooth + 1)))
        XCTAssertTrue(try client.messages(pipe.takeSent()).isEmpty)
        XCTAssertEqual(phone.recents.first?.status, .waitingForWiFi)
    }

    func testSentTextReachesThePhoneButPasswordsDoNot() throws {
        var (client, pipe) = try pairedPhone()
        XCTAssertEqual(phone.send(text: "Fixture note"), "Sent to your phone.")
        guard case let .clip(_, body)? = try client.messages(pipe.takeSent()).first else { return XCTFail("Expected a clip") }
        XCTAssertEqual(String(data: body, encoding: .utf8), "Fixture note")

        XCTAssertEqual(phone.send(text: "Tr0ub4dor&3"), "Frog does not send passwords and keys.")
        XCTAssertTrue(pipe.sent.isEmpty)
    }

    func testUnpairTellsThePhoneAndForgetsIt() throws {
        var (client, pipe) = try pairedPhone()
        phone.unpair(try XCTUnwrap(phone.phones.first))
        XCTAssertEqual(try client.messages(pipe.takeSent()), [.unpair])
        XCTAssertTrue(pipe.closed)
        XCTAssertTrue(phone.phones.isEmpty)
    }

    func testOnePairingCodePairsOnlyOnePhoneAndRejectsCancelledCodeWithoutHello() throws {
        phone.beginPairing()
        let url = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(phone.pairing?.url)))
        XCTAssertTrue(phone.store.macIDPersisted, "Mac ID is saved to disk before the QR code is shown")

        // Two phones complete their cleartext handshakes while the code is still shown.
        let firstPipe = TestPipe(), secondPipe = TestPipe()
        phone.accept(firstPipe)
        phone.accept(secondPipe)
        var first = TestPhone(secret: url.secret), second = TestPhone(secret: url.secret)
        firstPipe.feed(CompanionHandshake(deviceID: first.id, nonce: first.nonce).encoded())
        secondPipe.feed(CompanionHandshake(deviceID: second.id, nonce: second.nonce).encoded())
        first.reader.append(firstPipe.takeSent())
        second.reader.append(secondPipe.takeSent())
        let server1 = try XCTUnwrap(try first.reader.readHandshake())
        let server2 = try XCTUnwrap(try second.reader.readHandshake())
        let keys1 = CompanionKeys.derive(secret: url.secret, clientNonce: first.nonce, serverNonce: server1.nonce)
        let keys2 = CompanionKeys.derive(secret: url.secret, clientNonce: second.nonce, serverNonce: server2.nonce)
        first.sealer = CompanionFrameSealer(key: keys1.clientToServer); first.opener = CompanionFrameOpener(key: keys1.serverToClient)
        second.sealer = CompanionFrameSealer(key: keys2.clientToServer); second.opener = CompanionFrameOpener(key: keys2.serverToClient)

        // The first phone finishes hello and pairs; the second finishes afterwards and gets no hello.
        firstPipe.feed(try first.frame(.hello(name: "First phone", platform: "android", version: 1)))
        XCTAssertEqual(try first.messages(firstPipe.takeSent()), [.hello(name: "Test Mac", platform: "macos", version: 1)])
        secondPipe.feed(try second.frame(.hello(name: "Second phone", platform: "android", version: 1)))
        XCTAssertTrue(secondPipe.sent.isEmpty, "Second phone must not receive Mac hello after code was used")
        XCTAssertTrue(secondPipe.closed)
        XCTAssertEqual(phone.phones.map(\.name), ["First phone"])

        // Cancel a new code after handshake: a late hello is closed without sending Mac's hello.
        phone.beginPairing()
        let cancelledURL = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(phone.pairing?.url)))
        let latePipe = TestPipe()
        phone.accept(latePipe)
        var late = TestPhone(secret: cancelledURL.secret)
        latePipe.feed(CompanionHandshake(deviceID: late.id, nonce: late.nonce).encoded())
        late.reader.append(latePipe.takeSent())
        let server3 = try XCTUnwrap(try late.reader.readHandshake())
        let keys3 = CompanionKeys.derive(secret: cancelledURL.secret, clientNonce: late.nonce, serverNonce: server3.nonce)
        late.sealer = CompanionFrameSealer(key: keys3.clientToServer); late.opener = CompanionFrameOpener(key: keys3.serverToClient)
        phone.endPairing()
        latePipe.feed(try late.frame(.hello(name: "Late phone", platform: "android", version: 1)))
        XCTAssertTrue(latePipe.sent.isEmpty, "Cancelled pairing must never send hello")
        XCTAssertTrue(latePipe.closed)
        XCTAssertEqual(phone.phones.map(\.name), ["First phone"])
    }

    func testPendingConnectionCapClosesExcessUnauthenticatedPipes() {
        let pipes = (0...CompanionProtocol.maxPendingConnections).map { _ in TestPipe() }
        for pipe in pipes { phone.accept(pipe) }
        for pipe in pipes.dropLast() { XCTAssertFalse(pipe.closed) }
        XCTAssertTrue(pipes.last?.closed == true, "Excess pending connection must be refused")
    }

    func testPairingURLRefreshesWhenPortOrNetworkChanges() throws {
        var hosts = ["192.0.2.10"]
        let store = PhonePairingStore(fileURL: PhonePairingStore.defaultFile(in: directory.appendingPathComponent("refresh")),
                                      secrets: InMemoryPhoneSecretStore())
        let controller = PhoneController(store: store, clipboard: history, downloads: directory.appendingPathComponent("Downloads"),
                                         macName: "Test Mac", startsTransports: false, ipv4Addresses: { hosts })
        controller.start()
        defer { controller.stop() }
        controller.beginPairing()
        let initial = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(controller.pairing?.url)))
        XCTAssertEqual(initial.port, CompanionProtocol.defaultTCPPort)
        XCTAssertEqual(initial.hosts, ["192.0.2.10"])

        controller.updateListeningPort(54321)
        hosts = ["198.51.100.7"]
        controller.refreshPairingURL()
        let updated = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(controller.pairing?.url)))
        XCTAssertEqual(updated.secret, initial.secret, "Secret stays stable while URL refreshes")
        XCTAssertEqual(updated.port, 54321)
        XCTAssertEqual(updated.hosts, ["198.51.100.7"])
    }

    func testBluetoothRadioResetDropsPublishedService() {
        XCTAssertEqual(PhoneBluetoothPeripheral.RadioChange(.poweredOn), .init(availability: .on, dropsService: false))
        XCTAssertEqual(PhoneBluetoothPeripheral.RadioChange(.poweredOff), .init(availability: .off, dropsService: true))
        XCTAssertEqual(PhoneBluetoothPeripheral.RadioChange(.unauthorized), .init(availability: .unauthorized, dropsService: true))
        XCTAssertEqual(PhoneBluetoothPeripheral.RadioChange(.unsupported), .init(availability: .unsupported, dropsService: true))
        XCTAssertEqual(PhoneBluetoothPeripheral.RadioChange(.resetting), .init(availability: .unknown, dropsService: true))
    }

    /// Real local TCP loopback with `PhoneTCPServer` and `NWConnection`, exercising the exact wire sequence
    /// Frog Companion on Android uses: pair handshake -> hello -> clip -> ack -> ping -> pong -> unpair.
    func testLiveTCPLoopbackWithAndroidWireProtocol() async throws {
        let server = PhoneTCPServer(deviceID: phone.store.macID, port: 0, advertise: false, loopbackOnly: true)
        var boundPort: UInt16?
        let ready = expectation(description: "TCP server listening")
        server.onPortChange = { port in
            if let port, boundPort == nil { boundPort = port; ready.fulfill() }
        }
        server.onNewPipe = { [weak self] pipe in self?.phone.accept(pipe) }
        server.start()
        defer { server.stop() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(boundPort)

        phone.beginPairing()
        let url = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(phone.pairing?.url)))
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let connected = expectation(description: "TCP client connected")
        connection.stateUpdateHandler = { state in
            if case .ready = state { connected.fulfill() }
        }
        connection.start(queue: .global(qos: .userInitiated))
        await fulfillment(of: [connected], timeout: 5)

        func sendBytes(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                })
            }
        }
        func readChunk() async throws -> Data {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, error in
                    if let error { cont.resume(throwing: error) }
                    else { cont.resume(returning: data ?? Data()) }
                }
            }
        }

        let clientID = UUID()
        let clientNonce = CompanionBytes.random(count: 32)
        try await sendBytes(CompanionHandshake(deviceID: clientID, nonce: clientNonce).encoded())

        var reader = CompanionFrameReader()
        var serverHandshake: CompanionHandshake?
        while serverHandshake == nil {
            reader.append(try await readChunk())
            serverHandshake = try reader.readHandshake()
        }
        let serverHelloHandshake = try XCTUnwrap(serverHandshake)
        XCTAssertEqual(serverHelloHandshake.deviceID, phone.store.macID)

        let keys = CompanionKeys.derive(secret: url.secret, clientNonce: clientNonce, serverNonce: serverHelloHandshake.nonce)
        var sealer = CompanionFrameSealer(key: keys.clientToServer)
        var opener = CompanionFrameOpener(key: keys.serverToClient)
        func nextMessage() async throws -> CompanionMessage {
            while true {
                if let sealed = try reader.readSealedFrame() {
                    return try CompanionMessage.decode(try opener.open(sealed))
                }
                reader.append(try await readChunk())
            }
        }

        // Hello exchange
        try await sendBytes(try sealer.seal(CompanionMessage.hello(name: "Android Loopback", platform: "android", version: 1).encoded()))
        let macHello = try await nextMessage()
        XCTAssertEqual(macHello, .hello(name: "Test Mac", platform: "macos", version: 1))
        XCTAssertEqual(phone.overall, .wifi)

        // Text clip -> clipboard + ack
        let clipBody = Data("Hello from Android over loopback".utf8)
        let clipID = UUID().companionString
        let clip = CompanionClipHeader(id: clipID, kind: .text, mime: "text/plain", size: clipBody.count)
        try await sendBytes(try sealer.seal(CompanionMessage.clip(clip, body: clipBody).encoded()))
        let ack = try await nextMessage()
        XCTAssertEqual(ack, .ack(id: clipID))
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello from Android over loopback")

        // Ping -> pong
        try await sendBytes(try sealer.seal(CompanionMessage.ping.encoded()))
        let pong = try await nextMessage()
        XCTAssertEqual(pong, .pong)

        // Unpair -> Frog forgets phone
        try await sendBytes(try sealer.seal(CompanionMessage.unpair.encoded()))
        for _ in 0..<40 where !phone.phones.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(phone.phones.isEmpty)
        XCTAssertEqual(phone.overall, .offline)
    }
}

/// The Phone plugin: nothing exists while it is off; its actions, run as `frog run` runs them.
@MainActor
final class PhonePluginTests: XCTestCase {
    private var directory: URL!
    private var pasteboard: NSPasteboard!
    private var history: ClipboardHistoryStore!
    private var model: AppModel!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("frog-phone-plugin-\(UUID().uuidString)", isDirectory: true)
        try ConfigurationStore(directory: directory).save(Configuration())
        pasteboard = NSPasteboard.withUniqueName()
        history = ClipboardHistoryStore(pasteboard: pasteboard, gate: ClipboardHistoryCaptureGate())
        model = AppModel(dataDirectory: directory, registerShortcuts: false, complete: { text, _, _, _ in text }, readKey: { _ in nil },
                         writeClipboard: { _ in }, clipboardHistoryStore: history)
        model.start()
        await model.pluginHost.syncAndWait()
    }

    override func tearDown() async throws {
        await model.pluginHost.stopAll()
        model.shutdown()
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }

    private var plugin: PhonePlugin? { model.pluginHost.running["phone"] as? PhonePlugin }

    private func run(_ id: String, _ values: [String: String] = [:], text: String? = nil) async throws -> ActionResult {
        try await model.pluginHost.run(id, ActionInput(values: values, text: text, source: .agent))
    }

    func testSecretLookingFilesAreKnownByNameFolderAndContents() throws {
        let home = directory.appendingPathComponent("home", isDirectory: true)
        for folder in [".ssh", "Library/Keychains", "Documents"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        func file(_ path: String, _ contents: String = "fixture") throws -> URL {
            let url = home.appendingPathComponent(path)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        for path in [".ssh/config", "Library/Keychains/login.keychain-db", "Documents/AuthKey.p8", "Documents/release.jks",
                     "Documents/upload.keystore", "Documents/cert.p12", "Documents/.env", "Documents/tls.key"] {
            XCTAssertTrue(PhoneController.looksSecret(try file(path), home: home), path)
        }
        let block = "-----BEGIN " + "PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC\n-----END " + "PRIVATE KEY-----\n"
        XCTAssertTrue(PhoneController.looksSecret(try file("Documents/backup.txt", block), home: home), "A key inside an ordinary name")
        XCTAssertFalse(PhoneController.looksSecret(try file("Documents/photo-notes.txt", "Holiday photos, day two."), home: home))
        XCTAssertFalse(PhoneController.looksSecret(home.appendingPathComponent("Documents/missing.txt"), home: home))
    }

    func testOffHoldsNothingAndOnSeedsItsTable() async throws {
        try await model.pluginHost.setEnabled("phone", false)
        XCTAssertNil(plugin)
        XCTAssertFalse(history.forwardsCopies)
        do { _ = try await run("phone.status"); XCTFail("Phone is off") } catch ActionError.pluginOff {}

        try await model.pluginHost.setEnabled("phone", true)
        XCTAssertNotNil(plugin?.phone)
        XCTAssertTrue(history.forwardsCopies, "Auto-send is on by default")
        XCTAssertEqual(model.settingsFile.document.value(at: ["phone", "auto-send"]), .bool(true))

        plugin?.setAutoSend(false)
        XCTAssertFalse(history.forwardsCopies)
        XCTAssertEqual(model.settingsFile.document.value(at: ["phone", "auto-send"]), .bool(false))
        XCTAssertEqual(model.configuration.preferences.toolkitSettings.phoneAutoSend, false, "The preferences keep a copy")
        // Reload and Import follow the old key.
        try model.updateToolkit { $0.phoneAutoSend = true }
        PhonePlugin.adoptLegacySettings(model)
        XCTAssertEqual(model.settingsFile.document.value(at: ["phone", "auto-send"]), .bool(true))
        XCTAssertTrue(history.forwardsCopies)
        let stale = try XCTUnwrap(plugin?.phone)

        try await model.pluginHost.setEnabled("phone", false)
        XCTAssertNil(plugin)
        XCTAssertFalse(history.forwardsCopies)
        XCTAssertNil(history.onCopy)
        stale.beginPairing()
        XCTAssertNil(stale.pairing, "A Phone page left open after Phone was turned off pairs nothing")
    }

    func testActions() async throws {
        try await model.pluginHost.setEnabled("phone", true)
        let phone = try XCTUnwrap(plugin?.phone)
        do { let text = try await run("phone.status").text; XCTAssertEqual(text, "No phone paired") }

        let shown = try await run("phone.pair")
        let url = try XCTUnwrap(CompanionPairingURL(string: try XCTUnwrap(phone.pairing?.url)))
        XCTAssertFalse(shown.text.contains(url.string) || shown.json.contains(url.string), "The code's secret is never printed")
        let pipe = TestPipe()
        phone.accept(pipe)
        var client = TestPhone(secret: url.secret)
        try client.connect(pipe)
        _ = try client.messages(pipe.takeSent())

        let status = try await run("phone.status")
        XCTAssertTrue(status.text.hasPrefix("Connected\nTest phone  Wi-Fi  "), status.text)
        XCTAssertTrue(status.json.contains("\"name\" : \"Test phone\""), status.json)

        do { let text = try await run("phone.send", text: "Fixture from stdin").text; XCTAssertEqual(text, "Sent to your phone.") }
        do { let text = try await run("phone.send", ["text": "Fixture option"]).text; XCTAssertEqual(text, "Sent to your phone.") }
        let bodies = try client.messages(pipe.takeSent()).compactMap { message -> String? in
            if case let .clip(_, body) = message { return String(data: body, encoding: .utf8) }
            return nil
        }
        XCTAssertEqual(bodies, ["Fixture from stdin", "Fixture option"])
        do { _ = try await run("phone.send", ["text": "Tr0ub4dor&3"]); XCTFail("A password is refused") } catch ActionError.failed {}
        do { _ = try await run("phone.send", ["file": "relative.txt"]); XCTFail("A relative path is refused") } catch ActionError.invalid {}
        do { _ = try await run("phone.send", ["text": String(repeating: "x", count: PhoneController.textLimit + 1)]); XCTFail("Too long") } catch ActionError.failed {}

        // Files an agent asks to send: keys and secrets stay, an ordinary file goes.
        let token = "gh" + "p_" + String(repeating: "aB3x", count: 9)
        let files: [(String, String)] = [("server.pem", "fixture"), (".env.local", "fixture"), ("notes.txt", "Shopping list\nGITHUB_TOKEN=\(token)\n"),
                                         ("readme.txt", "An ordinary fixture file.")]
        for (name, contents) in files { try contents.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        for name in ["server.pem", ".env.local", "notes.txt"] {
            do { _ = try await run("phone.send", ["file": directory.appendingPathComponent(name).path]); XCTFail(name) } catch ActionError.failed {}
        }
        do { let text = try await run("phone.send", ["file": directory.appendingPathComponent("readme.txt").path]).text; XCTAssertEqual(text, "Sending 1 file to your phone.") }

        do { _ = try await run("phone.unpair", ["phone": "Other phone"]); XCTFail("Unknown phone") } catch ActionError.failed {}
        do { let text = try await run("phone.unpair", ["phone": "test phone"]).text; XCTAssertEqual(text, "Unpaired Test phone.") }
        XCTAssertTrue(phone.phones.isEmpty)
    }
}
