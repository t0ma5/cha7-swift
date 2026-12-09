// The connection of a call, checked with two connections on this Mac.

// The web client's calls need two browsers. Here two of this app's own
// connections do: the offer goes from one to the other, the answer comes
// back, and the two find each other over the local network (the host
// candidates of this machine) and open the channel of the data. The frame
// that arrives is the proof that the plumbing is the same as the browser's.

import XCTest
import WebRTC
import Cha7Core
@testable import Cha7App

final class RTCTests: XCTestCase {

    /// Two connections: the one that calls and the one that answers.
    private func twoPeers() -> (RTCPeer, RTCPeer) {
        (RTCPeer(label: "cha7"), RTCPeer(label: "cha7"))
    }

    /// The whole exchange: the offer goes out, the answer comes back, the
    /// channel opens and a frame arrives on the other side.
    func testTwoConnectionsOpenTheChannelAndCarryAFrame() async throws {
        let (caller, answerer) = twoPeers()

        // The offer, with the candidates in it.
        let offer = try await caller.makeOffer()
        XCTAssertTrue(offer.contains("a=candidate"), "the offer carries the candidates")
        XCTAssertTrue(offer.contains("m=application"), "it is a data channel")

        // The answer, and back to the caller.
        let answer = try await answerer.takeOffer(offer)
        XCTAssertTrue(answer.contains("a=candidate"), "the answer carries the candidates")
        try await caller.takeAnswer(answer)

        // The channel opens on both sides.
        let opened = expectation(description: "the channel opens")
        var carryOn = false
        caller.onState = { state in
            if state == .connected, !carryOn {
                carryOn = true
                opened.fulfill()
            }
        }

        // The frame that arrives on the other side.
        let received = expectation(description: "the frame arrives")
        var what = ""
        answerer.onMessage = { data, _ in
            what = String(data: data, encoding: .utf8) ?? ""
            received.fulfill()
        }

        // Wait for the channel to be open on the caller's side.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !caller.isChannelOpen {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(caller.isChannelOpen, "the channel opens on the caller's side")

        // And on the other side, the channel that came from the caller.
        while Date() < deadline, !answerer.isChannelOpen {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(answerer.isChannelOpen, "the channel opens on the answerer's side")

        caller.send("hola")

        await fulfillment(of: [opened, received], timeout: 25)
        XCTAssertEqual(what, "hola", "the frame arrives whole")

        caller.close()
        answerer.close()
    }

    /// A voice call: the offer opens the audio line, and the answer carries
    /// it too (the microphone goes into the connection before the offer is
    /// made).
    func testTheVoiceCallOpensTheAudioLine() async throws {
        let caller = RTCPeer(label: "call", media: .voice)
        let answerer = RTCPeer(label: "call", media: .voice)

        let offer = try await caller.makeOffer()
        XCTAssertTrue(offer.contains("m=audio"), "the offer opens the audio line")
        XCTAssertTrue(offer.contains("m=application"), "and the channel of the data")

        let answer = try await answerer.takeOffer(offer)
        XCTAssertTrue(answer.contains("m=audio"), "the answer carries the audio line")

        caller.close()
        answerer.close()
    }

    /// A frame of the call goes over the channel and comes back whole.
    func testAFrameOfTheCallTravels() async throws {
        let (caller, answerer) = twoPeers()
        let offer = try await caller.makeOffer()
        let answer = try await answerer.takeOffer(offer)
        try await caller.takeAnswer(answer)

        let received = expectation(description: "the frame arrives")
        var what: CallFrame?
        answerer.onFrame = { frame in
            what = frame
            received.fulfill()
        }

        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !caller.isChannelOpen {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(caller.sendFrame(.cam(on: true, screen: false)), "the frame goes out")

        await fulfillment(of: [received], timeout: 25)
        XCTAssertEqual(what, .cam(on: true, screen: false))

        caller.close()
        answerer.close()
    }

    /// The audio really travels: the statistics of the other side count the
    /// bytes that arrived.
    func testTheAudioTravels() async throws {
        let caller = RTCPeer(label: "call", media: .voice)
        let answerer = RTCPeer(label: "call", media: .voice)
        let offer = try await caller.makeOffer()
        let answer = try await answerer.takeOffer(offer)
        try await caller.takeAnswer(answer)

        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline, caller.state != .connected {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.state, .connected, "the two find each other")

        // The bytes that arrive on the other side.
        var bytes = 0.0
        while Date() < deadline, bytes <= 0 {
            try await Task.sleep(for: .milliseconds(500))
            for stat in await answerer.stats() {
                guard stat["type"]?.stringValue == "inbound-rtp" else { continue }
                guard stat["kind"]?.stringValue == "audio" else { continue }
                bytes += stat["bytesReceived"]?.numberValue ?? 0
            }
        }
        XCTAssertGreaterThan(bytes, 0, "the audio arrived")

        caller.close()
        answerer.close()
    }
}
