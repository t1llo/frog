public import Foundation

/// Gives each window a `WindowID` that lasts as long as the window. Pure and generic over the handle (an
/// `AXElement` live, anything `Hashable` in tests).
///
/// A window is the same window when its app is the same and either WindowServer's number or the handle matches.
/// Titles never count. A window a scan did not list while its app still runs is retired by number for a while: one
/// scan can miss a window (one overlapping a change of Desktop, say), and when it comes back it keeps its id and so
/// its place in the recent order.
public struct WindowIdentities<Handle: Hashable & Sendable>: Sendable {
    public struct Entry: Sendable, Equatable {
        public let id: WindowID
        public let pid: pid_t
        public var handle: Handle?
        public var number: UInt32?
    }

    private struct Retired: Hashable, Sendable {
        let pid: pid_t
        let number: UInt32
    }

    /// How long a missed window keeps its id.
    public static var retirement: Duration { .seconds(300) }
    public static var retiredLimit: Int { 256 }

    public private(set) var entries: [WindowID: Entry] = [:]
    private var byHandle: [Handle: WindowID] = [:]
    private var byNumber: [Retired: WindowID] = [:]
    private var retired: [Retired: (id: WindowID, since: ContinuousClock.Instant)] = [:]
    private var nextID: UInt64 = 1

    public init() {}

    /// The id of the window with this handle and number, made when it is new.
    public mutating func resolve(handle: Handle?, pid: pid_t, number: UInt32?) -> WindowID {
        if let id = match(handle: handle, pid: pid, number: number) {
            update(id, handle: handle, number: number)
            return id
        }
        let id: WindowID
        if let number, let back = retired.removeValue(forKey: Retired(pid: pid, number: number)) {
            id = back.id
        } else {
            id = WindowID(rawValue: nextID)
            nextID += 1
        }
        entries[id] = Entry(id: id, pid: pid, handle: handle, number: number)
        if let handle { byHandle[handle] = id }
        if let number { byNumber[Retired(pid: pid, number: number)] = id }
        return id
    }

    /// The id of a known window, without making one.
    public func match(handle: Handle?, pid: pid_t, number: UInt32?) -> WindowID? {
        if let number, let id = byNumber[Retired(pid: pid, number: number)] { return id }
        if let handle, let id = byHandle[handle], entries[id]?.pid == pid { return id }
        return nil
    }

    public func entry(_ id: WindowID) -> Entry? { entries[id] }
    public func handle(_ id: WindowID) -> Handle? { entries[id]?.handle }

    private mutating func update(_ id: WindowID, handle: Handle?, number: UInt32?) {
        guard var entry = entries[id] else { return }
        if let handle, handle != entry.handle {
            if let old = entry.handle { byHandle[old] = nil }
            byHandle[handle] = id
            entry.handle = handle
        }
        if let number, number != entry.number {
            if let old = entry.number { byNumber[Retired(pid: entry.pid, number: old)] = nil }
            byNumber[Retired(pid: entry.pid, number: number)] = id
            entry.number = number
        }
        entries[id] = entry
    }

    /// The window is gone for sure (destroyed): its id is never given out again.
    public mutating func remove(_ id: WindowID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if let handle = entry.handle, byHandle[handle] == id { byHandle[handle] = nil }
        if let number = entry.number {
            let key = Retired(pid: entry.pid, number: number)
            if byNumber[key] == id { byNumber[key] = nil }
            retired[key] = nil
        }
    }

    /// A scan did not list the window while its app still runs: keep its id by number for a while.
    public mutating func retire(_ id: WindowID, at now: ContinuousClock.Instant) {
        guard let entry = entries[id] else { return }
        remove(id)
        if let number = entry.number { retired[Retired(pid: entry.pid, number: number)] = (id, now) }
    }

    /// The app quit: none of its windows come back.
    public mutating func removeApp(_ pid: pid_t) {
        for id in entries.values.filter({ $0.pid == pid }).map(\.id) { remove(id) }
        retired = retired.filter { $0.key.pid != pid }
    }

    /// Drops retired ids that are too old, and the oldest past the limit.
    public mutating func pruneRetired(at now: ContinuousClock.Instant) {
        retired = retired.filter { $0.value.since.duration(to: now) < Self.retirement }
        if retired.count > Self.retiredLimit {
            for key in retired.sorted(by: { $0.value.since < $1.value.since }).prefix(retired.count - Self.retiredLimit).map(\.key) {
                retired[key] = nil
            }
        }
    }

    /// Whether a retired id is waiting for its window to come back.
    public func isRetired(_ id: WindowID) -> Bool { retired.values.contains { $0.id == id } }

    public func ids(of pid: pid_t) -> [WindowID] { entries.values.filter { $0.pid == pid }.map(\.id) }
}

/// The order windows were used in, most recent first, and how a list is sorted by it. Pure.
public struct WindowRecency: Sendable, Equatable {
    public static var limit: Int { 256 }
    public private(set) var order: [WindowID] = []

    public init(order: [WindowID] = []) { self.order = order }

    /// The window was focused: it goes first.
    public mutating func noteFocused(_ id: WindowID) {
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        if order.count > Self.limit { order.removeLast(order.count - Self.limit) }
    }

    /// Seeds the order of windows never focused while Frog ran, front to back as WindowServer stacks them, behind
    /// every window already ranked.
    public mutating func seed(frontToBack ids: [WindowID]) {
        let known = Set(order)
        order += ids.filter { !known.contains($0) }
        if order.count > Self.limit { order.removeLast(order.count - Self.limit) }
    }

    public mutating func remove(_ id: WindowID) { order.removeAll { $0 == id } }
    public mutating func keep(only ids: Set<WindowID>) { order.removeAll { !ids.contains($0) } }

    /// The windows ranked: used most recently first; unranked windows follow in front-to-back order (`stack`, by
    /// WindowServer number), then in the order given.
    public func sorted(_ windows: [WindowInfo], stack: [UInt32] = []) -> [WindowInfo] {
        let ranks = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let depth = Dictionary(stack.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return windows.enumerated().sorted { left, right in
            let l = ranks[left.element.id], r = ranks[right.element.id]
            if l != r { return (l ?? .max) < (r ?? .max) }
            let ld = left.element.number.flatMap { depth[$0] }, rd = right.element.number.flatMap { depth[$0] }
            if ld != rd { return (ld ?? .max) < (rd ?? .max) }
            return left.offset < right.offset
        }.map(\.element)
    }
}
