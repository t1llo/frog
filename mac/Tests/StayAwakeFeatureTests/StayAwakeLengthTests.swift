import Foundation
import FrogCore
import Testing
@testable import StayAwakeFeature

@Suite struct StayAwakeLengthTests {
    @Test func parsesMinutesHoursAndClockTimes() {
        #expect(StayAwakeLength("60") == .minutes(60))
        #expect(StayAwakeLength(" 90m ") == .minutes(90))
        #expect(StayAwakeLength("1h") == .minutes(60))
        #expect(StayAwakeLength("1h30m") == .minutes(90))
        #expect(StayAwakeLength("1h30") == .minutes(90))
        #expect(StayAwakeLength("1h 30m") == .minutes(90))
        #expect(StayAwakeLength("2H") == .minutes(120))
        #expect(StayAwakeLength("until 17:30") == .until(hour: 17, minute: 30))
        #expect(StayAwakeLength("17:30") == .until(hour: 17, minute: 30))
        #expect(StayAwakeLength("7:05") == .until(hour: 7, minute: 5))
        for off in ["", "off", "until-off", "until off", "forever", "OFF"] { #expect(StayAwakeLength(off) == .untilOff) }
    }

    @Test func refusesWhatIsNotALength() {
        for text in ["0", "0m", "h", "m", "abc", "1x", "24:00", "12:60", "-5", "1.5h", "1m30h", "1h2h", "30m5", "1 h",
                     "12:", ":30", "1:2:3", "until", "until 90", "until 1h", "until 1h30m", "until17:30", "until  ", "１２"] {
            #expect(StayAwakeLength(text) == nil, "\(text)")
        }
        #expect(StayAwakeLength("until   7:05") == .until(hour: 7, minute: 5))
    }

    @Test func refusesMoreThanAWeekWithoutOverflowing() {
        #expect(StayAwakeLength("10080") == .minutes(10080))
        #expect(StayAwakeLength("168h") == .minutes(10080))
        #expect(StayAwakeLength("10081") == nil)
        #expect(StayAwakeLength("167h61m") == nil)
        #expect(StayAwakeLength("99999999999999999999999") == nil)
        #expect(StayAwakeLength("9223372036854775807h") == nil)
    }

    @Test func deadlinesCountFromNowOrFindTheNextClockTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Zurich"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 18, minute: 10)))
        #expect(StayAwakeLength.minutes(90).deadline(from: now, calendar: calendar) == now.addingTimeInterval(5400))
        #expect(StayAwakeLength.untilOff.deadline(from: now, calendar: calendar) == nil)
        let later = StayAwakeLength.until(hour: 19, minute: 0).deadline(from: now, calendar: calendar)
        #expect(later == calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 19, minute: 0)))
        // A time that has passed today is tomorrow.
        let tomorrow = StayAwakeLength.until(hour: 17, minute: 30).deadline(from: now, calendar: calendar)
        #expect(tomorrow == calendar.date(from: DateComponents(year: 2026, month: 3, day: 3, hour: 17, minute: 30)))
    }

    @Test func customLengthsTakeWholeMinutesOrHoursUpToAWeek() {
        #expect(StayAwakeLength.customMinutes("45", hours: false) == 45)
        #expect(StayAwakeLength.customMinutes(" 2 ", hours: true) == 120)
        #expect(StayAwakeLength.customMinutes("168", hours: true) == 10080)
        #expect(StayAwakeLength.customMinutes("169", hours: true) == nil)
        #expect(StayAwakeLength.customMinutes("10081", hours: false) == nil)
        for text in ["", "0", "-1", "1.5", "abc", "99999999999999999999"] {
            #expect(StayAwakeLength.customMinutes(text, hours: false) == nil, "\(text)")
        }
    }

    @Test func titlesSayTheLengthInWords() {
        #expect(StayAwakeLength.title(minutes: 1) == "1 minute")
        #expect(StayAwakeLength.title(minutes: 45) == "45 minutes")
        #expect(StayAwakeLength.title(minutes: 60) == "1 hour")
        #expect(StayAwakeLength.title(minutes: 120) == "2 hours")
        #expect(StayAwakeLength.title(minutes: 90) == "1 h 30 min")
    }
}

@Suite struct StayAwakeSettingsTests {
    func decode(_ json: String) throws -> StayAwakeSettings {
        try JSONDecoder().decode(StayAwakeSettings.self, from: Data(json.utf8))
    }

