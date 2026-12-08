// Nearby: the compact description, the code and the frames.
//
// The web client checks its own in the same ground (web/src/lib/nearwire.ts
// and its tests); this is the app side of it: what goes into a code, what
// a code may not be read by, and what a frame on the channel may be.
// Nothing here needs a network or a camera.
//
// The last test is the one that matters most: the vectors come from the
// web own format (run through the web own code), so a code made here
// opens in the browser and the other way round.

import XCTest
@testable import Cha7Core

final class NearwireTests: XCTestCase {

    // MARK: The SDP of a data channel

    /// The SDP of a browser: a host candidate, a reflexive one and a relay
    /// one, the way the app own connection writes it.
    private func sdp(candidates: [String]? = nil, setup: String = "actpass", ufrag: String = "F7gI") -> String {
        let cands = candidates ?? [
            "a=candidate:1 1 udp 2130706431 192.168.1.20 54321 typ host",
            "a=candidate:2 1 udp 2130706431 10.0.0.5 54322 typ host",
            "a=candidate:3 1 udp 1694498815 203.0.113.7 54323 typ srflx raddr 0.0.0.0 rport 0",
            "a=candidate:4 1 udp 1677724915 198.51.100.9 54324 typ relay raddr 203.0.113.7 rport 54323",
        ]
        let fingerprint = (0..<32).map { String(format: "%02X", $0 * 7 + 1) }.joined(separator: ":")
        return ([
            "v=0",
            "o=- 4611731400430051336 2 IN IP4 127.0.0.1",
            "s=-",
            "t=0 0",
            "a=group:BUNDLE 0",
            "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
            "c=IN IP4 0.0.0.0",
        ] + cands + [
            "a=ice-ufrag:\(ufrag)",
            "a=ice-pwd:x/1ByE9dG6gk4Cz6z",
            "a=ice-options:trickle",
            "a=fingerprint:sha-256 \(fingerprint)",
            "a=setup:\(setup)",
            "a=mid:0",
            "a=sctp-port:5000",
            "a=max-message-size:262144",
        ]).joined(separator: "\r\n") + "\r\n"
    }

