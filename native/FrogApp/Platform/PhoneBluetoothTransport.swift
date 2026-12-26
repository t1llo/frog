import CoreBluetooth
import FrogCore
import Foundation
import os

/// The byte stream with one central subscribed to tx.
@MainActor
final class PhoneBluetoothPipe: CompanionPipe {
    let transport = CompanionTransport.bluetooth
    let label = "bluetooth"
    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?

    let central: CBCentral
    fileprivate weak var peripheral: PhoneBluetoothPeripheral?
    fileprivate var outgoing = CompanionByteQueue()
    fileprivate private(set) var closed = false

    fileprivate init(central: CBCentral, peripheral: PhoneBluetoothPeripheral) {
        self.central = central
        self.peripheral = peripheral
    }

    func start() {}

    func send(_ data: Data) {
        guard !closed else { return }
        outgoing.append(data)
        peripheral?.pump()
    }

    /// Ends the stream. Bytes already queued (such as `unpair`) still drain via `pump()`.
    func close() {
        guard !closed else { return }
        closed = true
        let handler = onClose
        onClose = nil
        onReceive = nil
        peripheral?.pump()
        handler?()
    }

    /// Drops unsent bytes immediately, as when Bluetooth goes off or the same central re-subscribes.
    fileprivate func abandon() {
        outgoing.removeAll()
        close()
    }

    fileprivate func deliver(_ data: Data) {
        guard !closed else { return }
        onReceive?(data)
    }
}

/// The Mac as a Bluetooth LE peripheral with the Frog Companion service: the phone writes rx, the Mac
/// notifies tx. The manager, and with it the Bluetooth permission prompt, exists only while Phone is on.
///
/// Each subscribed central gets its own pipe and session, so a nearby device can never cut the paired
/// phone's session; only the same central subscribing again replaces its own pipe.
@MainActor
final class PhoneBluetoothPeripheral: NSObject {
    enum Availability: Equatable { case unknown, on, off, unauthorized, unsupported }

    /// What a new radio state means here: every state except `.poweredOn` (including `.resetting`, when
    /// `bluetoothd` restarts without passing through `.poweredOff`) drops the published GATT service,
    /// advertisement, and subscriptions.
    struct RadioChange: Equatable {
        let availability: Availability
        let dropsService: Bool

        init(availability: Availability, dropsService: Bool) {
            self.availability = availability
            self.dropsService = dropsService
        }

        init(_ state: CBManagerState) {
            let availability: Availability = switch state {
            case .poweredOn: .on
            case .poweredOff: .off
            case .unauthorized: .unauthorized
            case .unsupported: .unsupported
            default: .unknown
            }
            self.init(availability: availability, dropsService: state != .poweredOn)
        }
    }

    /// Centrals served at once; more are ignored until one leaves.
    static let maxCentrals = 4

    var onNewPipe: ((PhoneBluetoothPipe) -> Void)?
    var onAvailabilityChange: ((Availability) -> Void)?

    private(set) var availability = Availability.unknown
    private var manager: CBPeripheralManager?
    private var txCharacteristic: CBMutableCharacteristic?
    private var serviceAdded = false
    private var subscribed: [UUID: (pipe: PhoneBluetoothPipe, central: CBCentral)] = [:]
    private let log = Logger(subsystem: "frog", category: "phone")

    private let serviceUUID = CBUUID(string: CompanionProtocol.bleServiceUUID)
    private let rxUUID = CBUUID(string: CompanionProtocol.bleRxUUID)
    private let txUUID = CBUUID(string: CompanionProtocol.bleTxUUID)

    func start() {
        guard manager == nil else { return }
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        abandonAll()
        if let manager {
            if manager.isAdvertising { manager.stopAdvertising() }
            manager.removeAllServices()
            manager.delegate = nil
        }
        manager = nil
        txCharacteristic = nil
        serviceAdded = false
        setAvailability(.unknown)
    }

    /// Sends as many chunks as the stack takes for every central, and resumes when it is ready again.
    fileprivate func pump() {
        if let manager, let tx = txCharacteristic {
            sending: for (pipe, central) in subscribed.values {
                let chunkSize = min(CompanionProtocol.maxBluetoothChunk, max(20, central.maximumUpdateValueLength))
                while let chunk = pipe.outgoing.peek(upTo: chunkSize) {
                    guard manager.updateValue(chunk, for: tx, onSubscribedCentrals: [central]) else { break sending }
                    pipe.outgoing.skip(chunk.count)
                }
            }
        }
        subscribed = subscribed.filter { !($0.value.pipe.closed && ($0.value.pipe.outgoing.count == 0 || txCharacteristic == nil)) }
    }

    private func abandonAll() {
        let pipes = subscribed.values.map(\.pipe)
        subscribed = [:]
        for pipe in pipes { pipe.abandon() }
    }

    private func setUpService() {
        guard let manager, !serviceAdded else { return }
        let rx = CBMutableCharacteristic(type: rxUUID, properties: [.write], value: nil, permissions: [.writeable])
        let tx = CBMutableCharacteristic(type: txUUID, properties: [.notify], value: nil, permissions: [.readable])
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [rx, tx]
        txCharacteristic = tx
        serviceAdded = true
        // Remove any lingering service copy first so phones never talk to an orphaned duplicate after BT toggles.
        manager.removeAllServices()
        manager.add(service)
    }

    private func startAdvertising() {
        guard let manager, manager.state == .poweredOn, !manager.isAdvertising else { return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
                                  CBAdvertisementDataLocalNameKey: CompanionProtocol.bleLocalName])
    }

    private func setAvailability(_ value: Availability) {
        guard availability != value else { return }
        availability = value
        onAvailabilityChange?(value)
    }

    private func dropService() {
        abandonAll()
        serviceAdded = false
        txCharacteristic = nil
    }
}

extension PhoneBluetoothPeripheral: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        let change = RadioChange(peripheral.state)
        setAvailability(change.availability)
        if change.dropsService { dropService() } else { setUpService() }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager else { return }
        if let error {
            log.error("Phone Bluetooth service failed: \(error.localizedDescription, privacy: .public)")
            serviceAdded = false
            return
        }
        startAdvertising()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == txUUID else { return }
        // Only the same central subscribing again replaces its own pipe; another central gets its own.
        if let old = subscribed.removeValue(forKey: central.identifier) {
            old.pipe.abandon()
        } else {
            pump()
            guard subscribed.count < Self.maxCentrals else {
                log.info("Ignoring a Bluetooth subscription: too many centrals at once")
                return
            }
        }
        peripheral.setDesiredConnectionLatency(.low, for: central)
        let pipe = PhoneBluetoothPipe(central: central, peripheral: self)
        subscribed[central.identifier] = (pipe, central)
        onNewPipe?(pipe)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == txUUID,
              let (pipe, _) = subscribed.removeValue(forKey: central.identifier) else { return }
        pipe.abandon()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard peripheral === manager, let first = requests.first else { return }
        // Only a subscribed central may write, only to rx, only from offset 0, and one batch per central.
        let writer = first.central.identifier
        let valid = requests.allSatisfy {
            $0.characteristic.uuid == rxUUID && $0.offset == 0 && $0.central.identifier == writer
        }
        guard valid, let pipe = subscribed[writer]?.pipe, !pipe.closed else {
            peripheral.respond(to: first, withResult: .writeNotPermitted)
            return
        }
        peripheral.respond(to: first, withResult: .success)
        for request in requests { if let value = request.value, !value.isEmpty { pipe.deliver(value) } }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        peripheral.respond(to: request, withResult: .readNotPermitted)
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        pump()
    }
}
