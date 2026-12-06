import Foundation

struct CleanerAppRow: Identifiable, Equatable {
    var identity: AppIdentity
    var size: CleanerSize?
    var id: String { identity.path }
}

enum CleanerGroupKind: String, CaseIterable, Identifiable {
    case application, sure, likely, possible, shared
    var id: String { rawValue }

    var title: String {
        switch self {
        case .application: "App"
        case .sure: "Sure matches"
        case .likely: "Likely matches"
        case .possible: "Possible matches"
        case .shared: "Used by other apps"
        }
    }

    /// The group an item is listed in; nil for a possible match while those are hidden.
    static func of(_ item: CleanerItem, showPossible: Bool) -> CleanerGroupKind? {
        if item.kind == .application { return .application }
        if item.confidence == .possible, !showPossible { return nil }
        if !item.sharedWith.isEmpty { return .shared }
        switch item.confidence {
        case .certain: return .sure
        case .likely: return .likely
        case .possible: return .possible
        }
    }
}

struct CleanerGroup: Identifiable, Equatable {
    var kind: CleanerGroupKind
    var items: [CleanerItem]
    var id: CleanerGroupKind { kind }
}

/// One app's bundle and leftovers, with what the user ticked.
struct CleanerReview: Equatable {
    var app: AppIdentity
    /// The bundle is already gone; only its leftovers are listed.
    var removedApp = false
    var items: [CleanerItem]
    var selected: Set<String>
    var sizes: [String: CleanerSize]
    var fullDiskAccess: Bool?

    /// application, sure (certain), likely, possible (only when shown), shared; empty groups dropped.
    func groups(showPossible: Bool) -> [CleanerGroup] {
        var found: [CleanerGroupKind: [CleanerItem]] = [:]
        for item in items {
            guard let kind = CleanerGroupKind.of(item, showPossible: showPossible) else { continue }
            found[kind, default: []].append(item)
        }
        return CleanerGroupKind.allCases.compactMap { kind in found[kind].map { CleanerGroup(kind: kind, items: $0) } }
    }

    /// The ticked items without those inside another ticked folder: they move with it (`RemovalPlan`), so they
    /// are neither counted nor measured twice.
    var tickedItems: [CleanerItem] {
        let chosen = items.filter { selected.contains($0.id) }
        let ids = chosen.map(\.id)
        return chosen.filter { item in !ids.contains { item.id.hasPrefix($0 + "/") } }
    }

    var selectedBytes: Int64 { tickedItems.reduce(0) { $0 + (sizes[$1.id]?.bytes ?? $1.size ?? 0) } }

    var selectedCount: Int { tickedItems.count }

    /// A ticked item has no size yet or only part of one, so `selectedBytes` is a lower bound.
    var selectedSizeIncomplete: Bool {
        tickedItems.contains { item in
            if let size = sizes[item.id] { return !size.complete }
            return item.size == nil
        }
    }

    /// "7 items · 4.9 MB", "7 items · at least 4.9 MB" while a size is unknown, "1 item" while none is known,
    /// or "Nothing ticked".
    func selectionSummary(formatBytes: (Int64) -> String = CleanerFormat.bytes) -> String {
        let ticked = tickedItems
        guard !ticked.isEmpty else { return "Nothing ticked" }
        let items = "\(ticked.count) \(ticked.count == 1 ? "item" : "items")"
        guard ticked.contains(where: { sizes[$0.id] != nil || $0.size != nil }) else { return items }
        let bytes = formatBytes(selectedBytes)
        return items + " · " + (selectedSizeIncomplete ? "at least \(bytes)" : bytes)
    }

    /// Containers are measured only with Full Disk Access: reading them could ask the user about other apps' data.
    func measures(_ item: CleanerItem) -> Bool {
        fullDiskAccess == true || !(item.needsFullDiskAccess || [.container, .groupContainer].contains(item.kind))
    }

    /// Some items can be measured or moved only with Full Disk Access, which Frog does not have.
    var needsFullDiskAccess: Bool { fullDiskAccess != true && items.contains { !measures($0) } }