    @Test func defaultsKeepTheScreenOnWithoutALimit() {
        let settings = StayAwakeSettings()
        #expect(settings.duration == .untilOff)
        #expect(settings.keepScreenOn)
        #expect(!settings.lidClosed)
        #expect(settings.menuBarItem && settings.menuBarWhileOff)
        #expect(settings.menuBarStyle == .ring)
        #expect(settings.shortcut == nil)
        #expect(settings.chosenLength == .untilOff)
    }

    @Test func anEmptyOrPartialFileKeepsTheDefaults() throws {
        #expect(try decode("{}") == StayAwakeSettings())
        let partial = try decode(#"{"duration": "3h", "keepScreenOn": false}"#)
        #expect(partial.duration == .threeHours)
        #expect(!partial.keepScreenOn)
        #expect(partial.until == "18:00")
        #expect(partial.chosenLength == .minutes(180))
    }

    @Test func aWrongValueLosesOnlyItself() throws {
        let settings = try decode(#"""
        {"duration": "fortnight", "until": "25:99", "customMinutes": 999999, "keepScreenOn": "yes",
         "lidClosed": true, "menuBarStyle": "sparkles", "shortcut": {"keyCode": "x"}}
        """#)
        #expect(settings.duration == .untilOff)
        #expect(settings.until == "18:00")
        #expect(settings.customMinutes == StayAwakeLength.maxMinutes)
        #expect(settings.keepScreenOn)
        #expect(settings.lidClosed)
        #expect(settings.menuBarStyle == .ring)
        #expect(settings.shortcut == nil)
        #expect(try decode(#"{"customMinutes": -4}"#).customMinutes == 1)
    }

    @Test func settingsSurviveARoundTrip() throws {
        var settings = StayAwakeSettings()
        settings.duration = .custom
        settings.customMinutes = 135
        settings.until = "07:30"
        settings.menuBarStyle = .time
        settings.shortcut = KeyCombo(keyCode: 8, modifiers: [.command, .option])
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(StayAwakeSettings.self, from: data)
        #expect(decoded == settings)
        #expect(decoded.chosenLength == .minutes(135))
    }

    @Test func untilATimeUsesTheSavedTime() {
        var settings = StayAwakeSettings()
        settings.duration = .untilTime
        settings.until = "07:30"
        #expect(settings.chosenLength == .until(hour: 7, minute: 30))
    }
}

@Suite struct StayAwakeFaceTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theRingDrainsInStepsAsTheSessionRunsOut() {
        let face = StayAwakeFace(style: .ring, on: true, startedAt: now.addingTimeInterval(-3600),
                                 deadline: now.addingTimeInterval(3600), now: now)
        #expect(face.remaining == 0.5)
        #expect(face.text == nil)
        #expect(face.refreshInterval == 20)
        let almost = StayAwakeFace(style: .ring, on: true, startedAt: now.addingTimeInterval(-3599),
                                   deadline: now.addingTimeInterval(1), now: now)
        #expect(almost.remaining == 0.02, "Rounded up, so a ring with time left never looks empty")
        let over = StayAwakeFace(style: .ring, on: true, startedAt: now.addingTimeInterval(-10),
                                 deadline: now.addingTimeInterval(-1), now: now)
        #expect(over.remaining == 0)
    }

    @Test func aSessionWithoutAnEndShowsAFullCupThatNeverRedraws() {
        let face = StayAwakeFace(style: .time, on: true, startedAt: now, deadline: nil, now: now)
        #expect(face.remaining == 1)
        #expect(face.text == nil)
        let off = StayAwakeFace(style: .ring, on: false, startedAt: nil, deadline: nil, now: now)
        #expect(!off.on && off.refreshInterval == nil)
    }

    @Test func theTimeStyleSaysWhatIsLeft() {
        let face = StayAwakeFace(style: .time, on: true, startedAt: now, deadline: now.addingTimeInterval(3 * 3600 + 42 * 60), now: now)
        #expect(face.text == "3h 42m")
        #expect(StayAwakeFace.left(until: now.addingTimeInterval(30), now: now) == "1m")
        #expect(StayAwakeFace.left(until: now.addingTimeInterval(42 * 60), now: now) == "42m")
        #expect(StayAwakeFace.left(until: now, now: now) == nil)
    }
}
