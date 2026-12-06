import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import FrogIntelligence

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("frog-dl-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private final class FakeDownloadTransport: DownloadTransport {
    struct Request: Equatable, Sendable {
        let repository: String
        let path: String
        let offset: Int64
    }

    typealias Handler = @Sendable (String, String, Int64) async throws -> DownloadResponse

    private let filesHandler: @Sendable (String) async throws -> [RemoteFile]
    private let fetchHandler: Handler
    private let recorded = Mutex<[Request]>([])

    init(files: [RemoteFile], payloads: [String: Data], chunkSize: Int = 64, statusForOffset: (@Sendable (Int64) -> Int)? = nil) {
        self.filesHandler = { _ in files }
        self.fetchHandler = { _, path, offset in
            guard let data = payloads[path] else { throw DownloadFailure.status(404) }
            let status = statusForOffset?(offset) ?? (offset > 0 ? (offset >= data.count ? 416 : 206) : 200)
            let start = status == 206 ? min(Int(offset), data.count) : 0
            let slice = status == 416 ? Data() : data[start...]
            let stream = AsyncThrowingStream<Data, any Error> { continuation in
                var index = slice.startIndex
                while index < slice.endIndex {
                    let end = slice.index(index, offsetBy: chunkSize, limitedBy: slice.endIndex) ?? slice.endIndex
                    continuation.yield(Data(slice[index..<end]))
                    index = end
                }
                continuation.finish()
            }
            return DownloadResponse(status: status, chunks: stream)
        }
    }

    init(filesHandler: @escaping @Sendable (String) async throws -> [RemoteFile], fetchHandler: @escaping Handler) {
        self.filesHandler = filesHandler
        self.fetchHandler = fetchHandler
    }

    var requests: [Request] { recorded.withLock { $0 } }

    func files(in repository: String) async throws -> [RemoteFile] {
        try await filesHandler(repository)
    }

    func fetch(repository: String, path: String, from offset: Int64) async throws -> DownloadResponse {
        recorded.withLock { $0.append(Request(repository: repository, path: path, offset: offset)) }
        return try await fetchHandler(repository, path, offset)
    }
}

struct ModelDownloaderTests {
    private let mlxModel = LocalModel.find("qwen3.5-0.8b")!

