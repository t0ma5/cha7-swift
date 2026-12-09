//
//  AskDevicesTests.swift
//  cha7
//
//  Asking my other devices for a file that is not here: the rule that says
//  which state a row is in (the web's `MediaView.svelte:128-290`), the row
//  that remembers the asking, and the two frames that carry it — `want` and
//  `ready`, the web's `shared/src/payload.ts:335-337`.
//

import XCTest
@testable import Cha7Core

final class AskDevicesTests: XCTestCase {
    /// A row with a file that is not here.
    private func row(asked: Double? = nil, removed: Bool? = nil, error: String? = nil,
                     have: Bool = false, uploaded: Bool? = nil) -> MediaMeta {
        MediaMeta(id: "m1", key: "k", nb: "n", n: 1, size: 10,
                  kind: .image, mime: "image/jpeg", have: have,
                  uploaded: uploaded, error: error, asked: asked, removed: removed)
    }

    // MARK: - The row that remembers the asking

    /// The asking travels with the row and comes back with it.
    func testTheAskingIsKeptInTheRow() {
        let when = 1_700_000_000_000.0
        let json = row(asked: when).json()
        XCTAssertEqual(json["asked"]?.numberValue, when)
        let back = MediaMeta.parse(json)
        XCTAssertEqual(back?.asked, when)
        XCTAssertEqual(back?.have, false, "the file is still not here")
    }

    /// A row written before the asking existed still loads: the field is
    /// simply not there.
    func testARowWithoutTheAskingStillLoads() {
        let json = row().json()
        XCTAssertNil(json["asked"])
        let back = MediaMeta.parse(json)
        XCTAssertNotNil(back)
        XCTAssertNil(back?.asked)
    }

    /// And a row that was asked for and then took the file keeps both: the
    /// asking is a fact about the row, not about the file.
    func testARowWithTheAskingAndTheFileKeepsBoth() {
        let json = row(asked: 1, have: true).json()
        let back = MediaMeta.parse(json)
        XCTAssertEqual(back?.asked, 1)
        XCTAssertEqual(back?.have, true)
    }

    // MARK: - The states, in the web's order

    /// The error comes first: it says why the file is not here.
    func testTheErrorComesFirst() {
        let m = row(asked: 1, removed: true, error: "Download failed.")
        XCTAssertEqual(m.fileState(expired: true, waiting: true, out: true),
                       .error("Download failed."))
    }

    /// Then the asking.
    func testTheAskingComesNext() {
        let m = row(asked: 1, removed: true)
        XCTAssertEqual(m.fileState(expired: true, waiting: true, out: true), .asked)
    }

    /// Then the removal.
    func testTheRemovalComesNext() {
        let m = row(removed: true)
        XCTAssertEqual(m.fileState(expired: true, waiting: true, out: true), .removed)
    }

    /// Then the expiry.
    func testTheExpiryComesNext() {
        let m = row()
        XCTAssertEqual(m.fileState(expired: true, waiting: true, out: true), .expired)
    }

    /// Then the load, and mine, and the last one.
    func testTheLastStates() {
        let m = row()
        XCTAssertEqual(m.fileState(expired: false, waiting: true, out: false), .tapToLoad)
        XCTAssertEqual(m.fileState(expired: false, waiting: false, out: true), .uploading)
        XCTAssertEqual(m.fileState(expired: false, waiting: false, out: false), .loading)
    }

    // MARK: - What is missing, and what can be asked

    /// The file is missing when it failed, when it expired, or when it was
    /// taken off this device (the web's `missing`).
    func testWhatIsMissing() {
        XCTAssertTrue(row(error: "Download failed.").isMissing(deleted: false, expired: false))
        XCTAssertTrue(row().isMissing(deleted: false, expired: true))
        XCTAssertTrue(row(removed: true).isMissing(deleted: false, expired: false))
        XCTAssertFalse(row().isMissing(deleted: false, expired: false),
                       "a file that is simply not here yet is not missing")
        XCTAssertFalse(row(error: "Download failed.").isMissing(deleted: true, expired: false),
                       "a deleted message is not missing a file")
    }

    /// The offer is made only when the account has another device that may
    /// still have the file (the web's `canAsk`).
    func testCanAsk() {
        let m = row(error: "Download failed.")
        XCTAssertTrue(m.canAsk(deleted: false, expired: false, multi: true))
        XCTAssertFalse(m.canAsk(deleted: false, expired: false, multi: false),
                       "there is nobody to ask")
        XCTAssertFalse(row().canAsk(deleted: false, expired: false, multi: true),
                       "a file that is not missing is not asked for")
    }

    /// The asking is the asking while there is no error: a download that
    /// failed says why (the web's `askedDevices`).
    func testAskedDevices() {
        XCTAssertTrue(row(asked: 1).askedDevices)
        XCTAssertFalse(row(asked: 1, error: "Download failed.").askedDevices)
        XCTAssertFalse(row(asked: 1, have: true).askedDevices, "the file is here")
        XCTAssertFalse(row().askedDevices)
    }

    /// The removal is the removal while the file is not here.
    func testRemoved() {
        XCTAssertTrue(row(removed: true).removedFromDevice)
        XCTAssertFalse(row(removed: true, have: true).removedFromDevice)
        XCTAssertFalse(row().removedFromDevice)
    }

    // MARK: - The two frames

    /// The frame that asks, byte for byte what the web sends
    /// (`shared/src/payload.ts`: `{t:'sync', op:'want', peer, id}`).
    func testTheWantFrame() {
        let frame = Payload.SyncPayload.want(peer: "peer", id: "id").json()
        XCTAssertEqual(JSONValue.stringify(frame),
                       "{\"t\":\"sync\",\"op\":\"want\",\"peer\":\"peer\",\"id\":\"id\"}")
        XCTAssertEqual(JSONValue.stringifyBytes(frame),
                       Array("{\"t\":\"sync\",\"op\":\"want\",\"peer\":\"peer\",\"id\":\"id\"}".utf8))
    }

    /// And the one that answers (`{t:'sync', op:'ready', peer, id}`).
    func testTheReadyFrame() {
        let frame = Payload.SyncPayload.ready(peer: "peer", id: "id").json()
        XCTAssertEqual(JSONValue.stringify(frame),
                       "{\"t\":\"sync\",\"op\":\"ready\",\"peer\":\"peer\",\"id\":\"id\"}")
        XCTAssertEqual(JSONValue.stringifyBytes(frame),
                       Array("{\"t\":\"sync\",\"op\":\"ready\",\"peer\":\"peer\",\"id\":\"id\"}".utf8))
    }
}
