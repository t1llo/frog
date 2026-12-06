import Foundation
import FrogCore
import XCTest
@testable import AppCleanerFeature

/// Rules the rebuild adds or leans on: tricky names and shared group containers in a fake home, Frog's own apps,
/// suites in subfolders, the command bar's "Remove app…", the feature's start/stop cycle, and the promise that
/// nothing is ever deleted outright.
final class AppCleanerMatchingTests: XCTestCase {
    private func identity(_ name: String, _ bundleID: String, groups: [String] = [], teamID: String? = nil,
                          in fixture: CleanerFixture) -> AppIdentity {
        AppIdentity(path: fixture.system.appendingPathComponent("Applications/\(name).app").path, name: name,
                    bundleID: bundleID, bundleName: name, executableName: name, teamID: teamID, appGroups: groups)
    }

    private func scan(_ app: AppIdentity, others: [AppIdentity], fixture: CleanerFixture) throws -> [String: CleanerItem] {
        let roots = fixture.roots
        let scanner = LeftoverScanner(roots: roots, safety: CleanerSafety(roots: roots))
        let items = try scanner.scan(app: app, otherApps: others)
        return Dictionary(items.dropFirst().map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func testTrickyNamesInAFakeHome() throws {
        let fixture = try CleanerFixture()
        defer { fixture.remove() }
        let team = "BQR82RBBHL"
        let slack = identity("Slack", "com.tinyspeck.slackmacgap", groups: ["\(team).com.tinyspeck.slackmacgap"],
                             teamID: team, in: fixture)
        try fixture.app("Slack", bundleID: slack.bundleID)
        let slacker = identity("Slacker", "org.example.slacker", in: fixture)
        let notes = identity("Notes Pro", "com.example.notespro", in: fixture)

        try fixture.item(.applicationSupport, "Slack")
        try fixture.item(.applicationSupport, "Slacker")
        try fixture.item(.applicationSupport, "Notes")
        try fixture.item(.caches, "com.tinyspeck.slackmacgap.ShipIt")
        try fixture.item(.caches, "com.tinyspeck.slackmacgapbeta")
        try fixture.item(.preferences, "com.tinyspeck.slackmacgap.plist", directory: false)
        try fixture.item(.preferences, "com.tinyspeck.slack.plist", directory: false)
        try fixture.item(.savedState, "com.tinyspeck.slackmacgap.savedState")
        try fixture.item(.cookies, "com.tinyspeck.slackmacgap.binarycookies", directory: false)
        try fixture.item(.httpStorages, "com.tinyspeck.slackmacgap")
        try fixture.item(.webKit, "com.tinyspeck.slackmacgap")
        try fixture.item(.logs, "Slack Helper (Renderer)")
        try fixture.item(.groupContainers, "\(team).com.tinyspeck.slackmacgap")
        try fixture.item(.groupContainers, "\(team).unrelated")
        try fixture.item(.containers, "com.tinyspeck.slackmacgap")

        let found = try scan(slack, others: [slacker, notes], fixture: fixture)

        XCTAssertEqual(found["Slack"]?.confidence, .likely, "A folder named exactly after a distinctive app name")
        XCTAssertNil(found["Slacker"], "Named exactly after another installed app: it is that app's")
        XCTAssertNil(found["Notes"], "A generic name is never Slack's")
        XCTAssertEqual(found["com.tinyspeck.slackmacgap.ShipIt"]?.confidence, .certain, "The bundle ID and a dot")
        XCTAssertNotEqual(found["com.tinyspeck.slackmacgapbeta"]?.confidence, .certain, "No dot after the ID: not certain")
        XCTAssertNil(found["com.tinyspeck.slackmacgapbeta"].flatMap { $0.isPreselected ? $0 : nil }, "and never ticked")
        XCTAssertNil(found["com.tinyspeck.slack.plist"].flatMap { $0.confidence >= .likely ? $0 : nil },
                     "A shorter ID of the same developer is not the app's")
        for name in ["com.tinyspeck.slackmacgap.plist", "com.tinyspeck.slackmacgap.savedState",
                     "com.tinyspeck.slackmacgap.binarycookies"] {
            XCTAssertEqual(found[name]?.confidence, .certain, name)
        }
        XCTAssertEqual(found["com.tinyspeck.slackmacgap.plist"]?.kind, .preferences)
        XCTAssertEqual(found["Slack Helper (Renderer)"]?.confidence, .possible, "Only contains the name")
        XCTAssertEqual(found["\(team).com.tinyspeck.slackmacgap"]?.kind, .groupContainer)
        XCTAssertEqual(found["\(team).com.tinyspeck.slackmacgap"]?.confidence, .certain)
        XCTAssertEqual(found["\(team).unrelated"]?.confidence ?? .possible, .possible,
                       "Another group of the same team is at most a possible match")
        XCTAssertEqual(found["com.tinyspeck.slackmacgap"]?.kind, .container, "The container is probed by its exact name")
        let roots = fixture.roots
        let paths = try LeftoverScanner(roots: roots, safety: CleanerSafety(roots: roots))
            .scan(app: slack, otherApps: [slacker, notes]).map(\.url.path)
        XCTAssertTrue(paths.contains { $0.contains("/HTTPStorages/") })
        XCTAssertTrue(paths.contains { $0.contains("/WebKit/") })
    }

    func testAGroupContainerTwoAppsDeclareIsSharedAndNeverTicked() throws {
        let fixture = try CleanerFixture()
        defer { fixture.remove() }
        let group = "ABCDE12345.group.com.example.suite"
        let writer = identity("Writer", "com.example.writer", groups: [group], teamID: "ABCDE12345", in: fixture)
        let reader = identity("Reader", "com.example.reader", groups: [group], teamID: "ABCDE12345", in: fixture)
        try fixture.app("Writer", bundleID: writer.bundleID)
        try fixture.item(.groupContainers, group)

        let found = try scan(writer, others: [reader], fixture: fixture)
        let item = try XCTUnwrap(found[group])
        XCTAssertEqual(item.confidence, .certain)
        XCTAssertEqual(item.sharedWith, ["Reader"])
        XCTAssertFalse(item.isPreselected, "Data another installed app uses is never ticked")
        XCTAssertEqual(CleanerGroupKind.of(item, showPossible: false), .shared)
    }

    func testFrogAndAppleAppsAreNeverOffered() throws {
        let fixture = try CleanerFixture()
        defer { fixture.remove() }
        let roots = fixture.roots, safety = CleanerSafety(roots: roots)
        func refusal(_ bundleID: String) -> String? {
            let app = identity("Some", bundleID, in: fixture)
            return CleanerModel.refusal(for: app, roots: roots, safety: safety, ownBundleID: "xyz.beffa.frog.next")
        }
        XCTAssertEqual(refusal("xyz.beffa.frog"), CleanerModel.frogItself)
        XCTAssertEqual(refusal("xyz.beffa.frog.next"), CleanerModel.frogItself)
        XCTAssertEqual(refusal("XYZ.Beffa.Frog.Beta"), CleanerModel.frogItself)
        XCTAssertEqual(refusal("com.apple.Safari"), CleanerModel.appleApp)
        XCTAssertNil(refusal("xyz.beffa.froggy"), "Only Frog's own IDs")
        XCTAssertNil(refusal("com.example.app"))
        let outside = AppIdentity(path: fixture.home.appendingPathComponent("Downloads/Loose.app").path, name: "Loose",
                                  bundleID: "com.example.loose")
        XCTAssertEqual(CleanerModel.refusal(for: outside, roots: roots, safety: safety, ownBundleID: "x.y.z"),
                       CleanerModel.outsideApplications)
    }

    func testFrogsOwnDataIsNeverALeftover() throws {
        let fixture = try CleanerFixture()
        defer { fixture.remove() }
        let support = try fixture.item(.applicationSupport, "Frog")
        let roots = fixture.roots
        let safety = CleanerSafety(roots: roots, protectedPaths: [support])
        XCTAssertEqual(safety.refusal(for: support.appendingPathComponent("settings.json"), purpose: .leftover),
                       "Frog never moves its own files.")
        let app = identity("Frog", "com.example.frog", in: fixture)
        try fixture.app("Frog", bundleID: app.bundleID)
        let items = try LeftoverScanner(roots: roots, safety: safety).scan(app: app, otherApps: [])
        XCTAssertFalse(items.contains { $0.url.lastPathComponent == "Frog" && $0.kind != .application })
    }

    func testSuiteAppsAreFoundUpToThreeFoldersDownButNeverInsideAnApp() throws {
        let fixture = try CleanerFixture()
        defer { fixture.remove() }
        let applications = fixture.system.appendingPathComponent("Applications")
        try fixture.app("Top", bundleID: "com.example.top")
        try fixture.app("Photo", bundleID: "com.example.photo", in: applications.appendingPathComponent("Adobe Photo 2025"))
        try fixture.app("Deep", bundleID: "com.example.deep", in: applications.appendingPathComponent("a/b/c"))
        try fixture.app("Too deep", bundleID: "com.example.toodeep", in: applications.appendingPathComponent("a/b/c/d"))
        try fixture.app("Helper", bundleID: "com.example.helper",
                        in: applications.appendingPathComponent("Top.app/Contents/Library/LoginItems"))
        let found = SuiteApps.find(in: [applications]).map(\.lastPathComponent)
        XCTAssertEqual(Set(found), ["Photo.app", "Deep.app"], "Top-level apps come from the Apps service")
    }

    func testTheCommandBarVerbIsStripped() {
        XCTAssertEqual(CleanerCommand.appQuery("uninstall  Slack "), "Slack")
        XCTAssertEqual(CleanerCommand.appQuery("Remove slack"), "slack")
        XCTAssertNil(CleanerCommand.appQuery("remove"))
        XCTAssertNil(CleanerCommand.appQuery("slack"))
    }
}

/// Nothing in the cleaner deletes for good: every removal goes through the Trash.
final class AppCleanerNeverDeletesTests: XCTestCase {
    /// The calls that would delete an item for good. `PrivateFile` unlinks only its own temporary file, after the
    /// rename, and is the one exception.
    func testNoSourceFileCallsADeletingAPI() throws {
        // The test file resolves to mac/Tests/AppCleanerFeatureTests; the sources sit beside it.
        let package = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = package.appendingPathComponent("Sources/Features/AppCleanerFeature")
        let forbidden = ["removeItem(", "unlink(", "rmdir(", "removefile(", "remove(", "emptyTrash", "deleteItem", "rm -"]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            checked += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                for call in forbidden where code.contains(call) {
                    if file.lastPathComponent == "PrivateFile.swift", call == "unlink(", code.contains("temporary.path") { continue }
                    if call == "remove(", code.contains(".remove(") || code.contains("Removal") { continue }
                    XCTFail("\(file.lastPathComponent):\(number + 1) calls \(call)")
                }
            }
        }
        XCTAssertGreaterThan(checked, 10)
    }

