public import Foundation
import CryptoKit
import Darwin
import FrogCore

/// Where a model download stands: the fraction its bar shows and the line under the bar.
public struct DownloadProgress: Equatable, Sendable {
    public var bytesReceived: Int64
    public var bytesExpected: Int64
    /// Averaged over the last few seconds; nil until that average is steady.
    public var bytesPerSecond: Double?
    /// The files are in and are being checked.
    public var verifying = false

    public init(bytesReceived: Int64, bytesExpected: Int64, bytesPerSecond: Double? = nil, verifying: Bool = false) {
        self.bytesReceived = bytesReceived
        self.bytesExpected = bytesExpected
        self.bytesPerSecond = bytesPerSecond
        self.verifying = verifying
    }

    public var fraction: Double {
        guard bytesExpected > 0 else { return 0 }
        return min(1, Double(bytesReceived) / Double(bytesExpected))
    }

    /// "412 MB of 1 GB · 8.1 MB/s · about 1 min left". What is not known is left out.
    public var summary: String {
        if verifying { return "Checking files…" }
        var parts = ["\(Self.bytes(bytesReceived)) of \(Self.bytes(bytesExpected))"]
        if let rate = bytesPerSecond {
            // A speed of zero promises no time left: nothing has arrived for a while.
            if rate < 1 {
                parts.append("stalled")
            } else {
                parts.append("\(Self.bytes(Int64(rate)))/s")
                if bytesExpected > bytesReceived { parts.append(Self.timeLeft(Double(bytesExpected - bytesReceived) / rate)) }
            }
        }
        return parts.joined(separator: " · ")
    }

    static func timeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 90 ? "about \(minutes) min left" : "about \(Int((seconds / 3600).rounded())) h left"
    }

    private static func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "en")))
    }
}

/// What checking a downloaded model's files found, as paths relative to its folder.
public struct ModelFileCheck: Equatable, Sendable {
    public var missing: [String] = []
    public var damaged: [String] = []
    public var passed: Bool { missing.isEmpty && damaged.isEmpty }

    public init(missing: [String] = [], damaged: [String] = []) {
        self.missing = missing
        self.damaged = damaged
    }

    /// "2 files missing, 1 damaged: tokenizer.json, config.json, model.safetensors"
    public var summary: String {
        guard !passed else { return "All files are present and match the download." }
        var counts: [String] = []
        if !missing.isEmpty { counts.append(missing.count == 1 ? "1 file missing" : "\(missing.count) files missing") }
        if !damaged.isEmpty {
            let noun = missing.isEmpty ? (damaged.count == 1 ? " file" : " files") : ""
            counts.append("\(damaged.count)\(noun) damaged")
        }
        let files = missing + damaged
        return counts.joined(separator: ", ") + ": " + files.prefix(3).joined(separator: ", ") + (files.count > 3 ? "…" : "")
    }
}

/// The record that a model is downloaded completely: written last, so a folder without it is an unfinished download.
struct InstalledManifest: Codable, Equatable {
    var model: String
    var repository: String
    var files: [RemoteFile]
}

/// The layout of the model folder: `<root>/<model id>/` with the repository's files, `installed.json` once complete,
/// and `.frog-download` while a download is unfinished (so Frog never touches a folder that isn't its own).
public struct ModelFolder: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var standard: URL { FrogDirectories.models }

    public func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    func manifestURL(_ id: String) -> URL { directory(id).appendingPathComponent("installed.json") }
    func markerURL(_ id: String) -> URL { directory(id).appendingPathComponent(".frog-download") }

    func manifest(_ id: String) -> InstalledManifest? {
        guard let data = try? Data(contentsOf: manifestURL(id)),
              let manifest = try? JSONDecoder().decode(InstalledManifest.self, from: data), manifest.model == id else { return nil }
        return manifest
    }

    /// Downloaded completely: the manifest is there and every file has its size. Cheap (no hashing), for launch.
    public func isInstalled(_ id: String) -> Bool {
        guard let manifest = manifest(id) else { return false }
        return manifest.files.allSatisfy { size(directory(id).appendingPathComponent($0.path)) == $0.size }
    }

    /// A download of Frog's own stopped part-way and left its files.
    public func isUnfinished(_ id: String) -> Bool {
        !isInstalled(id) && FileManager.default.fileExists(atPath: markerURL(id).path)
    }

    func size(_ url: URL) -> Int64? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return nil }
        return Int64(values.fileSize ?? 0)
    }

    /// What the files in a model's folder take on disk.
    public func allocatedSize(_ id: String) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: directory(id), includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Checks every file of a downloaded model against its manifest, hashing those with a recorded SHA-256. Takes a
    /// few seconds for gigabytes; run it off the main actor.
    public func check(_ model: LocalModel) -> ModelFileCheck {
        guard let manifest = manifest(model.id) else {
            return ModelFileCheck(missing: model.requiredFiles)
        }
        var check = ModelFileCheck()
        for file in manifest.files {
            let url = directory(model.id).appendingPathComponent(file.path)
            guard let size = size(url) else { check.missing.append(file.path); continue }
            if size != file.size { check.damaged.append(file.path); continue }
            if let sha = file.sha256, ModelDownloader.sha256(of: url) != sha { check.damaged.append(file.path) }
        }
        for path in model.requiredFiles where !manifest.files.contains(where: { $0.path == path }) {
            check.missing.append(path)
        }
        return check
    }
}

