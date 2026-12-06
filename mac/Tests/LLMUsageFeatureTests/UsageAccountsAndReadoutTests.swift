import AppKit
import Foundation
import Testing
@testable import LLMUsageFeature

@Suite struct UsageAccountsAndReadoutTests {
    private let base: TimeInterval = 1_800_000_000
    private var now: Date { Date(timeIntervalSince1970: base) }

    // MARK: - Claude Ultra session limit hiding (commit e339c48)

    @Test func claudeUltraPlanIsRecognizedAndHasNoSessionLimit() {
        #expect(claudePlanName(["organizationType": "claude_ultra", "organizationRateLimitTier": "default_claude_ultra"]) == "Ultra")
        #expect(claudePlanName(["organizationType": "claude_max", "organizationRateLimitTier": "default_claude_max_20x"]) == "Max 20×")
        #expect(claudePlanName(["organizationType": "claude_max", "organizationRateLimitTier": "default_claude_max_5x"]) == "Max 5×")
        #expect(claudePlanName(["organizationType": "team"]) == "Team")
        #expect(claudePlanName(["organizationType": "enterprise"]) == "Enterprise")
        #expect(claudePlanName(["organizationType": "claude_pro"]) == "Pro")
        #expect(claudePlanName([:]) == nil)
        #expect(!claudePlanHasSession("Ultra"))
        #expect(claudePlanHasSession("Max 20×"))
        #expect(claudePlanHasSession("Pro"))
        #expect(claudePlanHasSession(nil))
    }

    @MainActor @Test func claudeUltraHidesSessionLimitInWindowsCombinationAndMenuBar() {
        let usage = Usage(limits: [
            Limit(id: "five_hour", label: "Session", pct: 25, resetsAt: now.addingTimeInterval(3600), window: 5 * 3600),
            Limit(id: "seven_day", label: "Week", pct: 64, resetsAt: now.addingTimeInterval(3 * 86_400), window: 7 * 86_400),
        ])
        let ultraWindows = LLMUsageModel.windows(usage, claude: true, plan: "Ultra", now: now)
        #expect(ultraWindows.map(\.id) == ["seven_day"], "Ultra drops five_hour and never synthesizes a Session row")

        // A renewed session on a non-Ultra plan keeps its row as unknown (NaN).
        let renewed = Usage(limits: [
            Limit(id: "five_hour", label: "Session", pct: 21, resetsAt: now.addingTimeInterval(-60), window: 5 * 3600),
            Limit(id: "seven_day", label: "Week", pct: 12, resetsAt: now.addingTimeInterval(4 * 86_400), window: 7 * 86_400),
        ])
        let proWindows = LLMUsageModel.windows(renewed, claude: true, plan: "Pro", now: now)
        #expect(proWindows.map(\.id) == ["five_hour", "seven_day"])
        #expect(proWindows[0].percentage.isNaN)
        #expect(proWindows[0].usedText == "—")
        #expect(proWindows[1].percentage == 12)

        // Combination: Ultra neither counts nor is listed as missing for five_hour.
        let proAccount = ClaudeAccountsCombination.Account(label: "A", plan: "Pro", windows: [
            UsageWindow(id: "five_hour", title: "Session", percentage: 40, resetsAt: now.addingTimeInterval(3600), duration: 5 * 3600),
        ])
        let ultraAccount = ClaudeAccountsCombination.Account(label: "B", plan: "Ultra", windows: [
            UsageWindow(id: "seven_day", title: "Week", percentage: 10, resetsAt: now.addingTimeInterval(86_400), duration: 7 * 86_400),
        ])
        let combined = ClaudeAccountsCombination.combine([proAccount, ultraAccount], window: "five_hour", now: now)
        #expect(combined.percentage == 40)
        #expect(combined.missing.isEmpty)
        #expect(combined.breakdown == "A 40%")

        // Menu bar face: Ultra falls back to its Week when menu bar shows Session.
        let summaryA = UsageAccountSummary(
            id: "/a", label: "A", shortLabel: "A",
            windows: [UsageWindow(id: "five_hour", title: "Session", percentage: 37.4, resetsAt: now.addingTimeInterval(3600), duration: 5 * 3600),
                      UsageWindow(id: "seven_day", title: "Week", percentage: 12, resetsAt: now.addingTimeInterval(86_400), duration: 7 * 86_400)],
            plan: "Pro", sources: [], age: now, readingSource: "Claude app", stale: false, status: nil, included: true, needsLiveSetup: false, mergedNote: nil)
        let summaryB = UsageAccountSummary(
            id: "/b", label: "B", shortLabel: "B",
            windows: [UsageWindow(id: "seven_day", title: "Week", percentage: 64.9, resetsAt: now.addingTimeInterval(86_400), duration: 7 * 86_400)],
            plan: "Ultra", sources: [], age: now, readingSource: "Claude app", stale: false, status: nil, included: true, needsLiveSetup: false, mergedNote: nil)
        let face = UsageReadoutFace(accounts: [summaryA, summaryB], window: "session")
        #expect(face.labels == ["A", "B"])
        #expect(face.values == ["37%", "64%"])
    }

