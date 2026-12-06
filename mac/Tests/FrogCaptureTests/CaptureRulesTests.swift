import Foundation
import Testing
@testable import FrogCapture

@Suite struct CaptureRulesTests {
    let temporaryRoot = URL(fileURLWithPath: "/private/var/folders/xy/T/TemporaryItems")
    let desktop = URL(fileURLWithPath: "/Users/someone/Desktop")
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func classify(_ path: String, marked: Bool = true, age: TimeInterval = 1, regular: Bool = true,
                          prefix: String? = nil) -> CapturedFile? {
        let info = CaptureFileInfo(isRegularFile: regular, size: 100, created: now.addingTimeInterval(-age), hasScreenCaptureMark: marked)
        return CaptureRules.classify(URL(fileURLWithPath: path), info: info, temporaryRoot: temporaryRoot, saveFolder: desktop,
                                     namePrefix: prefix, now: now)
    }

    @Test func aMarkedScreenshotInTheSaveFolderCounts() throws {
        let file = try #require(classify("/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.00.png"))
        #expect(file.kind == .screenshot)
        #expect(!file.isTemporary)
        #expect(file.finalURL == file.url)
        #expect(file.name == "Screenshot 2026-11-07 at 10.00.00")
    }

    @Test func aMarkedImageWithAnyNameCounts() {
        #expect(classify("/Users/someone/Desktop/whatever.jpg") != nil)
    }

    @Test func anUnmarkedImageInTheSaveFolderIsLeftAlone() {
        #expect(classify("/Users/someone/Desktop/holiday.png", marked: false) == nil)
    }

    @Test func anUnmarkedFileWithAScreenshotNameCountsUntilTheMarkIsWritten() {
        #expect(classify("/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.00.png", marked: false) != nil)
        #expect(classify("/Users/someone/Desktop/Bildschirmfoto 2026-11-07 um 10.00.00.png", marked: false) != nil)
        #expect(classify("/Users/someone/Desktop/Screen Recording 2026-11-07 at 10.00.00.mov", marked: false)?.kind == .recording)
        #expect(classify("/Users/someone/Desktop/Screenshot of my app.png", marked: false) == nil)
    }

    @Test func aCustomNamePrefixCounts() {
        #expect(classify("/Users/someone/Desktop/Shot 2026-11-07 at 10.00.00.png", marked: false, prefix: "Shot") != nil)
        #expect(classify("/Users/someone/Desktop/Shot 2026-11-07 at 10.00.00.png", marked: false) == nil)
    }

    @Test func screencaptureuisTemporaryCopyCountsWithoutAMark() throws {
        let path = temporaryRoot.path + "/NSIRD_screencaptureui_ab12CD/Screenshot 2026-11-07 at 10.00.01.png"
        let file = try #require(classify(path, marked: false))
        #expect(file.isTemporary)
        #expect(file.finalURL.path == "/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.01.png")
    }

    @Test func otherAppsTemporaryFilesAreLeftAlone() {
        #expect(classify(temporaryRoot.path + "/NSIRD_swift-build_x/Screenshot 2026-11-07 at 10.00.01.png") == nil)
    }

    @Test func aRecordingInTheTemporaryFolderIsStillBeingRecorded() {
        #expect(classify(temporaryRoot.path + "/NSIRD_screencaptureui_ab/Screen Recording 2026-11-07 at 10.00.01.mov") == nil)
    }

    @Test func aMarkedRecordingInTheSaveFolderCounts() {
        #expect(classify("/Users/someone/Desktop/Screen Recording 2026-11-07 at 10.00.01.mov")?.kind == .recording)
    }

    @Test func hiddenOldOtherFolderAndOtherTypesNeverCount() {
        #expect(classify("/Users/someone/Desktop/.Screenshot 2026-11-07 at 10.00.00.png") == nil)
        #expect(classify("/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.00.png", age: 61) == nil)
        #expect(classify("/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.00.png", age: -60) == nil)
        #expect(classify("/Users/someone/Desktop/sub/Screenshot 2026-11-07 at 10.00.00.png") == nil)
        #expect(classify("/Users/someone/Documents/Screenshot 2026-11-07 at 10.00.00.png") == nil)
        #expect(classify("/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.00.pdf") == nil)
        #expect(classify("/Users/someone/Desktop/Screenshot 2026-11-07 at 10.00.00.png", regular: false) == nil)
    }

