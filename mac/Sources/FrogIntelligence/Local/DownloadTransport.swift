public import Foundation
import Synchronization

/// A file of a model repository: its path, size and, for files stored by LFS (the weights), the SHA-256 of its bytes.
public struct RemoteFile: Codable, Hashable, Sendable {
    public var path: String
    public var size: Int64
    public var sha256: String?

    public init(path: String, size: Int64, sha256: String? = nil) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

/// One response of a file download.
public struct DownloadResponse: Sendable {
    /// 200 (the whole file), 206 (from the offset asked for) or 416 (nothing left after the offset).
    public var status: Int
    public var chunks: AsyncThrowingStream<Data, any Error>

    public init(status: Int, chunks: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.chunks = chunks
    }
}

/// The network under model downloads. `HuggingFaceTransport` is the real one; tests script one.
public protocol DownloadTransport: Sendable {
    /// Every file of the repository's main branch.
    func files(in repository: String) async throws -> [RemoteFile]
    /// The bytes of a file from `offset` on. Ending the iteration of `chunks` cancels the request.
    func fetch(repository: String, path: String, from offset: Int64) async throws -> DownloadResponse
}

/// Downloads from Hugging Face without an account, straight into Frog's model folder (no shared cache in the home
/// folder that deleting a model in Frog would never empty).
public final class HuggingFaceTransport: DownloadTransport {
    private let session: URLSession
    private let host: URL

    public init(host: URL = URL(string: "https://huggingface.co")!) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["User-Agent": "Frog"]
        session = URLSession(configuration: configuration)
        self.host = host
    }

    public func files(in repository: String) async throws -> [RemoteFile] {
        guard Self.isRepository(repository) else { throw IntelligenceError("The model source \(repository) is not a valid repository.") }
        var next: URL? = host.appendingPathComponent("api/models/\(repository)/tree/main")
            .appending(queryItems: [URLQueryItem(name: "recursive", value: "true")])
        var files: [RemoteFile] = []
        var pages = 0
        while let url = next, pages < 50 {
            pages += 1
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.httpShouldHandleCookies = false
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard http.statusCode == 200 else { throw DownloadFailure.status(http.statusCode) }
            files += try Self.decodeTree(data)
            next = Self.nextPage(http.value(forHTTPHeaderField: "Link"))
        }
        return files
    }

    public func fetch(repository: String, path: String, from offset: Int64) async throws -> DownloadResponse {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        guard Self.isRepository(repository), let escaped = path.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: host.absoluteString + "/\(repository)/resolve/main/\(escaped)") else {
            throw IntelligenceError("The model file \(path) has a name Frog cannot download.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let streamer = ChunkStreamer()
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        let task = session.dataTask(with: request)
        task.delegate = streamer
        let status = try await streamer.start(task: task, continuation: continuation)
        continuation.onTermination = { _ in task.cancel() }
        return DownloadResponse(status: status, chunks: stream)
    }

    static func isRepository(_ repository: String) -> Bool {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        }
    }

    /// Reads one page of `api/models/<repo>/tree/main?recursive=true`.
    static func decodeTree(_ data: Data) throws -> [RemoteFile] {
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw IntelligenceError("Hugging Face returned a file list Frog cannot read. Try again later.", transient: true)
        }
        return entries.compactMap { entry in
            guard entry["type"] as? String == "file", let path = entry["path"] as? String else { return nil }
            let lfs = entry["lfs"] as? [String: Any]
            let size = (lfs?["size"] as? NSNumber ?? entry["size"] as? NSNumber)?.int64Value ?? 0
            let sha = (lfs?["oid"] as? String ?? lfs?["sha256"] as? String).flatMap { isSHA256($0) ? $0 : nil }
            return RemoteFile(path: path, size: size, sha256: sha)
        }
    }

    static func nextPage(_ link: String?) -> URL? {
        guard let link else { return nil }
        for part in link.split(separator: ",") where part.contains("rel=\"next\"") {
            guard let start = part.firstIndex(of: "<"), let end = part.firstIndex(of: ">"), start < end else { continue }
            return URL(string: String(part[part.index(after: start)..<end]))
        }
        return nil
    }

    static func isSHA256(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

enum DownloadFailure: Error {
    case status(Int)
}

/// Passes a data task's bytes on as they arrive, and its status once the response is in.
private final class ChunkStreamer: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var started: CheckedContinuation<Int, any Error>?
        var stream: AsyncThrowingStream<Data, any Error>.Continuation?
    }

    private let state = Mutex(State())

    func start(task: URLSessionDataTask, continuation: AsyncThrowingStream<Data, any Error>.Continuation) async throws -> Int {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (started: CheckedContinuation<Int, any Error>) in
                state.withLock {
                    $0.started = started
                    $0.stream = continuation
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let started = state.withLock { state -> CheckedContinuation<Int, any Error>? in
            defer { state.started = nil }
            return state.started
        }
        started?.resume(returning: status)
        completionHandler((200...299).contains(status) ? .allow : .cancel)
        if !(200...299).contains(status) { state.withLock { $0.stream?.finish(); $0.stream = nil } }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        _ = state.withLock { $0.stream?.yield(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (started, stream) = state.withLock { state in
            defer { state.started = nil; state.stream = nil }
            return (state.started, state.stream)
        }
        if let started { started.resume(throwing: error ?? URLError(.badServerResponse)) }
        if let error { stream?.finish(throwing: error) } else { stream?.finish() }
    }
}
