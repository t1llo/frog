public import Foundation

/// The network under the provider clients. `URLSessionTransport` is the real one; tests replay recorded responses.
public protocol HTTPTransport: Sendable {
    /// The whole response.
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// The response's lines as they arrive. Ending the iteration cancels the request.
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>)
}

/// URLSession without cookies, caching or redirects: a redirect would forward the key and the text to an address the
/// person did not configure.
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects.shared)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        guard !Task.isCancelled, (200...299).contains(http.statusCode) else {
            bytes.task.cancel()
            return (http, AsyncThrowingStream { $0.finish() })
        }
        let reader = LineReader(bytes: bytes)
        let stream = AsyncThrowingStream<String, any Error>(unfolding: {
            try await withTaskCancellationHandler {
                try await reader.next()
            } onCancel: {
                reader.cancel()
            }
        })
        return (http, stream)
    }
}

private actor LineReader {
    private var iterator: AsyncLineSequence<URLSession.AsyncBytes>.AsyncIterator?
    private let task: URLSessionTask

    init(bytes: URLSession.AsyncBytes) {
        self.iterator = bytes.lines.makeAsyncIterator()
        self.task = bytes.task
    }

    deinit {
        task.cancel()
    }

    func next() async throws -> String? {
        guard var current = iterator else { return nil }
        do {
            let line = try await current.next()
            if line == nil {
                iterator = nil
                task.cancel()
            } else {
                iterator = current
            }
            return line
        } catch {
            iterator = nil
            task.cancel()
            throw error
        }
    }

    nonisolated func cancel() {
        task.cancel()
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, Sendable {
    static let shared = NoRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse,
                    completionHandler: @escaping @Sendable (CachedURLResponse?) -> Void) {
        completionHandler(nil)
    }
}

enum Transport {
    /// URLSession errors can include the full URL. Says what happened, nothing more.
    static func error(_ error: any Error, what: String = "the provider") -> any Error {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if error is IntelligenceError { return error }
        if (error as? URLError)?.code == .timedOut {
            return IntelligenceError("The request to \(what) timed out. Try again or choose a faster model.", transient: true)
        }
        return IntelligenceError("Could not connect to \(what). Check its endpoint and your network connection.", transient: true)
    }
}
