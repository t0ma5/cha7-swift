// The rule that asks the owner about a device that has been away for days
// (shared/src/devices.ts, ported to macos/Sources/Cha7Core/Devices.swift).
// Pure arithmetic: the clock is an argument, so the whole rule is tested
// with one fixed moment.

import Foundation
import XCTest
@testable import Cha7Core

final class IdleDeviceTests: XCTestCase {
    private let day: Double = 24 * 3_600_000
    /// A fixed moment: the rule never reads a clock of its own.
    private let now: Double = 1_800_000_000_000
    /// This device: never one to ask about.
    private let me = "me"

    /// A device of mine that was last seen `daysAgo` days ago.
    private func device(_ id: String, daysAgo: Double, on: Bool = false) -> Hello.Device {
        Hello.Device(id: id, added: 0, seen: Int(now - daysAgo * day), push: false, on: on)
    }

    // ---------- three days ----------

    func testADeviceAwayThreeDaysIsAskedAbout() throws {
        let three = device("d3", daysAgo: 3)
        let two = device("d2", daysAgo: 2)
        let ask = Cha7Devices.idleDevice([three], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "d3")
        XCTAssertEqual(ask.map { $0.seen }, three.seen)
        // Two days is not three days.
        XCTAssertNil(Cha7Devices.idleDevice([two], selfId: me, now: now, snooze: [:], forgetDays: 0))
        // Nor is it, when another device qualifies.
        let both = Cha7Devices.idleDevice([two, three], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(both.map { $0.id }, "d3")
    }

    func testThisDeviceIsNeverAskedAbout() throws {
        let mine = device(me, daysAgo: 100)
        XCTAssertNil(Cha7Devices.idleDevice([mine], selfId: me, now: now, snooze: [:], forgetDays: 0))
    }

    func testADeviceConnectedNowIsNotAskedAbout() throws {
        let here = device("d1", daysAgo: 100, on: true)
        XCTAssertNil(Cha7Devices.idleDevice([here], selfId: me, now: now, snooze: [:], forgetDays: 0))
        // It does not hide another one that is away.
        let away = device("d2", daysAgo: 4)
        let ask = Cha7Devices.idleDevice([here, away], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "d2")
    }

    func testADeviceWithNoTimeAtAllIsNotAskedAbout() throws {
        let never = Hello.Device(id: "d0", added: 0, seen: 0, push: false, on: false)
        XCTAssertNil(Cha7Devices.idleDevice([never], selfId: me, now: now, snooze: [:], forgetDays: 0))
    }

    // ---------- "Not now" ----------

    func testASnoozedDeviceIsNotAskedAboutUntilTheSnoozeIsOver() throws {
        let d = device("d1", daysAgo: 5)
        // Put off until later: no question.
        let snooze = ["d1": now + 1000]
        XCTAssertNil(Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: snooze, forgetDays: 0))
        XCTAssertNil(Cha7Devices.idleDevice([d], selfId: me, now: now + 999, snooze: snooze, forgetDays: 0))
        // Over: the question comes again.
        let ask = Cha7Devices.idleDevice([d], selfId: me, now: now + 1000, snooze: snooze, forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "d1")
    }

    func testTheSnoozeOfOneDeviceDoesNotHideAnother() throws {
        let d1 = device("d1", daysAgo: 5)
        let d2 = device("d2", daysAgo: 6)
        let snooze = ["d1": now + 1000]
        let ask = Cha7Devices.idleDevice([d1, d2], selfId: me, now: now, snooze: snooze, forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "d2")
    }

    // ---------- what the server forgets by itself ----------

    func testADeviceTheServerWillForgetSoonIsNotAskedAbout() throws {
        // Away four days: the server forgets it in four days, so it is
        // about to be forgotten by itself: no question.
        let d = device("d1", daysAgo: 4)
        XCTAssertNil(Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: [:], forgetDays: 4))
        // A day later, the same thing: the server forgets it within a day.
        XCTAssertNil(Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: [:], forgetDays: 5))
        // But not in two days.
        let ask = Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: [:], forgetDays: 6)
        XCTAssertEqual(ask.map { $0.id }, "d1")
    }

    func testWithoutForgetDaysTheRuleIsLeftOut() throws {
        let d = device("d1", daysAgo: 4)
        let ask = Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "d1")
    }

    // ---------- the one away longest ----------

    func testTheDeviceAwayLongestWins() throws {
        let soon = device("soon", daysAgo: 3)
        let long = device("long", daysAgo: 10)
        let ask = Cha7Devices.idleDevice([soon, long], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "long")
        // The order of the list does not matter.
        let other = Cha7Devices.idleDevice([long, soon], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(other.map { $0.id }, "long")
    }

    func testDaysAreWholeDays() throws {
        let d = device("d1", daysAgo: 3.5)
        let ask = Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(ask.map { $0.days }, 3)
        let nearly = device("d2", daysAgo: 9.99)
        let ask2 = Cha7Devices.idleDevice([nearly], selfId: me, now: now, snooze: [:], forgetDays: 0)
        XCTAssertEqual(ask2.map { $0.days }, 9)
    }

    // ---------- the snooze record ----------

    func testIdleSnoozedKeepsOnlyTheSnoozesStillInForce() throws {
        let d1 = device("d1", daysAgo: 1)
        let d2 = device("d2", daysAgo: 2)
        let snooze = ["d1": now + 1000,     // still in force
                      "d2": now - 1,         // over
                      "d4": now + 5000]      // a device the server no longer lists
        let out = Cha7Devices.idleSnoozed(snooze, devices: [d1, d2], id: "d3", now: now)
        // The one still in force is kept.
        XCTAssertEqual(out["d1"], now + 1000)
        // The one that is over is gone.
        XCTAssertNil(out["d2"])
        // And so is the one whose device is.
        XCTAssertNil(out["d4"])
        // The device asked about is put off from now.
        XCTAssertEqual(out["d3"], now + Cha7Devices.idleSnoozeMs)
        XCTAssertEqual(out.count, 2)
        // The old record is left alone.
        XCTAssertEqual(snooze.count, 3)
        XCTAssertEqual(snooze["d2"], now - 1)
    }

    func testASnoozedDeviceIsAskedAboutAgainAfterTheSnoozeIsOver() throws {
        let d = device("d1", daysAgo: 5)
        let snoozed = Cha7Devices.idleSnoozed([:], devices: [d], id: "d1", now: now)
        // While the snooze lasts: no question.
        XCTAssertNil(Cha7Devices.idleDevice([d], selfId: me, now: now, snooze: snoozed, forgetDays: 0))
        XCTAssertNil(Cha7Devices.idleDevice([d], selfId: me, now: now + Cha7Devices.idleSnoozeMs - 1,
                                             snooze: snoozed, forgetDays: 0))
        // After it: the question comes again.
        let ask = Cha7Devices.idleDevice([d], selfId: me, now: now + Cha7Devices.idleSnoozeMs,
                                          snooze: snoozed, forgetDays: 0)
        XCTAssertEqual(ask.map { $0.id }, "d1")
    }

    // ---------- the times themselves ----------

    func testTheTimes() throws {
        XCTAssertEqual(Cha7Devices.idleAskMs, 3 * 24 * 60 * 60 * 1000)
        XCTAssertEqual(Cha7Devices.idleSnoozeMs, 3 * 24 * 60 * 60 * 1000)
        XCTAssertEqual(Cha7Devices.idleForgetSoonMs, 24 * 60 * 60 * 1000)
    }
}
