// A voice call in a group chat: the signalling payload
// (shared/src/payload.ts) and what the planner does with it. The native app
// has no group calls yet: the payload is known (so it is not "from a newer
// cha7") and dropped, like the other group signalling.

import XCTest
@testable import Cha7Core

final class GroupCallTests: XCTestCase {
    private let now: Double = 1_700_000_000_000
    /// A group id (a message id: twenty-two base64url characters).
    private let group = "AAAAAAAAAAAAAAAAAAAAAA"
    /// An audio-only SDP, as a call's first offer carries.
    private let sdp = "v=0\nm=audio 9 UDP/TLS/RTP/SAVPF 111\n"

    /// The four that carry no connection: I start, I am in, I am out, it is over.
    func testTheKindsThatCarryNoConnection() {
        for kind in ["ring", "join", "leave", "end"] {
            let json = #"{"t":"gcall","g":"\#(group)","kind":"\#(kind)","sid":"\#(group)"}"#
            let decoded = Payload.decode(json: json)
            XCTAssertNotNil(decoded.payload, kind)
            XCTAssertFalse(decoded.unknownType, "\(kind) is a type this app knows")
            XCTAssertEqual(decoded.payload?.type, "gcall")
        }
        XCTAssertTrue(Payload.knownTypes.contains("gcall"))
    }

    /// A connection: an offer or an answer, with its SDP.
    func testTheConnectionsCarryTheirSdp() {
        for kind in ["offer", "answer"] {
            let json = #"{"t":"gcall","g":"\#(group)","kind":"\#(kind)","sid":"\#(group)","sdp":"v=0\nm=audio 9 UDP/TLS/RTP/SAVPF 111\n"}"#
            XCTAssertNotNil(Payload.decode(json: json).payload, kind)
        }
        // Without the SDP, a connection is not one.
        XCTAssertNil(Payload.decode(json: #"{"t":"gcall","g":"\#(group)","kind":"offer","sid":"\#(group)"}"#).payload)
    }

    /// A call is voice only: an SDP with a video line is not one of ours.
    func testAVideoCallIsNotAVoiceCall() {
        let json = #"{"t":"gcall","g":"\#(group)","kind":"offer","sid":"\#(group)","sdp":"v=0\nm=audio 9 UDP/TLS/RTP/SAVPF 111\nm=video 9 UDP/TLS/RTP/SAVPF 96\n"}"#
        XCTAssertNil(Payload.decode(json: json).payload)
    }

    /// The group and the session id are message ids; anything else is junk.
    func testTheIdsAreChecked() {
        XCTAssertNil(Payload.decode(json: #"{"t":"gcall","g":"nope","kind":"ring","sid":"\#(group)"}"#).payload)
        XCTAssertNil(Payload.decode(json: #"{"t":"gcall","g":"\#(group)","kind":"ring","sid":"nope"}"#).payload)
        XCTAssertNil(Payload.decode(json: #"{"t":"gcall","g":"\#(group)","kind":"whatever","sid":"\#(group)"}"#).payload)
    }

    /// The wire form: four fields, and the SDP on a connection.
    func testTheWireForm() {
        XCTAssertEqual(Payload.groupCall(.init(g: group, kind: .ring, sid: group)).jsonString(),
                       #"{"t":"gcall","g":"\#(group)","kind":"ring","sid":"\#(group)"}"#)
        XCTAssertEqual(Payload.groupCall(.init(g: group, kind: .offer, sid: group, sdp: sdp)).jsonString(),
                       #"{"t":"gcall","g":"\#(group)","kind":"offer","sid":"\#(group)","sdp":"v=0\nm=audio 9 UDP/TLS/RTP/SAVPF 111\n"}"#)
    }

    /// It is signalling, not a message: no row, no receipt, no pop-up.
    func testItIsNeverAMessage() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: "ann", name: "Ann", status: .accepted, added: now))
        let taken = await store.store([
            Incoming(id: "gc1", from: "ann", ts: now - 1000, at: now - 999,
                     payload: .groupCall(.init(g: group, kind: .ring, sid: group)))
        ], now: now)
        XCTAssertEqual(taken, [.done], "it is acked: it does not stay on the server")
        XCTAssertEqual(try store.messageCount(peer: "ann"), 0)
    }
}
