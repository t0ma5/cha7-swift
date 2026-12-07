// One sound at a time: the player that starts silences the others (the
// web's `lib/solo.ts`).

import XCTest
@testable import Cha7App

@MainActor
final class SoloTests: XCTestCase {
    /// A player of the test: all it needs is an identity and a way to stop.
    private final class FakePlayer {
        var paused = false
        var id: ObjectIdentifier { ObjectIdentifier(self) }
    }

    /// The one that starts stops the others, and only the others.
    func testThePlayerThatStartsSilencesTheOthers() {
        let solo = Solo()
        let first = FakePlayer()
        let second = FakePlayer()
        solo.join(first.id, pause: { first.paused = true })
        solo.join(second.id, pause: { second.paused = true })

        solo.started(first.id)
        XCTAssertFalse(first.paused, "the one that started keeps playing")
        XCTAssertTrue(second.paused, "the other one stops")

        // A player whose screen went away is not in the list any more.
        solo.leave(second.id)
        second.paused = false
        solo.started(first.id)
        XCTAssertFalse(second.paused)
    }

    /// Joining again with the same identity replaces the old entry.
    func testJoiningAgainReplacesTheEntry() {
        let solo = Solo()
        let player = FakePlayer()
        var stops = 0
        solo.join(player.id, pause: { stops += 1 })
        solo.join(player.id, pause: { stops += 1 })
        let other = FakePlayer()
        solo.join(other.id, pause: {})
        solo.started(other.id)
        XCTAssertEqual(stops, 1, "the old entry is gone")
    }
}