    func testARemovalMovesEveryItemIntoTheTrashWithItsBytes() async throws {
        let fixture = try CleanerFixture()
        defer { fixture.remove() }
        let bundle = try fixture.app("Chatter", bundleID: "com.example.chatter")
        let cache = try fixture.item(.caches, "com.example.chatter", bytes: 4_096)
        let prefs = try fixture.item(.preferences, "com.example.chatter.plist", directory: false, bytes: 100)
        let roots = fixture.roots, safety = CleanerSafety(roots: roots)
        let app = try AppBundleInspector().identity(of: bundle)
        let items = try LeftoverScanner(roots: roots, safety: safety).scan(app: app, otherApps: [])
        let plan = RemovalPlan.make(app: app, items: items, selected: Set(items.map(\.id)), purpose: .leftover, safety: safety)
        let trashFolder = fixture.root.appendingPathComponent("Trash", isDirectory: true)
        let log = CleanerCallLog()
        let trash = FakeCleanerTrash(folder: trashFolder, log: log)
        let remover = CleanerRemover(trash: trash, system: FakeCleanerSystem(log: log), store: nil, safety: safety)
        let outcome = await remover.perform(plan, title: "Chatter", confirmForceQuit: { _ in false })

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.moved.count, 3)
        for original in [bundle, cache, prefs] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: original.path), "\(original.lastPathComponent) left its place")
        }
        let trashed = try FileManager.default.contentsOfDirectory(atPath: trashFolder.path).sorted()
        XCTAssertEqual(trashed, ["Chatter.app", "com.example.chatter", "com.example.chatter.plist"],
                       "Everything that left is in the Trash")
        let data = try Data(contentsOf: trashFolder.appendingPathComponent("com.example.chatter/data"))
        XCTAssertEqual(data.count, 4_096, "Contents travel with the folder")
        XCTAssertTrue(log.entries.allSatisfy { $0.hasPrefix("trash ") || $0.hasPrefix("finder ") || $0 == "automation" || $0 == "running" },
                      "Only Trash moves: \(log.entries)")
    }

    func testADiskWithoutATrashStopsInsteadOfDeleting() {
        let error = SystemCleanerTrash.trashFailure(CocoaError(.featureUnsupported))
        XCTAssertEqual(error as? CleanerError, .message("This disk has no Trash. Frog does not delete items for good."))
    }
}

