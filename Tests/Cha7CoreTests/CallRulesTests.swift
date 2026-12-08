// The rules of the calls (Cha7Core/CallRules.swift), checked against the
// web client's own tests (scripts/groupcall-test.ts and the rtc.ts unit
// test): the same inputs, the same answers.

import XCTest
@testable import Cha7Core

final class CallRulesTests: XCTestCase {

    /// The SDP of a browser with a host candidate and a relay candidate.
    private let sdp: String = [
        "v=0\r\n",
        "o=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n",
        "s=-\r\n",
        "t=0 0\r\n",
        "a=group:BUNDLE 0\r\n",
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n",
        "c=IN IP4 0.0.0.0\r\n",
        "a=ice-ufrag:4ZcD\r\n",
        "a=ice-pwd:2/1muCWoOi3uLifh0NuRHlig\r\n",
        "a=candidate:1467250027 1 udp 2113937151 6f1a2b3c.local 54400 typ host generation 0\r\n",
        "a=candidate:1 1 udp 2122260223 192.168.1.5 52000 typ relay raddr 203.0.113.7 rport 40000\r\n",
        "a=fingerprint:sha-256 75:74:5A:A6\r\n",
        "a=setup:actpass\r\n",
        "a=mid:0\r\n",
        "a=sctp-port:5000\r\n",
    ].joined(separator: "\r\n") + "\r\n"

    /// The address of the RTCP line is blanked too, the way the web does
    /// it: the whole " IN IP4 1.2.3.4" at the end becomes " IN IP4 0.0.0.0".
    func testRelayOnlyBlanksTheRtcpAddress() {
        let out = outgoingSdp(sdp, relay: .only)!
        XCTAssertFalse(out.contains("a=rtcp:"), "there is no RTCP line in this SDP")
        let withRtcp = "v=0\r\nc=IN IP4 0.0.0.0\r\na=rtcp:9 IN IP4 203.0.113.7\r\na=candidate:1 1 udp 2122260223 192.168.1.5 52000 typ relay raddr 203.0.113.7 rport 40000\r\n"
        let blanked = outgoingSdp(withRtcp, relay: .only)!
        XCTAssertTrue(blanked.contains("a=rtcp:9 IN IP4 0.0.0.0"), "the address goes: \(blanked)")
        XCTAssertFalse(blanked.contains("203.0.113.7"), "and it leaves nothing behind")
    }

    /// Without relay only, the SDP leaves as it is.
    func testWithoutRelayOnlyTheSdpGoesAsItIs() {
        XCTAssertEqual(outgoingSdp(sdp, relay: .direct), sdp)
    }

    /// Relay only: the host candidate is dropped and the relay one stays.
    func testRelayOnlyKeepsTheRelayCandidate() {
        let out = outgoingSdp(sdp, relay: .only)
        XCTAssertNotNil(out)
        XCTAssertTrue(out!.contains("typ relay"), "the relay candidate stays")
        XCTAssertFalse(out!.contains("typ host"), "the host candidate goes")
    }

    /// The related address of the relay candidate is blanked: it can be this
    /// machine's public IP.
    func testRelayOnlyBlanksTheRelatedAddress() {
        let out = outgoingSdp(sdp, relay: .only)!
        XCTAssertFalse(out.contains("203.0.113.7"), "the public address does not leave")
        XCTAssertTrue(out.contains("raddr 0.0.0.0 rport 0"), out)
    }

    /// The connection address is blanked too.
    func testRelayOnlyBlanksTheConnectionAddress() {
        let out = outgoingSdp(sdp, relay: .only)!
        XCTAssertTrue(out.contains("c=IN IP4 0.0.0.0"), out)
    }

    /// No relay candidate: nothing goes out.
    func testWithoutARelayCandidateNothingGoesOut() {
        let onlyHost = "v=0\r\n"
            + "a=candidate:1 1 udp 1 192.168.1.5 52000 typ host generation 0\r\n"
            + "c=IN IP4 0.0.0.0\r\n"
        XCTAssertNil(outgoingSdp(onlyHost, relay: .only))
    }

    /// An IPv6 connection address becomes the unspecified one.
    func testRelayOnlyBlanksTheIPv6Address() {
        let sdp6 = "v=0\r\n"
            + "a=candidate:1 1 udp 1 192.168.1.5 52000 typ relay raddr 0.0.0.0 rport 0\r\n"
            + "c=IN IP6 ::\r\n"
        let out = outgoingSdp(sdp6, relay: .only)!
        XCTAssertTrue(out.contains("c=IN IP6 ::"), out)
    }

