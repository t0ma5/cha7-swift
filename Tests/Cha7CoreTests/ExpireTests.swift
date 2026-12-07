// The disappearing-messages timer: the choices, the words, and the hour a
// message goes.
//
// What is pinned here is what a wrong answer would make expensive: a timer
// that is not one of the three the protocol knows, an expiry that is
// computed from a clock that runs ahead, and a sweep that leaves a row
// behind.

import XCTest
@testable import Cha7Core

final class ExpireTests: XCTestCase {
    /// The four choices of the web (seconds; 0 is off).
    func testTheChoicesAreTheWebsFour() {
        XCTAssertEqual(Cha7Expire.choices.map(\.label), ["Off", "1 hour", "1 day", "1 week"])
        XCTAssertEqual(Cha7Expire.choices.map(\.ttl), [0, 3600, 86400, 604800])
    }

    /// A timer is one of the three, or off. Anything else is not a timer.
    func testWhatIsATimer() {
        XCTAssertTrue(Cha7Expire.isTimer(0))
        XCTAssertTrue(Cha7Expire.isTimer(3600))
        XCTAssertTrue(Cha7Expire.isTimer(86400))
        XCTAssertTrue(Cha7Expire.isTimer(604800))
        XCTAssertFalse(Cha7Expire.isTimer(60), "a minute is not a timer")
        XCTAssertFalse(Cha7Expire.isTimer(-1))
    }

    /// What a timer says, and what an unknown or off one says (nothing).
    func testWhatATimerSays() {
        XCTAssertEqual(Cha7Expire.label(86400), "1 day")
        XCTAssertEqual(Cha7Expire.label(0), "")
        XCTAssertEqual(Cha7Expire.label(nil), "")
        XCTAssertEqual(Cha7Expire.label(60), "", "not one of the timers: no words")
    }

    /// When a message goes: the timer after the moment it was sent.
    func testWhenAMessageGoes() {
        let sent: Double = 1_000_000
        let now: Double = 1_000_100
        XCTAssertEqual(Cha7Expire.expiry(sent: sent, ttl: 3600, now: now), sent + 3_600_000)
        XCTAssertNil(Cha7Expire.expiry(sent: sent, ttl: 0, now: now), "off: it never goes")
        XCTAssertNil(Cha7Expire.expiry(sent: sent, ttl: nil, now: now))
    }

    /// A clock that runs ahead must not make a message live longer: the
    /// expiry counts from the earlier of the two clocks (the web's rule).
    func testAClockThatRunsAheadDoesNotMakeAMessageLiveLonger() {
        let sent: Double = 1_000_000
        let future: Double = 9_000_000
        let expiry = Cha7Expire.expiry(sent: sent, ttl: 3600, now: future)
        XCTAssertEqual(expiry, sent + 3_600_000)
    }

    /// The line the chat says when the timer changes.
    func testTheLineTheChatSays() {
        XCTAssertEqual(Cha7Expire.timerText(by: "You", ttl: 86400), "You set disappearing messages to 1 day")
        XCTAssertEqual(Cha7Expire.timerText(by: "Ann", ttl: 0), "Ann turned off disappearing messages")
    }

    /// The sweep: the rows that are due go, and only those.
    func testTheSweepTakesTheDueOnesAndOnlyThose() throws {
        let store = try Store(path: ":memory:")
        let now: Double = 1_000_000
        func row(_ id: String, exp: Double?) throws {
            try store.save(Message(peer: "ann", id: id, out: false, ts: now - 1000,
                                   status: .received, kind: .text, text: "hi", exp: exp))
        }
        try row("due", exp: now - 1)
        try row("later", exp: now + 100_000)
        try row("never", exp: nil)

        let gone = try store.takeExpired(now: now)
        XCTAssertEqual(gone.map(\.id), ["due"])
        XCTAssertEqual(try store.messageCount(peer: "ann"), 2)
        XCTAssertNotNil(try store.message(peer: "ann", id: "later"))
    }

    /// A row's timer and its hour survive a write and a read (the two
    /// columns the sweep reads).
    func testTheTimerAndTheHourSurviveTheRow() throws {
        let store = try Store(path: ":memory:")
        let now: Double = 1_000_000
        try store.save(Message(peer: "ann", id: "m1", out: false, ts: now, status: .received,
                               kind: .text, text: "hola", ttl: 3600, exp: now + 3_600_000))
        let back = try XCTUnwrap(try store.message(peer: "ann", id: "m1"))
        XCTAssertEqual(back.ttl, 3600)
        XCTAssertEqual(back.exp, now + 3_600_000)
    }
}