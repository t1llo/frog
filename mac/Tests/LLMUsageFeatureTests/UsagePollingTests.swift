import Foundation
import Testing
@testable import LLMUsageFeature

@Suite struct UsagePollingTests {
    private func saved(_ state: ClaudePollingState) throws -> ClaudePollingState {
        try JSONDecoder().decode(ClaudePollingState.self, from: JSONEncoder().encode(state))
    }

    @MainActor @Test func lastGoodLimitsAndGlobalCooldownSurviveAccountChangeAndRestart() throws {
        let now = Date()
        var state = ClaudePollingState()
        let started = state.begin(at: now)
        #expect(started)
        state.succeeded(Usage(limits: [Limit(id: "five_hour", label: "Session", pct: 34, resetsAt: now.addingTimeInterval(5000), window: 18000)]), at: now)
        state.failed(FetchError.http(429, retryAfter: 7200, message: nil), at: now)
        var local = UsageLocalState()
        local.polling[ClaudePollingState.defaultsKey] = try saved(state)
        let store = UsageLocalStore(persistence: UsageLocalMemory(), state: local)
        var io = ClaudeStoreIO.inert
        io.currentDate = { now }
        let restored = ClaudeStore(loginSource: .automatic, directory: FileManager.default.temporaryDirectory, local: store, io: io)
        #expect(restored.displayUsage(now: now)?.limits.first?.pct == 34)
        restored.setLoginSource(.pi)
        #expect(restored.usage == nil)
        #expect(restored.nextFetchAt == now.addingTimeInterval(7200))
        var restarted = ClaudePollingState.restored(store.state.polling[ClaudePollingState.defaultsKey], now: now)
        let beforeCooldown = restarted.begin(at: now.addingTimeInterval(7199))
        #expect(!beforeCooldown)
        let afterCooldown = restarted.begin(at: now.addingTimeInterval(7200))
        #expect(afterCooldown)
    }