    private func mlxFixture() -> ([RemoteFile], [String: Data]) {
        let config = Data(#"{"model_type":"qwen"}"#.utf8)
        let tokenizer = Data(#"{"version":"1.0"}"#.utf8)
        let tokConfig = Data(#"{"bos_token":"<s>"}"#.utf8)
        let weights = Data((0..<200).map { UInt8($0 & 0xFF) })
        let ignored = Data("readme".utf8)
        let files = [
            RemoteFile(path: "config.json", size: Int64(config.count)),
            RemoteFile(path: "tokenizer.json", size: Int64(tokenizer.count)),
            RemoteFile(path: "tokenizer_config.json", size: Int64(tokConfig.count)),
            RemoteFile(path: "model.safetensors", size: Int64(weights.count), sha256: sha256Hex(weights)),
            RemoteFile(path: "README.md", size: Int64(ignored.count)),
        ]
        let payloads = [
            "config.json": config,
            "tokenizer.json": tokenizer,
            "tokenizer_config.json": tokConfig,
            "model.safetensors": weights,
            "README.md": ignored,
        ]
        return (files, payloads)
    }

    @Test func downloadsVerifiesAndInstallsManifest() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (files, payloads) = mlxFixture()
        let transport = FakeDownloadTransport(files: files, payloads: payloads, chunkSize: 32)
        let folder = ModelFolder(root: root)
        var downloader = ModelDownloader(transport: transport, folder: folder)
        downloader.freeSpace = { _ in 10_000_000_000 }

        let updates = Mutex<[DownloadProgress]>([])
        try await downloader.download(mlxModel) { update in
            updates.withLock { $0.append(update) }
        }

        #expect(folder.isInstalled(mlxModel.id))
        #expect(!folder.isUnfinished(mlxModel.id))
        #expect(!FileManager.default.fileExists(atPath: folder.directory(mlxModel.id).appendingPathComponent("README.md").path))
        #expect(folder.allocatedSize(mlxModel.id) > 0)
        #expect(updates.withLock { $0.last?.verifying } == true)

        let check = folder.check(mlxModel)
        #expect(check.passed)
        #expect(check.summary == "All files are present and match the download.")
    }

    @Test func resumesFromPartialFileVia206AndHandles416And200Fallback() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (files, payloads) = mlxFixture()
        let folder = ModelFolder(root: root)
        let dir = folder.directory(mlxModel.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: folder.markerURL(mlxModel.id))
        // Pre-write complete config.json, half of model.safetensors.part, full tokenizer.json.part (to trigger 416)
        try payloads["config.json"]!.write(to: dir.appendingPathComponent("config.json"))
        try payloads["model.safetensors"]!.prefix(80).write(to: dir.appendingPathComponent("model.safetensors.part"))
        try payloads["tokenizer.json"]!.write(to: dir.appendingPathComponent("tokenizer.json.part"))
        #expect(folder.isUnfinished(mlxModel.id))

        let transport = FakeDownloadTransport(files: files, payloads: payloads, chunkSize: 40)
        var downloader = ModelDownloader(transport: transport, folder: folder)
        downloader.freeSpace = { _ in 10_000_000_000 }

        try await downloader.download(mlxModel) { _ in }
        #expect(folder.isInstalled(mlxModel.id))
        #expect(!folder.isUnfinished(mlxModel.id))

        // config.json was skipped; model.safetensors resumed at 80; tokenizer.json resumed at full size (416)
        #expect(!transport.requests.contains { $0.path == "config.json" })
        #expect(transport.requests.contains { $0.path == "model.safetensors" && $0.offset == 80 })
        #expect(transport.requests.contains { $0.path == "tokenizer.json" && $0.offset == Int64(payloads["tokenizer.json"]!.count) })
        #expect(folder.check(mlxModel).passed)

        // Also verify HTTP 200 fallback restarts cleanly when server ignores Range
        let root2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root2) }
        let folder2 = ModelFolder(root: root2)
        let dir2 = folder2.directory(mlxModel.id)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        try Data().write(to: folder2.markerURL(mlxModel.id))
        try Data(repeating: 0xAA, count: 50).write(to: dir2.appendingPathComponent("model.safetensors.part"))