    /// Finder moves containers without Full Disk Access; only the items Frog moves itself need it to move.
    func needsFullDiskAccessToMove(_ item: CleanerItem) -> Bool {
        !measures(item) && RemovalPlan.route(for: item) == .fileManager
    }

    /// The review's notice while Frog lacks Full Disk Access, or nil when nothing needs it.
    var fullDiskAccessNotice: String? {
        guard needsFullDiskAccess else { return nil }
        return items.contains(where: needsFullDiskAccessToMove)
            ? "Some items need Full Disk Access to be measured or moved."
            : "Without Full Disk Access, Frog cannot measure some items. Finder can still move them."
    }

    /// The sentence shown when the app was found without any other file; nil when there are others.
    func nothingElseFound(showPossible: Bool) -> String? {
        guard !items.contains(where: { $0.kind != .application && CleanerGroupKind.of($0, showPossible: showPossible) != nil })
        else { return nil }
        let hidden = items.filter { $0.kind != .application && CleanerGroupKind.of($0, showPossible: showPossible) == nil }.count
        let found = removedApp ? "Frog found no files of \(app.name)" : "Frog found no other files of \(app.name)"
        switch hidden {
        case 0: return found + "."
        case 1: return found + " it is sure about. 1 possible match is hidden."
        default: return found + " it is sure about. \(hidden) possible matches are hidden."
        }
    }
}

/// What the page says once a removal has finished.
struct RemovalSummary: Equatable {
    /// "Moved 12 items to the Trash · 1.4 GB", "… · at least 1.4 GB" when a size is unknown, "Moved 1 item to the
    /// Trash" when none is known, or "Nothing was moved."
    let title: String
    /// "Could not move 1 item", "Could not move 2 items", or nil when nothing failed.
    let failureTitle: String?
    /// The outcome's notes, then a reminder that the space is freed only when the Trash is emptied.
    let notes: [String]

    static let emptyTheTrash = "Empty the Trash to free the space."

    init(_ outcome: RemovalOutcome, formatBytes: (Int64) -> String = CleanerFormat.bytes) {
        let moved = outcome.moved.count
        let known = outcome.moved.compactMap(\.bytes)
        let size = known.isEmpty ? ""
            : " · " + (known.count < moved ? "at least " : "") + formatBytes(known.reduce(0, +))
        title = moved == 0 ? "Nothing was moved." : "Moved \(moved) \(moved == 1 ? "item" : "items") to the Trash" + size
        let failed = outcome.failures.count
        failureTitle = failed == 0 ? nil : "Could not move \(failed) \(failed == 1 ? "item" : "items")"
        notes = outcome.notes + (moved > 0 ? [Self.emptyTheTrash] : [])
    }

    enum SettingsLink: Equatable {
        case automation, fullDiskAccess
        var title: String { self == .automation ? "Open Automation Settings" : "Open Full Disk Access Settings" }
        var url: URL {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?"
                + (self == .automation ? "Privacy_Automation" : "Privacy_AllFiles"))!
        }
    }

    /// The System Settings pane that lets the next attempt succeed, for the failures that name one.
    static func settingsLink(for message: String) -> SettingsLink? {
        switch message {
        case CleanerRemover.automationDenied: .automation
        case CleanerRemover.needsFullDiskAccess: .fullDiskAccess
        default: nil
        }
    }
}

/// What the page says once items were put back from the Trash.
struct PutBackSummary: Equatable {
    /// "Put back 12 items.", "Put back 1 item." or "Nothing was put back."
    let title: String
    let failures: [RemovalFailure]
    /// How many items this Put Back moved out of the Trash.
    let restored: Int

    init(before: RemovalRecord, after: RemovalRecord, failures: [RemovalFailure]) {
        let earlier = Set(before.entries.filter(\.restored).map(\.original))
        restored = after.entries.filter { $0.restored && !earlier.contains($0.original) }.count
        title = restored == 0 ? "Nothing was put back." : "Put back \(restored) \(restored == 1 ? "item" : "items")."
        self.failures = failures
    }
}

