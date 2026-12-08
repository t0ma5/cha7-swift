// Nearby: the app's side, checked with two chats on this Mac.
//
// The web client needs two browsers for this. Here two of the app's own
// chats do: the code goes from one side to the other, the two find each
// other over the local network (the host candidates of this machine), the
// channel opens, and a message arrives on the other side. That is the whole
// of Nearby: nothing of it goes to the cha7 server, and no server is even
// asked for the addresses.

import XCTest
import Cha7Core
@testable import Cha7App

final class NearwireTests: XCTestCase {

    /// The two accounts of the chat, and the key they share.
    private func pair() throws -> (Identity, Identity, Data) {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        return (mine, theirs, key)
    }

    /// The whole exchange: the codes go back and forth, the two find each
    /// other, and a message arrives.
    @MainActor
    func testTwoNearbyChatsFindEachOtherAndCarryAMessage() async throws {
        let (mine, theirs, key) = try pair()
        let caller = NearChat(peer: theirs.publicKeyB64, peerName: "Ana", key: key, myPub: mine.publicKeyB64)
        let answerer = NearChat(peer: mine.publicKeyB64, peerName: "Beto", key: key, myPub: theirs.publicKeyB64)

        // The code of the side that shows it first.
        let offer = await caller.myOfferText()
        XCTAssertNotNil(offer, "the code is made")
        XCTAssertEqual(nearKind(offer!), .offer, "it is an offer")
        XCTAssertEqual(caller.state, .offering)

        // The other side takes it, and shows a code of its own.
        let answer = try await answerer.takeOffer(offer!)
        XCTAssertEqual(nearKind(answer), .answer, "it is an answer")
        XCTAssertEqual(answerer.state, .answering)

        // The first side takes that one: the two find each other.
        try await caller.takeAnswer(answer)

        // The chat opens on both sides.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, caller.state != .open || answerer.state != .open {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.state, .open, "the chat opens")
        XCTAssertEqual(answerer.state, .open, "the chat opens on both sides")

        // A message goes.
        XCTAssertTrue(caller.send("hello there"), "the message goes out")
        XCTAssertEqual(caller.messages.count, 1)

        // And arrives.
        let until = Date().addingTimeInterval(10)
        while Date() < until, answerer.messages.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(answerer.messages.count, 1, "the message arrives")
        XCTAssertEqual(answerer.messages.first?.text, "hello there")
        XCTAssertEqual(answerer.messages.first?.mine, false)

        // And the other side is told it arrived.
        let mark = Date().addingTimeInterval(10)
        while Date() < mark, !(caller.messages.first?.delivered ?? false) {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.messages.first?.delivered, true, "the arrival is known")
    }

    /// A code of another contact is refused: the key of the two of them is
    /// what opens it.
    @MainActor
    func testACodeOfAnotherContactIsRefused() async throws {
        let (mine, theirs, key) = try pair()
        let chat = NearChat(peer: theirs.publicKeyB64, peerName: "Ana", key: key, myPub: mine.publicKeyB64)
        let stranger = NearChat(peer: theirs.publicKeyB64, peerName: "Ana",
                                key: Data((0..<32).map { UInt8($0 + 50) }), myPub: mine.publicKeyB64)
        let offer = await chat.myOfferText()
        XCTAssertNotNil(offer)
        do {
            _ = try await stranger.takeOffer(offer!)
            XCTFail("a code of another contact must be refused")
        } catch let e as NearError {
            XCTAssertEqual(e, .refused)
        }
    }

    /// Something that is not a code at all is refused the same way.
    @MainActor
    func testSomethingThatIsNotACodeIsRefused() async throws {
        let (mine, theirs, key) = try pair()
        let chat = NearChat(peer: theirs.publicKeyB64, peerName: "Ana", key: key, myPub: mine.publicKeyB64)
        do {
            _ = try await chat.takeOffer("hello")
            XCTFail("that is not a code")
        } catch let e as NearError {
            XCTAssertEqual(e, .notACode)
        }
    }

    /// The words of the web, word for word.
    func testTheWordsAreTheWebs() {
        XCTAssertEqual(NearError.notACode.message(for: "Ana"),
                       "That isn't a cha7 nearby code. Scan the code on Ana's screen.")
        XCTAssertEqual(NearError.stale.message(for: "Ana"),
                       "That code answers another code, not the one on this device. Tap Start over on both devices.")
        XCTAssertEqual(NearError.refused.message(for: "Ana"),
                       "Refused: that code wasn't made by Ana for you. Nearby only works between two contacts, each in the chat with the other.")
        XCTAssertEqual(NearError.noNetwork.message(for: "Ana"),
                       "No local network found. Join the same wifi or hotspot as the other device, then try again.")
        XCTAssertEqual(NearError.noCode.message(for: "Ana"),
                       "This device couldn't make a code for a nearby chat.")
    }
}