    // ---------- who can call a group ----------

    func testWhoCanCallAGroup() {
        XCTAssertEqual(groupCallBlock(listed: 3, others: 2), "")
        XCTAssertEqual(groupCallBlock(listed: 4, others: 3), "")
        XCTAssertEqual(groupCallBlock(listed: 3, others: 1), "")
        // A group of 5 cannot, and the reason names both numbers.
        let tooBig = groupCallBlock(listed: 5, others: 4)
        XCTAssertTrue(tooBig.contains("up to 4 people"), tooBig)
        XCTAssertTrue(tooBig.contains("has 5"), tooBig)
        // The size counts everyone on the list, also who has not said yes.
        XCTAssertNotEqual(groupCallBlock(listed: 5, others: 2), "")
        // Nobody else in the group yet: no call.
        let alone = groupCallBlock(listed: 3, others: 0)
        XCTAssertNotEqual(alone, "")
        XCTAssertFalse(alone.contains("up to"), alone)
    }

    // ---------- two offers at once ----------

    func testTwoOffersAtOnce() {
        let low = String(repeating: "A", count: 43)
        let high = String(repeating: "B", count: 43)
        // No connection to them yet: their offer is answered.
        XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: nil))
        XCTAssertTrue(takeTheirOffer(me: high, peer: low, mine: nil))
        // Both offered: the lower key keeps its own offer.
        XCTAssertFalse(takeTheirOffer(me: low, peer: high, mine: (out: true, step: .offering)))
        // The higher key gives way and answers.
        XCTAssertTrue(takeTheirOffer(me: high, peer: low, mine: (out: true, step: .offering)))
        // Exactly one side gives way, whoever looks.
        XCTAssertNotEqual(takeTheirOffer(me: low, peer: high, mine: (out: true, step: .offering)),
                          takeTheirOffer(me: high, peer: low, mine: (out: true, step: .offering)))
        // A new offer over a connection that is going: they came in again.
        for step in [LinkStep.answering, .connecting, .connected, .reconnecting] {
            XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: (out: true, step: step)))
            XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: (out: false, step: step)))
        }
        // An offer over one I am answering (theirs, sent twice) is answered.
        XCTAssertTrue(takeTheirOffer(me: low, peer: high, mine: (out: false, step: .offering)))
    }

    // ---------- who is speaking ----------

    func testWhoIsSpeaking() {
        let t = 1_000_000.0
        XCTAssertEqual(loudAt(was: 0, level: speakLevel, now: t), t)
        XCTAssertEqual(loudAt(was: 0, level: 0.5, now: t), t)
        XCTAssertEqual(loudAt(was: t - 100, level: speakLevel / 2, now: t), t - 100)
        XCTAssertEqual(loudAt(was: 0, level: 0, now: t), 0)
        XCTAssertEqual(loudAt(was: t - 100, level: nil, now: t), t - 100)
        XCTAssertTrue(isSpeaking(lastLoud: t, now: t))
        XCTAssertTrue(isSpeaking(lastLoud: t, now: t + speakHoldMs - 1))
        XCTAssertFalse(isSpeaking(lastLoud: t, now: t + speakHoldMs))
        XCTAssertFalse(isSpeaking(lastLoud: 0, now: t))
    }

    // ---------- the line in the chat ----------

    func testHowLongARingsAndHowLongACallWas() {
        XCTAssertEqual(ringLeft(age: 0), Cha7Protocol.callRingMs)
        XCTAssertEqual(ringLeft(age: 58_000), Cha7Protocol.callMinRingMs)
        XCTAssertEqual(callLength(secs: 40), "40 s")
        XCTAssertEqual(callLength(secs: 60), "1 min")
        XCTAssertEqual(callLength(secs: 240), "4 min")
    }

    /// The line after a call of two people says the time the other way:
    /// minutes and seconds.
    func testHowLongTheCallWas() {
        XCTAssertEqual(callDuration(secs: 0), "0:00")
        XCTAssertEqual(callDuration(secs: 42), "0:42")
        XCTAssertEqual(callDuration(secs: 247), "4:07")
        XCTAssertEqual(callDuration(secs: -5), "0:00")
    }

    /// A call this device heard of is over after six hours without news.
    func testWhenACallIsStillLive() {
        let now = 10_000_000.0
        XCTAssertTrue(stillLive(since: now - 1000, now: now))
        XCTAssertFalse(stillLive(since: now - liveMaxMs - 1, now: now))
        XCTAssertFalse(stillLive(since: nil, now: now))
    }
}
