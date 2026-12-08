// The group calls (Cha7App/GroupCalls.swift) and the rules they lean on
// (Cha7Core/CallRules.swift), checked against the web client's own tests
// (scripts/groupcall-test.ts): the same inputs, the same answers.
//
// Nothing here needs a camera or a network: the connections of the mesh are
// the app's business, and the rules around them are pure.

import XCTest
import WebRTC
@testable import Cha7App
@testable import Cha7Core

@MainActor
final class GroupCallsTests: XCTestCase {

    /// The calls of a device that signals nothing and reaches nobody.
    private func calls(members: @escaping (String) -> [String] = { _ in [] }) -> GroupCalls {
        GroupCalls(myPub: "me",
                   signal: { _, _, _ in false },
                   relays: { _ in [] },
                   relayOnly: { false },
                   members: members)
    }

    // ---------- two offers at once ----------

    /// Both sides offer at the same moment: the lower key's offer stands.
    func testTheTieWhenBothOfferAtOnce() {
        let low = String(repeating: "A", count: 43)
        let high = String(repeating: "B", count: 43)
        // No offer of mine waiting: theirs is answered.
        XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: nil))
        // Both offered: the lower key keeps its own offer.
        XCTAssertFalse(takeTheirOffer(me: low, peer: high, mine: (out: true, step: .offering)))
        // The higher key gives way and answers theirs.
        XCTAssertTrue(takeTheirOffer(me: high, peer: low, mine: (out: true, step: .offering)))
        // Exactly one side gives way, whoever looks.
        XCTAssertNotEqual(takeTheirOffer(me: low, peer: high, mine: (out: true, step: .offering)),
                          takeTheirOffer(me: high, peer: low, mine: (out: true, step: .offering)))
        // A connection that is going: they came in again, so theirs wins.
        for step in [LinkStep.answering, .connecting, .connected, .reconnecting] {
            XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: (out: true, step: step)))
            XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: (out: false, step: step)))
        }
    }

    // ---------- who may be called ----------

    /// A group of up to four people can be called; a bigger one cannot, and
    /// nobody else yet cannot either.
    func testWhoMayBeCalled() {
        XCTAssertEqual(groupCallBlock(listed: 4, others: 3), "")
        let tooBig = groupCallBlock(listed: 5, others: 4)
        XCTAssertTrue(tooBig.contains("up to 4 people"), tooBig)
        XCTAssertTrue(tooBig.contains("has 5"), tooBig)
        let alone = groupCallBlock(listed: 3, others: 0)
        XCTAssertFalse(alone.isEmpty)
        XCTAssertFalse(alone.contains("up to"), alone)
    }

    /// The call of a group with nobody else in it is refused, and the reason
    /// is on screen.
    func testTheCallOfAGroupWithNobodyElseIsRefused() async {
        let calls = calls()
        let ok = await calls.start(group: "g", title: "G")
        XCTAssertFalse(ok, "the call cannot be started")
        XCTAssertTrue(calls.error.contains("Nobody else has joined"), calls.error)
        XCTAssertNil(calls.call, "no call is on")
    }

    /// The call of a group that is too big is refused too.
    func testTheCallOfATooBigGroupIsRefused() async {
        let calls = calls(members: { _ in ["a", "b", "c", "d"] })
        let ok = await calls.start(group: "g", title: "G")
        XCTAssertFalse(ok, "the call cannot be started")
        XCTAssertTrue(calls.error.contains("up to 4 people"), calls.error)
        XCTAssertNil(calls.call, "no call is on")
    }

    // ---------- the ringing ----------

    /// The ring lasts a minute, and never less than a few seconds.
    func testTheRingTimeLeft() {
        XCTAssertEqual(ringLeft(age: 0), Cha7Protocol.callRingMs)
        XCTAssertEqual(ringLeft(age: 10_000), 50_000)
        // What is left of the minute, but never under a few seconds.
        XCTAssertEqual(ringLeft(age: 58_000), Cha7Protocol.callMinRingMs)
        XCTAssertEqual(ringLeft(age: 600_000), Cha7Protocol.callMinRingMs)
    }

    /// A ring that arrives too late (the app was away) is a missed call.
    func testARingThatArrivesLateIsAMissedCall() {
        let calls = calls(members: { _ in ["peer"] })
        calls.onSignal(from: "peer", group: "g",
                       payload: Payload.GroupCallPayload(g: "g", kind: .ring, sid: "s1"),
                       age: 90_000, late: true)
        XCTAssertEqual(calls.notes["g"]?.kind, .missed)
        XCTAssertNil(calls.call, "no call is ringing")
    }

    // ---------- the length of the call ----------

    /// "40 s", "4 min": how long the call was, for the line in the chat.
    func testTheLengthOfTheCall() {
        XCTAssertEqual(callLength(secs: 40), "40 s")
        XCTAssertEqual(callLength(secs: 60), "1 min")
        XCTAssertEqual(callLength(secs: 240), "4 min")
    }

    /// The line the group's chat shows about its last call.
    func testTheLineTheChatShows() {
        XCTAssertEqual(GroupCallNote(kind: .ended, secs: 240).line, "Group call, 4 min")
        XCTAssertEqual(GroupCallNote(kind: .lost, secs: 40).line, "Group call lost, 40 s")
        XCTAssertEqual(GroupCallNote(kind: .missed, secs: 0).line, "Missed group call")
        XCTAssertEqual(GroupCallNote(kind: .noanswer, secs: 0).line, "Nobody joined the group call.")
        XCTAssertEqual(GroupCallNote(kind: .over, secs: 0).line, "The group call is over.")
        XCTAssertEqual(GroupCallNote(kind: .failed, secs: 0).line,
                       "Couldn't connect to the group call. Try again.")
    }

    // ---------- who is speaking ----------

    /// The mark of the voice: a voice below the threshold does not speak, and
    /// the hold keeps the mark between the words.
    func testTheSpeakingMark() {
        let t = 1_000_000.0
        // Below the threshold: nobody is speaking.
        XCTAssertEqual(loudAt(was: 0, level: speakLevel / 2, now: t), 0)
        XCTAssertFalse(isSpeaking(lastLoud: 0, now: t))
        // At the threshold: they are.
        XCTAssertEqual(loudAt(was: 0, level: speakLevel, now: t), t)
        XCTAssertTrue(isSpeaking(lastLoud: t, now: t))
        // The hold: the mark stays a moment after the last loud word.
        XCTAssertTrue(isSpeaking(lastLoud: t, now: t + speakHoldMs - 1))
        XCTAssertFalse(isSpeaking(lastLoud: t, now: t + speakHoldMs))
        // A voice that was loud and then went quiet keeps the old moment.
        XCTAssertEqual(loudAt(was: t - 100, level: nil, now: t), t - 100)
    }

    // ---------- a call that is still on ----------

    /// A call this device heard of is over after six hours without news.
    func testWhenACallIsStillLive() {
        let now = 10_000_000.0
        XCTAssertTrue(stillLive(since: now - 1000, now: now))
        XCTAssertFalse(stillLive(since: now - liveMaxMs - 1, now: now))
        XCTAssertFalse(stillLive(since: nil, now: now))
    }
}
