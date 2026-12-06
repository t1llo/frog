// What LLM usage keeps on this Mac only, beside the settings: request gates and last readings, account labels and
// folders. Never in settings.json, never exported, never a token.
import Foundation
import FrogCore

/// Machine-local state. Every field decodes leniently, so a file from an older version or a damaged one never stops
/// the feature: what cannot be read starts from its default.
struct UsageLocalState: Codable, Equatable, Sendable {
    /// Polling state by key: `ClaudePollingState.defaultsKey` for the one account, a key per account slot otherwise.
    var polling: [String: ClaudePollingState] = [:]
    /// Labels and inclusion of Claude accounts, by slot path.
    var accountLabels: [String: ClaudeAccountLabels.Entry] = [:]
    /// Folders added on the page.
    var extraFolders: [String] = []
    var accountsNoticeDismissed = false
    /// The Claude Code folder chosen on the page; nil reads `CLAUDE_CONFIG_DIR` or ~/.claude.
    var claudeFolder: String?

    init() {}

    private enum CodingKeys: String, CodingKey { case polling, accountLabels, extraFolders, accountsNoticeDismissed, claudeFolder }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // One damaged entry loses only itself.
        if let raw = try? values.decodeIfPresent([String: LenientEntry<ClaudePollingState>].self, forKey: .polling) {
            polling = raw.compactMapValues(\.value)
        }
        if let raw = try? values.decodeIfPresent([String: LenientEntry<ClaudeAccountLabels.Entry>].self, forKey: .accountLabels) {
            accountLabels = raw.compactMapValues(\.value)
        }
        extraFolders = (try? values.decodeIfPresent([String].self, forKey: .extraFolders)) ?? []
        accountsNoticeDismissed = (try? values.decodeIfPresent(Bool.self, forKey: .accountsNoticeDismissed)) ?? false
        claudeFolder = (try? values.decodeIfPresent(String.self, forKey: .claudeFolder)) ?? nil
    }
}

private struct LenientEntry<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// Where the local state lives: a file in Frog's support folder, or memory in tests.
protocol UsageLocalPersistence: Sendable {
    func load() -> Data?
    func save(_ data: Data)
}

struct UsageLocalFile: UsageLocalPersistence {
    let url: URL
    static func standard() -> UsageLocalFile { UsageLocalFile(url: AppDirectories.support.appendingPathComponent("llm-usage.json")) }

    func load() -> Data? { try? Data(contentsOf: url) }
    func save(_ data: Data) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            Log(category: "llm-usage").error("Local state not saved: \(error)")
        }
    }
}

final class UsageLocalMemory: UsageLocalPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    init(_ data: Data? = nil) { self.data = data }
    var stored: Data? { lock.withLock { data } }
    func load() -> Data? { lock.withLock { data } }
    func save(_ data: Data) { lock.withLock { self.data = data } }
}

/// The local state in memory, written off the main actor in order, the newest state last.
@MainActor
final class UsageLocalStore {
    private(set) var state: UsageLocalState
    private let persistence: any UsageLocalPersistence
    private let writer: UsageLocalWriter

    /// Reads the file once. It is a few kilobytes; read it from a task when it matters.
    init(persistence: any UsageLocalPersistence, state: UsageLocalState? = nil) {
        self.persistence = persistence
        writer = UsageLocalWriter(persistence: persistence)
        if let state {
            self.state = state
        } else if let data = persistence.load(), let decoded = try? JSONDecoder().decode(UsageLocalState.self, from: data) {
            self.state = decoded
        } else {
            self.state = UsageLocalState()
        }
    }

    /// Reads the file off the main actor.
    static func load(_ persistence: any UsageLocalPersistence) async -> UsageLocalState {
        await Task.detached(priority: .utility) {
            guard let data = persistence.load() else { return UsageLocalState() }
            return (try? JSONDecoder().decode(UsageLocalState.self, from: data)) ?? UsageLocalState()
        }.value
    }

    func update(_ change: (inout UsageLocalState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        state = next
        writer.write(next)
    }

    /// Waits for every write asked for so far. Tests and quitting.
    func flush() async { await writer.flush() }
}

/// Encodes and writes on a background executor, one write at a time.
final class UsageLocalWriter: Sendable {
    private let persistence: any UsageLocalPersistence
    private let queue = DispatchQueue(label: "xyz.beffa.frog.llm-usage.state", qos: .utility)

    init(persistence: any UsageLocalPersistence) { self.persistence = persistence }

    func write(_ state: UsageLocalState) {
        let persistence = persistence
        queue.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(state) { persistence.save(data) }
        }
    }

    func flush() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { done.resume() } }
    }
}