@MainActor
final class AppCleanerFeatureLifecycleTests: XCTestCase {
    private func makeFeature(root: URL, settings: Data? = nil) -> (AppCleanerFeature, ActionRegistry) {
        let actions = ActionRegistry()
        let store = SettingsStore(persistence: MemorySettingsPersistence(settings))
        let context = FeatureContext(id: AppCleanerFeature.info.id, services: Services(), actions: actions, settingsStore: store)
        let feature = AppCleanerFeature(context: context)
        feature.makeDependencies = { .fake(root: root) }
        return (feature, actions)
    }

    func testStartRegistersRemoveAppAndStopLeavesNothing() async throws {
        let fixture = try AppFixture()
        defer { fixture.remove() }
        try fixture.app("Chatter", bundleID: "com.example.chatter")
        let (feature, actions) = makeFeature(root: fixture.root)
        for _ in 0..<2 {
            await feature.start()
            let action = try XCTUnwrap(actions.action(AppCleanerFeature.removeAction))
            XCTAssertEqual(action.title, "Remove app…")
            XCTAssertTrue(action.keywords.contains("uninstall"))
            let cleaner = feature.cleaner
            await cleaner.loadApps()
            XCTAssertEqual(cleaner.apps.map(\.identity.name), ["Chatter"])
            await feature.stop()
            XCTAssertNil(actions.action(AppCleanerFeature.removeAction))
            XCTAssertTrue(cleaner.isIdle, "Stopping drops what the cleaner read")
        }
    }