    // MARK: - Window pace & rounding

    @Test func usageWindowPaceElapsedAndRounding() {
        func window(_ used: Double, remaining: Double = 302_400, duration: Double? = 604_800) -> UsageWindow {
            UsageWindow(id: "week", title: "Week", percentage: used, resetsAt: now.addingTimeInterval(remaining), duration: duration)
        }
        #expect(window(50).pace(at: now) == "On pace")
        #expect(window(68).pace(at: now) == "Ahead of pace")
        #expect(window(12).pace(at: now) == "Under pace")
        #expect(window(100).pace(at: now) == "Limit reached")
        #expect(window(.nan).pace(at: now) == nil)
        #expect(window(50, duration: nil).pace(at: now) == nil)
        #expect(window(50, remaining: -1).pace(at: now) == nil)
        #expect(window(50, remaining: 700_000).pace(at: now) == nil)

        #expect(window(99.6).usedText == "99%")
        #expect(window(99.6).leftText == "1% left")
        #expect(window(100).usedText == "100%")
        #expect(window(100).leftText == "0% left")
        #expect(window(0.4).usedText == "0%")
        #expect(window(0.4).leftText == "100% left")
        #expect(window(.nan).usedText == "—")
        #expect(window(.nan).leftText == nil)
        #expect(window(50).shortTitle == "7d")
        #expect(UsageWindow(id: "five_hour", title: "Session", percentage: 20, resetsAt: nil, duration: 5 * 3600).shortTitle == "5h")
    }

    // MARK: - Claude Desktop usage

