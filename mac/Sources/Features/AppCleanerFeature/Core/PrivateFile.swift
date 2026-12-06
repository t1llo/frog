import Darwin
import Foundation

/// A sentence the cleaner shows as it is.
enum CleanerError: LocalizedError, Equatable {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

/// Small private files read and written without following links: Info.plists and launchd plists the cleaner reads,
/// and the cleaner's own records, written atomically with mode 0600 in a 0700 folder.
enum PrivateFile {
    /// nil when the file does not exist. Throws for anything but a regular file of at most `maximumBytes`.
    static func read(_ url: URL, maximumBytes: Int) throws -> Data? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw CleanerError.message("Unable to read \(url.lastPathComponent).")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= maximumBytes else {
            throw CleanerError.message("\(url.lastPathComponent) is not a supported data file. The original file was preserved.")
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CleanerError.message("Unable to read \(url.lastPathComponent).") }
        defer { close(descriptor) }
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= maximumBytes else { throw CleanerError.message("Unable to read the data file safely.") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw CleanerError.message("Unable to read \(url.lastPathComponent).")
            }
            if count == 0 { break }
            guard data.count + count <= maximumBytes else { throw CleanerError.message("The data file is too large.") }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    static func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, chmod(directory.path, 0o700) == 0 else {
            throw CleanerError.message("Unable to secure the Frog data directory.")
        }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CleanerError.message("Unable to create a private data file.") }
        // Only Frog's own temporary file is ever unlinked; after the rename it no longer exists.
        defer { close(descriptor); unlink(temporary.path) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CleanerError.message("Unable to save the data file.") }
                offset += count
            }
        }
        guard fsync(descriptor) == 0, rename(temporary.path, url.path) == 0 else {
            throw CleanerError.message("Unable to finish saving the data file. The previous file was preserved.")
        }
    }
}
