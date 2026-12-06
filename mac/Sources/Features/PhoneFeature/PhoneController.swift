import AppKit
public import Foundation
import FrogCore
public import FrogPasteboard
public import Observation
import UniformTypeIdentifiers
import UserNotifications

/// Pairs Android phones running Frog Companion and moves clipboard items and files between them and
/// this Mac over Wi-Fi or Bluetooth (docs/companion-protocol.md). Nothing listens, advertises or asks
/// for a permission until Phone is switched on.
@MainActor
@Observable
public final class PhoneController {
    public enum Connection: Equatable, Sendable {
        case wifi, bluetooth, offline

        public var label: String {
            switch self {
            case .wifi: "Wi-Fi"
            case .bluetooth: "Bluetooth"
            case .offline: "Offline"
            }
        }
    }

    /// The QR code while it is shown, and the phone that paired with it.
    public struct Pairing: Equatable, Sendable {
        public let secret: Data
        public let url: String
        public let expiresAt: Date
        public var pairedPhoneName: String?

        public func isPending(at date: Date = Date()) -> Bool { pairedPhoneName == nil && date < expiresAt }
    }

    public static let pairingLifetime: TimeInterval = 10 * 60
    public static let recentLimit = 20
    public static let textLimit = 1024 * 1024
    private static let outboxLimit = 20
    private static let fileCategory = "frog.phone.file"
    private static let showAction = "show"
    private static let notificationPathKey = "phoneFile"

    public private(set) var phones: [PairedPhone]
    public private(set) var connections: [UUID: Connection] = [:]
    public private(set) var recents: [PhoneRecentItem] = []
    public private(set) var pairing: Pairing?
    public private(set) var bluetooth = PhoneBluetoothAvailability.unknown
    public private(set) var listeningPort: UInt16?
    public var autoSend: Bool

    @ObservationIgnored public let store: PhonePairingStore
    @ObservationIgnored public let macName: String
    @ObservationIgnored private let pasteboard: any PasteboardService
    @ObservationIgnored private let downloads: URL
    @ObservationIgnored private let startsTransports: Bool
    @ObservationIgnored private let postsNotifications: Bool
    @ObservationIgnored private var tcp: PhoneTCPServer?
    @ObservationIgnored private var ble: PhoneBluetoothPeripheral?
    @ObservationIgnored private var sessions: [UUID: CompanionSession] = [:]
    @ObservationIgnored private var outbox: [UUID: [OutboxEntry]] = [:]
    @ObservationIgnored private var receivedIDs: [String] = []
    @ObservationIgnored private var receivedChangeCounts: [Int] = []
    @ObservationIgnored private var pairingExpiry: Task<Void, Never>?
    @ObservationIgnored private var clipboardWatch: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var askedForNotifications = false
    @ObservationIgnored private let log = Log(category: "phone")

    private struct OutboxEntry {
        let clip: PhoneOutgoingClip
        var inFlightOn: UUID?
    }

    public init(store: PhonePairingStore, pasteboard: any PasteboardService, downloads: URL? = nil,
                macName: String = Host.current().localizedName ?? "Mac",
                autoSend: Bool = true, startsTransports: Bool = true, postsNotifications: Bool = false) {
        self.store = store
        self.pasteboard = pasteboard
        self.downloads = downloads ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        self.macName = macName
        self.autoSend = autoSend
        self.startsTransports = startsTransports
        self.postsNotifications = postsNotifications
        self.phones = store.phones
    }

    // MARK: Lifecycle

    public func start() {
        guard !running else { return }
        running = true
        startClipboardWatch()
        guard startsTransports else { return }
        let tcp = PhoneTCPServer(deviceID: store.macID)
        tcp.onPortChange = { [weak self] in self?.listeningPort = $0 }
        tcp.onNewPipe = { [weak self] in self?.accept($0) }
        tcp.start()
        self.tcp = tcp
        let ble = PhoneBluetoothPeripheral()
        ble.onAvailabilityChange = { [weak self] in self?.bluetooth = $0 }
        ble.onNewPipe = { [weak self] in self?.accept($0) }
        ble.start()
        self.ble = ble
    }

    public func stop() {
        guard running else { return }
        running = false
        clipboardWatch?.cancel()
        clipboardWatch = nil
        endPairing()
        for session in Array(sessions.values) { session.close(reason: "Phone turned off") }
        sessions = [:]
        outbox = [:]
        tcp?.stop(); tcp = nil
        ble?.stop(); ble = nil
        listeningPort = nil
        bluetooth = .unknown
        connections = [:]
    }