    private func desktopHistory(version: Int = 2, _ samples: [(offset: TimeInterval, org: String?, used: [String: Any])]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "samples": samples.map { sample -> [String: Any] in
            var entry: [String: Any] = ["t": (base + sample.offset) * 1000]
            if let org = sample.org { entry["org"] = org }
            if version == 1 { entry.merge(sample.used) { $1 } } else { entry["u"] = sample.used }
            return entry
        }])
    }

    @Test func claudeDesktopParsesBothVersionsInfersRenewalsAndExpiresWindows() throws {
        for version in [1, 2] {
            let data = try desktopHistory(version: version, [
                (-600, "org-a", ["fh": 10, "sd": 20]),
                (0, "org-a", ["fh": 12.5, "sd": 140, "so": 7, "sn": -3]),
            ])
            let reading = try #require(ClaudeDesktopUsage.reading(from: data))
            #expect(reading.observedAt == now)
            #expect(reading.organization == "org-a")
            #expect(reading.limits.map(\.id) == ["five_hour", "seven_day", "seven_day_sonnet", "seven_day_opus"])
            #expect(reading.limits.map(\.pct) == [12.5, 100, 0, 7])
        }
        #expect(ClaudeDesktopUsage.reading(from: try desktopHistory(version: 3, [(0, nil, ["fh": 10])])) == nil)
        #expect(ClaudeDesktopUsage.reading(from: Data("not json".utf8)) == nil)

        let pinned = try #require(ClaudeDesktopUsage.reading(from: try desktopHistory([
            (-900, "org-a", ["fh": 0, "sd": 80]),
            (-300, "org-b", ["fh": 90, "sd": 1]),
            (300, "org-a", ["fh": 4, "sd": 2]),
            (900, "org-a", ["fh": 9, "sd": 3]),
        ])))
        #expect(pinned.limits.first { $0.id == "five_hour" }?.resetsAt == Date(timeIntervalSince1970: base + 5 * 3600))
        #expect(pinned.limits.first { $0.id == "seven_day" }?.resetsAt == Date(timeIntervalSince1970: base + 7 * 86_400))

        let reading = ClaudeDesktopReading(observedAt: now, organization: nil, limits: [
            Limit(id: "five_hour", label: "Session", pct: 40, resetsAt: nil, window: 5 * 3600),
            Limit(id: "seven_day", label: "Week", pct: 60, resetsAt: now.addingTimeInterval(3 * 86_400), window: 7 * 86_400),
        ])
        #expect(reading.usage(at: now.addingTimeInterval(3600))?.limits.map(\.id) == ["five_hour", "seven_day"])
        #expect(reading.usage(at: now.addingTimeInterval(6 * 3600))?.limits.map(\.id) == ["seven_day"])
        #expect(reading.usage(at: now.addingTimeInterval(4 * 86_400)) == nil)
        #expect(reading.usage(at: now.addingTimeInterval(-3600)) == nil)
    }

    @Test func claudeDesktopMatchesPlanByOrganizationAndCachesUnchangedFiles() throws {
        let home = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("Library/Application Support/Claude-Account-B")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try desktopHistory([(0, "org-b", ["fh": 40])]).write(to: ClaudeDesktopUsage.historyURL(folder: folder))
        let profiles = ["org-a", "org-b"].map { home.appendingPathComponent(".claude-\($0)/.claude.json") }
        for (url, (org, type)) in zip(profiles, [("org-a", "claude_max"), ("org-b", "claude_pro")]) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"oauthAccount":{"organizationUuid":"\#(org)","organizationType":"\#(type)"}}"#.utf8).write(to: url)
        }
        let files = ClaudeDesktopFiles()
        let reading = try #require(readClaudeDesktop(folder: folder, profiles: profiles, files: files))
        #expect(reading.plan == "Pro")
        #expect(readClaudeDesktop(folder: folder, profiles: profiles, files: files)?.plan == "Pro")
        #expect(readClaudeDesktop(folder: folder, profiles: [profiles[0]])?.plan == nil)
    }

    // MARK: - Multi-account matching, labels & combination

    @Test func claudeAccountMatchingAndLabelsHandleSharedDefaultProfileAndMerges() async throws {
        let home = URL(fileURLWithPath: "/fixture/home")
        func app(_ name: String, _ org: String?) -> ClaudeAccountMatching.App {
            .init(folder: home.appendingPathComponent("Library/Application Support/\(name)"), organization: org)
        }
        func profile(_ name: String, _ org: String?) -> ClaudeAccountMatching.Profile {
            let folder = home.appendingPathComponent(name)
            let file = name == ".claude" ? home.appendingPathComponent(".claude.json") : folder.appendingPathComponent(".claude.json")
            return .init(folder: folder, file: file, organization: org)
        }

        // Shared ~/.claude naming B still stays paired with A when B has its own folder.
        let paired = ClaudeAccountMatching.accounts(
            apps: [app("Claude", "org-1"), app("Claude-Account-B", "org-2")],
            profiles: [profile(".claude", "org-2"), profile(".claude-account-b", "org-2")],
            home: home)
        #expect(paired.map(\.defaultLabel) == ["A", "B"])
        #expect(paired[0].codeFolder?.lastPathComponent == ".claude")
        #expect(paired[1].codeFolder?.lastPathComponent == ".claude-account-b")

        // App folders of the same organization merge into one account.
        let merged = ClaudeAccountMatching.accounts(
            apps: [app("Claude", "org-1"), app("Claude-2", "org-1"), app("Claude-3", nil)],
            profiles: [], home: home)
        #expect(merged.count == 2)
        #expect(merged[0].mergedDescription == "Claude and Claude-2 are signed in to the same account")
        #expect(merged[1].mergedDescription == nil)

        // Labels: unique renaming, truncation, reset on empty, inclusion toggle.
        let local = await MainActor.run { UsageLocalStore(persistence: UsageLocalMemory()) }
        await MainActor.run {
            let labels = ClaudeAccountLabels(local: local)
            #expect(labels.label(for: paired[0]) == "A")
            let kept = labels.rename(paired[0], to: "  Personal Work Account Exceeding Limit  ", among: paired)
            #expect(kept.count <= ClaudeAccountLabels.maximumLength)
            let collision = labels.rename(paired[1], to: kept, among: paired)
            #expect(collision.hasSuffix(" 2"))
            labels.rename(paired[0], to: "   ", among: paired)
            #expect(labels.label(for: paired[0]) == "A")
            labels.setIncluded(false, for: paired[1])
            #expect(!labels.isIncluded(paired[1]))
            #expect(labels.isIncluded(paired[0]))
        }
    }

    @Test func claudeAccountDiscoveryFindsAppsAndLoggedInProfilesOnly() throws {
        let home = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let appA = home.appendingPathComponent("Library/Application Support/Claude")
        let appOther = home.appendingPathComponent("Library/Application Support/ClaudeUsageBar")
        try FileManager.default.createDirectory(at: appA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appOther, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: appA.appendingPathComponent(ClaudeDesktopUsage.historyFileName))
        try Data("{}".utf8).write(to: appOther.appendingPathComponent(ClaudeDesktopUsage.historyFileName))

        let codeWork = home.appendingPathComponent(".claude-work")
        let codeEmpty = home.appendingPathComponent(".claude-empty")
        try FileManager.default.createDirectory(at: codeWork, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codeEmpty, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"organizationUuid":"org-work"}}"#.utf8).write(to: codeWork.appendingPathComponent(".claude.json"))
        try Data("{}".utf8).write(to: codeEmpty.appendingPathComponent(".claude.json"))

        let found = ClaudeAccountDiscovery.sources(home: home, environment: [:])
        #expect(found.count == 2)
        if case .app(let folder) = found[0] {
            #expect(folder.standardizedFileURL.path == appA.standardizedFileURL.path)
        } else {
            Issue.record("Expected first source to be .app")
        }
        #expect(found[1].folder.lastPathComponent == ".claude-work")
    }

    @Test func claudeAccountsCombinationWeightsByPlanSizeOrEqualAndTracksMissing() {
        func acct(_ label: String, plan: String? = nil, included: Bool = true, session: Double, resets: TimeInterval? = 3600) -> ClaudeAccountsCombination.Account {
            .init(label: label, included: included, plan: plan, windows: [
                UsageWindow(id: "five_hour", title: "Session", percentage: session, resetsAt: resets.map { now.addingTimeInterval($0) }, duration: 5 * 3600),
            ])
        }
        let weighted = ClaudeAccountsCombination.combine([acct("A", plan: "Max 20×", session: 40), acct("B", plan: "Pro", session: 82)],
                                                         window: "five_hour", now: now)
        #expect(weighted.basis == .planSize)
        #expect(weighted.basisDescription == "Weighted by plan size")
        #expect(abs(weighted.percentage - (20 * 40 + 82) / 21.0) < 1e-9)

        let equal = ClaudeAccountsCombination.combine([acct("A", plan: "Team", session: 30), acct("B", plan: "Pro", session: 80)],
                                                      window: "five_hour", now: now)
        #expect(equal.basis == .equal)
        #expect(abs(equal.percentage - 55) < 1e-9)

        let mixed = ClaudeAccountsCombination.combine([
            acct("A", plan: "Pro", session: 30),
            acct("B", plan: "Pro", session: .nan),
            acct("C", plan: "Pro", session: 90, resets: -60),
            acct("D", plan: "Pro", included: false, session: 100),
        ], window: "five_hour", now: now)
        #expect(mixed.percentage == 30)
        #expect(mixed.missing == ["B", "C"])
    }

    // MARK: - Menu bar readout & meter designs

    @MainActor @Test func menuBarReadoutFacesDescriptionsAndMeterStyles() {
        let windows = [
            UsageWindow(id: "five_hour", title: "Session", percentage: 37.4, resetsAt: now.addingTimeInterval(3600), duration: 5 * 3600),
            UsageWindow(id: "seven_day", title: "Week", percentage: 81.9, resetsAt: now.addingTimeInterval(3 * 86_400), duration: 7 * 86_400),
        ]
        var face = UsageReadoutFace(provider: "Claude", windows: windows)
        #expect(face.labels == ["5h", "7d"])
        #expect(face.values == ["37%", "81%"])
        #expect(face.meter == nil, "Numbers style uses the readout renderer directly")

        // Equal faces with NaN stay equal so SwiftUI skips redraws.
        let nanA = UsageReadoutFace(provider: "Claude", windows: [UsageWindow(id: "five_hour", title: "Session", percentage: .nan, resetsAt: nil, duration: 5 * 3600)])
        let nanB = UsageReadoutFace(provider: "Claude", windows: [UsageWindow(id: "five_hour", title: "Session", percentage: .nan, resetsAt: nil, duration: 5 * 3600)])
        #expect(nanA == nanB)

        // Every style and palette renders a valid 22pt image; only clean is template.
        for style in UsageMenuBarStyle.allCases {
            for palette in UsageMenuBarPalette.allCases {
                for dark in [false, true] {
                    face.style = style
                    face.palette = palette
                    face.dark = palette != .clean && dark
                    let img = UsageReadout.image(face)
                    #expect(img.size.height == UsageReadout.height)
                    #expect(img.size.width > 0)
                    #expect(img.isTemplate == (palette == .clean))
                }
            }
        }

        // Steps rounding: 0 -> 0, tiny >0 -> 1, 1.0 -> 5.
        #expect(UsageMenuBarMeter.litSteps(nil) == 0)
        #expect(UsageMenuBarMeter.litSteps(0) == 0)
        #expect(UsageMenuBarMeter.litSteps(0.01) == 1)
        #expect(UsageMenuBarMeter.litSteps(0.5) == 3)
        #expect(UsageMenuBarMeter.litSteps(1.0) == 5)

        // At most 3 accounts in face, all 4 in description, never an email address.
        let summaries = ["A", "B", "C", "D"].map { label in
            UsageAccountSummary(id: "/\(label)", label: label, shortLabel: label, windows: windows, plan: "Pro",
                                sources: ["Claude app · Claude-\(label)"], age: now.addingTimeInterval(-120),
                                readingSource: "Claude app", stale: label == "B", status: nil, included: true, needsLiveSetup: false, mergedNote: nil)
        }
        let multiFace = UsageReadoutFace(accounts: summaries, window: "session")
        #expect(multiFace.labels == ["A", "B", "C"])
        #expect(multiFace.dimmedEntries == [false, true, false])
        let desc = UsageReadout.description(accounts: summaries, now: now)
        for label in ["A", "B", "C", "D"] { #expect(desc.contains("\(label) · Session 37% used")) }
        #expect(!desc.contains("@"))

        // Popup footer tone.
        #expect(UsagePopupStatus.tone(age: nil, warning: nil) == .off)
        #expect(UsagePopupStatus.tone(age: now, warning: nil) == .good)
        #expect(UsagePopupStatus.tone(age: now, warning: "stale") == .warning)
    }

    // MARK: - ClaudeCodeCLI & ClaudeSignIn launcher

    @Test func claudeCodeCLIEnvironmentQuotingAndLauncherPlist() throws {
        let home = URL(fileURLWithPath: "/Users/someone")
        let inherited = ["HOME": "/Users/someone", "USER": "someone", "ANTHROPIC_API_KEY": "secret", "HTTPS_PROXY": "http://proxy:8080"]
        let personal = ClaudeCodeCLI.environment(inherited, directory: ClaudePaths.defaultDirectory(home: home), home: home)
        #expect(personal["ANTHROPIC_API_KEY"] == nil)
        #expect(personal["CLAUDE_CONFIG_DIR"] == nil)
        #expect(personal["HTTPS_PROXY"] == "http://proxy:8080")

        let work = ClaudeCodeCLI.environment(inherited, directory: home.appendingPathComponent(".claude-work"), home: home)
        #expect(work["CLAUDE_CONFIG_DIR"] == "/Users/someone/.claude-work")

        let cmd = ClaudeCodeCLI.signInCommand(executable: URL(fileURLWithPath: "/Users/it's/claude"),
                                              directory: home.appendingPathComponent(".claude-work"), home: home)
        #expect(cmd == "exec '/usr/bin/env' 'CLAUDE_CONFIG_DIR=/Users/someone/.claude-work' '/Users/it'\\''s/claude' 'auth' 'login'")

        #expect(ClaudeCodeCLI.executable(home: home, environment: ["PATH": ".:rel:/opt/bin"],
                                         isExecutable: { $0 == "./claude" || $0 == "/opt/bin/claude" })?.path == "/opt/bin/claude")

        let past = (base - 60) * 1000, future = (base + 3600) * 1000
        #expect(claudeCodeLoginLapsed([["accessToken": "a", "refreshToken": "r", "expiresAt": past]], now: now))
        #expect(!claudeCodeLoginLapsed([["accessToken": "a", "refreshToken": "r", "expiresAt": future]], now: now))
        #expect(!claudeCodeLoginLapsed([["accessToken": "a", "expiresAt": past]], now: now))

        let temp = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = try ClaudeSignIn.launcher(command: cmd, directory: temp)
        let plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        #expect(plist["CommandString"] as? String == cmd)
        #expect(plist["RunCommandAsShell"] as? Bool == false)
    }
}