/// The texts and buttons of one record in Recently moved, decided apart from the view so they are tested.
struct RecentlyMovedRow: Identifiable {
    let record: RemovalRecord
    /// "12 items · 1.4 GB", "12 items · at least 1.4 GB" when a size is unknown, or "12 items" when none is known.
    let detail: String
    /// "3 put back", or nil while nothing is back.
    let restoredText: String?
    /// "2 no longer in the Trash", or nil while every item that is not back is still there.
    let missingText: String?
    /// Some item Frog may put back itself is still in the Trash.
    let canPutBack: Bool
    /// Some item still in the Trash needs Finder's Put Back: an administrator's item, or one Finder gave no place for.
    let needsFinder: Bool
    /// The original paths of items that left the Trash after they moved.
    let missing: Set<String>
    var id: UUID { record.id }

    init(_ record: RemovalRecord, missing: Set<String> = [], formatBytes: (Int64) -> String = CleanerFormat.bytes) {
        self.record = record
        self.missing = missing
        let count = record.entries.count
        let items = "\(count) \(count == 1 ? "item" : "items")"
        let known = record.entries.compactMap(\.bytes)
        if known.isEmpty {
            detail = items
        } else {
            let bytes = formatBytes(known.reduce(0, +))
            detail = items + " · " + (known.count < count ? "at least \(bytes)" : bytes)
        }
        let restored = record.entries.filter(\.restored).count
        restoredText = restored == 0 ? nil : "\(restored) put back"
        let waiting = record.entries.filter { !$0.restored && !missing.contains($0.original) }
        let gone = record.entries.filter { !$0.restored && missing.contains($0.original) }.count
        missingText = gone == 0 ? nil : "\(gone) no longer in the Trash"
        canPutBack = waiting.contains(where: \.restorable)
        needsFinder = waiting.contains { !$0.restorable }
    }

    /// What the disclosure says about one item; `missing` when it left the Trash after it moved.
    static func state(of entry: RemovalRecord.Entry, missing: Bool = false) -> String {
        if entry.restored { return "Put back" }
        if missing { return "No longer in the Trash" }
        if entry.trashed == nil { return "Finder did not say where it went · Use Put Back in Finder" }
        if !entry.restorable { return "Use Put Back in Finder" }
        return "In the Trash"
    }
}

/// What the confirmation asks to move to the Trash.
struct RemovalRequest: Equatable {
    var app: AppIdentity?
    var items: [CleanerItem]
    var selected: Set<String>
    var purpose: CleanerSafety.Purpose
    /// The record's title: the app's name or "12 items".
    var title: String
    var sizes: [String: CleanerSize]
}

struct PendingRemoval: Identifiable {
    let id = UUID()
    var request: RemovalRequest
    var plan: RemovalPlan
    var prompt: RemovalPrompt
}

struct ForceQuitQuestion: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
}

enum CleanerAppSort: String, CaseIterable {
    case name, size
    var title: String { self == .name ? "Name" : "Size" }
}

extension CleanerRoots {
    /// "~/Library/Caches" in home and "/Applications" below the system root, whatever folder the system root
    /// stands for, so a path never shows its temporary or `/private` spelling.
    func shownPath(_ url: URL) -> String {
        let path = resolved(url).path
        if path == home.path || Self.relative(path, below: home.path) != nil { return displayPath(url) }
        if let relative = Self.relative(path, below: system.path) { return "/" + relative }
        return displayPath(url)
    }

    /// An item's own name and the folder it sits in, read on two lines rather than one path cut mid-word.
    func shownParts(_ url: URL) -> (name: String, folder: String) {
        let full = shownPath(url)
        guard let slash = full.lastIndex(of: "/"), full != "/", full != "~" else { return (full, "") }
        let folder = String(full[..<slash])
        return (String(full[full.index(after: slash)...]), folder.isEmpty ? "/" : folder)
    }
}
