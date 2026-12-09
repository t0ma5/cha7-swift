// Which chats share one upload when a file is forwarded to several of them
// (the web client rule: web/src/lib/forward.ts, tested there by
// scripts/forward-test.ts).

import XCTest
@testable import Cha7Core

final class ForwardTests: XCTestCase {
    /// A 1:1 chat: the contact reads the file there.
    private func one(_ pub: String) -> ForwardTarget {
        ForwardTarget(pub: pub, readers: [pub])
    }

    /// `count` different readers.
    private func people(_ count: Int, from: String = "r") -> [String] {
        (0..<count).map { "\(from)\($0)" }
    }

    func testThreeContactsShareOneUpload() {
        let plan = ForwardPlanner.planUploads([one("A"), one("B"), one("C")])
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].chats, ["A", "B", "C"])
        XCTAssertEqual(plan[0].readers, ["A", "B", "C"])
    }

    func testContactGroupAndContactShareOneUpload() {
        let mem = people(4, from: "m")
        let plan = ForwardPlanner.planUploads([one("A"), ForwardTarget(pub: "G", readers: mem), one("B")])
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].readers.count, 6)
        XCTAssertEqual(plan[0].readers, ["A"] + mem + ["B"])
        XCTAssertEqual(plan[0].chats, ["A", "G", "B"])
    }

    func testSomeoneInTwoChatsNeverGetsOneFileTwice() {
        let plan = ForwardPlanner.planUploads([one("A"), ForwardTarget(pub: "G", readers: ["A", "B", "C"]), one("D")])
        XCTAssertEqual(plan.count, 2)
        for upload in plan {
            XCTAssertEqual(Set(upload.readers).count, upload.readers.count)
        }
        let chats = plan.map { $0.chats }
        XCTAssertTrue(chats == [["A", "D"], ["G"]] || chats == [["A"], ["G", "D"]], "\(chats)")
    }

    func testMoreReadersThanTheLimitSplitsInAsFewUploadsAsNeeded() {
        let plan = ForwardPlanner.planUploads([ForwardTarget(pub: "G1", readers: people(6, from: "a")),
                                              ForwardTarget(pub: "G2", readers: people(6, from: "b")),
                                              ForwardTarget(pub: "G3", readers: people(3, from: "c"))])
        XCTAssertEqual(plan.count, 2)
        for upload in plan {
            XCTAssertLessThanOrEqual(upload.readers.count, Blob.maxReaders)
        }
        XCTAssertEqual(plan.flatMap { $0.chats }.sorted(), ["G1", "G2", "G3"])
    }

    func testTheFewestUploadsNotJustTheFirstThatFits() {
        // Every chat has readers of its own (as in the web, where they are
        // fresh keys): six chats of 3, 3, 3, 6, 6 and 6 readers.
        let targets: [ForwardTarget] = [3, 3, 3, 6, 6, 6].enumerated().map { index, n in
            let readers = people(n, from: "g\(index)-")
            return ForwardTarget(pub: "G\(index)", readers: readers)
        }
        let plan = ForwardPlanner.planUploads(targets)
        XCTAssertEqual(plan.count, 3)
        for upload in plan {
            XCTAssertEqual(upload.readers.count, Blob.maxReaders)
        }
    }

    func testAFullGroupTakesAnUploadAlone() {
        let plan = ForwardPlanner.planUploads([ForwardTarget(pub: "G", readers: people(Blob.maxReaders)), one("A")])
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan[0].chats, ["G"])
        XCTAssertEqual(plan[1].chats, ["A"])
    }

    func testNotesAndAGroupOfOneStandAlone() {
        let plan = ForwardPlanner.planUploads([ForwardTarget(pub: "ME", readers: []), one("A"),
                                              ForwardTarget(pub: "G", readers: []), one("B")])
        XCTAssertEqual(plan.count, 3)
        XCTAssertEqual(plan.map { $0.chats }, [["ME"], ["A", "B"], ["G"]])
    }

    func testOneChatIsOneUpload() {
        let plan = ForwardPlanner.planUploads([one("A")])
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].chats, ["A"])
        XCTAssertEqual(plan[0].readers, ["A"])
    }

    func testNoChatsIsNoUpload() {
        XCTAssertTrue(ForwardPlanner.planUploads([]).isEmpty)
    }

    func testAReaderListedTwiceInOneChatCountsOnce() {
        let plan = ForwardPlanner.planUploads([ForwardTarget(pub: "G", readers: ["A", "A", "B"])])
        XCTAssertEqual(plan[0].readers, ["A", "B"])
    }

    func testManyChatsKeepTheRules() {
        let targets = (0..<14).map { i in
            ForwardTarget(pub: "C\(i)", readers: people(1 + (i % 4), from: "r\(i)"))
        }
        let plan = ForwardPlanner.planUploads(targets)
        let total = targets.reduce(0) { $0 + $1.readers.count }
        XCTAssertEqual(plan.flatMap { $0.chats }.count, 14)
        for upload in plan {
            XCTAssertLessThanOrEqual(upload.readers.count, Blob.maxReaders)
        }
        XCTAssertLessThan(plan.count, 14)
        XCTAssertGreaterThanOrEqual(plan.count, (total + Blob.maxReaders - 1) / Blob.maxReaders)
    }

    func testALowerLimitIsKept() {
        XCTAssertEqual(ForwardPlanner.planUploads([one("A"), one("B"), one("C")], max: 2).count, 2)
    }

    func testTheStoredIdIsTheSharedOne() {
        let shared = BlobRef(id: "own", key: "k", nb: "n", n: 1, size: 1, at: "me", src: "shared")
        XCTAssertEqual(Blob.key(shared), "shared")
        XCTAssertEqual(Blob.key(BlobRef(id: "own", key: "k", nb: "n", n: 1, size: 1)), "own")
    }
}
