public import Foundation
public import Observation
import Synchronization

/// One feature's settings: a value type with defaults for every field, so a new field never breaks an old file.
/// Decode with `decodeIfPresent` (or give every property a default and let `FeatureSettings` fill gaps).
public protocol FeatureSettings: Codable, Sendable, Equatable {
    init()
}

/// One feature's settings, observable on their own, so a change in one feature re-renders only views that read it.
@MainActor
@Observable
public final class SettingsBox<S: FeatureSettings> {
    public var value: S {
        didSet { if value != oldValue { onChange(value) } }
    }
    @ObservationIgnored private let onChange: (S) -> Void

    init(value: S, onChange: @escaping (S) -> Void) {
        self.value = value
        self.onChange = onChange
    }
}

/// Where the settings file lives. The app uses `FileSettingsPersistence`; tests use `MemorySettingsPersistence`.
public protocol SettingsPersistence: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

/// Every setting in one JSON file: which features are on, and each feature's own settings under its id.
/// Writes are debounced and atomic.
@MainActor
@Observable
public final class SettingsStore {
    nonisolated public static let schemaVersion = 1

    struct File: Codable {
        var version: Int = SettingsStore.schemaVersion
        var enabled: [String: Bool] = [:]
        var features: [String: JSONValue] = [:]

        init(enabled: [String: Bool] = [:], features: [String: JSONValue] = [:]) {
            self.enabled = enabled
            self.features = features
        }

        /// Lenient: a missing or damaged key loses only itself, never the rest of the file.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? SettingsStore.schemaVersion
            enabled = (try? container.decodeIfPresent([String: Bool].self, forKey: .enabled)) ?? [:]
            features = (try? container.decodeIfPresent([String: JSONValue].self, forKey: .features)) ?? [:]
        }
    }

    public private(set) var enabled: [FeatureID: Bool] = [:]
    @ObservationIgnored private var raw: [String: JSONValue] = [:]
    @ObservationIgnored private var boxes: [FeatureID: AnyObject] = [:]
    @ObservationIgnored private let persistence: any SettingsPersistence
    @ObservationIgnored private let writer: SettingsWriter
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let log = Log(category: "settings")

    public init(persistence: any SettingsPersistence, debounce: Duration = .milliseconds(300)) {
        self.persistence = persistence
        let log = Log(category: "settings")
        self.writer = SettingsWriter(persistence: persistence, log: log)
        self.debounce = debounce
        do {
            if let data = try persistence.load() {
                let file = try JSONDecoder().decode(File.self, from: data)
                enabled = Dictionary(uniqueKeysWithValues: file.enabled.map { (FeatureID(rawValue: $0.key), $0.value) })
                raw = file.features
            }
        } catch {
            self.log.error("Settings file unreadable, starting from defaults: \(error)")
        }
    }

    isolated deinit {
        pendingSave?.cancel()
    }

    public func isEnabled(_ info: FeatureInfo) -> Bool {
        enabled[info.id] ?? info.enabledByDefault
    }

    public func setEnabled(_ on: Bool, for id: FeatureID) {
        enabled[id] = on
        scheduleSave()
    }

    public func box<S: FeatureSettings>(for id: FeatureID, _ type: S.Type = S.self) -> SettingsBox<S> {
        if let existing = boxes[id] {
            guard let box = existing as? SettingsBox<S> else {
                preconditionFailure("Settings for \(id) were read as \(type) and as another type.")
            }
            return box
        }
        var value = S()
        if let stored = raw[id.rawValue] {
            do {
                value = try stored.decode(S.self)
            } catch DecodingError.keyNotFound {
                do {
                    if case .object(let defaults) = try JSONValue(encoding: S()),
                       case .object(let existing) = stored {
                        value = try JSONValue.object(defaults.merging(existing) { _, stored in stored }).decode(S.self)
                    }
                } catch {
                    log.error("Settings for \(id) unreadable, using defaults: \(error)")
                }
            } catch {
                log.error("Settings for \(id) unreadable, using defaults: \(error)")
            }
        }
        let box = SettingsBox(value: value) { [weak self] new in
            guard let self else { return }
            do {
                raw[id.rawValue] = try JSONValue(encoding: new)
                scheduleSave()
            } catch {
                log.error("Settings for \(id) not encodable: \(error)")
            }
        }
        boxes[id] = box
        return box
    }

    /// Writes now, cancelling a pending debounced write. Called at quit.
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let data = encode() else { return }
        writer.writeSynchronously(data)
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self, debounce] in
            if debounce > .zero {
                do { try await Task.sleep(for: debounce) } catch { return }
            }
            guard !Task.isCancelled, let self, let data = self.encode() else { return }
            self.writer.enqueue(data)
        }
    }

    private func encode() -> Data? {
        let file = File(enabled: Dictionary(uniqueKeysWithValues: enabled.map { ($0.key.rawValue, $0.value) }), features: raw)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(file)
        } catch {
            log.error("Settings not saved: \(error)")
            return nil
        }
    }
}

/// Serializes off-main-actor settings writes and synchronous quit-time flushes so a stale queued write can never
/// overwrite a newer save or `flush()`.
private final class SettingsWriter: Sendable {
    private let queue = DispatchQueue(label: "xyz.beffa.frog.settings.write", qos: .utility)
    private let generation = Mutex<UInt64>(0)
    private let persistence: any SettingsPersistence
    private let log: Log

    init(persistence: any SettingsPersistence, log: Log) {
        self.persistence = persistence
        self.log = log
    }

    func enqueue(_ data: Data) {
        let ticket = generation.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        queue.async { [self] in
            guard generation.withLock({ $0 }) == ticket else { return }
            do { try persistence.save(data) } catch { log.error("Settings not saved: \(error)") }
        }
    }

    func writeSynchronously(_ data: Data) {
        let ticket = generation.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        queue.sync {
            guard generation.withLock({ $0 }) == ticket else { return }
            do { try persistence.save(data) } catch { log.error("Settings not saved: \(error)") }
        }
    }
}

/// Writes the settings file atomically in Application Support.
public struct FileSettingsPersistence: SettingsPersistence {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static func standard(directory: URL = AppDirectories.support) -> FileSettingsPersistence {
        FileSettingsPersistence(url: directory.appendingPathComponent("settings.json"))
    }

    public func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func save(_ data: Data) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try data.write(to: url, options: .atomic)
    }
}

public final class MemorySettingsPersistence: SettingsPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?

    public init(_ data: Data? = nil) { self.data = data }

    public var stored: Data? { lock.withLock { data } }
    public func load() throws -> Data? { lock.withLock { data } }
    public func save(_ data: Data) throws { lock.withLock { self.data = data } }
}

public enum AppDirectories {
    /// `~/Library/Application Support/Frog` (or `FROG_SUPPORT_DIR` when set, for tests and side-by-side builds).
    public static var support: URL {
        if let override = ProcessInfo.processInfo.environment["FROG_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.object(forInfoDictionaryKey: "FrogSupportFolder") as? String ?? "Frog",
                                           isDirectory: true)
    }
}
