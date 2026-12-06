import Foundation
import Testing
@testable import FrogStorage

struct UsageLogStoreTests {
    let day = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func insertsAndQueriesByDateAndProvider() async throws {
        let store = UsageLogStore(database: try FrogDatabase.inMemory())
        try await store.insert([
            UsageRecord(date: day, provider: "Claude", source: "Claude Code", model: "claude-opus", inputTokens: 10,
                        outputTokens: 20, cacheWriteTokens: 30, cacheWrite1hTokens: 5, cacheReadTokens: 40, cost: 0.25),
            UsageRecord(date: day.addingTimeInterval(60), provider: "OpenAI", source: "Codex", model: "gpt", outputTokens: 1),
            UsageRecord(date: day.addingTimeInterval(-86_400), provider: "Claude", source: "Frog", model: "claude-haiku"),
        ])
        let all = try await store.records(from: day.addingTimeInterval(-100_000))
        #expect(all.map(\.model) == ["claude-haiku", "claude-opus", "gpt"])
        #expect(all[1] == UsageRecord(date: day, provider: "Claude", source: "Claude Code", model: "claude-opus",
                                      inputTokens: 10, outputTokens: 20, cacheWriteTokens: 30, cacheWrite1hTokens: 5,
                                      cacheReadTokens: 40, cost: 0.25))
        #expect(all[0].cost == nil)
        #expect(try await store.records(from: day).count == 2)
        #expect(try await store.records(from: day, provider: "OpenAI").map(\.model) == ["gpt"])
        #expect(try await store.records(from: day, to: day.addingTimeInterval(60)).map(\.model) == ["claude-opus"])
    }

    @Test func aRepeatedMessageKeepsTheMostOutput() async throws {
        let store = UsageLogStore(database: try FrogDatabase.inMemory())
        try await store.insert([UsageRecord(messageID: "msg_1", date: day, provider: "Claude", source: "Claude Code", model: "m", outputTokens: 5)])
        try await store.insert([UsageRecord(messageID: "msg_1", date: day, provider: "Claude", source: "Claude Code", model: "m", outputTokens: 50)])
        try await store.insert([UsageRecord(messageID: "msg_1", date: day, provider: "Claude", source: "Claude Code", model: "m", outputTokens: 7)])
        try await store.insert([UsageRecord(date: day, provider: "Claude", source: "Frog", model: "m"),
                                UsageRecord(date: day, provider: "Claude", source: "Frog", model: "m")])
        let records = try await store.records(from: .distantPast)
        #expect(records.count == 3, "records without a message ID are never merged")
        #expect(records.first { $0.messageID == "msg_1" }?.outputTokens == 50)
    }

    @Test func deletesOldRecords() async throws {
        let store = UsageLogStore(database: try FrogDatabase.inMemory())
        try await store.insert((0..<5).map { UsageRecord(date: day.addingTimeInterval(Double($0) * 86_400), provider: "p", source: "s", model: "m") })
        #expect(try await store.deleteRecords(before: day.addingTimeInterval(2 * 86_400)) == 2)
        #expect(try await store.records(from: .distantPast).count == 3)
    }
}

struct RunHistoryStoreTests {
    @Test func savesListsReplacesAndDeletes() async throws {
        let store = RunHistoryStore(database: try FrogDatabase.inMemory())
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let first = RunRecord(date: base, category: "text", action: "Fix grammar", input: "teh", output: "the",
                              provider: "Apple", model: "system", targetLanguage: "en")
        var second = RunRecord(date: base.addingTimeInterval(10), category: "audio", action: "Dictation", input: "",
                               output: "hello", transcriptState: "partial", details: Data(#"{"a":1}"#.utf8))
        try await store.save(first)
        try await store.save(second)
        #expect(try await store.latest().map(\.id) == [second.id, first.id])
        #expect(try await store.record(id: first.id) == first)

        second.transcriptState = "complete"
        second.output = "hello world"
        try await store.save(second)
        #expect(try await store.count() == 2)
        #expect(try await store.record(id: second.id) == second)

        try await store.delete(id: first.id)
        #expect(try await store.latest().map(\.id) == [second.id])
        try await store.clear()
        #expect(try await store.count() == 0)
    }

    @Test func insertNewLeavesExistingRunsAlone() async throws {
        let store = RunHistoryStore(database: try FrogDatabase.inMemory())
        let run = RunRecord(action: "Explain", input: "x", output: "original")
        try await store.save(run)
        var changed = run
        changed.output = "changed"
        #expect(try await store.insertNew([changed, RunRecord(action: "Explain", input: "y", output: "z")]) == 1)
        #expect(try await store.record(id: run.id)?.output == "original")
    }

    @Test func pruneKeepsTheNewest() async throws {
        let store = RunHistoryStore(database: try FrogDatabase.inMemory())
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<10 {
            try await store.save(RunRecord(date: base.addingTimeInterval(Double(index)), action: "run \(index)", input: "", output: ""))
        }
        #expect(try await store.prune(keeping: 6, since: base.addingTimeInterval(2)) == 4)
        #expect(try await store.latest().map(\.action) == ["run 9", "run 8", "run 7", "run 6", "run 5", "run 4"])
    }

    @Test func latestAndClearFilterByCategory() async throws {
        let store = RunHistoryStore(database: try FrogDatabase.inMemory())
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let text1 = RunRecord(date: base, category: "text", action: "Rewrite", input: "a", output: "b")
        let audio1 = RunRecord(date: base.addingTimeInterval(10), category: "audio", action: "Dictate", input: "", output: "hi")
        let text2 = RunRecord(date: base.addingTimeInterval(20), category: "text", action: "Polish", input: "c", output: "d")
        try await store.save(text1)
        try await store.save(audio1)
        try await store.save(text2)

        #expect(try await store.latest(category: "text").map(\.id) == [text2.id, text1.id])
        #expect(try await store.latest(category: "text", limit: 1).map(\.id) == [text2.id])
        #expect(try await store.latest(category: "audio").map(\.id) == [audio1.id])

        try await store.clear(category: "text")
        #expect(try await store.latest(category: "text").isEmpty)
        #expect(try await store.latest(category: "audio").map(\.id) == [audio1.id])
        #expect(try await store.count() == 1)
    }
}
