// Several Claude accounts on one Mac: where they are, which folders belong together, and their names.
import Foundation
import CryptoKit

/// A place on this Mac that can hold a Claude account. Only names and the existence of files
/// decide that a place is one; its contents are read later, by whoever shows its usage.
enum ClaudeAccountSource: Hashable, Sendable {
    /// A Claude app folder under Application Support.
    case app(URL)
    /// A Claude Code configuration folder and the profile file that names its account.
    case code(URL, profile: URL)

    var folder: URL {
        switch self {
        case .app(let folder), .code(let folder, _): folder
        }
    }
}

/// Finds the Claude app folders and Claude Code profiles on this Mac. Names are listed and files
/// checked for existence; the only contents read are each profile's `.claude.json`, for whether it
/// holds a login. The Claude app's `config.json`, cookies and storage are never opened, and no
/// other process is looked at.
enum ClaudeAccountDiscovery {
    static let appMarkers = (history: ClaudeDesktopUsage.historyFileName, sessions: "claude-code-sessions")
    /// A profile file is a few kilobytes; one far larger is not Claude Code's.
    static let maximumProfileSize = 4 << 20

    /// The Claude app folders by name, then the Claude Code profiles: the default one, the
    /// `.claude-*` folders by name, `.config/claude`, the folder chosen in Frog, `CLAUDE_CONFIG_DIR`
    /// and `extraFolders`. A folder reached twice, also through a symbolic link, counts once.
    static func sources(home: URL, extraFolders: [URL] = [],
                        environment: [String: String] = ProcessInfo.processInfo.environment,
                        chosen: String? = nil,
                        fileManager: FileManager = .default,
                        read: (URL) -> Data? = { try? Data(contentsOf: $0) }) -> [ClaudeAccountSource] {
        var seen = Set<String>()
        func unseen(_ url: URL) -> Bool { seen.insert(url.resolvingSymlinksInPath().path).inserted }
        let apps = appFolders(home: home, fileManager: fileManager).filter(unseen).map(ClaudeAccountSource.app)
        let profiles = profileFolders(home: home, extraFolders: extraFolders, environment: environment, chosen: chosen,
                                      fileManager: fileManager).compactMap { folder -> ClaudeAccountSource? in
            let profile = claudeProfileURL(directory: folder, home: home)
            guard isDirectory(folder, fileManager), unseen(folder),
                  hasLogin(profile, fileManager: fileManager, read: read) else { return nil }
            return .code(folder, profile: profile)
        }
        return apps + profiles
    }

    /// `Claude`, `Claude-…` and `Claude …` directly under Application Support, when they hold the
    /// app's usage history or its Claude Code sessions. This leaves out other apps such as
    /// `ClaudeUsageBar`.
    static func appFolders(home: URL, fileManager: FileManager = .default) -> [URL] {
        let support = home.appendingPathComponent("Library/Application Support")
        let names = (try? fileManager.contentsOfDirectory(atPath: support.path)) ?? []
        return names.filter(isAppFolderName).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { support.appendingPathComponent($0) }
            .filter { folder in
                isRegularFile(folder.appendingPathComponent(appMarkers.history), fileManager)
                    || isDirectory(folder.appendingPathComponent(appMarkers.sessions), fileManager)
            }
    }