        let transport200 = FakeDownloadTransport(files: files, payloads: payloads, statusForOffset: { _ in 200 })
        var downloader2 = ModelDownloader(transport: transport200, folder: folder2)
        downloader2.freeSpace = { _ in 10_000_000_000 }
        try await downloader2.download(mlxModel) { _ in }
        #expect(folder2.check(mlxModel).passed)
    }

    @Test func rejectsChecksumMismatchAndOversizedStream() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = ModelFolder(root: root)

        let (files, varPayloads) = mlxFixture()
        var badPayloads = varPayloads
        badPayloads["model.safetensors"] = Data(repeating: 0x99, count: varPayloads["model.safetensors"]!.count)
        var downloader = ModelDownloader(transport: FakeDownloadTransport(files: files, payloads: badPayloads), folder: folder)
        downloader.freeSpace = { _ in 10_000_000_000 }

        await #expect(throws: IntelligenceError.self) {
            try await downloader.download(mlxModel) { _ in }
        }
        #expect(!folder.isInstalled(mlxModel.id))
        #expect(folder.isUnfinished(mlxModel.id))
        #expect(!FileManager.default.fileExists(atPath: folder.directory(mlxModel.id).appendingPathComponent("model.safetensors.part").path))

        // Oversized stream (more bytes than RemoteFile.size) must fail as damaged and remove .part
        let root2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root2) }
        let folder2 = ModelFolder(root: root2)
        var oversizedPayloads = varPayloads
        oversizedPayloads["config.json"] = varPayloads["config.json"]! + Data("EXTRA".utf8)
        var downloader2 = ModelDownloader(transport: FakeDownloadTransport(files: files, payloads: oversizedPayloads), folder: folder2)
        downloader2.freeSpace = { _ in 10_000_000_000 }

        do {
            try await downloader2.download(mlxModel) { _ in }
            Issue.record("Expected checksum mismatch for oversized file")
        } catch let error as IntelligenceError {
            #expect(error.message.contains("damaged"))
            #expect(error.isTransient)
        }
        #expect(!FileManager.default.fileExists(atPath: folder2.directory(mlxModel.id).appendingPathComponent("config.json.part").path))
    }

    @Test func refusesLowDiskSpaceAlienFolderAndMissingRequiredFiles() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = ModelFolder(root: root)
        let (files, payloads) = mlxFixture()

        // Low disk space
        var lowDisk = ModelDownloader(transport: FakeDownloadTransport(files: files, payloads: payloads), folder: folder)
        lowDisk.freeSpace = { _ in 100 }
        do {
            try await lowDisk.download(mlxModel) { _ in }
            Issue.record("Expected low disk space error")
        } catch let error as IntelligenceError {
            #expect(error.message.contains("free space"))
        }

        // Alien folder (non-empty without .frog-download)
        let alienRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: alienRoot) }
        let alienFolder = ModelFolder(root: alienRoot)
        let alienDir = alienFolder.directory(mlxModel.id)
        try FileManager.default.createDirectory(at: alienDir, withIntermediateDirectories: true)
        try Data("user file".utf8).write(to: alienDir.appendingPathComponent("notes.txt"))
        let alienDownloader = ModelDownloader(transport: FakeDownloadTransport(files: files, payloads: payloads), folder: alienFolder)
        do {
            try await alienDownloader.download(mlxModel) { _ in }
            Issue.record("Expected alien folder error")
        } catch let error as IntelligenceError {
            #expect(error.message.contains("isn't Frog's"))
        }

        // Missing required files in remote repo
        let incomplete = files.filter { $0.path != "tokenizer.json" }
        let incompleteRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: incompleteRoot) }
        let incompleteDownloader = ModelDownloader(transport: FakeDownloadTransport(files: incomplete, payloads: payloads),
                                                   folder: ModelFolder(root: incompleteRoot))
        do {
            try await incompleteDownloader.download(mlxModel) { _ in }
            Issue.record("Expected missing required files error")
        } catch let error as IntelligenceError {
            #expect(error.message.contains("tokenizer.json"))
        }
    }

    @Test func fileCheckDetectsMissingAndDamagedFiles() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, payloads) = mlxFixture()
        let folder = ModelFolder(root: root)
        var downloader = ModelDownloader(transport: FakeDownloadTransport(files: files, payloads: payloads), folder: folder)
        downloader.freeSpace = { _ in 10_000_000_000 }
        try await downloader.download(mlxModel) { _ in }

        let dir = folder.directory(mlxModel.id)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("tokenizer.json"))
        try Data(repeating: 0x11, count: payloads["model.safetensors"]!.count).write(to: dir.appendingPathComponent("model.safetensors"))

        let check = folder.check(mlxModel)
        #expect(!check.passed)
        #expect(check.missing == ["tokenizer.json"])
        #expect(check.damaged == ["model.safetensors"])
        #expect(check.summary.contains("1 file missing"))
        #expect(check.summary.contains("1 damaged"))
    }

    @Test func pathSafetyHTTPFailuresProgressAndHuggingFaceParsers() throws {
        #expect(ModelDownloader.isSafe("config.json"))
        #expect(ModelDownloader.isSafe("Encoder.mlmodelc/coremldata.bin"))
        #expect(!ModelDownloader.isSafe(""))
        #expect(!ModelDownloader.isSafe("/etc/passwd"))
        #expect(!ModelDownloader.isSafe("../secret"))
        #expect(!ModelDownloader.isSafe("a/../b"))
        #expect(!ModelDownloader.isSafe("a//b"))
        #expect(!ModelDownloader.isSafe("folder/"))

        #expect(HuggingFaceTransport.isRepository("mlx-community/Qwen3.5-2B-4bit"))
        #expect(!HuggingFaceTransport.isRepository("invalid"))
        #expect(!HuggingFaceTransport.isRepository("../evil"))
        #expect(!HuggingFaceTransport.isRepository("a/b/c"))

        let validSHA = String(repeating: "a", count: 64)
        #expect(HuggingFaceTransport.isSHA256(validSHA))
        #expect(!HuggingFaceTransport.isSHA256(validSHA.uppercased()))
        #expect(!HuggingFaceTransport.isSHA256("short"))

        let treeJSON = """
        [
          {"type":"directory","path":"Encoder.mlmodelc"},
          {"type":"file","path":"config.json","size":42},
          {"type":"file","path":"weights.safetensors","size":10,"lfs":{"size":999,"oid":"\(validSHA)"}}
        ]
        """
        let decoded = try HuggingFaceTransport.decodeTree(Data(treeJSON.utf8))
        #expect(decoded.count == 2)
        #expect(decoded[0] == RemoteFile(path: "config.json", size: 42, sha256: nil))
        #expect(decoded[1] == RemoteFile(path: "weights.safetensors", size: 999, sha256: validSHA))

        let link = #"<https://huggingface.co/api/models/a/b/tree/main?cursor=abc>; rel="next", <https://huggingface.co/last>; rel="last""#
        #expect(HuggingFaceTransport.nextPage(link)?.absoluteString == "https://huggingface.co/api/models/a/b/tree/main?cursor=abc")
        #expect(HuggingFaceTransport.nextPage(#"<https://x>; rel="prev""#) == nil)

        // Failure mapping
        let e401 = ModelDownloader.failure(DownloadFailure.status(401), model: mlxModel) as? IntelligenceError
        #expect(e401?.isTransient == false)
        let e429 = ModelDownloader.failure(DownloadFailure.status(429), model: mlxModel) as? IntelligenceError
        #expect(e429?.isTransient == true)
        let eNet = ModelDownloader.failure(URLError(.notConnectedToInternet), model: mlxModel) as? IntelligenceError
        #expect(eNet?.isTransient == true)
        #expect(ModelDownloader.failure(URLError(.cancelled), model: mlxModel) is CancellationError)

        // Progress & Meter & ShownProgress
        let p = DownloadProgress(bytesReceived: 500_000, bytesExpected: 1_000_000, bytesPerSecond: 100_000)
        #expect(p.fraction == 0.5)
        #expect(p.summary.contains("less than a minute left"))
        #expect(DownloadProgress(bytesReceived: 10, bytesExpected: 100, bytesPerSecond: 0).summary.contains("stalled"))
        #expect(DownloadProgress(bytesReceived: 100, bytesExpected: 100, verifying: true).summary == "Checking files…")

        let clock = Mutex<TimeInterval>(10)
        var meter = Meter(now: { clock.withLock { $0 } })
        let r0 = meter.add(0)
        #expect(r0 == nil)
        clock.withLock { $0 = 12 }
        let r1 = meter.add(200)
        #expect(r1 == nil)
        clock.withLock { $0 = 13 }
        let r2 = meter.add(300)
        #expect(r2 == 100)

        var shown = ShownProgress()
        let show1 = shown.shouldShow(DownloadProgress(bytesReceived: 1, bytesExpected: 100), now: 1.0)
        let show2 = shown.shouldShow(DownloadProgress(bytesReceived: 1, bytesExpected: 100), now: 1.2)
        let show3 = shown.shouldShow(DownloadProgress(bytesReceived: 2, bytesExpected: 100), now: 1.2)
        let show4 = shown.shouldShow(DownloadProgress(bytesReceived: 2, bytesExpected: 100), now: 1.8)
        #expect(show1)
        #expect(!show2)
        #expect(show3)
        #expect(show4)
    }

    @Test func ignoresOversizedPartFileInInitialProgressAndRoomCheck() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (files, payloads) = mlxFixture()
        let folder = ModelFolder(root: root)
        let dir = folder.directory(mlxModel.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: folder.markerURL(mlxModel.id))
        // Pre-write an oversized .part file larger than config.json's expected size.
        let configSize = payloads["config.json"]!.count
        try Data(repeating: 0xAA, count: configSize + 500).write(to: dir.appendingPathComponent("config.json.part"))

        let transport = FakeDownloadTransport(files: files, payloads: payloads, chunkSize: 32)
        var downloader = ModelDownloader(transport: transport, folder: folder)
        downloader.freeSpace = { _ in 10_000_000_000 }

        let updates = Mutex<[DownloadProgress]>([])
        try await downloader.download(mlxModel) { update in
            updates.withLock { $0.append(update) }
        }

        let recorded = updates.withLock { $0 }
        // Initial progress must ignore the oversized .part (bytesReceived == 0, never exceeding bytesExpected).
        #expect(recorded.first?.bytesReceived == 0)
        #expect(recorded.allSatisfy { $0.bytesReceived <= $0.bytesExpected })
        #expect(folder.isInstalled(mlxModel.id))
        #expect(folder.check(mlxModel).passed)
    }
}