public enum FrogDirectories {
    /// `<Application Support>/Frog/Models` (or the side-by-side build's folder).
    public static var models: URL {
        AppDirectories.support.appendingPathComponent("Models", isDirectory: true)
    }
}

/// Downloads one model's files into its folder: resumes what an earlier attempt left, checks each file's size and
/// SHA-256 as it arrives, and records the installation last. Cancelling (the task) stops it and keeps the files; the
/// caller removes them when the person cancelled.
struct ModelDownloader: Sendable {
    let transport: any DownloadTransport
    let folder: ModelFolder
    /// The bytes free on the disk of a folder; nil when it cannot be told.
    var freeSpace: @Sendable (URL) -> Int64? = ModelDownloader.availableCapacity
    var now: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Room a download leaves on the disk besides the model, for macOS and other apps.
    static let spareBytes: Int64 = 200_000_000

    func download(_ model: LocalModel, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        let base = folder.directory(model.id)
        let marker = folder.markerURL(model.id)
        let fileManager = FileManager.default
        let resuming = fileManager.fileExists(atPath: marker.path)
        guard resuming || !fileManager.fileExists(atPath: base.path) || isEmpty(base) else {
            throw IntelligenceError("A folder named \(model.id) is already in the models folder and isn't Frog's. Move it aside, then try again.")
        }
        let listing: [RemoteFile]
        do {
            listing = try await transport.files(in: model.repository)
        } catch {
            throw Self.failure(error, model: model)
        }
        let files = listing.filter { file in model.filePatterns.contains { Self.matches($0, file.path) } && Self.isSafe(file.path) }
        guard !files.isEmpty else {
            throw IntelligenceError("\(model.name) has no files at \(model.repository) on Hugging Face. The repository may have been renamed or removed.")
        }
        let missing = model.requiredFiles.filter { required in !files.contains { $0.path == required } }
        guard missing.isEmpty else {
            throw IntelligenceError("\(model.name) at \(model.repository) lacks files it needs (\(missing.prefix(3).joined(separator: ", "))). The repository may have changed.")
        }
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        if !resuming { try Data().write(to: marker) }
        let total = files.reduce(0) { $0 + $1.size }
        // What is already here: complete files and the parts of unfinished ones.
        var done: Int64 = 0
        for file in files {
            let url = base.appendingPathComponent(file.path)
            if folder.size(url) == file.size {
                done += file.size
            } else if let partSize = folder.size(partial(url)), partSize <= file.size {
                done += partSize
            }
        }
        try ensureRoom(needed: total - done, in: base, model: model)
        var meter = Meter(now: now)
        progress(DownloadProgress(bytesReceived: done, bytesExpected: total))
        for file in files {
            try Task.checkCancellation()
            let url = base.appendingPathComponent(file.path)
            if folder.size(url) == file.size { continue }
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try await fetch(file, model: model, to: url) { received in
                    done += received
                    let rate = meter.add(done)
                    progress(DownloadProgress(bytesReceived: done, bytesExpected: total, bytesPerSecond: rate))
                }
            } catch let error as ChecksumMismatch {
                throw IntelligenceError("A file of \(model.name) (\(error.path)) arrived damaged and was removed. Try the download again.",
                                        transient: true)
            } catch {
                throw Self.failure(error, model: model)
            }
        }
        progress(DownloadProgress(bytesReceived: total, bytesExpected: total, verifying: true))
        try Task.checkCancellation()
        let manifest = InstalledManifest(model: model.id, repository: model.repository, files: files)
        try JSONEncoder().encode(manifest).write(to: folder.manifestURL(model.id), options: .atomic)
        try? fileManager.removeItem(at: marker)
    }

    private struct ChecksumMismatch: Error { let path: String }

    /// Fetches one file into `<file>.part`, resuming from what the part holds, hashing as it goes, and moves it into
    /// place once its size and hash match. `received` gets each chunk's length.
    private func fetch(_ file: RemoteFile, model: LocalModel, to url: URL, received: (Int64) -> Void) async throws {
        let part = partial(url)
        var offset = folder.size(part) ?? 0
        if offset > file.size { try? FileManager.default.removeItem(at: part); offset = 0 }
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        var hasher = SHA256()
        if file.sha256 != nil, offset > 0 { offset = try Self.hash(part, into: &hasher, upTo: offset) }
        let response = try await transport.fetch(repository: model.repository, path: file.path, from: offset)
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        switch response.status {
        case 206:
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seekToEnd()
        case 200:
            // The server sent the whole file: start over.
            if offset > 0 { received(-offset) }
            offset = 0
            hasher = SHA256()
            try handle.truncate(atOffset: 0)
        case 416:
            // Nothing after the offset: the part is complete.
            break
        default:
            throw DownloadFailure.status(response.status)
        }
        var length = offset
        if response.status != 416 {
            for try await chunk in response.chunks {
                try Task.checkCancellation()
                length += Int64(chunk.count)
                guard length <= file.size else {
                    try? FileManager.default.removeItem(at: part)
                    throw ChecksumMismatch(path: file.path)
                }
                try handle.write(contentsOf: chunk)
                if file.sha256 != nil { hasher.update(data: chunk) }
                received(Int64(chunk.count))
            }
            try Task.checkCancellation()
        }
        try handle.synchronize()
        let size = folder.size(part) ?? 0
        guard size == file.size else {
            if size > file.size { try? FileManager.default.removeItem(at: part) }
            throw size > file.size ? ChecksumMismatch(path: file.path) : URLError(.networkConnectionLost)
        }
        if let sha = file.sha256 {
            if response.status == 416 { _ = try Self.hash(part, into: &hasher, upTo: size, from: offset) }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == sha else {
                try? FileManager.default.removeItem(at: part)
                throw ChecksumMismatch(path: file.path)
            }
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }

    private func partial(_ url: URL) -> URL { url.appendingPathExtension("part") }

    private func isEmpty(_ folder: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty
    }

    private func ensureRoom(needed: Int64, in base: URL, model: LocalModel) throws {
        guard needed > 0, let free = freeSpace(base) else { return }
        let required = needed + Self.spareBytes
        guard free < required else { return }
        throw IntelligenceError("\(model.name) needs about \(LocalModel.byteCount(required)) of free space, but the disk has \(LocalModel.byteCount(max(free, 0))) free. Free up space, then try again.")
    }

    /// Feeds the first `upTo` bytes of a file (from `from`) to the hasher; returns how many it read.
    static func hash(_ url: URL, into hasher: inout SHA256, upTo limit: Int64, from start: Int64 = 0) throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        var read = start
        while read < limit {
            let chunk = try autoreleasepool { try handle.read(upToCount: Int(min(4 << 20, limit - read))) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            read += Int64(chunk.count)
        }
        return read
    }

    static func sha256(of url: URL) -> String? {
        var hasher = SHA256()
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
              (try? hash(url, into: &hasher, upTo: size.int64Value)) != nil else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Glob match on the whole path, `*` crossing folders, as swift-transformers' snapshot did.
    static func matches(_ pattern: String, _ path: String) -> Bool {
        fnmatch(pattern, path, 0) == 0
    }

    /// A relative path inside the model folder: no `..`, no absolute path, no empty segment.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    /// The bytes macOS would free for a download the person asked for.
    static func availableCapacity(_ folder: URL) -> Int64? {
        var folder = folder.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 { folder.deleteLastPathComponent() }
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values.volumeAvailableCapacity.map(Int64.init)
    }

    /// The failures a person can act on, in their words.
    static func failure(_ error: any Error, model: LocalModel) -> any Error {
        if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if let error = error as? IntelligenceError { return error }
        let kept = "the files already downloaded are kept."
        if case DownloadFailure.status(let status) = error {
            switch status {
            case 401, 403: return IntelligenceError("Hugging Face asks for an account or an accepted license for \(model.repository). Frog downloads without signing in and cannot fetch this model.")
            case 404: return IntelligenceError("A file of \(model.name) is missing from \(model.repository) on Hugging Face. The repository may have been renamed or removed.")
            case 429: return IntelligenceError("Hugging Face is limiting downloads at the moment. Try again in a few minutes; \(kept)", transient: true)
            default: return IntelligenceError("Hugging Face answered with an error (HTTP \(status)). Try again later; \(kept)", transient: true)
            }
        }
        let code = error as NSError
        if (code.domain == NSCocoaErrorDomain && code.code == NSFileWriteOutOfSpaceError) || (code.domain == NSPOSIXErrorDomain && code.code == Int(ENOSPC)) {
            return IntelligenceError("Not enough free disk space for \(model.name) (\(model.downloadSize)). Free up space and try again; \(kept)")
        }
        if error is URLError {
            return IntelligenceError("The connection dropped. Reconnect and try again; \(kept)", transient: true)
        }
        return IntelligenceError("Could not download \(model.name). Try again; \(kept)", transient: true)
    }
}

/// Download speed averaged over the last five seconds, reported once the average covers three.
struct Meter {
    static let window: TimeInterval = 5
    static let steady: TimeInterval = 3
    let now: @Sendable () -> TimeInterval
    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    init(now: @escaping @Sendable () -> TimeInterval) { self.now = now }

    mutating func add(_ bytes: Int64) -> Double? {
        let time = now()
        samples.append((time, bytes))
        while samples.count > 1, samples[1].time <= time - Self.window { samples.removeFirst() }
        let span = time - samples[0].time
        return span >= Self.steady ? Double(bytes - samples[0].bytes) / span : nil
    }
}