    private func startClipboardWatch() {
        clipboardWatch?.cancel()
        let stream = pasteboard.changes()
        clipboardWatch = Task { @MainActor [weak self] in
            for await snapshot in stream {
                guard let self, !Task.isCancelled else { return }
                await self.handlePasteboardChange(snapshot)
            }
        }
    }

    // MARK: Status

    public func connection(for phone: PairedPhone) -> Connection { connections[phone.id] ?? .offline }

    public var overall: Connection {
        if connections.values.contains(.wifi) { return .wifi }
        if connections.values.contains(.bluetooth) { return .bluetooth }
        return .offline
    }

    public var statusText: String {
        if phones.isEmpty { return "No phone paired" }
        if overall != .offline { return "Connected" }
        return phones.count == 1 ? "\(phones[0].name) is offline" : "No phone connected"
    }

    // MARK: Pairing

    public func beginPairing() {
        guard running else { return }
        let secret = CompanionBytes.random(count: CompanionProtocol.secretLength)
        let url = CompanionPairingURL(macID: store.macID, macName: macName, secret: secret,
                                      port: listeningPort ?? CompanionProtocol.defaultTCPPort,
                                      hosts: PhoneNetwork.ipv4Addresses()).string
        pairing = Pairing(secret: secret, url: url, expiresAt: Date().addingTimeInterval(Self.pairingLifetime))
        pairingExpiry?.cancel()
        pairingExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.pairingLifetime))
            guard !Task.isCancelled, let self, self.pairing?.secret == secret, self.pairing?.pairedPhoneName == nil else { return }
            self.endPairing()
        }
    }

    /// Hides the QR code and forgets its secret.
    public func endPairing() {
        pairingExpiry?.cancel()
        pairingExpiry = nil
        pairing = nil
    }

    private var pendingSecret: Data? {
        guard let pairing, pairing.isPending() else { return nil }
        return pairing.secret
    }

    public func unpair(_ phone: PairedPhone) {
        for session in Array(sessions.values) where session.peerID == phone.id { session.sendUnpairAndClose() }
        forget(phone.id)
    }

    private func forget(_ id: UUID) {
        do { try store.remove(id) } catch { log.error("Could not forget a phone: \(error.localizedDescription)") }
        outbox[id] = nil
        phones = store.phones
        for session in Array(sessions.values) where session.peerID == id && !session.isClosed { session.close(reason: "forgotten") }
        refreshConnections()
    }

    // MARK: Sessions

    /// Takes a new connection from a transport, or from a test.
    public func accept(_ pipe: any CompanionPipe) {
        guard running else { pipe.close(); return }
        let session = CompanionSession(pipe: pipe, localID: store.macID, localName: macName)
        session.delegate = self
        sessions[session.id] = session
        session.start()
    }

    private func refreshConnections() {
        var result: [UUID: Connection] = [:]
        for session in sessions.values where session.isEstablished {
            guard let peer = session.peerID else { continue }
            if session.transport == .tcp { result[peer] = .wifi } else if result[peer] == nil { result[peer] = .bluetooth }
        }
        if result != connections { connections = result }
    }

    /// Wi-Fi before Bluetooth.
    private func bestSession(for phoneID: UUID) -> CompanionSession? {
        let live = sessions.values.filter { $0.isEstablished && $0.peerID == phoneID }
        return live.first { $0.transport == .tcp } ?? live.first
    }

    // MARK: Sending

    func handlePasteboardChange(_ snapshot: PasteboardSnapshot) async {
        guard running, autoSend else { return }
        // Never echo back a clip we just received from the phone.
        if receivedChangeCounts.contains(snapshot.changeCount) { return }
        // Never send secrets, redacted copies, or Finder files automatically (protocol §8).
        guard snapshot.isStorable, snapshot.kind != .files else { return }
        if let clip = await Self.outgoingClip(from: snapshot) {
            dispatch(clip)
        }
    }

    /// Sends what is on the clipboard now: files copied in Finder, or text or image.
    @discardableResult
    public func sendClipboard() async -> String {
        guard let snapshot = await pasteboard.read() else {
            return "Nothing on the clipboard to send."
        }
        if snapshot.flags.isSecret || snapshot.kind == .redacted {
            return "Frog does not send passwords and keys."
        }
        if snapshot.kind == .files, !snapshot.fileURLs.isEmpty {
            return sendFiles(snapshot.fileURLs)
        }
        guard let clip = await Self.outgoingClip(from: snapshot) else {
            return "Nothing on the clipboard to send."
        }
        return dispatch(clip) ? "Sent to your phone." : "No phone is connected."
    }

    /// Sends text, as the phone would get a copy of it. Passwords and keys are refused.
    @discardableResult
    public func send(text: String) -> String {
        guard !text.isEmpty else { return "Nothing to send." }
        guard text.utf8.count <= Self.textLimit else { return "Text up to 1 MB can be sent; send a longer one as a file." }
        guard SecretText.detect(text) == nil else { return "Frog does not send passwords and keys." }
        let data = Data(text.utf8)
        let clip = PhoneOutgoingClip(kind: .text, mime: "text/plain", size: data.count, payload: .data(data),
                                     title: PhoneRecentItem.title(kind: .text, name: nil, text: text))
        return dispatch(clip) ? "Sent to your phone." : "No phone is connected."
    }

    /// Sends files, one clip each; folders and files over 200 MB are left out.
    @discardableResult
    public func sendFiles(_ urls: [URL]) -> String {
        let clips = urls.compactMap(PhoneOutgoingClip.file)
        guard !clips.isEmpty else { return "Choose files up to 200 MB; folders are not sent." }
        var reached = false
        for clip in clips { reached = dispatch(clip) || reached }
        let noun = clips.count == 1 ? "1 file" : "\(clips.count) files"
        return reached ? "Sending \(noun) to your phone." : "No phone is connected."
    }

    @concurrent
    private static func outgoingClip(from snapshot: PasteboardSnapshot) async -> PhoneOutgoingClip? {
        switch snapshot.kind {
        case .text, .richText, .link:
            guard let text = snapshot.text ?? snapshot.urls.first?.absoluteString, !text.isEmpty else { return nil }
            guard SecretText.detect(text) == nil else { return nil }
            let data = Data(text.utf8)
            guard data.count <= CompanionProtocol.maxClipTCP else { return nil }
            return PhoneOutgoingClip(kind: .text, mime: "text/plain", size: data.count, payload: .data(data),
                                     title: PhoneRecentItem.title(kind: .text, name: nil, text: text))
        case .image:
            let png: Data?
            if let existing = snapshot.png {
                png = existing
            } else if let tiff = snapshot.tiff,
                      let rep = NSBitmapImageRep(data: tiff) {
                png = rep.representation(using: .png, properties: [:])
            } else {
                png = nil
            }
            guard let png, !png.isEmpty, png.count <= CompanionProtocol.maxClipTCP else { return nil }
            return PhoneOutgoingClip(kind: .image, mime: "image/png", size: png.count, payload: .data(png), title: "Image")
        case .files, .redacted, .other:
            return nil
        }
    }

    /// Queues the clip for each connected phone and sends it. False when no phone is connected.
    @discardableResult
    private func dispatch(_ clip: PhoneOutgoingClip) -> Bool {
        guard running else { return false }
        var reached = false
        for phone in store.phones where bestSession(for: phone.id) != nil {
            reached = true
            var entries = outbox[phone.id, default: []]
            entries.append(OutboxEntry(clip: clip, inFlightOn: nil))
            if entries.count > Self.outboxLimit { entries.removeFirst(entries.count - Self.outboxLimit) }
            outbox[phone.id] = entries
        }
        insertRecent(PhoneRecentItem(id: clip.id, direction: .sent, kind: clip.kind, title: clip.title, peerName: sentPeerLabel(),
                                     date: Date(), status: reached ? .sending : .notDelivered, fileURL: clip.fileURL, size: clip.size))
        for phone in store.phones { flush(phone.id) }
        return reached
    }

    private func sentPeerLabel() -> String {
        let connected = store.phones.filter { bestSession(for: $0.id) != nil }
        switch connected.count {
        case 0: return store.phones.count == 1 ? store.phones[0].name : "your phone"
        case 1: return connected[0].name
        default: return "\(connected.count) phones"
        }
    }

    /// Sends every queued clip that is not in flight and fits the current link.
    private func flush(_ phoneID: UUID) {
        guard let session = bestSession(for: phoneID), var entries = outbox[phoneID] else { return }
        var failed = Set<String>()
        for index in entries.indices where entries[index].inFlightOn == nil {
            let clip = entries[index].clip
            guard clip.size <= session.transport.maxClipSize else { continue }
            do {
                let body = try clip.loadBody()
                guard body.count == clip.size else { throw CocoaError(.fileReadCorruptFile) }
                try session.send(.clip(clip.header, body: body))
                entries[index].inFlightOn = session.id
            } catch {
                log.error("Could not send a clip: \(error.localizedDescription)")
                failed.insert(clip.id)
                updateRecent(clip.id) { $0.status = .notDelivered }
            }
        }
        outbox[phoneID] = entries.filter { !failed.contains($0.clip.id) }
        refreshSentStatuses()
    }

    private func refreshSentStatuses() {
        var waiting = Set<String>(), pending = Set<String>()
        for entries in outbox.values {
            for entry in entries {
                pending.insert(entry.clip.id)
                if entry.inFlightOn == nil, entry.clip.size > CompanionTransport.bluetooth.maxClipSize { waiting.insert(entry.clip.id) }
            }
        }
        for item in recents where item.direction == .sent && (item.status == .sending || item.status == .waitingForWiFi) && pending.contains(item.id) {
            let status: PhoneRecentItem.Status = waiting.contains(item.id) ? .waitingForWiFi : .sending
            if item.status != status { updateRecent(item.id) { $0.status = status } }
        }
    }

    // MARK: Receiving

    private func save(_ header: CompanionClipHeader, body: Data, from session: CompanionSession) async -> CompanionReceiveResult {
        let peer = session.peerName.isEmpty ? "Phone" : session.peerName
        var savedURL: URL?
        var title = PhoneRecentItem.title(kind: header.kind, name: header.name, text: nil)
        switch header.kind {
        case .text:
            guard let text = String(data: body, encoding: .utf8) else { return .failed }
            let isSecret = SecretText.detect(text) != nil
            do {
                // Secrets from the phone go on the clipboard for pasting, never into history or recents.
                let options = isSecret ? WriteOptions(history: .skip, concealed: true) : WriteOptions(history: .record)
                let count = try await pasteboard.write(.text(text), options: options)
                rememberReceivedChangeCount(count)
            } catch {
                log.error("Could not write received text to clipboard: \(error.localizedDescription)")
                return .failed
            }
            title = isSecret ? "Hidden text" : PhoneRecentItem.title(kind: .text, name: nil, text: text)
        case .image:
            let (png, tiff) = await Self.prepareReceivedImage(body, mime: header.mime)
            guard png != nil || tiff != nil else { return .failed }
            do {
                let count = try await pasteboard.write(.image(png: png, tiff: tiff), options: WriteOptions(history: .record))
                rememberReceivedChangeCount(count)
            } catch {
                log.error("Could not write received image to clipboard: \(error.localizedDescription)")
                return .failed
            }
        case .file:
            do {
                let url = try await Self.saveFile(body, suggestedName: header.name, in: downloads)
                savedURL = url
                title = url.lastPathComponent
                notifyFileSaved(url, from: peer)
            } catch {
                log.error("Could not save a received file: \(error.localizedDescription)")
                return .failed
            }
        }
        insertRecent(PhoneRecentItem(id: header.id, direction: .received, kind: header.kind, title: title, peerName: peer,
                                     date: Date(), status: .received, fileURL: savedURL, size: body.count))
        return .stored
    }

    private func rememberReceivedChangeCount(_ count: Int) {
        receivedChangeCounts.append(count)
        if receivedChangeCounts.count > 32 {
            receivedChangeCounts.removeFirst(receivedChangeCounts.count - 32)
        }
    }

    @concurrent
    private static func prepareReceivedImage(_ body: Data, mime: String) async -> (png: Data?, tiff: Data?) {
        let lower = mime.lowercased()
        let rep = NSBitmapImageRep(data: body)
        let png: Data? = lower == "image/png" ? body : rep?.representation(using: .png, properties: [:])
        let tiff: Data? = rep?.tiffRepresentation
        return (png, tiff)
    }

    @concurrent
    private static func saveFile(_ data: Data, suggestedName: String?, in folder: URL) async throws -> URL {
        try CompanionFileSaver.save(data, suggestedName: suggestedName, in: folder)
    }

    private func notifyFileSaved(_ url: URL, from phoneName: String) {
        guard postsNotifications else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "Received from \(phoneName)"
        content.body = "Saved \u{201C}\(url.lastPathComponent)\u{201D} to \(url.deletingLastPathComponent().lastPathComponent)."
        content.categoryIdentifier = Self.fileCategory
        content.userInfo = [Self.notificationPathKey: url.path]
        let request = UNNotificationRequest(identifier: "phone." + UUID().uuidString, content: content, trigger: nil)
        let ask = !askedForNotifications
        askedForNotifications = true
        Task {
            if ask { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
            try? await center.add(request)
        }
    }

    // MARK: Recents

    private func insertRecent(_ item: PhoneRecentItem) {
        recents = Array(([item] + recents.filter { $0.id != item.id }).prefix(Self.recentLimit))
    }

    private func updateRecent(_ id: String, _ change: (inout PhoneRecentItem) -> Void) {
        guard let index = recents.firstIndex(where: { $0.id == id }) else { return }
        change(&recents[index])
    }

    public func clearRecents() { recents = [] }
}

