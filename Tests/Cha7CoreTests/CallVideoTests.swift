// The video of a call (Cha7Core/CallVideo.swift), checked against the web
// client's own tests (scripts/callvideo-test.ts): the same frames, the same
// caps, the same path.

import XCTest
@testable import Cha7Core

final class CallVideoTests: XCTestCase {

    /// A frame goes out and comes back as it was.
    func testTheFramesGoAndComeBack() {
        let frames: [CallFrame] = [
            .end,
            .cam(on: true, screen: false),
            .cam(on: true, screen: true),
            .cam(on: false, screen: false),
            .mute(on: true),
            .sdp(type: .offer, sdp: "v=0\r\n"),
            .sdp(type: .answer, sdp: "v=0\r\n"),
        ]
        for frame in frames {
            guard let text = encodeCallFrame(frame) else {
                XCTFail("the frame does not go out: \(frame)")
                continue
            }
            XCTAssertEqual(parseCallFrame(text), frame)
        }
    }

    /// What is not a frame is nothing.
    func testJunkIsNotAFrame() {
        XCTAssertNil(parseCallFrame(""))
        XCTAssertNil(parseCallFrame("not json"))
        XCTAssertNil(parseCallFrame("[]"))
        XCTAssertNil(parseCallFrame("{\"t\":\"what\"}"))
        XCTAssertNil(parseCallFrame("{\"t\":\"cam\"}"), "without the switch")
        XCTAssertNil(parseCallFrame("{\"t\":\"sdp\",\"type\":\"what\",\"sdp\":\"v=0\"}"))
        XCTAssertNil(parseCallFrame("{\"t\":\"sdp\",\"type\":\"offer\",\"sdp\":\"\"}"))
    }

    /// A screen that is off is just "off".
    func testAScreenThatIsOffIsJustOff() {
        let frame = parseCallFrame("{\"t\":\"cam\",\"on\":false,\"screen\":true}")
        XCTAssertEqual(frame, .cam(on: false, screen: false))
    }

    /// An SDP that is too big does not go out.
    func testAnSdpTooBigDoesNotGoOut() {
        let big = String(repeating: "x", count: callMaxSdpChars + 1)
        XCTAssertNil(encodeCallFrame(.sdp(type: .offer, sdp: big)))
    }

    /// The SDP of a change inside a running call: no addresses, no
    /// candidates.
    func testTheChangeDropsTheAddresses() {
        let sdp = [
            "v=0",
            "c=IN IP4 192.168.1.5",
            "a=candidate:1 1 udp 2122260223 192.168.1.5 52000 typ host generation 0",
            "a=end-of-candidates",
            "a=rtcp:9 IN IP4 0.0.0.0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96",
        ].joined(separator: "\r\n") + "\r\n"
        let out = changeSdp(sdp)
        XCTAssertFalse(out.contains("192.168.1.5"), "the address goes")
        XCTAssertFalse(out.contains("a=candidate"), "the candidates go")
        XCTAssertFalse(out.contains("a=end-of-candidates"))
        XCTAssertTrue(out.contains("c=IN IP4 0.0.0.0"))
        XCTAssertTrue(out.contains("m=video"), "the rest stays")
    }

    /// A direct path sends more than a relayed one.
    func testTheCapsFollowThePath() {
        XCTAssertEqual(videoCap(relayed: false), capDirect)
        XCTAssertEqual(videoCap(relayed: true), capRelayed)
        XCTAssertEqual(videoCap(relayed: nil), capRelayed, "an unknown path counts as relayed")
        XCTAssertEqual(videoCap(relayed: false, screen: true), screenCapDirect)
        XCTAssertEqual(videoCap(relayed: true, screen: true), screenCapRelayed)
    }

    /// A picture that fits the cap goes whole; one that does not is shrunk
    /// just enough.
    func testThePictureIsShrunkJustEnough() {
        XCTAssertEqual(scaleDown(width: 640, height: 480, cap: capDirect), 1)
        XCTAssertEqual(scaleDown(width: 1920, height: 1080, cap: capDirect), 1.5)
        XCTAssertEqual(scaleDown(width: nil, height: nil, cap: capDirect), 1)
    }

    /// What the sender is told follows the cap of the path.
    func testTheEncodingFollowsTheCap() {
        let direct = videoEncoding(width: 1280, height: 720, relayed: false)
        XCTAssertEqual(direct.maxBitrate, capDirect.maxBitrate)
        XCTAssertEqual(direct.maxFramerate, capDirect.maxFramerate)
        XCTAssertEqual(direct.scaleResolutionDownBy, 1)
        let relayed = videoEncoding(width: 1280, height: 720, relayed: true)
        XCTAssertEqual(relayed.maxBitrate, capRelayed.maxBitrate)
        XCTAssertEqual(relayed.maxFramerate, capRelayed.maxFramerate)
    }

    /// The path is read from the statistics: a relay on either side is a
    /// relayed path.
    func testThePathIsReadFromTheStatistics() {
        let relayed = [
            stat("pair", type: "candidate-pair", extra: ["localCandidateId": .string("l"), "remoteCandidateId": .string("r"), "nominated": .bool(true), "state": .string("succeeded")]),
            stat("l", type: "local-candidate", extra: ["candidateType": .string("relay")]),
            stat("r", type: "remote-candidate", extra: ["candidateType": .string("host")]),
        ]
        XCTAssertEqual(pathRelayed(relayed), true)
        let direct = [
            stat("pair", type: "candidate-pair", extra: ["localCandidateId": .string("l"), "remoteCandidateId": .string("r"), "nominated": .bool(true), "state": .string("succeeded")]),
            stat("l", type: "local-candidate", extra: ["candidateType": .string("host")]),
            stat("r", type: "remote-candidate", extra: ["candidateType": .string("host")]),
        ]
        XCTAssertEqual(pathRelayed(direct), false)
        XCTAssertNil(pathRelayed([]), "no pair in use: the path is not known")
    }

    /// Video may go out while the allowance lasts.
    func testVideoIsNotAllowedThroughARelayWithoutAllowance() {
        XCTAssertTrue(videoAllowed(relayed: false, relayFull: true))
        XCTAssertFalse(videoAllowed(relayed: true, relayFull: true))
        XCTAssertFalse(videoAllowed(relayed: nil, relayFull: true))
        XCTAssertTrue(videoAllowed(relayed: true, relayFull: false))
    }

    /// One entry of the statistics, as the framework gives it.
    private func stat(_ id: String, type: String, extra: [String: JSONValue]) -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("id", .string(id)),
            ("type", .string(type)),
        ]
        for (key, value) in extra { kv.append((key, value)) }
        return .object(kv)
    }
}
