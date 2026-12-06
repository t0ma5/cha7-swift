// The clock: the device clock, and the correction that makes it agree with
// the server's.
//
// The port of scripts/clock-test.ts (the web's own unit test for
// shared/src/clock.ts and the app's half of web/src/lib/clock.ts). Every
// number here is the web's: an app that corrects its clock by different
// rules is an app whose signatures the server refuses.

import XCTest
@testable import Cha7Core

final class ClockTests: XCTestCase {
    /// The listeners the clock tells: a box, because the closure the clock
    /// calls is @Sendable.
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double] = []
        func append(_ value: Double) { lock.withLock { values.append(value) } }
        var count: Int { lock.withLock { values.count } }
        var first: Double? { lock.withLock { values.first } }
    }

    /// An hour, in ms.
    private let hour: Double = 3_600_000
    /// The web's T0: 4 December 2026, 12:00 UTC.
    private var t0: Double {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 12
        parts.day = 4
        parts.hour = 12
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: parts)!.timeIntervalSince1970 * 1000
    }

    /// The HTTP "Date" header, the way a server sends it.
    private func httpDate(_ ms: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    // ---------- reading the server's time ----------

    func testTheServerTimeIsReadFromTheHeaders() {
        XCTAssertEqual(Cha7Clock.serverTime(date: nil, cha7Now: "\(Int(t0) + 123)"), t0 + 123,
                       "Cha7-Now is exact")
        XCTAssertEqual(Cha7Clock.serverTime(date: httpDate(t0), cha7Now: nil), t0 + 500,
                       "Date is whole seconds, half a second is added")
        XCTAssertEqual(Cha7Clock.serverTime(date: httpDate(t0 - hour), cha7Now: "\(Int(t0) + 9)"), t0 + 9,
                       "Cha7-Now wins over Date")
        XCTAssertNil(Cha7Clock.serverTime(date: nil, cha7Now: nil), "no header -> none")
        XCTAssertNil(Cha7Clock.serverTime(date: "yesterday", cha7Now: "soon"), "junk -> none")
        XCTAssertEqual(Cha7Clock.serverTime(date: httpDate(t0), cha7Now: "-5"), t0 + 500,
                       "junk Cha7-Now falls back to Date")
    }

    // ---------- the estimate ----------

    func testAClockThatIsRightIsNotCorrected() {
        var e = ClockEstimate()
        XCTAssertEqual(e.offset, 0)
        XCTAssertFalse(e.known, "nothing known -> no correction")
        XCTAssertFalse(e.add(server: t0 + 700, sent: t0, got: t0 + 200))
        XCTAssertEqual(e.offset, 0, "a right clock is not corrected")
        XCTAssertTrue(e.known)
        XCTAssertFalse(e.add(server: t0 + 4000, sent: t0, got: t0 + 100))
        XCTAssertEqual(e.offset, 0, "...nor by a few seconds")
    }

    func testTheFirstAnswerIsEnough() {
        // Set by hand an hour ahead (flew east, automatic time off): the server
        // is an hour behind the device.
        var e = ClockEstimate()
        XCTAssertTrue(e.add(server: t0 - hour + 50, sent: t0, got: t0 + 100))
        XCTAssertEqual(e.offset, -hour)
        XCTAssertFalse(e.add(server: t0 - hour + 900, sent: t0, got: t0 + 100),
                       "the same again changes nothing")
        XCTAssertEqual(e.offset, -hour)
        XCTAssertFalse(e.add(server: t0 - hour - 1200, sent: t0, got: t0 + 100),
                       "a second of noise changes nothing")
        XCTAssertEqual(e.offset, -hour)
    }

    func testOneOddAnswerChangesNothing() {
        var e = ClockEstimate()
        _ = e.add(server: t0 - hour + 50, sent: t0, got: t0 + 100)
        XCTAssertFalse(e.add(server: t0 + 5 * hour, sent: t0, got: t0 + 100),
                       "one odd answer changes nothing")
        XCTAssertEqual(e.offset, -hour)
        XCTAssertFalse(e.add(server: t0 - hour + 50, sent: t0, got: t0 + 100),
                       "...and the next good one keeps it")
        XCTAssertEqual(e.offset, -hour)
    }

    func testANewValueNeedsTwoAnswersThatAgree() {
        var e = ClockEstimate()
        _ = e.add(server: t0 - hour + 50, sent: t0, got: t0 + 100)
        XCTAssertFalse(e.add(server: t0 + 50, sent: t0, got: t0 + 100),
                       "a new value is not taken from one answer")
        XCTAssertEqual(e.offset, -hour)
        XCTAssertTrue(e.add(server: t0 + 60, sent: t0, got: t0 + 100),
                      "...but from two that agree")
        XCTAssertEqual(e.offset, 0)
    }

    func testARefusalWithTheTimeCountsAtOnce() {
        var e = ClockEstimate()
        _ = e.add(server: t0 + 50, sent: t0, got: t0 + 100)
        _ = e.add(server: t0 + 50, sent: t0, got: t0 + 100)
        // The server itself said the timestamp was wrong and gave its time.
        XCTAssertTrue(e.add(server: t0 + 2 * hour + 50, sent: t0, got: t0 + 100, sure: true))
        XCTAssertEqual(e.offset, 2 * hour)
        XCTAssertFalse(e.add(server: t0, sent: t0, got: t0 + 11_000),
                       "an answer that took too long is ignored")
        XCTAssertEqual(e.offset, 2 * hour)
        XCTAssertFalse(e.add(server: t0, sent: t0, got: t0 - 500),
                       "the clock set while the request was out is ignored")
        XCTAssertEqual(e.offset, 2 * hour)
        XCTAssertFalse(e.add(server: t0 + 20 * 365 * 86_400_000, sent: t0, got: t0 + 100, sure: true),
                       "an absurd time is ignored")
        XCTAssertEqual(e.offset, 2 * hour)
        XCTAssertFalse(e.add(server: .nan, sent: t0, got: t0 + 100, sure: true), "junk is ignored")
        XCTAssertEqual(e.offset, 2 * hour)
    }

    func testTheRememberedCorrectionIsUsedUntilAnAnswerComes() {
        var e = ClockEstimate()
        e.restore(-hour)
        XCTAssertEqual(e.offset, -hour)
        XCTAssertFalse(e.known)
        XCTAssertTrue(e.add(server: t0 + 50, sent: t0, got: t0 + 100),
                      "the first answer replaces it (the clock was set right meanwhile)")
        XCTAssertEqual(e.offset, 0)
        XCTAssertTrue(e.known)
        e.restore(5 * hour)
        XCTAssertEqual(e.offset, 0, "nothing is restored over an answer")

        var f = ClockEstimate()
        f.restore(.nan)
        f.restore(50 * 365 * 86_400_000)
        XCTAssertEqual(f.offset, 0, "a junk remembered value is not used")
    }

    func testSmallStepsAreNotCorrected() {
        var e = ClockEstimate()
        XCTAssertFalse(e.add(server: t0 + 4000, sent: t0, got: t0), "4 s off is left alone")
        XCTAssertEqual(e.offset, 0)
        XCTAssertTrue(e.add(server: t0 + 6000, sent: t0, got: t0), "6 s off is corrected")
        XCTAssertEqual(e.offset, 6000)
        XCTAssertFalse(e.add(server: t0 + 4000, sent: t0, got: t0), "back to 4 s: no change")
        XCTAssertFalse(e.add(server: t0 + 4000, sent: t0, got: t0))
        XCTAssertEqual(e.offset, 6000)
        XCTAssertEqual(Cha7Clock.stepMs, 5000, "step constant")
    }

    func testHowFarOffItIsSaid() {
        XCTAssertEqual(Cha7Clock.offText(-hour), "60 min")
        XCTAssertEqual(Cha7Clock.offText(hour + 20_000), "60 min")
        XCTAssertEqual(Cha7Clock.offText(90_000), "2 min")
        XCTAssertEqual(Cha7Clock.offText(3 * hour), "3 hours")
        XCTAssertEqual(Cha7Clock.offText(72 * hour), "3 days")
        XCTAssertEqual(Cha7Clock.offText(20_000), "1 min")
    }

    // ---------- the refusal counter ----------

    func testTheFifthRefusalGivesUp() {
        var r = Refusals()
        var t: Double = 1_000_000
        var gave = false
        for _ in 1..<Refusals.maxRefusals {
            t += 1000
            gave = gave || r.refused(now: t)
        }
        XCTAssertFalse(gave, "four in a row is not giving up")
        XCTAssertFalse(r.stopped)
        XCTAssertEqual(r.n, 4)
        XCTAssertEqual(r.wait(now: t), 0)
        XCTAssertFalse(r.ok(), "an accepted one starts from zero")
        XCTAssertEqual(r.n, 0)
        for _ in 1..<Refusals.maxRefusals {
            t += 1000
            _ = r.refused(now: t)
        }
        t += 1000
        XCTAssertTrue(r.refused(now: t), "the fifth gives up")
        XCTAssertTrue(r.stopped)
        XCTAssertEqual(r.wait(now: t), Refusals.giveUpMs, "then 15 minutes of nothing")
        XCTAssertEqual(r.wait(now: t + Refusals.giveUpMs - 1), 1)
        XCTAssertEqual(r.wait(now: t + Refusals.giveUpMs), 0)
    }

    func testAPersonMakesItTryAgain() {
        var r = Refusals()
        var t: Double = 1_000_000
        for _ in 1..<Refusals.maxRefusals {
            t += 1000
            _ = r.refused(now: t)
        }
        t += 1000
        _ = r.refused(now: t)
        XCTAssertFalse(r.resume(now: t + 5000), "not yet (the last try is a moment old)")
        XCTAssertFalse(r.resume(now: t + Refusals.resumeAfterMs - 1))
        XCTAssertTrue(r.resume(now: t + Refusals.resumeAfterMs), "a person a minute later: one try")
        XCTAssertFalse(r.resume(now: t + Refusals.resumeAfterMs + 10), "...and not a second one at once")
        t += Refusals.resumeAfterMs + 500
        XCTAssertFalse(r.refused(now: t), "that try refused too: no new \"gave up\"")
        XCTAssertTrue(r.stopped)
        XCTAssertEqual(r.wait(now: t), Refusals.giveUpMs, "the long wait again")
    }

    func testTheLongTimerGivesOneTryAtATime() {
        var r = Refusals()
        var t: Double = 1_000_000
        for _ in 1..<Refusals.maxRefusals {
            t += 1000
            _ = r.refused(now: t)
        }
        t += 1000
        _ = r.refused(now: t)
        t += Refusals.giveUpMs
        XCTAssertEqual(r.wait(now: t), 0, "after 15 minutes one try by itself")
        r.trying(now: t)
        XCTAssertEqual(r.wait(now: t + 10), Refusals.giveUpMs - 10,
                       "while that try is out, nothing else goes")
        XCTAssertFalse(r.resume(now: t + 10))
        XCTAssertTrue(r.ok(), "accepted: all open again")
        XCTAssertFalse(r.stopped)
        XCTAssertEqual(r.n, 0)
        XCTAssertEqual(r.wait(now: t), 0)
        XCTAssertFalse(r.resume(now: t))
    }

    func testAServerThatRefusesAllDayGetsAboutAHundredRequests() {
        // The worst case of requests while a server refuses for a whole day:
        // five, then one per fifteen minutes.
        var d = Refusals()
        var sent = 0
        var next: Double = 0
        var now: Double = 0
        while now < 86_400_000 {
            if now < next || d.wait(now: now) > 0 {
                now += 1000
                continue
            }
            if d.stopped { d.trying(now: now) }
            sent += 1
            _ = d.refused(now: now)
            next = d.stopped ? 0 : now + 1000
            now += 1000
        }
        XCTAssertGreaterThanOrEqual(sent, Refusals.maxRefusals + 90)
        XCTAssertLessThanOrEqual(sent, Refusals.maxRefusals + 96)
    }

    func testAClockSetBackNeverMeansAWaitOfAnHour() {
        var b = Refusals(max: 2)
        _ = b.refused(now: 5 * hour)
        _ = b.refused(now: 5 * hour)
        XCTAssertEqual(b.wait(now: 4 * hour), 0, "the wait is over")
        XCTAssertTrue(b.resume(now: 4 * hour), "a person may try")
    }

    // ---------- the pace of forced reconnects ----------

    func testThePaceOfForcedReconnects() {
        var p = Pace()
        XCTAssertEqual(p.wait(now: 50), 0)
        XCTAssertTrue(p.go(now: 50), "the first goes")
        XCTAssertFalse(p.go(now: 51), "the next within 30 s does not")
        XCTAssertFalse(p.go(now: 50 + Pace.pokeMinMs - 1))
        XCTAssertEqual(p.wait(now: 50 + 10_000), Pace.pokeMinMs - 10_000)
        XCTAssertTrue(p.go(now: 50 + Pace.pokeMinMs), "after 30 s it does")
        XCTAssertTrue(p.go(now: 10), "clock set back -> goes")

        // "visible"/"online" four times a second for an hour.
        var q = Pace()
        var n = 0
        var now: Double = 1
        while now <= 3_600_000 {
            if q.go(now: now) { n += 1 }
            now += 250
        }
        XCTAssertEqual(n, 120, "an hour of events four times a second -> 120 forced connects at most")
    }

    // ---------- the app's half ----------

    func testTheAppSignsWithTheCorrectedTime() {
        DeviceClock.reset()
        defer { DeviceClock.reset() }
        XCTAssertEqual(DeviceClock.offset, 0, "nothing known -> the device clock")
        XCTAssertFalse(DeviceClock.known)
        let before = Date().millisSinceEpoch
        XCTAssertEqual(DeviceClock.now(), before, accuracy: 50, "the device clock")

        let told = Told()
        DeviceClock.onChange = { told.append($0) }
        defer { DeviceClock.onChange = nil }

        // An answer an hour behind the device (the device is an hour ahead).
        XCTAssertTrue(DeviceClock.note(server: before - hour, sent: before, got: before + 100))
        XCTAssertEqual(DeviceClock.offset, -hour, accuracy: 2000, "the correction is an hour back")
        XCTAssertTrue(DeviceClock.known)
        XCTAssertEqual(told.count, 1, "the listeners are told")
        XCTAssertEqual(told.first ?? 0, -hour, accuracy: 2000)
        XCTAssertEqual(DeviceClock.now(), Date().millisSinceEpoch - hour, accuracy: 2000,
                       "the app's clock is the corrected one")
    }

    func testTheRememberedCorrectionIsRestored() {
        DeviceClock.reset()
        defer { DeviceClock.reset() }
        DeviceClock.restore(-hour)
        XCTAssertEqual(DeviceClock.offset, -hour)
        XCTAssertFalse(DeviceClock.known, "the remembered correction is not an answer")
        DeviceClock.reset()
        XCTAssertEqual(DeviceClock.offset, 0)
    }
}