extension PhoneController: CompanionSessionDelegate {
    public func session(_ session: CompanionSession, secretsForClient clientID: UUID) -> [CompanionSecretCandidate] {
        var candidates: [CompanionSecretCandidate] = []
        if let stored = store.secret(for: clientID) { candidates.append(.init(secret: stored, isPending: false)) }
        if let pending = pendingSecret { candidates.append(.init(secret: pending, isPending: true)) }
        return candidates
    }

    public func sessionDidEstablish(_ session: CompanionSession, using candidate: CompanionSecretCandidate) {
        guard let peer = session.peerID else { return }
        let name = session.peerName.isEmpty ? "Android phone" : session.peerName
        if candidate.isPending {
            do {
                try store.save(id: peer, name: name, secret: candidate.secret)
            } catch {
                log.error("Could not store a pairing: \(error.localizedDescription)")
                session.close(reason: "pairing not stored")
                return
            }
            pairing?.pairedPhoneName = name
            pairingExpiry?.cancel()
        } else {
            store.rename(peer, to: name)
        }
        phones = store.phones
        // One session per phone and link: the newest wins.
        for other in Array(sessions.values) where other !== session && other.peerID == peer && other.transport == session.transport {
            other.close(reason: "replaced by a newer connection")
        }
        refreshConnections()
        flush(peer)
    }

