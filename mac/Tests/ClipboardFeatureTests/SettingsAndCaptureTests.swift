import Foundation
import FrogCore
import FrogPasteboard
import FrogStorage
import Testing
@testable import ClipboardFeature

struct SettingsTests {
    private func decode(_ json: String) throws -> ClipboardSettings {
        try JSONDecoder().decode(ClipboardSettings.self, from: Data(json.utf8))
    }

    @Test func defaultsMatchTheOldApp() {
        let settings = ClipboardSettings()
        #expect(settings.shortcut == KeyCombo(keyCode: 9, modifiers: [.command, .shift]))
        #expect(settings.maxItems == 200)
        #expect(settings.keepFor == .month)
        #expect(settings.keepText && settings.keepLinks && settings.keepImages && settings.keepFiles)
        #expect(settings.ignoredApps.isEmpty)
    }

    @Test func emptyAndPartialFilesKeepTheDefaults() throws {
        #expect(try decode("{}") == ClipboardSettings())
        let partial = try decode(#"{"maxItems": 50, "keepImages": false}"#)
        #expect(partial.maxItems == 50)
        #expect(!partial.keepImages)
        #expect(partial.shortcut == ClipboardSettings.defaultShortcut)
        #expect(partial.keepFor == .month)
    }

    @Test func garbageFieldsFallBackOneByOne() throws {
        let settings = try decode(#"""
            {"shortcut": "cmd+v", "maxItems": "lots", "keepFor": "decade", "keepText": 3, "keepLinks": false,
             "ignoredApps": [{"bundleID": "com.a", "name": "A"}, 42, {"name": "no id"}, {"bundleID": "", "name": "x"},
                             {"bundleID": "com.a", "name": "Again"}, {"bundleID": "com.b", "name": "B"}]}
            """#)
        #expect(settings.shortcut == ClipboardSettings.defaultShortcut)
        #expect(settings.maxItems == 200)
        #expect(settings.keepFor == .month)
        #expect(settings.keepText)
        #expect(!settings.keepLinks)
        #expect(settings.ignoredApps.map(\.bundleID) == ["com.a", "com.b"])
    }

    @Test func aClearedShortcutStaysCleared() throws {
        var settings = ClipboardSettings()
        settings.shortcut = nil
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ClipboardSettings.self, from: data)
        #expect(decoded.shortcut == nil)
        #expect(try decode(#"{"shortcut": null}"#).shortcut == nil)
    }

    @Test func roundTrips() throws {
        var settings = ClipboardSettings()
        settings.shortcut = KeyCombo(keyCode: 11, modifiers: [.control, .option])
        settings.maxItems = 1000
        settings.keepFor = .forever
        settings.keepFiles = false
        settings.ignoredApps = [.init(bundleID: "com.x", name: "X")]
        let decoded = try JSONDecoder().decode(ClipboardSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test func itemCountsAreClamped() throws {
        #expect(try decode(#"{"maxItems": 0}"#).maxItems == 1)
        #expect(try decode(#"{"maxItems": 99999}"#).maxItems == 1000)
    }

    @Test func retentionFollowsTheSettings() {
        var settings = ClipboardSettings()
        settings.maxItems = 50
        settings.keepFor = .week
        #expect(settings.retention.maxCount == 50)
        #expect(settings.retention.maxAge == TimeInterval(7 * 86_400))
        settings.keepFor = .forever
        #expect(settings.retention.maxAge == nil)
    }

    @Test func policyFollowsTheSettings() {
        var settings = ClipboardSettings()
        settings.keepImages = false
        settings.keepLinks = false
        settings.ignoredApps = [.init(bundleID: "com.secret", name: "Secret")]
        #expect(settings.policy.kinds == [.text, .files])
        #expect(settings.policy.ignoredBundleIDs == ["com.secret"])
    }
}

struct CaptureTests {
    let all = RecordingPolicy()

    @Test func textKeepsItsSourceAndFormatting() throws {
        let snapshot = PasteboardSnapshot(changeCount: 1, kind: .richText, text: "Hello", rtf: Data("rtf".utf8),
                                          html: Data("<b>".utf8), source: SourceApp(bundleID: "com.apple.Safari", name: "Safari"),
                                          types: [PasteboardType.rtf, PasteboardType.string])
        let item = try ClipboardCapture.item(from: snapshot, policy: all).get()
        #expect(item.kind == .text)
        #expect(item.text == "Hello")
        #expect(item.payloads.map(\.type) == [ClipboardPayload.rtf, ClipboardPayload.html])
        #expect(item.source == ClipboardSource(bundleID: "com.apple.Safari", name: "Safari"))
    }

    @Test func aSourceNamedOnlyByIDGetsItsName() throws {
        let snapshot = PasteboardSnapshot(changeCount: 1, kind: .text, text: "x", source: SourceApp(bundleID: "com.a", name: nil))
        let item = try ClipboardCapture.item(from: snapshot, policy: all, sourceName: { $0 == "com.a" ? "App A" : nil }).get()
        #expect(item.source?.name == "App A")
    }

    @Test func linksFilesAndImages() throws {
        let link = PasteboardSnapshot(changeCount: 1, kind: .link, urls: [URL(string: "https://frog.app")!])
        #expect(try ClipboardCapture.item(from: link, policy: all).get().text == "https://frog.app")

        let files = PasteboardSnapshot(changeCount: 2, kind: .files, fileURLs: [URL(fileURLWithPath: "/tmp/a.txt"),
                                                                              URL(fileURLWithPath: "/tmp/b.txt")])
        let filesItem = try ClipboardCapture.item(from: files, policy: all).get()
        #expect(filesItem.kind == .files)
        #expect(filesItem.text == "/tmp/a.txt\n/tmp/b.txt")

        let image = PasteboardSnapshot(changeCount: 3, kind: .image, png: Data([1, 2, 3]))
        let imageItem = try ClipboardCapture.item(from: image, policy: all).get()
        #expect(imageItem.kind == .image)
        #expect(imageItem.payloads.map(\.type) == [ClipboardPayload.png])
    }

    @Test func secretsAreNeverKept() {
        let redacted = PasteboardSnapshot(changeCount: 1, kind: .redacted, flags: .concealed)
        #expect(ClipboardCapture.skip(redacted, policy: all) == .secret)
        let secretText = PasteboardSnapshot(changeCount: 1, kind: .text, text: "x", flags: .secretText)
        #expect(ClipboardCapture.skip(secretText, policy: all) == .secret)
        // Marked by type even if the flags missed it.
        let marked = PasteboardSnapshot(changeCount: 1, kind: .text, text: "x", types: [SecretMarkers.transient])
        #expect(ClipboardCapture.skip(marked, policy: all) == .secret)
        let manager = PasteboardSnapshot(changeCount: 1, kind: .text, text: "x", flags: .passwordManager)
        #expect(ClipboardCapture.skip(manager, policy: all) == .secret)
    }

    @Test func ignoredAppsAndKindsThatAreOff() {
        let policy = RecordingPolicy(kinds: [.text], ignoredBundleIDs: ["com.ignored"])
        let fromIgnored = PasteboardSnapshot(changeCount: 1, kind: .text, text: "x", source: SourceApp(bundleID: "com.ignored", name: nil))
        #expect(ClipboardCapture.skip(fromIgnored, policy: policy) == .ignoredApp)
        let image = PasteboardSnapshot(changeCount: 1, kind: .image, png: Data([1]))
        #expect(ClipboardCapture.skip(image, policy: policy) == .kindOff)
        let other = PasteboardSnapshot(changeCount: 1, kind: .other)
        #expect(ClipboardCapture.skip(other, policy: policy) == .nothingToKeep)
    }

    @Test func thumbnailsAreSmallAndKnowTheImageSize() throws {
        let png = makePNG(width: 1600, height: 400)
        let thumbnail = try #require(Thumbnail.make(from: png))
        #expect(thumbnail.width == 1600)
        #expect(thumbnail.height == 400)
        #expect(thumbnail.png.count < png.count || png.count < 10_000)
        #expect(Thumbnail.make(from: Data("not an image".utf8)) == nil)
        #expect(ClipboardCapture.imageText(width: 1600, height: 400) == "Image 1600 × 400")
        #expect(ClipboardCapture.imageText(width: nil, height: nil) == "Image")
    }

    @Test func contentKinds() {
        #expect(ClipboardContentKind("https://frog.app") == .link)
        #expect(ClipboardContentKind("me@example.com") == .email)
        #expect(ClipboardContentKind("~/Documents/a.txt") == .path)
        #expect(ClipboardContentKind("#a3d8af") == .color)
        #expect(ClipboardContentKind("1,234.5") == .number)
        #expect(ClipboardContentKind("git status") == .code)
        #expect(ClipboardContentKind("Hello there", formatted: true) == .richText)
        #expect(ClipboardContentKind("Hello there") == .text)
    }

    @Test func timestamps() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(RecentTimestamp.text(now.addingTimeInterval(-10), now: now) == "Just now")
        #expect(RecentTimestamp.text(now.addingTimeInterval(-12 * 60), now: now).hasSuffix("ago"))
    }
}