    @Test func extensionsAreCaseInsensitive() {
        #expect(CaptureRules.kind(of: URL(fileURLWithPath: "/a/B.PNG")) == .screenshot)
        #expect(CaptureRules.kind(of: URL(fileURLWithPath: "/a/B.MOV")) == .recording)
        #expect(CaptureRules.kind(of: URL(fileURLWithPath: "/a/B.txt")) == nil)
    }

    @Test func trailers() {
        let png = Fixture.png()
        #expect(CaptureRules.hasClosingTrailer(png.suffix(64), fileExtension: "png") == true)
        #expect(CaptureRules.hasClosingTrailer(png.prefix(png.count - 5).suffix(64), fileExtension: "PNG") == false)
        #expect(CaptureRules.hasClosingTrailer(Data([1, 2, 0xFF, 0xD9]), fileExtension: "jpg") == true)
        #expect(CaptureRules.hasClosingTrailer(Data([1, 2, 0xFF, 0xD9, 0, 0]), fileExtension: "jpeg") == true)
        #expect(CaptureRules.hasClosingTrailer(Data([0xFF, 0xD8, 0x12]), fileExtension: "jpg") == false)
        #expect(CaptureRules.hasClosingTrailer(Data(), fileExtension: "jpg") == false)
        #expect(CaptureRules.hasClosingTrailer(Data([1]), fileExtension: "heic") == nil)
    }

    @Test func theSaveFolderFollowsThePreference() throws {
        let folders = try Folders()
        let home = folders.root.realPath
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Pictures/Shots"), withIntermediateDirectories: true)
        #expect(SystemCaptureLocation.folder(location: nil, home: home).path == home.appendingPathComponent("Desktop").path)
        #expect(SystemCaptureLocation.folder(location: "", home: home).lastPathComponent == "Desktop")
        #expect(SystemCaptureLocation.folder(location: "~/Pictures/Shots", home: home).path
            == home.appendingPathComponent("Pictures/Shots").path)
        #expect(SystemCaptureLocation.folder(location: home.path + "/Pictures/Shots/", home: home).path
            == home.appendingPathComponent("Pictures/Shots").path)
        // A folder that is gone: macOS saves to the Desktop.
        #expect(SystemCaptureLocation.folder(location: "~/Gone", home: home).lastPathComponent == "Desktop")
    }

    @Test func pathsResolveAsFSEventsReportsThem() {
        #expect(URL(fileURLWithPath: "/var/folders").realPath.path == "/private/var/folders")
        #expect(URL(fileURLWithPath: "/tmp").realPath.path == "/private/tmp")
        #expect(URL(fileURLWithPath: "/no/such/folder").realPath.path == "/no/such/folder")
        #expect(CaptureEnvironment.systemTemporaryRoot.path.hasPrefix("/private/var/folders/"))
        #expect(CaptureEnvironment.systemTemporaryRoot.lastPathComponent == "TemporaryItems")
    }

    @Test func pixelSizesFitAndKeepTheirShape() {
        #expect(ScreenImages.pixelSize(points: CGSize(width: 800, height: 600), scale: 2, fitting: nil) == (1600, 1200))
        #expect(ScreenImages.pixelSize(points: CGSize(width: 800, height: 600), scale: 2,
                                       fitting: CGSize(width: 400, height: 400)) == (400, 300))
        #expect(ScreenImages.pixelSize(points: CGSize(width: 100, height: 50), scale: 1,
                                       fitting: CGSize(width: 400, height: 400)) == (100, 50))
        #expect(ScreenImages.pixelSize(points: .zero, scale: 0, fitting: nil) == (1, 1))
    }
}