    public func session(_ session: CompanionSession, didReceiveClip header: CompanionClipHeader, body: Data) async -> CompanionReceiveResult {
        let key = header.id.lowercased()
        if receivedIDs.contains(key) { return .duplicate }
        let result = await save(header, body: body, from: session)
        if result == .stored {
            receivedIDs.append(key)
            if receivedIDs.count > CompanionProtocol.rememberedClipIDs { receivedIDs.removeFirst() }
        }
        return result
    }

    public func session(_ session: CompanionSession, didReceiveAck clipID: String) {
        guard let peer = session.peerID else { return }
        let id = clipID.lowercased()
        outbox[peer]?.removeAll { $0.clip.id == id }
        updateRecent(id) { if $0.direction == .sent { $0.status = .delivered } }
        refreshSentStatuses()
    }

    public func sessionDidReceiveUnpair(_ session: CompanionSession) {
        guard let peer = session.peerID else { return }
        forget(peer)
    }

    public func sessionDidClose(_ session: CompanionSession) {
        sessions[session.id] = nil
        guard let peer = session.peerID else { return }
        if var entries = outbox[peer] {
            for index in entries.indices where entries[index].inFlightOn == session.id { entries[index].inFlightOn = nil }
            outbox[peer] = entries
        }
        refreshConnections()
        flush(peer)
        refreshSentStatuses()
    }
}

