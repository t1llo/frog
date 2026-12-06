// Pings the FrogInference XPC service from outside the app. check-launch.py compiles this into a throwaway
// Probe.app next to a copy of the built FrogInference.xpc, because an embedded XPC service only answers the app
// that contains it. The message types mirror Sources/FrogIntelligence/Inference/InferenceProtocol.swift; keep the
// field names in step with it.
// Usage: probe <service name>   Prints one JSON line: {"ok":true,"firstPingMs":..,"pingMs":..,"footprint":..}
import Foundation
import XPC

struct InferenceRequest: Codable { var command: String }
struct InferenceStatus: Codable {
    var processID: Int32
    var uptime: Double
    var memoryFootprint: UInt64
    var loadedModels: [String]
    var version: String
}
struct InferenceReply: Codable {
    var error: String?
    var status: InferenceStatus?
}

func fail(_ message: String) -> Never {
    print(#"{"ok":false,"error":"\#(message.replacingOccurrences(of: "\"", with: "'"))"}"#)
    exit(1)
}

guard CommandLine.arguments.count == 2 else { fail("usage: probe <service name>") }
let name = CommandLine.arguments[1]
do {
    let session = try XPCSession(xpcService: name)
    defer { session.cancel(reason: "probe done") }
    let clock = ContinuousClock()
    func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
    var start = clock.now
    let first: InferenceReply = try session.sendSync(InferenceRequest(command: "ping"))
    let firstPing = ms(clock.now - start)
    start = clock.now
    let _: InferenceReply = try session.sendSync(InferenceRequest(command: "ping"))
    let ping = ms(clock.now - start)
    let reply: InferenceReply = try session.sendSync(InferenceRequest(command: "status"))
    guard first.error == nil, let status = reply.status else { fail(first.error ?? reply.error ?? "no status") }
    let result: [String: Any] = ["ok": true, "firstPingMs": firstPing, "pingMs": ping,
                                 "footprint": status.memoryFootprint, "pid": status.processID, "version": status.version]
    print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
} catch {
    fail(String(describing: error))
}