    static func isAppFolderName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "claude" || lower.hasPrefix("claude-") || lower.hasPrefix("claude ")
    }

    /// Every folder that may be a Claude Code profile, in the order slots are listed.
    private static func profileFolders(home: URL, extraFolders: [URL], environment: [String: String],
                                       chosen: String?, fileManager: FileManager) -> [URL] {
        let names = (try? fileManager.contentsOfDirectory(atPath: home.path)) ?? []
        let named = names.filter { $0.hasPrefix(".claude-") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { home.appendingPathComponent($0) }
        let chosen = [chosen, environment["CLAUDE_CONFIG_DIR"]]
            .compactMap { path -> URL? in
                guard let path, !path.isEmpty else { return nil }
                return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            }
        return ([ClaudePaths.defaultDirectory(home: home)] + named + [home.appendingPathComponent(".config/claude")]
                + chosen + extraFolders).map(\.standardizedFileURL)
    }

    /// The profile file holds an `oauthAccount` object once Claude Code signed in there.
    private static func hasLogin(_ profile: URL, fileManager: FileManager, read: (URL) -> Data?) -> Bool {
        guard isRegularFile(profile, fileManager),
              let size = (try? fileManager.attributesOfItem(atPath: profile.path))?[.size] as? NSNumber,
              size.intValue <= maximumProfileSize,
              let data = read(profile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return root["oauthAccount"] is [String: Any]
    }

    private static func isDirectory(_ url: URL, _ fileManager: FileManager) -> Bool {
        var directory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func isRegularFile(_ url: URL, _ fileManager: FileManager) -> Bool {
        var directory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
    }
}

/// One Claude account, anchored to a slot: a Claude app folder, or a Claude Code profile that
/// belongs to no app folder. The organization is only held in memory to tell accounts apart; it
/// is never shown, saved or exported.
struct ClaudeAccount: Equatable, Identifiable, Sendable {
    /// The anchoring folder's path. It names the slot in saved labels and polling state.
    let slotPath: String
    var defaultLabel: String
    let appFolder: URL?
    let codeFolder: URL?
    let profileFile: URL?
    let organization: String?
    /// The organization its Claude Code profile named when the folders were matched. A new login
    /// there whose profile names another one has the folders matched again.
    let profileOrganization: String?
    /// Further app folders signed in to the same organization, shown as this one account.
    var mergedFolders: [URL] = []
    /// Where this slot's polling state is saved. The default slot keeps the key Frog used before
    /// it knew several accounts, so updating loses no cooldowns.
    let pollingKey: String

    var id: String { slotPath }

    /// Its own Claude Code folder, then those of profiles signed in to the same organization.
    var codeFolders: [URL] {
        [codeFolder].compactMap { $0 } + mergedFolders.filter { !ClaudeAccountDiscovery.isAppFolderName($0.lastPathComponent) }
    }

    /// "Claude and Claude-2 are signed in to the same account", or nil with nothing merged.
    var mergedDescription: String? {
        guard let first = appFolder, !mergedFolders.isEmpty else { return nil }
        let names = ([first] + mergedFolders).map(\.lastPathComponent)
        let list = names.count == 2 ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "\(list) are signed in to the same account"
    }

    static func pollingKey(slotPath: String, isDefault: Bool) -> String {
        guard !isDefault else { return ClaudePollingState.defaultsKey }
        let digest = SHA256.hash(data: Data(slotPath.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return ClaudePollingState.defaultsKey + "." + digest
    }
}

/// Decides which app folders and profiles are the same account, from the organization each one
/// names now: the newest sample of a folder's history, and a profile's `oauthAccount`.
enum ClaudeAccountMatching {
    struct App: Equatable, Sendable {
        let folder: URL
        /// `ClaudeDesktopReading.organization` of the folder's newest sample.
        let organization: String?
    }

    struct Profile: Equatable, Sendable {
        let folder: URL
        let file: URL
        /// `oauthAccount.organizationUuid` of the profile file.
        let organization: String?

        /// The default profile is the one whose file lies beside its folder, in the home folder.
        var isDefault: Bool {
            folder.lastPathComponent == ".claude"
                && file.standardizedFileURL == folder.deletingLastPathComponent().appendingPathComponent(".claude.json").standardizedFileURL
        }
    }

    /// The Claude Code folder that is an app folder's own, the one its live readings sign in to:
    /// `Claude` → `~/.claude`, `Claude-Account-B` → `~/.claude-account-b`, `Work` → `~/.claude-work`.
    static func ownFolder(for appFolder: URL, home: URL) -> URL {
        let name = appFolder.lastPathComponent.lowercased().replacingOccurrences(of: " ", with: "-")
        return home.appendingPathComponent(name.hasPrefix("claude") ? "." + name : ".claude-" + name).standardizedFileURL
    }

    /// App slots by folder, then the profiles that joined none. App folders naming one
    /// organization are one account, so combined totals never count it twice.
    ///
    /// A profile joins the app folder when exactly one app folder names its organization, the
    /// rule the plan badge follows. An app folder's own Claude Code folder joins it first, so a
    /// second profile naming that organization never takes its place. The default profile is
    /// the exception among those second profiles: the Claude Code sessions of every Claude app
    /// write `~/.claude.json`, so at times it names an account that has a folder of its own.
    /// Then it stays with the app folder it is the own folder of, `Claude`, when that one has none.
    static func accounts(apps: [App], profiles: [Profile], home: URL) -> [ClaudeAccount] {
        struct Slot { var app: App?; var profile: Profile?; var merged: [URL] = []; var ownProfile = false }
        var slots: [Slot] = []
        for app in apps {
            if let organization = app.organization,
               let index = slots.firstIndex(where: { $0.app?.organization == organization }) {
                slots[index].merged.append(app.folder)
            } else {
                slots.append(Slot(app: app))
            }
        }
        /// The slot of the one app folder that names `organization`.
        func owner(_ organization: String?) -> Int? {
            let owners = apps.filter { $0.organization != nil && $0.organization == organization }
            guard owners.count == 1 else { return nil }
            return slots.firstIndex { $0.app?.folder == owners[0].folder }
        }
        func isOwn(_ profile: Profile, of slot: Slot) -> Bool {
            slot.app.map { ownFolder(for: $0.folder, home: home).path == profile.folder.standardizedFileURL.path } ?? false
        }
        var others = profiles
        for index in slots.indices {
            guard let own = others.firstIndex(where: { isOwn($0, of: slots[index]) && owner($0.organization) == index }) else { continue }
            slots[index].profile = others.remove(at: own)
            slots[index].ownProfile = true
        }
        for profile in others {
            guard let index = owner(profile.organization) else { slots.append(Slot(profile: profile)); continue }
            if slots[index].profile == nil {
                slots[index].profile = profile
            } else if profile.isDefault, slots[index].ownProfile,
                      let own = slots.firstIndex(where: { $0.profile == nil && isOwn(profile, of: $0) }) {
                slots[own].profile = profile
            } else {
                slots[index].merged.append(profile.folder)
            }
        }
        let defaultSlot = slots.firstIndex { $0.app.map { $0.folder.lastPathComponent == "Claude" } ?? false }
            ?? slots.firstIndex { $0.profile?.isDefault == true }
        let anchors = slots.map { ($0.app?.folder ?? $0.profile!.folder).standardizedFileURL }
        let labels = ClaudeAccountLabels.defaultLabels(for: slots.map { $0.app.map { ClaudeAccountSource.app($0.folder) }
            ?? .code($0.profile!.folder, profile: $0.profile!.file) })
        return slots.indices.map { index in
            let slot = slots[index], path = anchors[index].path
            return ClaudeAccount(slotPath: path, defaultLabel: labels[index], appFolder: slot.app?.folder,
                                 codeFolder: slot.profile?.folder, profileFile: slot.profile?.file,
                                 organization: slot.app?.organization ?? slot.profile?.organization,
                                 profileOrganization: slot.profile?.organization, mergedFolders: slot.merged,
                                 pollingKey: ClaudeAccount.pollingKey(slotPath: path, isDefault: index == defaultSlot))
        }
    }
}

/// The names people see for their Claude accounts, and whether each counts in the menu bar and
/// combined totals. Saved on this Mac only, by slot path; never in the configuration file and
/// never exported.
@MainActor
final class ClaudeAccountLabels {
    nonisolated static let maximumLength = 16
    nonisolated static let shortLength = 6

    struct Entry: Codable, Equatable, Sendable {
        /// Nil keeps the default label.
        var label: String?
        var included = true
    }

    private let local: UsageLocalStore

    init(local: UsageLocalStore) { self.local = local }

    private var entries: [String: Entry] {
        get { local.state.accountLabels }
        set { local.update { $0.accountLabels = newValue } }
    }

    func label(for account: ClaudeAccount) -> String { entries[account.slotPath]?.label ?? account.defaultLabel }

    func isIncluded(_ account: ClaudeAccount) -> Bool { entries[account.slotPath]?.included ?? true }

    func setIncluded(_ included: Bool, for account: ClaudeAccount) {
        var entries = entries
        entries[account.slotPath, default: Entry()].included = included
        self.entries = entries
    }

    /// Spaces trimmed and at most 16 characters; empty returns to the default label. A label
    /// another account already has gets " 2", then " 3", added. Returns the label kept.
    @discardableResult
    func rename(_ account: ClaudeAccount, to name: String, among accounts: [ClaudeAccount]) -> String {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = Set(accounts.filter { $0.slotPath != account.slotPath }.map { label(for: $0).lowercased() })
        // Not `label`: that would shadow `label(for:)` above, which Swift 6.2.3 rejects as a circular reference.
        let kept = Self.unique(trimmed.isEmpty ? account.defaultLabel : trimmed, taken: taken)
        var entries = entries
        entries[account.slotPath, default: Entry()].label = kept == account.defaultLabel ? nil : kept
        self.entries = entries
        return kept
    }

    /// The menu bar has room for the first six characters.
    nonisolated static func shortLabel(_ label: String) -> String { String(label.prefix(shortLength)) }

    nonisolated private static func unique(_ label: String, taken: Set<String>) -> String {
        guard taken.contains(label.lowercased()) else { return label }
        var number = 2
        while true {
            let suffix = " \(number)"
            let candidate = String(label.prefix(maximumLength - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    // MARK: Default labels

    /// The default Claude app folder is A; a folder or profile named for one letter keeps that
    /// letter; `.claude-work` is "Work". Every other slot gets the next letter nobody has, in slot
    /// order: app folders by name, then profiles.
    nonisolated static func defaultLabels(for sources: [ClaudeAccountSource]) -> [String] {
        var labels = sources.map(namedLabel)
        var taken = Set<String>()
        for index in labels.indices {
            guard let label = labels[index] else { continue }
            if !taken.insert(label.lowercased()).inserted { labels[index] = nil }
        }
        var letters = (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }
            .filter { !taken.contains($0.lowercased()) }.makeIterator()
        return labels.indices.map { index in labels[index] ?? letters.next() ?? "Account \(index + 1)" }
    }

    /// The label a slot's own name gives it, or nil when it names none.
    nonisolated static func namedLabel(_ source: ClaudeAccountSource) -> String? {
        switch source {
        case .app(let folder):
            let name = folder.lastPathComponent
            if name.lowercased() == "claude" { return "A" }
            return letter(in: String(name.dropFirst("claude".count)))
        case .code(let folder, _):
            let name = folder.lastPathComponent
            guard name.lowercased().hasPrefix(".claude-") else { return nil }
            let rest = String(name.dropFirst(".claude-".count))
            if let letter = letter(in: "-" + rest) { return letter }
            guard let first = rest.first else { return nil }
            return String((first.uppercased() + rest.dropFirst()).prefix(maximumLength))
        }
    }

    /// "-Account-B", " B" and "-B" name the letter B, in either case.
    nonisolated private static func letter(in suffix: String) -> String? {
        var rest = Substring(suffix)
        guard let separator = rest.first, separator == "-" || separator == " " else { return nil }
        rest = rest.dropFirst()
        if rest.lowercased().hasPrefix("account"), rest.count == "account".count + 2,
           let next = rest.dropFirst("account".count).first, next == "-" || next == " " {
            rest = rest.dropFirst("account".count + 1)
        }
        guard rest.count == 1, let character = rest.first, character.isLetter, character.isASCII else { return nil }
        return character.uppercased()
    }
}
// MARK: - One value for several Claude accounts' limit of the same kind, such as everyone's session.

/// Each account renews on its own clock, so a combined window has no renewal time and no pace;
/// each account's renewal is listed in its caption instead.
enum ClaudeAccountsCombination {
    struct Account: Sendable {
        let label: String
        let included: Bool
        /// `claudePlanName` of the account's linked profile, nil when no profile names one.
        let plan: String?
        let windows: [UsageWindow]

        init(label: String, included: Bool = true, plan: String?, windows: [UsageWindow]) {
            self.label = label; self.included = included; self.plan = plan; self.windows = windows
        }
    }

    enum Basis: Equatable, Sendable {
        /// Weighted by how much each plan allows, Pro as one.
        case planSize
        /// At least one plan is unknown, so each account counts the same.
        case equal
    }

    struct Combined: Identifiable, Sendable {
        var id: String { window.id }
        /// The share of all counted accounts' limits used, NaN when no account counts.
        let percentage: Double
        let basis: Basis
        /// Included accounts that should count but have no current reading for this window. An
        /// account whose plan has no limit of this kind, such as a Pro plan without Week · Opus,
        /// is left out without being named.
        let missing: [String]
        /// "A 30% · B 80%".
        let breakdown: String
        /// "A 30% · resets 15:40 · B 80% · resets Thu 09:00".
        let renewals: String
        /// "Treats A and B as plans of the same size", or "Weighted by plan size".
        let basisDescription: String
        /// The combined row: its used and left texts round as every other row does. It keeps the
        /// window's length, for the menu bar's "5h" and "7d", but has no renewal time.
        let window: UsageWindow
    }

    /// Limits every Claude plan has. A reading without one of them is out of date (that limit
    /// renewed since); a reading without a model week may just be of a plan that has none.
    static let everyPlanHas: Set<String> = ["five_hour", "seven_day"]

    /// How much more a plan allows than Pro. Team, Enterprise and an unknown plan have no size.
    static func weight(plan: String?) -> Double? {
        switch plan {
        case "Pro": 1
        case "Max", "Max 5×": 5
        case "Max 20×": 20
        default: nil
        }
    }

    /// Combines the window with id `window` (such as "five_hour") over the included accounts that
    /// have a current reading of it: Σ wᵢ·usedᵢ / Σ wᵢ, with plan sizes as weights when every
    /// counted plan is known, else equal weights.
    static func combine(_ accounts: [Account], window id: String, now: Date = UsageClock.now) -> Combined {
        // An Ultra account has no session limit, so it neither counts nor is missing there.
        let included = accounts.filter { $0.included && (claudePlanHasSession($0.plan) || !id.hasPrefix("five_hour")) }
        var counted: [(account: Account, window: UsageWindow)] = []
        var missing: [String] = []
        for account in included {
            let window = account.windows.first { $0.id == id }
            if let window, window.percentage.isFinite, window.resetsAt.map({ $0 > now }) ?? true {
                counted.append((account, window))
            } else if window != nil || account.windows.isEmpty || everyPlanHas.contains(id) {
                missing.append(account.label)
            }
        }
        let weights = counted.map { weight(plan: $0.account.plan) }
        let known = !counted.isEmpty && weights.allSatisfy { $0 != nil }
        let basis: Basis = known ? .planSize : .equal
        let used = zip(counted, weights).map { entry, weight in (known ? weight! : 1, entry.window.percentage) }
        let total = used.reduce(0) { $0 + $1.0 }
        let percentage = total > 0 ? used.reduce(0) { $0 + $1.0 * $1.1 } / total : .nan
        let breakdown = counted.map { "\($0.account.label) \($0.window.usedText)" }.joined(separator: " · ")
        let renewals = counted.map { entry in
            "\(entry.account.label) \(entry.window.usedText)" + (entry.window.resetsAt.map { " · resets \(resetClock($0, now: now))" } ?? "")
        }.joined(separator: " · ")
        let labels = counted.isEmpty ? included.map(\.label) : counted.map(\.account.label)
        let basisDescription = basis == .planSize ? "Weighted by plan size"
            : "Treats \(labels.joined(separator: " and ")) as plans of the same size"
        let shown = counted.first?.window ?? included.lazy.compactMap { $0.windows.first { $0.id == id } }.first
        let title = shown?.title ?? id
        return Combined(percentage: percentage, basis: basis, missing: missing, breakdown: breakdown, renewals: renewals,
                        basisDescription: basisDescription,
                        window: UsageWindow(id: id, title: title, percentage: percentage, resetsAt: nil, duration: shown?.duration))
    }
}
