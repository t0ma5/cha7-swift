// The refusals of a device the server does not accept.

import XCTest
@testable import Cha7Core

final class RefusalCounterTests: XCTestCase {
    /// Five refusals in a row, and then the app stops asking by itself.
    func testFiveRefusalsGiveUp() {
        let c = RefusalCounter()
        for i in 1...4 {
            XCTAssertFalse(c.refused(now: 1000), "the refusal \(i) does not give up")
        }
        XCTAssertTrue(c.refused(now: 1000), "the fifth one does")
        XCTAssertTrue(c.stopped)
    }

    /// While it is stopped, the requests the app makes by itself do not go.
    func testStoppedGatesTheAutomaticRequests() {
        let c = RefusalCounter()
        for _ in 0..<5 { c.refused(now: 1000) }
        XCTAssertFalse(c.mayTry(now: 2000), "a gated request waits")
        // A quarter of an hour later it goes out again by itself.
        XCTAssertTrue(c.mayTry(now: 1000 + Refusals.giveUpMs + 1))
    }

    /// A person doing something makes it try at once.
    func testAPersonResumesIt() {
        let c = RefusalCounter()
        for _ in 0..<5 { c.refused(now: 1000) }
        XCTAssertFalse(c.mayTry(now: 2000))
        // The resume needs the last try to be at least a minute old.
        XCTAssertTrue(c.resume(now: 1000 + Refusals.resumeAfterMs + 1))
        XCTAssertTrue(c.mayTry(now: 2000), "the granted try goes out")
    }

    /// An accepted request puts the count back to zero.
    func testAcceptedStartsOver() {
        let c = RefusalCounter()
        for _ in 0..<4 { c.refused(now: 1000) }
        XCTAssertEqual(c.count, 4)
        c.accepted()
        XCTAssertEqual(c.count, 0)
        XCTAssertFalse(c.stopped)
    }

    /// The count is what the web shows in its log.
    func testTheCountIsTheNumberOfRefusals() {
        let c = RefusalCounter()
        XCTAssertEqual(c.count, 0)
        c.refused(now: 1000)
        c.refused(now: 1000)
        XCTAssertEqual(c.count, 2)
    }
}
