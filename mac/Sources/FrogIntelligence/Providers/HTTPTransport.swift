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
        let task = bytes.task
        let stream = AsyncThrowingStream<String, any Error> { continuation in
            let reader = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                // Ends the connection when the answer is complete, fails or is cancelled before the server closes it.
                task.cancel()
            }
        }
        return (http, stream)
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
