import Darwin
import Foundation
import Security
import Synchronization
import Testing
@testable import FrogIntelligence

private final class FakeHTTPTransport: HTTPTransport {
    typealias DataHandler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias LinesHandler = @Sendable (URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>)

    private let dataHandler: DataHandler
    private let linesHandler: LinesHandler
    private let recorded = Mutex<[URLRequest]>([])

    init(data: @escaping DataHandler = { _ in throw URLError(.unsupportedURL) },
         lines: @escaping LinesHandler = { _ in throw URLError(.unsupportedURL) }) {
        self.dataHandler = data
        self.linesHandler = lines
    }

    var requests: [URLRequest] { recorded.withLock { $0 } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.withLock { $0.append(request) }
        return try await dataHandler(request)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        recorded.withLock { $0.append(request) }
        return try await linesHandler(request)
    }
}

private func httpResponse(url: URL = URL(string: "https://example.com")!, status: Int = 200,
                          headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func lineStream(_ lines: [String]) -> AsyncThrowingStream<String, any Error> {
    AsyncThrowingStream { continuation in
        for line in lines { continuation.yield(line) }
        continuation.finish()
    }
}

/// Minimal loopback HTTP/1.1 test server for verifying real `URLSessionTransport.lines` cancellation behavior.
private final class LoopbackHTTPServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let clientClosed = Mutex<[String: Bool]>([:])
    private let closed = Mutex(false)

    init(responses: [String: (head: String, keepOpen: Bool)]) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw URLError(.cannotOpenFile) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw URLError(.cannotConnectToHost)
        }

        var assigned = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: assigned.sin_port)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let self, !self.closed.withLock({ $0 }) {
                let client = Darwin.accept(fd, nil, nil)
                guard client >= 0 else { break }
                DispatchQueue.global(qos: .userInitiated).async {
                    self.handle(client: client, responses: responses)
                }
            }
        }
    }

    func didClientClose(_ path: String) -> Bool {
        clientClosed.withLock { $0[path] == true }
    }

    func stop() {
        closed.withLock { $0 = true }
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }

    deinit { stop() }

    private func handle(client: Int32, responses: [String: (head: String, keepOpen: Bool)]) {
        defer { Darwin.close(client) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(client, &buf, buf.count)
        guard n > 0 else { return }
        let requestText = String(decoding: buf.prefix(n), as: UTF8.self)
        let path = requestText.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        guard let spec = responses[path] else { return }
        let bytes = Array(spec.head.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
        if spec.keepOpen {
            // Wait until the client cancels/closes the TCP socket.
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            while true {
                let r = Darwin.read(client, &buf, buf.count)
                if r <= 0 {
                    clientClosed.withLock { $0[path] = true }
                    break
                }
            }
        }
    }
}

struct ProviderTests {
    // MARK: - ProviderRequest formatting

    @Test func formatsRequestsForAllProviders() throws {
        let messages = [ChatMessage.user("Hello"), ChatMessage.assistant("Hi"), ChatMessage.user("Fix this")]

        // OpenAI
        let openAI = ProviderConfiguration(kind: .openAI)
        let openAIReq = try ProviderRequest.make(messages: messages, instructions: "Rewrite", model: "gpt-6-luna",
                                                 provider: openAI, apiKey: "sk-test", stream: true, maxTokens: 1024)
        #expect(openAIReq.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(openAIReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(openAIReq.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        let openAIBody = try JSONSerialization.jsonObject(with: openAIReq.httpBody!) as? [String: Any]
        #expect(openAIBody?["stream"] as? Bool == true)
        #expect((openAIBody?["messages"] as? [[String: String]])?.first?["role"] == "system")

        // Anthropic
        let anthropic = ProviderConfiguration(kind: .anthropic)
        let anthropicReq = try ProviderRequest.make(messages: [.user("Hi")], instructions: "Be clear", model: "claude-sonnet-5",
                                                    provider: anthropic, apiKey: "ant-key", stream: false, maxTokens: 4096)
        #expect(anthropicReq.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(anthropicReq.value(forHTTPHeaderField: "x-api-key") == "ant-key")
        #expect(anthropicReq.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let anthropicBody = try JSONSerialization.jsonObject(with: anthropicReq.httpBody!) as? [String: Any]
        #expect(anthropicBody?["system"] as? String == "Be clear")
        #expect(anthropicBody?["max_tokens"] as? Int == 4096)

        // Gemini streaming adds ?alt=sse and maps assistant -> model
        let gemini = ProviderConfiguration(kind: .gemini)
        let geminiReq = try ProviderRequest.make(messages: messages, instructions: "Explain", model: "models/gemini-3.8-flash",
                                                 provider: gemini, apiKey: "gem-key", stream: true, maxTokens: 2048)
        #expect(geminiReq.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:streamGenerateContent?alt=sse")
        #expect(geminiReq.value(forHTTPHeaderField: "x-goog-api-key") == "gem-key")
        let geminiBody = try JSONSerialization.jsonObject(with: geminiReq.httpBody!) as? [String: Any]
        let contents = geminiBody?["contents"] as? [[String: Any]]
        #expect(contents?[1]["role"] as? String == "model")

        // OpenRouter sets X-Title
        let openRouter = ProviderConfiguration(kind: .openRouter)
        let orReq = try ProviderRequest.make(messages: [.user("Hi")], instructions: "Help", model: "openai/gpt-6-luna",
                                             provider: openRouter, apiKey: "or-key", stream: false, maxTokens: 1000)
        #expect(orReq.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(orReq.value(forHTTPHeaderField: "X-Title") == "Frog")

        // Ollama needs no key and uses NDJSON for streaming
        let ollama = ProviderConfiguration(kind: .ollama)
        let ollamaReq = try ProviderRequest.make(messages: [.user("Hi")], instructions: "Help", model: "llama3.2",
                                                 provider: ollama, apiKey: nil, stream: true, maxTokens: 512)
        #expect(ollamaReq.url?.absoluteString == "http://localhost:11434/api/chat")
        #expect(ollamaReq.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(ollamaReq.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
    }

    @Test func validatesEndpointsKeysAndInputs() {
        let httpCloud = ProviderConfiguration(kind: .openAI, endpoint: "http://api.openai.com/v1")
        #expect(throws: IntelligenceError.self) { try ProviderRequest.endpoint(httpCloud) }

        let withCreds = ProviderConfiguration(kind: .ollama, endpoint: "http://user:pass@localhost:11434")
        #expect(throws: IntelligenceError.self) { try ProviderRequest.endpoint(withCreds) }

        let withQuery = ProviderConfiguration(kind: .ollama, endpoint: "http://localhost:11434?x=1")
        #expect(throws: IntelligenceError.self) { try ProviderRequest.endpoint(withQuery) }

        let cloud = ProviderConfiguration(kind: .anthropic)
        #expect(throws: IntelligenceError.self) {
            try ProviderRequest.make(messages: [.user("Hi")], instructions: "Go", model: "claude-sonnet-5",
                                     provider: cloud, apiKey: nil, stream: false, maxTokens: 100)
        }
        #expect(throws: IntelligenceError.self) {
            try ProviderRequest.make(messages: [.user("   ")], instructions: "Go", model: "claude-sonnet-5",
                                     provider: cloud, apiKey: "key", stream: false, maxTokens: 100)
        }
        #expect(throws: IntelligenceError.self) {
            try ProviderRequest.make(messages: [.user("Hi")], instructions: " ", model: "claude-sonnet-5",
                                     provider: cloud, apiKey: "key", stream: false, maxTokens: 100)
        }
    }

    @Test func decodesNonStreamingAnswersAndStripsReasoning() throws {
        let openAIData = Data(#"{"choices":[{"message":{"content":"<think>plan</think>\n  indented answer"},"finish_reason":"stop"}]}"#.utf8)
        #expect(try ProviderRequest.decode(openAIData, kind: .openAI) == "  indented answer")

        let truncatedOpenAI = Data(#"{"choices":[{"message":{"content":"cut off"},"finish_reason":"length"}]}"#.utf8)
        #expect(throws: IntelligenceError.self) { try ProviderRequest.decode(truncatedOpenAI, kind: .openAI) }

        let anthropicData = Data(#"{"content":[{"type":"thinking","thinking":"..."},{"type":"text","text":"Claude says hi"}],"stop_reason":"end_turn"}"#.utf8)
        #expect(try ProviderRequest.decode(anthropicData, kind: .anthropic) == "Claude says hi")

        let geminiData = Data(#"{"candidates":[{"content":{"parts":[{"thought":true,"text":"secret"},{"text":"Gemini answer"}]},"finishReason":"STOP"}]}"#.utf8)
        #expect(try ProviderRequest.decode(geminiData, kind: .gemini) == "Gemini answer")

        let ollamaData = Data(#"{"message":{"content":"Ollama answer"},"done":true}"#.utf8)
        #expect(try ProviderRequest.decode(ollamaData, kind: .ollama) == "Ollama answer")

        // Model list decoding
        let ollamaModels = try ProviderRequest.decodeModels(Data(#"{"models":[{"name":"qwen3"},{"name":"llama3.2"}]}"#.utf8), kind: .ollama)
        #expect(ollamaModels.map(\.id) == ["llama3.2", "qwen3"])

        let openAIModels = try ProviderRequest.decodeModels(Data(#"{"data":[{"id":"m2","name":"Model 2"},{"id":"m1"}]}"#.utf8), kind: .openRouter)
        #expect(openAIModels.map(\.id) == ["m1", "m2"])
    }

    // MARK: - StreamDecoder

    @Test func streamDecoderHandlesOpenAIAnthropicGeminiAndOllama() throws {
        // OpenAI SSE with split <think> tag across chunks and reasoning field
        var openAI = StreamDecoder(kind: .openAI)
        var events: [LanguageModelEvent] = []
        let openAILines = [
            ": keep-alive",
            #"data: {"choices":[{"delta":{"reasoning_content":"hmm"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"<thi"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"nk>inner</thi"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"nk>\nHello "}}]}"#,
            #"data: {"choices":[{"delta":{"content":"world"},"finish_reason":"length"}]}"#,
            "data: [DONE]",
        ]
        for line in openAILines { events += try openAI.feed(line: line) }
        events += try openAI.finish()
        #expect(openAI.isFinished)
        #expect(events.contains(.thinking))
        #expect(events.filter { if case .text = $0 { return true }; return false } == [.text("Hello "), .text("world")])
        #expect(events.last == .truncated)

        // Anthropic SSE
        var anthropic = StreamDecoder(kind: .anthropic)
        var antEvents: [LanguageModelEvent] = []
        let antLines = [
            "event: content_block_start",
            #"data: {"type":"content_block_start","content_block":{"type":"thinking"}}"#,
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"..."}}"#,
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi "}}"#,
            #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"there"}}"#,
            #"data: {"type":"message_stop"}"#,
        ]
        for line in antLines { antEvents += try anthropic.feed(line: line) }
        antEvents += try anthropic.finish()
        #expect(anthropic.isFinished)
        #expect(antEvents == [.thinking, .thinking, .text("Hi "), .text("there")])

        // Gemini SSE
        var gemini = StreamDecoder(kind: .gemini)
        var gemEvents: [LanguageModelEvent] = []
        gemEvents += try gemini.feed(line: #"data: {"candidates":[{"content":{"parts":[{"thought":true,"text":"plan"}]}}]}"#)
        gemEvents += try gemini.feed(line: #"data: {"candidates":[{"content":{"parts":[{"text":"Answer"}]},"finishReason":"STOP"}]}"#)
        gemEvents += try gemini.finish()
        #expect(gemEvents == [.thinking, .text("Answer")])

        // Ollama NDJSON
        var ollama = StreamDecoder(kind: .ollama)
        var olEvents: [LanguageModelEvent] = []
        olEvents += try ollama.feed(line: #"{"message":{"thinking":"hmm","content":""},"done":false}"#)
        olEvents += try ollama.feed(line: #"{"message":{"content":"Done."},"done":true}"#)
        olEvents += try ollama.finish()
        #expect(ollama.isFinished)
        #expect(olEvents == [.thinking, .text("Done.")])
    }

    @Test func streamDecoderSurfacesErrorsAndEmptyStream() throws {
        var decoder = StreamDecoder(kind: .openAI)
        #expect(throws: IntelligenceError.self) {
            _ = try decoder.feed(line: #"data: {"error":{"code":429,"type":"rate_limit_error"}}"#)
        }
        var empty = StreamDecoder(kind: .openAI)
        _ = try empty.feed(line: "data: [DONE]")
        #expect(throws: IntelligenceError.self) { _ = try empty.finish() }

        var blocked = StreamDecoder(kind: .gemini)
        #expect(throws: IntelligenceError.self) {
            _ = try blocked.feed(line: #"data: {"promptFeedback":{"blockReason":"SAFETY"}}"#)
        }
    }

    // MARK: - CloudLanguageClient

    @Test func cloudLanguageClientStreamsAndFallsBackWhenServerIgnoresSSE() async throws {
        let openAI = ProviderConfiguration(kind: .openAI)

        // Streaming SSE
        let sseTransport = FakeHTTPTransport(lines: { _ in
            (httpResponse(headers: ["Content-Type": "text/event-stream"]),
             lineStream([#"data: {"choices":[{"delta":{"content":"Streamed"}}]}"#, "data: [DONE]"]))
        })
        let sseClient = CloudLanguageClient(transport: sseTransport)
        var out: [LanguageModelEvent] = []
        for try await event in sseClient.stream([.user("Hi")], instructions: "Answer", model: "gpt-6-luna",
                                                provider: openAI, apiKey: "sk-1", options: .answer) {
            out.append(event)
        }
        #expect(out == [.text("Streamed")])

        // Non-SSE JSON fallback
        let jsonTransport = FakeHTTPTransport(lines: { _ in
            (httpResponse(headers: ["Content-Type": "application/json"]),
             lineStream([#"{"choices":[{"message":{"content":"Whole"},"finish_reason":"length"}]}"#]))
        })
        let jsonClient = CloudLanguageClient(transport: jsonTransport)
        var fallbackOut: [LanguageModelEvent] = []
        for try await event in jsonClient.stream([.user("Hi")], instructions: "Answer", model: "gpt-6-luna",
                                                 provider: openAI, apiKey: "sk-1", options: .answer) {
            fallbackOut.append(event)
        }
        #expect(fallbackOut == [.text("Whole"), .truncated])

        // Test & HTTP status errors
        let okTransport = FakeHTTPTransport(data: { _ in
            (Data(#"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#.utf8), httpResponse(status: 200))
        })
        let msg = try await CloudLanguageClient(transport: okTransport).test(provider: openAI, apiKey: "sk-1")
        #expect(msg.contains("Connected using"))

        let errTransport = FakeHTTPTransport(data: { _ in (Data(), httpResponse(status: 401)) })
        await #expect(throws: IntelligenceError.self) {
            _ = try await CloudLanguageClient(transport: errTransport).complete("Hi", instructions: "Go", model: "gpt-6-luna",
                                                                                provider: openAI, apiKey: "bad", options: .writing)
        }
    }

    // MARK: - CloudSpeechClient

    @Test func cloudSpeechClientEncodesWAVAndBuildsOpenAIAndGeminiRequests() async throws {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.5, -1.5, .nan]
        let wav = CloudSpeechClient.wave(samples)
        #expect(wav.count == 44 + samples.count * 2)
        #expect(String(data: wav.prefix(4), encoding: .ascii) == "RIFF")
        #expect(String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE")

        // OpenAI multipart transcription
        let openAI = ProviderConfiguration(kind: .openAI)
        let req = try CloudSpeechClient.request(samples: samples, provider: openAI, model: "gpt-4o-transcribe",
                                                language: "de", apiKey: "sk-key")
        #expect(req.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
        #expect(req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=Frog-") == true)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer sk-key")

        let transport = FakeHTTPTransport(data: { _ in
            (Data(#"{"text":"  Guten Tag  "}"#.utf8), httpResponse(status: 200))
        })
        let text = try await CloudSpeechClient(transport: transport).transcribe(samples: samples, provider: openAI,
                                                                                model: "gpt-4o-transcribe", language: "de", apiKey: "sk-key")
        #expect(text == "Guten Tag")

        // Gemini inlineData transcription
        let gemini = ProviderConfiguration(kind: .gemini)
        let gemReq = try CloudSpeechClient.request(samples: samples, provider: gemini, model: "gemini-3.8-flash",
                                                   language: "auto", apiKey: "gem-key")
        #expect(gemReq.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent")
        #expect(gemReq.value(forHTTPHeaderField: "x-goog-api-key") == "gem-key")

        let gemTransport = FakeHTTPTransport(data: { _ in
            (Data(#"{"candidates":[{"content":{"parts":[{"text":"Hello from Gemini"}]}}]}"#.utf8), httpResponse(status: 200))
        })
        let gemText = try await CloudSpeechClient(transport: gemTransport).transcribe(samples: samples, provider: gemini,
                                                                                      model: "gemini-3.8-flash", language: nil, apiKey: "gem-key")
        #expect(gemText == "Hello from Gemini")

        // Anthropic does not support transcription
        let anthropic = ProviderConfiguration(kind: .anthropic)
        #expect(throws: IntelligenceError.self) {
            try CloudSpeechClient.request(samples: samples, provider: anthropic, model: "claude-sonnet-5",
                                          language: nil, apiKey: "ant-key")
        }
    }

    // MARK: - Credentials (in-memory only, never touching macOS Keychain)

    @Test func credentialsValidationStoreAndKeychainErrorMessages() throws {
        #expect(try Credentials.validated("  sk-12345  ") == "sk-12345")
        #expect(throws: IntelligenceError.self) { try Credentials.validated("   ") }
        #expect(throws: IntelligenceError.self) { try Credentials.validated("sk with space") }
        #expect(throws: IntelligenceError.self) { try Credentials.validated("sk\nnewline") }
        #expect(throws: IntelligenceError.self) { try Credentials.validated(String(repeating: "a", count: 9_000)) }

        let store = InMemoryCredentialStore()
        let id = UUID()
        #expect(try store.read(id) == nil)
        try store.save("  sk-valid  ", for: id)
        #expect(try store.read(id) == "sk-valid")
        try store.delete(id)
        #expect(try store.read(id) == nil)

        // Pure OSStatus -> message mapping (no Keychain calls)
        #expect(KeychainCredentialStore.failure(errSecInteractionNotAllowed).message.contains("locked"))
        #expect(KeychainCredentialStore.failure(errSecUserCanceled).message.contains("cancelled"))
        #expect(KeychainCredentialStore.failure(errSecAuthFailed).message.contains("did not allow"))
        #expect(KeychainCredentialStore.failure(errSecNoDefaultKeychain).message.contains("No login keychain"))
        #expect(KeychainCredentialStore.failure(-12345).message.contains("-12345"))
    }

    @Test func urlSessionTransportCancelsNon2xxWithoutIteratingAndPullsLazilyOn2xx() async throws {
        let server = try LoopbackHTTPServer(responses: [
            "/err": (
                head: "HTTP/1.1 500 Internal Server Error\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n6\r\nerror\n\r\n",
                keepOpen: true
            ),
            "/ok": (
                head: "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 12\r\nConnection: close\r\n\r\nline1\nline2\n",
                keepOpen: false
            ),
            "/drop": (
                head: "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n6\r\nhello\n\r\n",
                keepOpen: true
            ),
        ])
        defer { server.stop() }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let transport = URLSessionTransport(session: session)

        // 1. Non-2xx response cancels bytes.task immediately and closes the connection even when uniterated.
        let errURL = URL(string: "http://127.0.0.1:\(server.port)/err")!
        let (errResp, errStream) = try await transport.lines(for: URLRequest(url: errURL))
        #expect(errResp.statusCode == 500)
        for _ in 0..<100 where !server.didClientClose("/err") {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.didClientClose("/err") == true)
        var errLines: [String] = []
        for try await line in errStream { errLines.append(line) }
        #expect(errLines.isEmpty)

        // 2. 200 response streams lines lazily via pull-based unfolding.
        let okURL = URL(string: "http://127.0.0.1:\(server.port)/ok")!
        let (okResp, okStream) = try await transport.lines(for: URLRequest(url: okURL))
        #expect(okResp.statusCode == 200)
        var okLines: [String] = []
        for try await line in okStream { okLines.append(line) }
        #expect(okLines == ["line1", "line2"])

        // 3. Dropping an uniterated 200 stream cancels the HTTP connection via LineReader.deinit.
        do {
            let dropURL = URL(string: "http://127.0.0.1:\(server.port)/drop")!
            let (dropResp, _) = try await transport.lines(for: URLRequest(url: dropURL))
            #expect(dropResp.statusCode == 200)
        }
        for _ in 0..<100 where !server.didClientClose("/drop") {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.didClientClose("/drop") == true)
    }
}