    func testRemoveAppOpensThePageOnTheNamedAppsReview() async throws {
        let fixture = try AppFixture()
        defer { fixture.remove() }
        try fixture.app("Chatter", bundleID: "com.example.chatter")
        try fixture.app("Chatter Pro", bundleID: "com.example.chatterpro")
        try fixture.item(.caches, "com.example.chatter", bytes: 10)
        let (feature, actions) = makeFeature(root: fixture.root)
        await feature.start()
        defer { Task { await feature.stop() } }
        let opened = CleanerCallLog()
        let token = NotificationCenter.default.addObserver(forName: .frogOpenFeaturePage, object: nil, queue: nil) { note in
            if let id = note.userInfo?["feature"] as? String { opened.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        try await actions.run(AppCleanerFeature.removeAction, ActionInput(source: .commandBar, text: "uninstall chatter"))
        XCTAssertEqual(opened.entries, ["app-cleaner"])
        XCTAssertEqual(feature.cleaner.review?.app.bundleID, "com.example.chatter", "An exact name opens its review")
        XCTAssertNil(feature.cleaner.pending, "Nothing moves from the command bar")

        try await actions.run(AppCleanerFeature.removeAction, ActionInput(source: .commandBar, text: "chat"))
        XCTAssertNil(feature.cleaner.review)
        XCTAssertEqual(feature.cleaner.search, "chat", "Anything else searches the list")
        XCTAssertEqual(feature.cleaner.visibleApps.count, 2)

        try await actions.run(AppCleanerFeature.removeAction, ActionInput(source: .commandBar, text: "Nothing Like It"))
        XCTAssertEqual(feature.cleaner.issue, CleanerModel.noApp("Nothing Like It"))

        try await actions.run(AppCleanerFeature.removeAction, ActionInput(source: .shortcut))
        XCTAssertNil(feature.cleaner.review)
        XCTAssertEqual(feature.cleaner.search, "")
        XCTAssertNil(feature.cleaner.issue)
    }

    func testSettingsDecodeLeniently() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(AppCleanerSettings.self, from: Data("{}".utf8)).possibleMatches, false)
        XCTAssertEqual(try decoder.decode(AppCleanerSettings.self, from: Data(#"{"possibleMatches":true}"#.utf8)).possibleMatches, true)
        XCTAssertEqual(try decoder.decode(AppCleanerSettings.self, from: Data(#"{"possibleMatches":"yes","x":1}"#.utf8)).possibleMatches, false)
        // A garbage settings file falls back to defaults in the store.
        let fixture = try AppFixture()
        defer { fixture.remove() }
        let garbage = Data(#"{"version":1,"features":{"app-cleaner":[1,2,3]}}"#.utf8)
        let (feature, _) = makeFeature(root: fixture.root, settings: garbage)
        XCTAssertFalse(feature.cleaner.showPossibleMatches)
        feature.setPossibleMatches(true)
        XCTAssertTrue(feature.cleaner.showPossibleMatches)
    }
}
