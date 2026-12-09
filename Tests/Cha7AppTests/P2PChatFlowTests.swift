// The P2P chat that goes through the server: checked with two chats on this
// Mac.
//
// The web client needs two browsers and a server for this. Here two of the
// app's own chats do: the offer and the answer go from one side to the
// other as the envelopes would (here straight from one to the other), the
// two find each other over the local network, and a message arrives on the
// other side.

import XCTest
import Cha7Core
@testable import Cha7App

final class P2PChatFlowTests: XCTestCase {

    /// My own key of this side of the pair.
    private let mine = "key-a"
    /// The key of the other side, as this side knows it.
    private let theirs = "key-b"

    /// A chat that is made later: the signalling of the other side needs it.
    private final class ChatBox: @unchecked Sendable {
        var chat: P2PChat?
    }

    /// The two chats, with the signalling of each going to the other.
    ///
    /// Each side calls the other by its own key: this side's contact is
    /// `theirs`, and the offer of this side arrives there as if it came
    /// from `mine`.
    @MainActor
    private func pair() -> (P2PChat, P2PChat) {
        let callerBox = ChatBox()
        let answererBox = ChatBox()
        let caller = P2PChat(myPub: mine,
                              signal: { _, payload in
                                  await MainActor.run {
                                      answererBox.chat?.onSignal(from: "key-a", payload: payload)
                                  }
                              },
                              relays: { _ in [] },
                              relayOnly: { false })
        let answerer = P2PChat(myPub: theirs,
                               signal: { _, payload in
                                   await MainActor.run {
                                       callerBox.chat?.onSignal(from: "key-b", payload: payload)
                                   }
                               },
                               relays: { _ in [] },
                               relayOnly: { false })
        callerBox.chat = caller
        answererBox.chat = answerer
        return (caller, answerer)
    }

    /// The whole exchange: the offer goes, the other side joins, the two find
    /// each other, and a message arrives.
    @MainActor
    func testTwoP2PChatsFindEachOtherAndCarryAMessage() async throws {
        let (caller, answerer) = pair()

        // The offer of the side that starts.
        await caller.start(theirs)
        XCTAssertEqual(caller.session?.state, .calling, "the offer is out")

        // The other side is asked.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, answerer.invites["key-a"] == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotNil(answerer.invites["key-a"], "the offer arrives")

        // And it joins.
        await answerer.join("key-a")

        // The two find each other.
        let open = Date().addingTimeInterval(30)
        while Date() < open,
              caller.session?.state != .connected || answerer.session?.state != .connected {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.session?.state, .connected, "the chat opens")
        XCTAssertEqual(answerer.session?.state, .connected, "the chat opens on both sides")

        // A message goes and arrives.
        XCTAssertTrue(caller.send("hello there"), "the message goes out")
        let got = Date().addingTimeInterval(20)
        while Date() < got, answerer.messages.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(answerer.messages.count, 1, "the message arrives")
        XCTAssertEqual(answerer.messages.first?.text, "hello there")
        XCTAssertEqual(answerer.messages.first?.out, false, "and it is theirs")

        // The other side says it arrived: the tick of mine.
        let acked = Date().addingTimeInterval(20)
        while Date() < acked, caller.messages.first?.acked != true {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.messages.first?.acked, true, "the tick is there")

        // A reaction goes and comes back.
        guard let id = caller.messages.first?.id else {
            XCTFail("the message of mine is there")
            return
        }
        XCTAssertTrue(caller.react(id, "👍"), "the reaction goes")
        let reacted = Date().addingTimeInterval(20)
        while Date() < reacted, answerer.messages.first?.reactThem == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(answerer.messages.first?.reactThem, "👍", "the reaction arrives")
    }
}