    /// The accounts of a nearby chat: mine, theirs, and one more (a
    /// contact I am not talking to).
    private func keys() throws -> (Data, Data, Data) {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let other = try Identity(seed: Data((0..<32).map { UInt8($0 + 100) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        let back = nearKey(mySecret: theirs.x25519Secret!, theirEdPub: mine.publicKey)!
        let stranger = nearKey(mySecret: mine.x25519Secret!, theirEdPub: other.publicKey)!
        return (key, back, stranger)
    }

    // MARK: The description

    /// The description is small, and the full SDP comes back out of it.
    func testTheDescriptionIsSmallAndTheFullSdpComesBack() {
        let full = sdp()
        let desc = nearDesc(from: full)!
        XCTAssertFalse(desc.cands.isEmpty, "the SDP is one this can describe")

        let back = nearFullSdp(desc)
        XCTAssertTrue(back.contains("a=ice-ufrag:F7gI"))
        XCTAssertTrue(back.contains("a=setup:actpass"))
        XCTAssertTrue(back.contains("m=application 9 UDP/DTLS/SCTP webrtc-datachannel"))
        XCTAssertEqual(nearDesc(from: back)!.cands, desc.cands, "and the same addresses back")
    }

    /// Only the local addresses go into the code: a reflexive address means
    /// nothing on a network the other side is not on.
    func testOnlyTheLocalAddressesGoIntoTheCode() {
        let desc = nearDesc(from: sdp())!
        XCTAssertEqual(desc.cands.map { $0.addr }, ["192.168.1.20", "10.0.0.5"])
        XCTAssertEqual(desc.cands.map { $0.port }, [54321, 54322])
    }

    /// The addresses are ranked the way the web ranks them, and there are
    /// never more than four of them (two of them IPv6).
    func testTheAddressesAreRankedAndCapped() {
        let many = [
            "a=candidate:1 1 udp 2130706431 203.0.113.7 5001 typ host",
            "a=candidate:2 1 udp 2130706431 192.168.1.20 5002 typ host",
            "a=candidate:3 1 udp 2130706431 10.0.0.5 5003 typ host",
            "a=candidate:4 1 udp 2130706431 fe80::1 5004 typ host",
            "a=candidate:5 1 udp 2130706431 fe80::2 5005 typ host",
            "a=candidate:6 1 udp 2130706431 fe80::3 5006 typ host",
            "a=candidate:7 1 udp 2130706431 6f1a2b3c.local 5007 typ host",
        ]
        let desc = nearDesc(from: sdp(candidates: many))!
        XCTAssertEqual(desc.cands.count, nearMaxCands, "no more than four")
        XCTAssertEqual(desc.cands.map { $0.addr }, ["192.168.1.20", "10.0.0.5", "203.0.113.7", "6f1a2b3c.local"],
                       "the LAN ones first, then the rest, and the IPv6 ones are left out (there is room for four)")
    }

    /// An SDP that is not the plain one-data-channel kind is not described:
    /// then the code would describe a connection that cannot open.
    func testAnSdpThatIsNotADataChannelIsRefused() {
        XCTAssertNil(nearDesc(from: "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"))
        XCTAssertNil(nearDesc(from: "v=0\r\n"))
        XCTAssertNil(nearDesc(from: sdp().replacingOccurrences(of: "a=sctp-port:5000\r\n", with: "")))
    }

    // MARK: The code

    /// The key of the two accounts is the same on both sides.
    func testTheKeyIsTheSameOnBothSides() throws {
        let (mine, theirs, _) = try keys()
        XCTAssertEqual(mine, theirs, "the same key on both sides")
        XCTAssertEqual(mine.count, 32)
    }

    /// A code is read only by the contact it was made for.
    func testACodeIsRefusedWhenItWasNotMadeForThisContact() throws {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let other = try Identity(seed: Data((0..<32).map { UInt8($0 + 100) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        let stranger = nearKey(mySecret: mine.x25519Secret!, theirEdPub: other.publicKey)!
        let desc = nearDesc(from: sdp())!
        let code = sealNear(desc, key: key, from: mine.publicKey, to: theirs.publicKey, offer: nil)!
        XCTAssertEqual(nearKind(code.text), .offer)
        switch openNear(code.text, key: key, from: mine.publicKey, to: theirs.publicKey, offer: nil) {
        case .ok(let d, _):
            XCTAssertEqual(d.ufrag, desc.ufrag, "the other side of the chat reads it")
        default:
            XCTFail("the other side of the chat reads it")
        }
        XCTAssertEqual(openNear(code.text, key: stranger, from: mine.publicKey, to: theirs.publicKey, offer: nil),
                       .forged, "not for this contact")
    }

    /// An answer answers one offer and no other.
    func testAnAnswerOnlyAnswersItsOwnOffer() throws {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        let offer = sealNear(nearDesc(from: sdp())!, key: key, from: mine.publicKey, to: theirs.publicKey, offer: nil)!
        let other = sealNear(nearDesc(from: sdp(ufrag: "Other"))!, key: key, from: mine.publicKey, to: theirs.publicKey, offer: nil)!
        let answer = sealNear(nearDesc(from: sdp(setup: "active"))!, key: key, from: mine.publicKey,
                             to: theirs.publicKey, offer: offer.bytes)!
        switch openNear(answer.text, key: key, from: mine.publicKey, to: theirs.publicKey, offer: offer.bytes) {
        case .ok(let d, _):
            XCTAssertTrue(d.answer, "it is an answer")
        default:
            XCTFail("the answer opens")
        }
        XCTAssertEqual(openNear(answer.text, key: key, from: mine.publicKey, to: theirs.publicKey, offer: other.bytes),
                       .forged, "it answers another offer")
    }

    /// The kind of a code is read without any key.
    func testTheKindIsReadWithoutTheKey() throws {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        let offer = sealNear(nearDesc(from: sdp())!, key: key, from: mine.publicKey, to: theirs.publicKey, offer: nil)!
        let answer = sealNear(nearDesc(from: sdp(setup: "active"))!, key: key, from: mine.publicKey,
                             to: theirs.publicKey, offer: offer.bytes)!

        XCTAssertEqual(nearKind(offer.text), .offer)
        XCTAssertEqual(nearKind(answer.text), .answer)
        XCTAssertNil(nearKind("CHA7N:not a code"))
        XCTAssertNil(nearKind(nearQrPrefix + "!!!"))

        // An answer where an offer is expected, and the other way round.
        XCTAssertEqual(openNear(answer.text, key: key, from: theirs.publicKey, to: mine.publicKey, offer: nil),
                       .forged, "an answer is not an offer")
    }

    /// A code that is not one at all is refused before anything is done
    /// with it.
    func testSomethingThatIsNotACodeIsRefused() throws {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        XCTAssertEqual(openNear("hello", key: key, from: theirs.publicKey, to: mine.publicKey, offer: nil), .other)
        XCTAssertEqual(openNear(nearQrPrefix, key: key, from: theirs.publicKey, to: mine.publicKey, offer: nil), .other)
        XCTAssertEqual(openNear(nearQrPrefix + "AB", key: key, from: theirs.publicKey, to: mine.publicKey, offer: nil), .other)
    }

    // MARK: The same bytes as the web

    /// The vectors of the web own format: the same description makes the
    /// same code and the same SDP there and here. The values come from the
    /// web own code (web/src/lib/nearwire.ts), so a code made in the app
    /// opens in the browser, and the other way round.
    func testTheCodeIsTheOneTheWebMakes() {
        let key = Data(repeating: 0x11, count: 32)
        let from = Data(repeating: 0x22, count: 32)
        let to = Data(repeating: 0x33, count: 32)

        let offerDesc = NearDesc(answer: false, setup: "actpass", ufrag: "kQ7bR2", pwd: "9zT4mV8x",
                                  fingerprint: Data((0..<32).map { UInt8($0) }),
                                  cands: [NearCand(addr: "192.168.1.10", port: 51820),
                                          NearCand(addr: "fe80::1", port: 51821),
                                          NearCand(addr: "printer.local", port: 51822)])
        let offer = sealNear(offerDesc, key: key, from: from, to: to, offer: nil)!
        XCTAssertEqual(offer.text,
                       "CHA7N:7129FIKWRE6CEBVBJVO1C100KB0*M0DY0W016C1PN1:Y1I12$C2BO2UZ2423ND3.O3G 33H00GO-50PQPFB088G0000000000000000008A07ZDKV1*KEG/D5$C4*5U3EAECRQPTUV2K8TVQOHRW 3A-B+ASBI6")
        XCTAssertEqual(nearFullSdp(offerDesc), webSdp(offerDesc), "and the same SDP")

        let answerDesc = NearDesc(answer: true, setup: "active", ufrag: "pR3vX9", pwd: "7wKd2LmQ",
                                   fingerprint: Data((0..<32).map { UInt8(255 - $0) }),
                                   cands: [NearCand(addr: "10.0.0.5", port: 40001)])
        let answer = sealNear(answerDesc, key: key, from: from, to: to, offer: offer.bytes)!
        XCTAssertEqual(answer.text,
                       "CHA7N:RT2E*KYBULDQV9U/.JTKNEGW+4WL%V2RVSFV94VZ$UGQU.EUN3U4$TUPTBET$2TI S:OSV50+B1500-XJ7%FH6R8OBNL5XQH/UAG6CM-1")
        XCTAssertEqual(nearFullSdp(answerDesc), webSdp(answerDesc), "and the same SDP")

        // And the code of the web opens here.
        switch openNear(offer.text, key: key, from: from, to: to, offer: nil) {
        case .ok(let d, let bytes):
            XCTAssertEqual(d.ufrag, offerDesc.ufrag)
            XCTAssertEqual(bytes, offer.bytes)
        default:
            XCTFail("the code of the web opens here")
        }
    }

    /// The SDP the web rebuilds for one description: the lines, one by
    /// one, as the web own code writes them.
    private func webSdp(_ d: NearDesc) -> String {
        let id = d.fingerprint.prefix(6).reduce(0) { $0 * 256 + Int($1) }
        let fingerprint = d.fingerprint.map { String(format: "%02X", $0) }.joined(separator: ":")
        var lines = [
            "v=0",
            "o=- \(id) 2 IN IP4 127.0.0.1",
            "s=-",
            "t=0 0",
            "a=group:BUNDLE 0",
            "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
            "c=IN IP4 0.0.0.0",
        ]
        for (i, cand) in d.cands.enumerated() {
            let priority = 126 * 16777216 + (65535 - i) * 256 + 255
            lines.append("a=candidate:\(i + 1) 1 udp \(priority) \(cand.addr) \(cand.port) typ host")
        }
        lines.append("a=ice-ufrag:\(d.ufrag)")
        lines.append("a=ice-pwd:\(d.pwd)")
        lines.append("a=ice-options:trickle")
        lines.append("a=fingerprint:sha-256 \(fingerprint)")
        lines.append("a=setup:\(d.setup)")
        lines.append("a=mid:0")
        lines.append("a=sctp-port:5000")
        lines.append("a=max-message-size:262144")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: The frames

    /// A frame goes and comes back.
    func testAFrameGoesAndComesBack() {
        let id = "abcdefghijklmnopqrstuv"
        let frame = P2pFrame.message(id: id, text: "hello there", ts: 1_700_000_000_000, re: nil)
        let text = p2pEncodeFrame(frame)!
        XCTAssertEqual(p2pParseFrame(text), frame)
        XCTAssertEqual(p2pParseFrame(p2pEncodeFrame(.ack(id: id))!), .ack(id: id))
        XCTAssertEqual(p2pParseFrame(p2pEncodeFrame(.react(id: id, e: "👍"))!), .react(id: id, e: "👍"))
        XCTAssertEqual(p2pParseFrame(p2pEncodeFrame(.end)!), .end)
    }

    /// A frame that cannot go is refused: an empty text, one over the
    /// limit, and an id that is not one.
    func testAFrameThatCannotGoIsRefused() {
        let id = "abcdefghijklmnopqrstuv"
        XCTAssertNil(p2pEncodeFrame(.message(id: "short", text: "hello", ts: 1, re: nil)))
        XCTAssertNil(p2pEncodeFrame(.message(id: id, text: "", ts: 1, re: nil)))
        XCTAssertNil(p2pEncodeFrame(.message(id: id, text: String(repeating: "x", count: Cha7Protocol.maxTextBytes + 1), ts: 1, re: nil)))
        XCTAssertNil(p2pParseFrame("not a frame"))
        XCTAssertNil(p2pParseFrame("{\"t\":\"msg\",\"id\":\"short\",\"text\":\"hi\",\"ts\":1}"))
        XCTAssertNil(p2pParseFrame("{\"t\":\"msg\",\"id\":\"\(id)\"}"))
        XCTAssertNil(p2pParseFrame("{\"t\":\"msg\",\"id\":\"\(id)\",\"text\":\"hi\",\"ts\":0}"))
    }
}