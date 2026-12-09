// View once: the rules, in the web client's own words.
//
// A view-once message is shown once and then deleted from the device that
// received it — and from the device that sent it, once it has left. What
// stays is a row that says what it was and that it was opened.
//
// These are the pure rules (`once.ts`); the storage and the network are
// proved elsewhere.

import XCTest
@testable import Cha7Core

final class OnceTests: XCTestCase {
    private let now: Double = 1_700_000_000_000

    /// A received view-once photo, closed.
    private func closed(_ st: OnceStatus = .closed, ts: Double? = nil) -> Message {
        Message(peer: "ann", id: "m1", out: false, ts: ts ?? now, status: .received,
                 type: "media", kind: .image, text: "atardecer",
                 media: MediaMeta(id: "blobid0000000000000000", key: String(repeating: "k", count: 43),
                                  nb: String(repeating: "n", count: 22), n: 1, size: 1000,
                                  kind: .image, mime: "image/jpeg", have: true),
                 once: OnceInfo(st: st, k: .image))
    }

    /// What a closed bubble of theirs says: what it was, and nothing else.
    func testTheClosedBubbleSaysWhatItWas() {
        XCTAssertEqual(Once.label(closed(), now: now), "Photo · view once")
        XCTAssertEqual(Once.label(closed(.opened), now: now), "Opened")
        XCTAssertEqual(Once.label(closed(.noOnce), now: now), "Photo · view once · not on this device")
    }

    /// Mine says `Opened` only once THEY opened it — their receipt wrote the
    /// stamp — and until then it says what it was.
    func testMineSaysOpenedOnlyAfterTheyOpenedIt() {
        var mine = closed()
        mine.out = true
        mine.once = OnceInfo(st: .out, k: .image)
        XCTAssertEqual(Once.label(mine, now: now), "Photo · view once")
        mine.once = OnceInfo(st: .out, k: .image, at: now)
        XCTAssertEqual(Once.label(mine, now: now), "Opened")
    }

    /// A closed message past its time is expired, even before the sweep got
    /// to it: `Photo · view once` becomes `Expired` on its own.
    func testAClosedMessageExpiresAfterFourteenDays() {
        let old = now - Once.ttlMs - 1000
        let message = closed(ts: old)
        XCTAssertTrue(Once.expired(message, now: now))
        XCTAssertEqual(Once.state(message, now: now), .expired)
        XCTAssertEqual(Once.label(message, now: now), "Expired")
        XCTAssertFalse(Once.canOpen(message, now: now), "an expired one cannot be opened")
        // One millisecond before the end of the time, it still can.
        XCTAssertFalse(Once.expired(closed(ts: now - Once.ttlMs + 1), now: now))
    }

    /// Only a received one, still closed, in time, can be opened.
    func testWhatCanBeOpened() {
        XCTAssertTrue(Once.canOpen(closed(), now: now))
        var mine = closed()
        mine.out = true
        XCTAssertFalse(Once.canOpen(mine, now: now), "mine is already seen")
        var deleted = closed()
        deleted.deleted = true
        XCTAssertFalse(Once.canOpen(deleted, now: now))
        XCTAssertFalse(Once.canOpen(closed(.opened), now: now), "opened once is opened")
    }

    /// The row without its content: the text and the file go, the once
    /// information stays.
    func testTheScrubbedRowKeepsWhatItWasAndLosesWhatItSaid() {
        let message = closed()
        let scrubbed = Once.scrub(message, to: .opened, at: now)
        XCTAssertEqual(scrubbed.text, "")
        XCTAssertNil(scrubbed.media)
        XCTAssertEqual(scrubbed.once?.st, .opened)
        XCTAssertEqual(scrubbed.once?.k, .image, "what it was is still known")
        XCTAssertEqual(scrubbed.once?.at, now)
        XCTAssertTrue(Once.hasContent(message), "before the scrub it still held it")
        XCTAssertFalse(Once.hasContent(scrubbed), "after the scrub it does not")
    }

    /// In a group: how many of the members opened it, and the words the web
    /// uses for it: "Photo · view once · Opened 2/4" (once.ts:95).
    func testInAGroupItSaysHowManyMembersOpenedIt() {
        var mine = closed()
        mine.out = true
        mine.once = OnceInfo(st: .out, k: .image)
        mine.mem = [
            "ann": MemberState(st: "sent"),
            "beto": MemberState(st: "sent", o: now),
            "cara": MemberState(st: "sent", o: now)
        ]
        let count = Once.openedCount(mine.mem)
        XCTAssertEqual(count.opened, 2, "two of the three opened it")
        XCTAssertEqual(count.of, 3)
        XCTAssertEqual(Once.label(mine, now: now), "Photo · view once · Opened 2/3")
        // Nobody opened it: it says what it was, and nothing else.
        mine.mem = ["ann": MemberState(st: "sent"), "beto": MemberState(st: "sent")]
        XCTAssertEqual(Once.label(mine, now: now), "Photo · view once")
        // The count of a row with no members at all.
        XCTAssertEqual(Once.openedCount(nil).opened, 0)
        XCTAssertEqual(Once.openedCount(nil).of, 0)
    }

    /// A 1:1 says "Opened" and nothing more: there is no group to count.
    func testAOneToOneHasNoCount() {
        var mine = closed()
        mine.out = true
        mine.once = OnceInfo(st: .out, k: .image, at: now)
        XCTAssertNil(mine.mem)
        XCTAssertEqual(Once.label(mine, now: now), "Opened")
    }

    /// The words: a photo is a photo, a voice note has no name and an audio
    /// file has one — that is the whole difference between the two.
    func testTheNames() {
        XCTAssertEqual(Once.name(.image), "Photo")
        XCTAssertEqual(Once.name(.voice), "Voice message")
        XCTAssertEqual(Once.name(.audio), "Audio")
        XCTAssertEqual(Once.name(.file), "File")
        XCTAssertEqual(Once.name(.text), "Message")
        XCTAssertEqual(Once.kind(of: .audio, fname: nil), .voice)
        XCTAssertEqual(Once.kind(of: .audio, fname: "song.m4a"), .audio)
        XCTAssertEqual(Once.kind(of: .image, fname: nil), .image)
    }
}
