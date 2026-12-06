import Foundation
import Testing
@testable import FrogApps

@Suite struct MacSettingsTests {
    @Test func theCatalogueHasDistinctDestinationsEndingInSystemSettings() {
        let settings = SystemSettingsCatalog.defaults
        #expect(settings.count >= 50)
        #expect(Set(settings.map(\.id)).count == settings.count)
        for setting in settings {
            #expect(setting.destinations.first?.scheme == "x-apple.systempreferences")
            #expect(setting.destinations.last?.absoluteString == "x-apple.systempreferences:")
        }
        let camera = settings.first { $0.title == "Camera Permissions" }
        #expect(camera?.id == "mac-setting:com.apple.settings.PrivacySecurity.extension?Privacy_Camera")
        #expect(camera?.destinations.first?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        #expect(camera?.destinations.dropFirst().first?.absoluteString == "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")
        let wallpaper = settings.first { $0.title == "Wallpaper" }
        #expect(wallpaper?.destinations.map(\.absoluteString) == [
            "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.desktopscreeneffect",
            "x-apple.systempreferences:",
        ])
    }

    @Test func aPaneNamedOnlyByItsBundleGetsAReadableTitle() {
        #expect(SystemSettingsCatalog.readableTitle("HeadphoneSettingsExtension") == "Headphone")
        #expect(SystemSettingsCatalog.readableTitle("GameControllerSettingsExtension") == "Game Controller")
        #expect(SystemSettingsCatalog.readableTitle("Classroom-Settings.extension") == "Classroom")
        #expect(SystemSettingsCatalog.readableTitle("CDs & DVDs") == "CDs & DVDs")
        #expect(SystemSettingsCatalog.readableTitle("FollowUps") == "FollowUps")
        #expect(SystemSettingsCatalog.readableTitle("Extension") == "Extension")
    }

    @Test func eachPaneTakesTheIconSystemSettingsShows() {
        func info(icons: [String: Any]? = nil, file: String? = nil, representations: [[String: Any]] = []) -> [String: Any] {
            var info: [String: Any] = ["EXAppExtensionAttributes": ["SettingsExtensionAttributes": ["representations": representations]]]
            info["CFBundleIcons"] = icons
            info["CFBundleIconFile"] = file
            return info
        }
        let battery = [["sidebar-iconUTTypeIdentifier": "com.apple.battery", "predicate": "powersource.battery == YES"],
                       ["sidebar-iconUTTypeIdentifier": "com.apple.energy", "predicate": "powersource.battery != YES"]]
        #expect(SystemSettingIcon.resolve(info: info(representations: battery), bundlePath: "/x", facts: ["powersource.battery": true],
                                          hasType: { _ in true }) == .type(identifier: "com.apple.battery"))
        #expect(SystemSettingIcon.resolve(info: info(representations: battery), bundlePath: "/x", facts: ["powersource.battery": false],
                                          hasType: { _ in true }) == .type(identifier: "com.apple.energy"))
        // A type this Mac does not declare is skipped, and so is a placeholder icon named `icon`.
        #expect(SystemSettingIcon.resolve(info: info(file: "icon", representations: battery), bundlePath: "/x",
                                          facts: ["powersource.battery": true], hasType: { _ in false }) == nil)
        #expect(SystemSettingIcon.resolve(info: info(icons: [:]), bundlePath: "/x", facts: [:], hasType: { _ in true }) == .bundle(path: "/x"))
        #expect(SystemSettingIcon.holds("unknown == YES", facts: [:]) == nil)
        #expect(SystemSettingIcon.holds("a == MAYBE", facts: ["a": true]) == nil)
        #expect(SystemSettingIcon.typeIdentifier(fromKey: SystemSettingIcon.type(identifier: "x.y").key) == "x.y")
        #expect(SystemSettingIcon.typeIdentifier(fromKey: "/System/x") == nil)
    }

    @Test func discoveryEnrichesKnownPanesAndAddsNewOnes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-panes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func appex(_ name: String, id: String, title: String, allows: Bool = true, terms: [String: Any]? = nil) throws {
            let contents = root.appendingPathComponent("\(name).appex/Contents", isDirectory: true)
            let resources = contents.appendingPathComponent("Resources/en.lproj", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            let info: [String: Any] = [
                "CFBundleIdentifier": id, "CFBundleDisplayName": title, "CFBundleIconName": "Icon",
                "EXAppExtensionAttributes": ["SettingsExtensionAttributes": ["allowsXAppleSystemPreferencesURLScheme": allows]],
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            if let terms {
                try PropertyListSerialization.data(fromPropertyList: terms, format: .xml, options: 0)
                    .write(to: resources.appendingPathComponent("Pane.searchTerms"))
            }
        }
        try appex("Wallpaper", id: "com.apple.Wallpaper-Settings.extension", title: "Hintergrundbild",
                  terms: ["group": ["title": "Bildschirmschoner, Dynamic", "index": "Fotos"]])
        try appex("Classroom", id: "com.apple.Classroom-Settings.extension", title: "ClassroomSettingsExtension")
        try appex("Hidden", id: "com.apple.Hidden-Settings.extension", title: "Hidden", allows: false)
        try appex("Other", id: "org.example.Settings", title: "Other")
        let found = MacSettingsDiscovery.scan(root: root, legacyRoot: root, languages: ["en"], facts: [:])
        #expect(found.count == SystemSettingsCatalog.defaults.count + 1)
        let wallpaper = try #require(found.first { $0.paneID == "com.apple.Wallpaper-Settings.extension" })
        #expect(wallpaper.title == "Wallpaper")
        #expect(wallpaper.aliases.contains("Hintergrundbild"))
        #expect(wallpaper.keywords.contains("Bildschirmschoner"))
        #expect(wallpaper.keywords.contains("Fotos"))
        // The scan sees the temporary folder through /private; both spellings are the same folder.
        let expected = root.appendingPathComponent("Wallpaper.appex").resolvingSymlinksInPath().path
        if case .bundle(let path) = wallpaper.icon {
            #expect(URL(fileURLWithPath: path).resolvingSymlinksInPath().path == expected)
        } else {
            Issue.record("Wallpaper has no bundle icon: \(String(describing: wallpaper.icon))")
        }
        #expect(found.last?.title == "Classroom")
        #expect(!found.contains { $0.paneID == "com.apple.Hidden-Settings.extension" || $0.paneID == "org.example.Settings" })
    }

    @Test func discoveryPropagatesPrivacyIconToPermissionRowsAndMergesLegacyTerms() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-panes-legacy-\(UUID().uuidString)", isDirectory: true)
        let legacyRoot = root.appendingPathComponent("Legacy", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Privacy & Security extension with a legacy prefPane searchTerms bundle.
        let extContents = root.appendingPathComponent("Privacy.appex/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: extContents, withIntermediateDirectories: true)
        let extInfo: [String: Any] = [
            "CFBundleIdentifier": "com.apple.settings.PrivacySecurity.extension",
            "CFBundleDisplayName": "Privacy & Security",
            "CFBundleIconName": "PrivacyIcon",
            "EXAppExtensionAttributes": ["SettingsExtensionAttributes": [
                "allowsXAppleSystemPreferencesURLScheme": true,
                "legacyPrefPaneBundleName": "Security.prefPane",
            ]],
        ]
        try PropertyListSerialization.data(fromPropertyList: extInfo, format: .xml, options: 0)
            .write(to: extContents.appendingPathComponent("Info.plist"))
        let legacyResources = legacyRoot.appendingPathComponent("Security.prefPane/Contents/Resources/en.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyResources, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["group": ["title": "FileVaultKey"]], format: .xml, options: 0)
            .write(to: legacyResources.appendingPathComponent("Security.searchTerms"))

        let found = MacSettingsDiscovery.scan(root: root, legacyRoot: legacyRoot, languages: ["en"], facts: [:])
        let privacy = try #require(found.first { $0.paneID == "com.apple.settings.PrivacySecurity.extension" && $0.anchor == nil })
        #expect(privacy.keywords.contains("FileVaultKey"))
        let camera = try #require(found.first { $0.anchor == "Privacy_Camera" })
        #expect(camera.icon == privacy.icon)
        #expect(camera.icon != nil)
    }

    @Test func macSettingsIndexCoalescesConcurrentLoadsAndCaches() async {
        let counter = Counter()
        let index = MacSettingsIndex {
            counter.increment()
            return SystemSettingsCatalog.defaults
        }
        async let first = index.load()
        async let second = index.load()
        let (a, b) = await (first, second)
        #expect(a == b)
        _ = await index.load()
        #expect(counter.value == 1)
    }

    @Test func searchWordsAreBoundedAndDeduplicated() {
        let deep: Any = (0..<20).reduce(["title": "bottom"] as Any) { inner, _ in ["child": inner] }
        #expect(MacSettingsDiscovery.searchWords(deep).isEmpty)
        let many: [String: Any] = ["list": (0..<400).map { ["title": "word\($0)"] }]
        #expect(MacSettingsDiscovery.searchWords(many).count == 256)
        #expect(MacSettingsDiscovery.searchWords(["title": "A, a, B", "index": " ,C"]) == ["A", "B", "C"])
    }

    @MainActor
    @Test func openingTriesEachDestinationThenSystemSettings() {
        let camera = SystemSettingsCatalog.defaults.first { $0.title == "Camera Permissions" }!
        var tried: [String] = []
        #expect(MacSettingsNavigation.open(camera) { tried.append($0.absoluteString); return tried.count == 2 })
        #expect(tried.count == 2)
        tried = []
        #expect(!MacSettingsNavigation.open(camera) { tried.append($0.absoluteString); return false })
        #expect(tried.last?.hasPrefix("file:///System/Applications/System%20Settings.app") == true)
    }
}

@Suite struct FileSearchTests {
    @Test func shortTextOnlyAsksForNamesThatBeginWithIt() {
        #expect(SpotlightFileSearch.predicates(text: "ab").count == 1)
        #expect(SpotlightFileSearch.predicates(text: "abc").count == 2)
        #expect(SpotlightFileSearch.predicates(text: "  ").count == 1)
        #expect(SpotlightFileSearch.predicates(text: "").first?.predicateFormat.contains("kMDItemLastUsedDate") == true)
        let words = SpotlightFileSearch.predicate(text: "budget 2026").predicateFormat
        #expect(words.contains("\"budget\"") && words.contains("\"2026\""))
        #expect(SpotlightFileSearch.readLimit(text: "") == 8)
        #expect(SpotlightFileSearch.readLimit(text: "a") == 200)
    }

    @Test func mergedListsEachFileOnceLeadingQueryFirst() {
        let a = FileHit(path: "/a", isFolder: false), b = FileHit(path: "/b", isFolder: true), c = FileHit(path: "/c", isFolder: false)
        #expect(SpotlightFileSearch.merged([[b, a], [a, c]]) == [b, a, c])
        #expect(FileHit(path: "/Users/x/Doc.pdf", isFolder: false).name == "Doc.pdf")
    }

    @Test func predicateMatchesSyntheticDocumentsAndFoldersOnlyAndAcceptsTrickyText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func item(_ name: String, _ types: [String], daysAgo: Double = 0) -> [String: Any] {
            ["kMDItemFSName": name, "kMDItemContentTypeTree": types, "kMDItemLastUsedDate": now.addingTimeInterval(-daysAgo * 86_400)]
        }
        let doc = item("Café project.txt", ["public.content", "public.plain-text"])
        let folder = item("Café project", ["public.folder"])
        let app = item("Café project.app", ["public.folder", "com.apple.application-bundle"])
        let old = item("Old.txt", ["public.content"], daysAgo: 8)
        let recent = SpotlightFileSearch.predicate(text: "", now: now)
        #expect(recent.evaluate(with: doc))
        #expect(recent.evaluate(with: folder))
        #expect(!recent.evaluate(with: app))
        #expect(!recent.evaluate(with: old))
        let named = SpotlightFileSearch.predicate(text: "project CAFE", now: now)
        #expect(named.evaluate(with: doc))
        #expect(named.evaluate(with: folder))
        #expect(!named.evaluate(with: app))
        #expect(!named.evaluate(with: item("Other project.txt", ["public.content"])))
        // Tricky characters must build valid NSMetadataQuery predicates without throwing.
        for text in ["", "ac", "project CAFE", "it's", "a\"b", "100%", "*", "\\", "a(b)", "🐸", String(repeating: "long ", count: 40)] {
            for predicate in SpotlightFileSearch.predicates(text: text, now: now) {
                let query = NSMetadataQuery()
                query.predicate = predicate
                #expect(query.predicate != nil)
            }
        }
    }
}

/// Asks the real Spotlight, so it only runs when `FROG_LIVE_SPOTLIGHT=1` is set: CI machines may have no index.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FROG_LIVE_SPOTLIGHT"] != nil))
struct LiveSpotlightTests {
    @Test func findsAFolderOffTheMainThreadAndFinishes() async {
        let search = SpotlightFileSearch(scopes: ["/System/Applications"])
        var last: [FileHit] = []
        let clock = ContinuousClock(), start = clock.now
        for await hits in search.search("Utilities") { last = hits }
        print("live spotlight: \(last.count) hits in \(clock.now - start): \(last.prefix(3).map(\.path))")
        #expect(last.contains { $0.path == "/System/Applications/Utilities" && $0.isFolder })
    }

    @Test func cancellingStopsTheSearch() async {
        let search = SpotlightFileSearch()
        let task = Task { for await _ in search.search("a") {} }
        task.cancel()
        await task.value
    }
}