    @Test func pollSlowedByThrottlingEasesBackAnHourAtATimeAlsoAcrossARestart() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000), hour: TimeInterval = 3600
        let limited = FetchError.http(429, retryAfter: nil, message: nil)
        var state = ClaudePollingState()
        for _ in 0..<5 { state.failed(limited, at: start) }
        #expect(state.interval == 600)
        // What throttling taught is kept while it is recent, so the poll does not swing back into it.
        state.succeeded(Usage(), at: start.addingTimeInterval(600))
        state.succeeded(Usage(), at: start.addingTimeInterval(hour - 1))
        #expect(state.interval == 600)
        state.succeeded(Usage(), at: start.addingTimeInterval(hour))
        #expect(state.interval == 300, "An hour without throttling takes one step back")
        state.succeeded(Usage(), at: start.addingTimeInterval(hour + 600))
        #expect(state.interval == 300, "The next step waits another hour")
        state.failed(limited, at: start.addingTimeInterval(hour + 900))
        #expect(state.interval == 600)
        state.succeeded(Usage(), at: start.addingTimeInterval(2 * hour))
        #expect(state.interval == 600, "Throttled again: the hour starts over")
        // A clock set back must not leave the slower pace waiting for a time far ahead.
        var setBack = state
        setBack.succeeded(Usage(), at: start.addingTimeInterval(-24 * hour))
        setBack.succeeded(Usage(), at: start.addingTimeInterval(-23 * hour))
        #expect(setBack.interval == 300)
        for step in 1...4 { state.succeeded(Usage(), at: start.addingTimeInterval(hour + 900 + Double(step) * hour)) }
        #expect(state.interval == 60)
        let resumed = state.begin(at: start.addingTimeInterval(9 * hour))
        #expect(resumed)
        #expect(state.nextFetchAt == start.addingTimeInterval(9 * hour + 60), "Every minute again")
        // Hours in which nothing was asked, without a login for example, are quiet hours too.
        var unasked = ClaudePollingState()
        for _ in 0..<5 { unasked.failed(limited, at: start) }
        unasked.succeeded(Usage(), at: start.addingTimeInterval(3 * hour))
        #expect(unasked.interval == 75, "A step for each of the three quiet hours")

        var slowed = ClaudePollingState()
        for _ in 0..<5 { slowed.failed(FetchError.http(429, retryAfter: 7200, message: nil), at: start) }
        let file = try saved(slowed)
        #expect(ClaudePollingState.restored(file, now: start.addingTimeInterval(60)).interval == 600)
        var paused = ClaudePollingState.restored(file, now: start.addingTimeInterval(2.5 * hour))
        #expect(paused.interval == 150, "A start after a pause takes a step for every hour of it")
        paused.succeeded(Usage(), at: start.addingTimeInterval(3 * hour))
        #expect(paused.interval == 75, "The half hour already gone counts towards the next step")
        let later = ClaudePollingState.restored(file, now: start.addingTimeInterval(8 * hour))
        #expect(later.interval == 60, "A start long after the throttling is back at every minute")
        #expect(later.nextFetchAt == start.addingTimeInterval(7200), "The server's own wait is never shortened")
        // An earlier version saved the slower pace without saying when it was learned.
        var earlier = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(slowed)) as? [String: Any])
        earlier["slowedAt"] = nil
        let old = try JSONDecoder().decode(ClaudePollingState.self, from: JSONSerialization.data(withJSONObject: earlier))
        #expect(ClaudePollingState.restored(old, now: start.addingTimeInterval(60)).interval == 60, "A pace kept for good counts as learned long ago")
    }

    @Test func anImpossibleSavedPaceStartsOver() throws {
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ClaudePollingState())) as? [String: Any])
        raw["interval"] = 5
        let decoded = try JSONDecoder().decode(ClaudePollingState.self, from: JSONSerialization.data(withJSONObject: raw))
        #expect(ClaudePollingState.restored(decoded).interval == 60)
        #expect(ClaudePollingState.restored(nil).nextFetchAt == .distantPast)
    }

    @Test func anOutageDelaysThePollWithoutTeachingItASlowerPace() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let down = FetchError.http(503, retryAfter: nil, message: nil)
        var state = ClaudePollingState()
        let started = state.begin(at: start)
        #expect(started)
        state.failed(down, at: start)
        #expect(state.nextFetchAt == start.addingTimeInterval(120))
        state.failed(down, at: start); state.failed(down, at: start)
        #expect(state.nextFetchAt == start.addingTimeInterval(480), "Longer waits while the outage lasts")
        for _ in 0..<5 { state.failed(down, at: start) }
        #expect(state.nextFetchAt == start.addingTimeInterval(600), "Ten minutes at most")
        state.failed(FetchError.http(502, retryAfter: 1800, message: nil), at: start)
        #expect(state.nextFetchAt == start.addingTimeInterval(1800), "Never sooner than the server asks")
        #expect(state.interval == 60, "An outage says nothing about how often the server may be asked")
        state.succeeded(Usage(), at: start.addingTimeInterval(1800))
        let recovered = state.begin(at: start.addingTimeInterval(1800))
        #expect(recovered)
        #expect(state.nextFetchAt == start.addingTimeInterval(1860), "Every minute again once the service answers")
        state.failed(down, at: start.addingTimeInterval(1900))
        #expect(state.nextFetchAt == start.addingTimeInterval(1900 + 120), "A new outage starts with the short wait")
        // A pace learned from throttling is kept through an outage, neither lengthened nor forgotten.
        let limited = FetchError.http(429, retryAfter: nil, message: nil)
        state.failed(limited, at: start.addingTimeInterval(2000)); state.failed(limited, at: start.addingTimeInterval(2000))
        #expect(state.interval == 240)
        state.failed(down, at: start.addingTimeInterval(2100))
        #expect(state.interval == 240)
        #expect(state.nextFetchAt == start.addingTimeInterval(2100 + 480))
    }

    @Test func anErrorThatIsNotTransientNeitherSlowsNorDelays() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ClaudePollingState()
        let started = state.begin(at: start)
        #expect(started)
        state.failed(FetchError.http(401, retryAfter: 900, message: nil), at: start)
        state.failed(FetchError.badJSON, at: start)
        #expect(state.interval == 60)
        #expect(state.nextFetchAt == start.addingTimeInterval(60))
        #expect(state.lastFailure == "couldn't refresh the last reading")
    }

    @Test func loginRenewalIsRareAndBacksOffWhileItFails() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ClaudePollingState()
        let r1 = state.beginRenewal(at: start)
        #expect(r1)
        let r2 = state.beginRenewal(at: start.addingTimeInterval(1799))
        #expect(!r2)
        state.renewalEnded(.failed, at: start)
        let r3 = state.beginRenewal(at: start.addingTimeInterval(3599))
        #expect(!r3)
        let r4 = state.beginRenewal(at: start.addingTimeInterval(3600))
        #expect(r4)
        for _ in 0..<10 { state.renewalEnded(.failed, at: start) }
        #expect(state.renewalInterval == 8 * 3600.0, "Eight hours at most")
        state.renewalEnded(.unavailable, at: start)
        let r5 = state.beginRenewal(at: start.addingTimeInterval(300))
        #expect(r5, "Nothing to renew is looked at again soon")
        state.renewalEnded(.renewed, at: start)
        #expect(state.renewalInterval == nil)
        #expect(state.nextRenewalAt == start.addingTimeInterval(ClaudePollingState.renewalFloor))
    }

    @Test func chatGPTLimitsAreAskedForAtTheUsualPaceAgainAfterAnAnswer() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var schedule = LiveFetchSchedule()
        let b1 = schedule.begin(at: start)
        #expect(b1)
        let b2 = schedule.begin(at: start.addingTimeInterval(119))
        #expect(!b2)
        schedule.failed(FetchError.http(429, retryAfter: nil, message: nil), at: start)
        schedule.failed(FetchError.http(503, retryAfter: nil, message: nil), at: start)
        schedule.failed(FetchError.badJSON, at: start)
        let b3 = schedule.begin(at: start.addingTimeInterval(479))
        #expect(!b3)
        let b4 = schedule.begin(at: start.addingTimeInterval(480))
        #expect(b4)
        let b5 = schedule.begin(at: start.addingTimeInterval(480 + 479))
        #expect(!b5, "Slower until the service answers")
        schedule.succeeded()
        let b6 = schedule.begin(at: start.addingTimeInterval(960))
        #expect(b6)
        let b7 = schedule.begin(at: start.addingTimeInterval(960 + 119))
        #expect(!b7)
        let b8 = schedule.begin(at: start.addingTimeInterval(960 + 120))
        #expect(b8, "Two minutes again after an answer")
        schedule.failed(FetchError.http(429, retryAfter: 3600, message: nil), at: start.addingTimeInterval(1080))
        let b9 = schedule.begin(at: start.addingTimeInterval(1080 + 3599))
        #expect(!b9, "Never sooner than the server asks")
        let b10 = schedule.begin(at: start.addingTimeInterval(1080 + 3600))
        #expect(b10)
    }

    @Test func retryAfterReadsSecondsAndHTTPDates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(retryAfterDelay("120", now: now) == 120)
        #expect(retryAfterDelay(" 0 ", now: now) == 0)
        #expect(retryAfterDelay("-5", now: now) == nil)
        #expect(retryAfterDelay("", now: now) == nil)
        #expect(retryAfterDelay(nil, now: now) == nil)
        #expect(retryAfterDelay("soon", now: now) == nil)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        #expect(retryAfterDelay(formatter.string(from: now.addingTimeInterval(900)), now: now) == 900)
        #expect(retryAfterDelay(formatter.string(from: now.addingTimeInterval(-900)), now: now) == 0, "A date gone by asks for no wait")
    }

    @MainActor @Test func claudeUltraPlanPersistsAcrossRelaunchDuringRateLimitCooldown() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ClaudePollingState()
        let started = state.begin(at: now)
        #expect(started)
        state.selectIdentity(ClaudeAuth(token: "tok", source: .claudeCode, identity: "claudeCode|/tmp|acct|org-ultra",
                                        label: "Ultra acct", hasAccountMetadata: true, plan: "Ultra", organization: "org-ultra"))
        state.succeeded(Usage(limits: [
            Limit(id: "five_hour", label: "Session", pct: 25, resetsAt: now.addingTimeInterval(3600), window: 5 * 3600),
            Limit(id: "seven_day", label: "Week", pct: 40, resetsAt: now.addingTimeInterval(3 * 86_400), window: 7 * 86_400),
        ]), at: now)
        state.failed(FetchError.http(429, retryAfter: 3600, message: nil), at: now)

        var local = UsageLocalState()
        local.polling[ClaudePollingState.defaultsKey] = try saved(state)
        let store = UsageLocalStore(persistence: UsageLocalMemory(), state: local)
        var io = ClaudeStoreIO.inert
        io.currentDate = { now }
        let restored = ClaudeStore(loginSource: .automatic, directory: FileManager.default.temporaryDirectory, local: store, io: io)
        #expect(restored.authPlan == "Ultra")
        #expect(restored.plan == "Ultra")
        let windows = LLMUsageModel.windows(restored.displayUsage(now: now), claude: true, plan: restored.plan, now: now)
        #expect(windows.map(\.id) == ["seven_day"], "Ultra session window stays hidden after relaunch during 429 cooldown")

        restored.setLoginSource(.pi)
        #expect(restored.authPlan == nil)
        #expect(store.state.polling[ClaudePollingState.defaultsKey]?.authPlan == nil)
    }

    @Test func chatGPTHistoryBacksOffExponentiallyAndHonorsRetryAfter() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var schedule = HistoryFetchSchedule()
        #expect(schedule.isDue(at: start))

        // Consecutive failures double from 300s up to 3600s.
        let serverError: [any Error] = [FetchError.http(503, retryAfter: nil, message: nil)]
        schedule.record(succeeded: false, errors: serverError, at: start)
        #expect(!schedule.isDue(at: start.addingTimeInterval(299)))
        #expect(schedule.isDue(at: start.addingTimeInterval(300)))

        let t1 = start.addingTimeInterval(300)
        schedule.record(succeeded: false, errors: serverError, at: t1)
        #expect(!schedule.isDue(at: t1.addingTimeInterval(599)))
        #expect(schedule.isDue(at: t1.addingTimeInterval(600)))

        // 429 Retry-After longer than current backoff is respected.
        let t2 = t1.addingTimeInterval(600)
        schedule.record(succeeded: false, errors: [FetchError.http(429, retryAfter: 1800, message: nil)], at: t2)
        #expect(!schedule.isDue(at: t2.addingTimeInterval(1799)))
        #expect(schedule.isDue(at: t2.addingTimeInterval(1800)))

        // Backoff caps at 3600s.
        var t = t2.addingTimeInterval(1800)
        for _ in 0..<5 {
            schedule.record(succeeded: false, errors: serverError, at: t)
            t = schedule.nextAt
        }
        #expect(schedule.backoff == HistoryFetchSchedule.maxBackoff)

        // Full success resets backoff and schedules 10 minutes out.
        schedule.record(succeeded: true, errors: [], at: t)
        #expect(schedule.backoff == HistoryFetchSchedule.initialBackoff)
        #expect(!schedule.isDue(at: t.addingTimeInterval(599)))
        #expect(schedule.isDue(at: t.addingTimeInterval(600)))

        // Partial success (one endpoint succeeds, other returns 429 with Retry-After) respects Retry-After.
        let t3 = t.addingTimeInterval(600)
        schedule.record(succeeded: true, errors: [FetchError.http(429, retryAfter: 900, message: nil)], at: t3)
        #expect(!schedule.isDue(at: t3.addingTimeInterval(899)))
        #expect(schedule.isDue(at: t3.addingTimeInterval(900)))
    }
}
