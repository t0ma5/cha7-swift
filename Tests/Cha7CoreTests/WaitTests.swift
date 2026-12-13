// The waits the server asks for (shared/src/wait.ts, ported to
// macos/Sources/Cha7Core/Wait.swift). Mirrors scripts/wait-test.ts, the
// TypeScript's own test of the same thing: a wait is read from an answer or
// a close, and `Holds` keeps a target alone until then.

import Foundation
import XCTest
@testable import Cha7Core

final class WaitTests: XCTestCase {
    private let hour: Double = 3_600_000
    private let day: Double = 24 * 3_600_000
    private let pub = "iqfe_1cXrlbplbPKGt7Ib1mhE8ocdp9cNhCztgIm6TA"
    private let other = "Zqfe_1cXrlbplbPKGt7Ib1mhE8ocdp9cNhCztgIm6TA"

    /// A moment in UTC, in milliseconds.
    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Double {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: comps)!.timeIntervalSince1970 * 1000
    }

    // ---------- what a wait is for ----------

    func testEveryRequestToOneInboxIsOneTarget() throws {
        let inbox = "/inbox/\(pub)"
        let urls = ["\(inbox)/send", "\(inbox)/key", "\(inbox)/blob/\(String(repeating: "a", count: 22))/0?n=1",
                    "\(inbox)/ws?ts=1", "\(inbox)/lock", inbox]
        XCTAssertEqual(Set(urls.compactMap { Cha7Wait.scope(of: $0) }).count, 1)
        XCTAssertEqual(Cha7Wait.scope(of: "\(inbox)/send"), inbox, "...named by its key")
        XCTAssertNotEqual(Cha7Wait.scope(of: "/inbox/\(other)/send"), Cha7Wait.scope(of: "\(inbox)/send"))
    }

    func testTheScopeOfARegistryActionAndOfAWholeAddress() throws {
        XCTAssertEqual(Cha7Wait.scope(of: "/api/pkget?id=abc"), "/api/pkget")
        XCTAssertEqual(Cha7Wait.scope(of: "/api/join"), "/api/join")
        XCTAssertEqual(Cha7Wait.scope(of: "https://cha7.example/inbox/\(pub)/send"), "/inbox/\(pub)")
        XCTAssertEqual(Cha7Wait.scope(of: "wss://cha7.example/inbox/\(pub)/ws?ts=1"), "/inbox/\(pub)")
    }

    func testPlainFilesAndJunkHaveNoScope() throws {
        XCTAssertNil(Cha7Wait.scope(of: "/version.json?t=1"))
        XCTAssertNil(Cha7Wait.scope(of: "/inbox/short/send"))
        XCTAssertNil(Cha7Wait.scope(of: "/apix/join"))
        XCTAssertNil(Cha7Wait.scope(of: "/inbox/\(pub)x/send"))
        XCTAssertNil(Cha7Wait.scope(of: ""))
    }

    // ---------- reading a wait ----------

    func testTheHeaderOfAnAnswer() throws {
        XCTAssertEqual(Cha7Wait.retryAfter("37"), 37)
        XCTAssertEqual(Cha7Wait.retryAfter(" 900 "), 900)
        // None, or not seconds -> no wait.
        XCTAssertNil(Cha7Wait.retryAfter(nil))
        XCTAssertNil(Cha7Wait.retryAfter(""))
        XCTAssertNil(Cha7Wait.retryAfter("Wed, 21 Oct 2026 07:28:00 GMT"))
        XCTAssertNil(Cha7Wait.retryAfter("-5"))
        XCTAssertNil(Cha7Wait.retryAfter("1.5"))
        // At least 1 s.
        XCTAssertEqual(Cha7Wait.retryAfter("0"), 1)
        // At most 25 hours, whatever a server says.
        XCTAssertEqual(Cha7Wait.retryAfter("999999999"), Cha7Wait.maxSeconds)
        XCTAssertEqual(Cha7Wait.maxSeconds, 25 * 3600)
        // A number too long to be seconds is no wait.
        XCTAssertNil(Cha7Wait.retryAfter(String(repeating: "9", count: 12)))
    }

    func testTheReasonOfAClose() throws {
        XCTAssertEqual(Cha7Wait.close, 1013)
        XCTAssertEqual(Cha7Wait.closeWait(code: 1013, reason: "wait 42"), 42)
        XCTAssertEqual(Cha7Wait.closeWait(code: 1013, reason: Cha7Wait.reason(41.2)), 42)
        // 1013 without a reason (Cloudflare) -> no wait.
        XCTAssertNil(Cha7Wait.closeWait(code: 1013, reason: ""))
        XCTAssertNil(Cha7Wait.closeWait(code: 1013, reason: "daily limit"))
        XCTAssertNil(Cha7Wait.closeWait(code: 1013, reason: "wait soon"))
        XCTAssertNil(Cha7Wait.closeWait(code: 1013, reason: "wait 5 s"))
        // Another code -> no wait.
        XCTAssertNil(Cha7Wait.closeWait(code: 1000, reason: "wait 42"))
        XCTAssertNil(Cha7Wait.closeWait(code: 4001, reason: "wait 42"))
        // Clamped like a header.
        XCTAssertEqual(Cha7Wait.closeWait(code: 1013, reason: "wait 0"), 1)
        XCTAssertEqual(Cha7Wait.closeWait(code: 1013, reason: "wait 99999999"), Cha7Wait.maxSeconds)
    }

    // ---------- the server's side: how long ----------

    func testHowLongTheServerWaits() throws {
        let noon = utc(2026, 12, 10, 12)
        XCTAssertEqual(Cha7Wait.untilMidnight(now: noon), 12 * 3600)
        XCTAssertEqual(Cha7Wait.untilMidnight(now: noon + 12 * hour - 1000), 1)
        XCTAssertEqual(Cha7Wait.untilMidnight(now: noon + 12 * hour - 1), 1)
        XCTAssertEqual(Cha7Wait.untilMidnight(now: noon + 12 * hour), 86_400)
        XCTAssertEqual(Cha7Wait.untilNextMinute(now: noon + 20_000), 40)
        XCTAssertEqual(Cha7Wait.untilNextMinute(now: noon + 59_999), 1)
        XCTAssertEqual(Cha7Wait.untilNextMinute(now: noon), 60)
        XCTAssertEqual(Cha7Wait.authSeconds, 900)
    }

    // ---------- holds ----------

    func testAHeldTargetIsLeftAlone() throws {
        let h = Holds(rand: { 0 })
        let a = "/inbox/\(pub)"
        var t: Double = 1_000_000
        // Nothing held -> go.
        XCTAssertEqual(h.wait(scope: a, now: t), 0)
        XCTAssertTrue(h.pass(scope: a, now: t))
        XCTAssertEqual(h.until(scope: a, now: t), 0)
        // An answer with a wait holds its target...
        XCTAssertEqual(h.note(scope: a, retryAfter: 600, now: t), t + 600_000)
        XCTAssertEqual(h.wait(scope: a, now: t), 600_000)
        XCTAssertFalse(h.pass(scope: a, now: t))
        // ...and no other.
        let b = "/inbox/\(other)"
        XCTAssertEqual(h.wait(scope: b, now: t), 0)
        XCTAssertTrue(h.pass(scope: b, now: t))
        XCTAssertEqual(h.wait(scope: "/api/join", now: t), 0)
        // It counts down.
        XCTAssertEqual(h.wait(scope: a, now: t + 100_000), 500_000)
        XCTAssertEqual(h.until(scope: a, now: t + 100_000), t + 600_000)
        // A person right away: not yet (the refused request was the last try).
        XCTAssertFalse(h.resume(scope: a, now: t + 5000))
        XCTAssertFalse(h.resume(scope: a, now: t + Cha7Wait.resumeMs - 1))
        XCTAssertFalse(h.pass(scope: a, now: t + 5000))
        t += Cha7Wait.resumeMs
        // A person a minute later: one try.
        XCTAssertTrue(h.resume(scope: a, now: t))
        XCTAssertEqual(h.wait(scope: a, now: t), 0)
        XCTAssertGreaterThan(h.until(scope: a, now: t), 0)
        // Asked twice before it went: still one try.
        XCTAssertTrue(h.resume(scope: a, now: t + 5))
        XCTAssertTrue(h.pass(scope: a, now: t + 10))
        XCTAssertFalse(h.pass(scope: a, now: t + 11))
        XCTAssertGreaterThan(h.wait(scope: a, now: t + 11), 0)
        // ...and not a second one for a minute.
        XCTAssertFalse(h.resume(scope: a, now: t + 1000))
        XCTAssertFalse(h.resume(scope: a, now: t + Cha7Wait.resumeMs - 1))
        XCTAssertTrue(h.resume(scope: a, now: t + Cha7Wait.resumeMs))
        // That try was answered with a wait again: held again, from now.
        t += Cha7Wait.resumeMs
        XCTAssertTrue(h.pass(scope: a, now: t))
        XCTAssertEqual(h.note(scope: a, retryAfter: 300, now: t), t + 300_000)
        XCTAssertFalse(h.pass(scope: a, now: t))
        XCTAssertFalse(h.resume(scope: a, now: t + 10))
        // Accepted: over.
        t += Cha7Wait.resumeMs
        XCTAssertTrue(h.resume(scope: a, now: t))
        XCTAssertTrue(h.pass(scope: a, now: t))
        XCTAssertEqual(h.note(scope: a, retryAfter: nil, now: t), 0)
        XCTAssertEqual(h.wait(scope: a, now: t), 0)
        XCTAssertTrue(h.pass(scope: a, now: t))
        XCTAssertTrue(h.pass(scope: a, now: t))
        // A person with nothing held: nothing to open.
        XCTAssertFalse(h.resume(scope: a, now: t))
        // Over when its time is.
        h.hold(scope: a, seconds: 30, now: t)
        XCTAssertEqual(h.wait(scope: a, now: t + 29_999), 1)
        XCTAssertEqual(h.wait(scope: a, now: t + 30_000), 0)
        XCTAssertTrue(h.pass(scope: a, now: t + 30_000))
        XCTAssertEqual(h.until(scope: a, now: t + 30_000), 0)
        // Clear ends it (the inbox said hello).
        h.hold(scope: a, seconds: 30, now: t)
        XCTAssertTrue(h.clear(scope: a))
        XCTAssertFalse(h.clear(scope: a))
        XCTAssertTrue(h.pass(scope: a, now: t))
    }

    func testWhatAServerMayAskFor() throws {
        let h = Holds(rand: { 0 })
        let a = "/inbox/\(pub)"
        let b = "/inbox/\(other)"
        let t = 5 * day
        // At most 25 hours.
        XCTAssertEqual(h.hold(scope: a, seconds: 10 * 24 * 3600, now: t), t + Double(Cha7Wait.maxSeconds) * 1000)
        // At least 1 s.
        XCTAssertEqual(h.hold(scope: b, seconds: 0, now: t), t + 1000)
        XCTAssertEqual(h.hold(scope: b, seconds: -5, now: t), t + 1000)
        XCTAssertEqual(h.hold(scope: b, seconds: Double.nan, now: t), t + 1000)
        // The device clock is set back (or forward) while something is held:
        // never "wait a week".
        h.hold(scope: a, seconds: 3600, now: t)
        XCTAssertEqual(h.wait(scope: a, now: t - hour), 0)
        XCTAssertTrue(h.pass(scope: a, now: t - hour))
        h.hold(scope: a, seconds: 3600, now: t)
        XCTAssertEqual(h.wait(scope: a, now: t + 2 * hour), 0)
    }

    func testTheExtraSeconds() throws {
        let a = "/inbox/\(pub)"
        let t = 7 * day
        let most = Holds(rand: { 1 })
        // 5% on a short wait.
        XCTAssertEqual(most.hold(scope: a, seconds: 60, now: t), t + 63_000)
        // At most 5 minutes on a long one.
        XCTAssertEqual(most.hold(scope: a, seconds: 12 * 3600, now: t), t + 12 * hour + Cha7Wait.jitterMaxMs)
        XCTAssertEqual(Cha7Wait.jitterMaxMs, 300_000)
        // A wait of 25 hours with its extra is still a wait.
        XCTAssertEqual(most.hold(scope: a, seconds: Double(Cha7Wait.maxSeconds), now: t),
                       t + Double(Cha7Wait.maxSeconds) * 1000 + Cha7Wait.jitterMaxMs)
        XCTAssertGreaterThan(most.wait(scope: a, now: t), 0)
        // Never earlier than asked, and spread out.
        let real = Holds()
        var ends: Set<Double> = []
        var ok = true
        for i in 0..<200 {
            let u = real.hold(scope: "/api/x\(String("abcdefghij".dropFirst(i % 10)))", seconds: 3600, now: t)
            ok = ok && u >= t + hour && u <= t + hour + 180_000
            ends.insert(u)
        }
        XCTAssertTrue(ok)
        XCTAssertGreaterThan(ends.count, 150)
    }

    func testOverAReload() throws {
        let a = "/inbox/\(pub)"
        let b = "/inbox/\(other)"
        let t = 9 * day
        let h = Holds(rand: { 0 })
        h.hold(scope: a, seconds: 3600, now: t)
        h.hold(scope: b, seconds: 60, now: t)   // to the next minute: not worth keeping
        h.hold(scope: "/api/turn", seconds: Cha7Wait.keepMs / 1000 + 1, now: t)
        let saved = h.dump(now: t)
        // Only waits of more than 2 minutes.
        XCTAssertEqual(Set(saved.keys), [a, "/api/turn"])
        XCTAssertEqual(saved[a]?[0], t + hour)
        XCTAssertEqual(saved[a]?[1], t)
        // What is over is not in it.
        XCTAssertTrue(h.dump(now: t + 2 * hour).isEmpty)
        // Held as before.
        let again = Holds(rand: { 0 })
        again.restore(saved, now: t + 60_000)
        XCTAssertEqual(again.wait(scope: a, now: t + 60_000), hour - 60_000)
        XCTAssertFalse(again.pass(scope: a, now: t + 60_000))
        XCTAssertEqual(again.wait(scope: b, now: t + 60_000), 0)
        // A person may try once the last try is a minute old.
        XCTAssertTrue(again.resume(scope: a, now: t + 60_000))
        XCTAssertTrue(again.pass(scope: a, now: t + 60_000))
        XCTAssertFalse(again.pass(scope: a, now: t + 60_000))
        // A reload is not a new try: the last one is kept.
        let soon = Holds(rand: { 0 })
        soon.restore(saved, now: t + 30_000)
        XCTAssertFalse(soon.resume(scope: a, now: t + 30_000))
        XCTAssertFalse(soon.pass(scope: a, now: t + 30_000))
        XCTAssertTrue(soon.resume(scope: a, now: t + 60_000))
        // The clock was set back: the last try lies in the future, so it
        // counts as long ago.
        let back = Holds(rand: { 0 })
        back.restore([a: [t + hour, t + 10 * 60_000]], now: t)
        XCTAssertTrue(back.resume(scope: a, now: t))
        XCTAssertTrue(back.pass(scope: a, now: t))
        // What is over is dropped.
        let late = Holds(rand: { 0 })
        late.restore(saved, now: t + 2 * hour)
        XCTAssertEqual(late.wait(scope: a, now: t + 2 * hour), 0)
        XCTAssertTrue(late.dump(now: t + 2 * hour).isEmpty)
        // The clock was changed while the app was closed: a wait further
        // away than any server may ask for.
        let far = Holds(rand: { 0 })
        far.restore([a: [t + 26 * hour, t], b: [t + 24 * hour, t]], now: t)
        XCTAssertEqual(far.wait(scope: a, now: t), 0)
        XCTAssertEqual(far.wait(scope: b, now: t), 24 * hour)
    }

    func testJunkIsIgnored() throws {
        let a = "/inbox/\(pub)"
        let b = "/inbox/\(other)"
        let t = 9 * day
        let junk = Holds(rand: { 0 })
        // A plain file, a path that is not a scope, a name that is not one,
        // a value that is not a pair, a pair of the wrong size.
        let saved = JSONValue.object([
            (key: "/version.json", value: .array([.number(t + hour), .number(t)])),
            (key: "\(a)/send", value: .array([.number(t + hour), .number(t)])),
            (key: "x", value: .array([.number(t + hour), .number(t)])),
            (key: b, value: .string("soon")),
            (key: "/api/pkget", value: .number(t + hour)),
            (key: "/api/invite", value: .array([.number(t + hour)])),
        ])
        junk.restore(json: saved, now: t)
        junk.restore(json: .string("holds"), now: t)
        junk.restore(json: .array([.number(t + hour)]), now: t)
        XCTAssertTrue(junk.dump(now: t).isEmpty)
        XCTAssertTrue(junk.pass(scope: a, now: t))
        XCTAssertTrue(junk.pass(scope: b, now: t))
        // Nothing is put over a wait noted since the start.
        let kept = Holds(rand: { 0 })
        kept.hold(scope: a, seconds: 600, now: t)
        kept.restore(json: JSONValue.object([(key: a, value: .array([.number(t + 5 * hour), .number(t)]))]), now: t)
        XCTAssertEqual(kept.until(scope: a, now: t), t + 600_000)
    }

    func testADayOverTheLimit() throws {
        // What it is for: an inbox over its daily limit, asked by itself all
        // day. Before: once a minute, 1,440 requests. Now: the one that was
        // told to wait, and one after midnight.
        let a = "/inbox/\(pub)"
        let h = Holds()
        let start = utc(2026, 12, 10, 0, 5)
        let midnight = utc(2026, 12, 11, 0, 0)
        var sent = 0
        var firstAfter: Double = 0
        var now = start
        while now < midnight + 10 * 60_000 {
            if h.pass(scope: a, now: now) {
                sent += 1
                if now < midnight {
                    h.note(scope: a, retryAfter: Cha7Wait.untilMidnight(now: now), now: now)
                } else {
                    if firstAfter == 0 { firstAfter = now }
                    h.note(scope: a, retryAfter: nil, now: now)
                }
            }
            now += 60_000
        }
        let after = firstAfter == 0 ? 0 : (midnight + 10 * 60_000 - firstAfter) / 60_000
        XCTAssertEqual(Double(sent) - after, 1, "\(sent) sent, \(after) after midnight")
        XCTAssertGreaterThanOrEqual(firstAfter, midnight)
        XCTAssertLessThanOrEqual(firstAfter, midnight + 6 * 60_000)
    }

    func testManyTargetsMakeRoom() throws {
        let h = Holds(rand: { 0 })
        let t = 11 * day
        func key(_ i: Int) -> String {
            let digits = String(i)
            return "/inbox/" + String(repeating: "A", count: max(0, 43 - digits.count)) + digits
        }
        for i in 0..<2500 { h.hold(scope: key(i), seconds: 600, now: t) }
        XCTAssertLessThanOrEqual(h.dump(now: t).count, 2000)
        XCTAssertEqual(h.wait(scope: key(2499), now: t), 600_000)
    }
}