/// A clip ready to send. Files stay on disk until a session sends them.
struct PhoneOutgoingClip: Identifiable, Sendable {
    enum Payload: Sendable {
        case data(Data)
        case file(URL)
    }

    let id = UUID().companionString
    let kind: CompanionClipKind
    let mime: String
    let name: String?
    let size: Int
    let payload: Payload
    let title: String

    var header: CompanionClipHeader { CompanionClipHeader(id: id, kind: kind, mime: mime, name: name, size: size) }
    var fileURL: URL? { if case .file(let url) = payload { url } else { nil } }

    func loadBody() throws -> Data {
        switch payload {
        case .data(let data): data
        case .file(let url): try Data(contentsOf: url, options: .mappedIfSafe)
        }
    }

    init(kind: CompanionClipKind, mime: String, name: String? = nil, size: Int, payload: Payload, title: String) {
        self.kind = kind; self.mime = mime; self.name = name; self.size = size; self.payload = payload; self.title = title
    }

    /// A regular file up to the Wi-Fi limit; nil for folders, packages and larger files.
    static func file(_ url: URL) -> PhoneOutgoingClip? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= CompanionProtocol.maxClipTCP else { return nil }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return PhoneOutgoingClip(kind: .file, mime: mime, name: url.lastPathComponent, size: size, payload: .file(url),
                                 title: url.lastPathComponent)
    }
}
