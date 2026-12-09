//
//  MediaRemovedTests.swift
//  cha7
//
//  The flag of a file that was taken off this device ("Clean up" in a
//  chat's media): the row says so, and the row keeps the rest of its
//  account.
//

import XCTest
@testable import Cha7Core

final class MediaRemovedTests: XCTestCase {
    /// A row with a file that is not here.
    private func row(removed: Bool? = nil) -> Message {
        let media = MediaMeta(id: "m1", key: "k", nb: "n", n: 1, size: 10,
                              kind: .image, mime: "image/jpeg", have: false,
                              removed: removed)
        return Message(peer: "p", id: "i", out: false, ts: 1, status: .received,
                       kind: .image, media: media)
    }

    /// The flag travels with the row.
    func testTheFlagIsKeptInTheRow() {
        let m = row(removed: true)
        let json = m.media?.json()
        XCTAssertEqual(json?["removed"]?.boolValue, true)
        let back = MediaMeta.parse(json!)
        XCTAssertEqual(back?.removed, true)
        XCTAssertEqual(back?.have, false, "the file is not here any more")
    }

    /// A row whose file is here says nothing about being removed.
    func testARowThatHasItsFileIsNotRemoved() {
        let back = MediaMeta.parse(row().media!.json())
        XCTAssertNil(back?.removed)
    }
}
