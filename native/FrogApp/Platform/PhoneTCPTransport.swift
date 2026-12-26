import FrogCore
import Foundation
import Network
import SystemConfiguration
import os

/// One accepted TCP connection from a phone.
@MainActor
final class PhoneTCPPipe: CompanionPipe {
    let transport = CompanionTransport.tcp
    let label = "tcp"
    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?

    private let connection: NWConnection
    private var closed = false

    init(connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.closeNow()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receiveNext()
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data, !data.isEmpty { self.onReceive?(data) }
                if isComplete || error != nil { self.closeNow() } else if !self.closed { self.receiveNext() }
            }
        }
    }

    func send(_ data: Data) {
        guard !closed else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            MainActor.assumeIsolated { self?.closeNow() }
        })
    }

    /// Ends the stream; what was sent before (such as `unpair`) still goes out, then the connection closes.
    func close() {
        guard !closed else { return }
        closed = true
        let handler = onClose
        onClose = nil
        onReceive = nil
        let connection = self.connection
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
        handler?()
    }

    private func closeNow() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        let handler = onClose
        onClose = nil
        onReceive = nil
        handler?()
    }
}

/// Listens on TCP 47321, or any free port when that one is taken, and advertises
/// `_frogcompanion._tcp` with TXT `id=<mac uuid>`. Created only while Phone is on.
@MainActor
final class PhoneTCPServer {
    /// `kDNSServiceErr_PolicyDenied`: macOS Local Network privacy setting is off for Frog.
    private static let policyDenied: Int32 = -65570

    var onNewPipe: ((PhoneTCPPipe) -> Void)?
    /// The bound port, nil while not listening.
    var onPortChange: ((UInt16?) -> Void)?
    var onLocalNetworkDeniedChange: ((Bool) -> Void)?
    var onPortTakenChange: ((Bool) -> Void)?
    /// Called when the Mac's usable network interfaces change (e.g. Wi-Fi reconnects).
    var onNetworkChange: (() -> Void)?

    private(set) var port: UInt16?
    private(set) var localNetworkDenied = false
    private(set) var portTaken = false
    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private let deviceID: UUID
    private let preferredPort: UInt16
    private let advertise: Bool
    private let loopbackOnly: Bool
    private var retryTask: Task<Void, Never>?
    private var stopped = false
    private let log = Logger(subsystem: "frog", category: "phone")

    /// - Parameters:
    ///   - port: the port to try first; 0 means any free port.
    ///   - advertise: publish the Bonjour service (off for loopback tests).
    ///   - loopbackOnly: accept only local connections (for loopback tests).
    init(deviceID: UUID, port: UInt16 = CompanionProtocol.defaultTCPPort, advertise: Bool = true, loopbackOnly: Bool = false) {
        self.deviceID = deviceID
        self.preferredPort = port
        self.advertise = advertise
        self.loopbackOnly = loopbackOnly
    }

    func start() {
        stopped = false
        if !loopbackOnly, pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else { return }
                    self.retryIfFailed()
                    self.onNetworkChange?()
                }
            }
            monitor.start(queue: .main)
            pathMonitor = monitor
        }
        listen(on: NWEndpoint.Port(rawValue: preferredPort) ?? .any)
    }

    func stop() {
        stopped = true
        pathMonitor?.cancel(); pathMonitor = nil
        retryTask?.cancel(); retryTask = nil
        listener?.cancel(); listener = nil
        setPort(nil)
        setLocalNetworkDenied(false)
        setPortTaken(false)
    }

    /// Tries again immediately after a failure, as when a network comes back.
    func retryIfFailed() {
        guard !stopped, listener == nil else { return }
        listen(on: NWEndpoint.Port(rawValue: preferredPort) ?? .any)
    }

    private func listen(on port: NWEndpoint.Port) {
        guard !stopped else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        parameters.allowLocalEndpointReuse = true
        if loopbackOnly { parameters.requiredInterfaceType = .loopback }

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: port)
        } catch {
            log.error("Phone listener could not start: \(error.localizedDescription, privacy: .public)")
            if port != .any { listen(on: .any) } else { scheduleRetry() }
            return
        }
        if advertise {
            var txt = NWTXTRecord()
            txt[CompanionProtocol.bonjourTXTKey] = deviceID.companionString
            listener.service = NWListener.Service(name: nil, type: CompanionProtocol.bonjourType, domain: nil, txtRecord: txt)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, listener === self.listener else { return }
                switch state {
                case .ready:
                    self.setLocalNetworkDenied(false)
                    self.setPort(listener.port?.rawValue)
                case .waiting(let error):
                    if Self.isPolicyDenied(error) { self.setLocalNetworkDenied(true) }
                case .failed(let error):
                    self.log.error("Phone listener failed: \(error.localizedDescription, privacy: .public)")
                    listener.cancel()
                    self.listener = nil
                    self.setPort(nil)
                    if port != .any, case .posix(.EADDRINUSE) = error {
                        self.setPortTaken(true)
                        self.listen(on: .any)
                    } else {
                        if Self.isPolicyDenied(error) { self.setLocalNetworkDenied(true) }
                        self.scheduleRetry()
                    }
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { connection.cancel(); return }
                self.onNewPipe?(PhoneTCPPipe(connection: connection))
            }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, !self.stopped, self.listener == nil else { return }
            self.retryIfFailed()
        }
    }

    private func setPort(_ value: UInt16?) {
        guard port != value else { return }
        port = value
        onPortChange?(value)
    }

    private func setLocalNetworkDenied(_ value: Bool) {
        guard localNetworkDenied != value else { return }
        localNetworkDenied = value
        onLocalNetworkDeniedChange?(value)
    }

    private func setPortTaken(_ value: Bool) {
        guard portTaken != value else { return }
        portTaken = value
        onPortTakenChange?(value)
    }

    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == policyDenied }
        return false
    }
}

enum PhoneNetwork {
    /// This Mac's name as people see it, without the DNS lookup `Host.current()` can block on.
    static func computerName() -> String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }

    /// IPv4 addresses of interfaces that are up, Ethernet and Wi-Fi first; no loopback, link-local,
    /// VPN tunnel or AirDrop interfaces.
    static func ipv4Addresses() -> [String] {
        var result: [(name: String, address: String)] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !address.hasPrefix("169.254.") else { continue }
            let name = String(cString: entry.ifa_name)
            guard !name.hasPrefix("utun"), !name.hasPrefix("awdl"), !name.hasPrefix("llw") else { continue }
            result.append((name, address))
        }
        let sorted = result.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }
        var seen = Set<String>()
        return sorted.map(\.address).filter { seen.insert($0).inserted }
    }
}
