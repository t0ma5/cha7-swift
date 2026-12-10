//
//  MessageActionsTests.swift
//  cha7
//
//  The decisions of a message's menu, checked on their own: when "Reply
//  privately" belongs in the menu, what the card of a shared contact
//  offers, and the text the coordinates of a place are copied in.
//
//  None of this needs a window or a network: the rules are the rules, and
//  they are the web's.
//

import XCTest
@testable import Cha7App
import Cha7Core

final class MessageActionsTests: XCTestCase {
    /// A message of a group, from one of its members.
    private func groupMessage(from: String? = "member", out: Bool = false,
                              deleted: Bool = false,
                              sys: Groups.SysLine? = nil) -> Message {
        Message(peer: "group", id: "m1", out: out, sender: from, ts: 1000,
                status: .received, kind: .text, text: "hola",
                deleted: deleted, sys: sys)
    }

    /// Everybody is a contact of mine, except the one named "stranger".
    private let isContact: (String) -> Bool = { $0 != "stranger" }

    /// "Reply privately" is on the message of another member of a group.
    func testReplyPrivatelyIsOnTheMessageOfAnotherMemberOfAGroup() {
        XCTAssertTrue(MessageActions.canReplyPrivately(message: groupMessage(),
                                                        isGroup: true,
                                                        isContact: isContact))
    }

    /// Not in a 1:1: there is nobody else there to answer alone.
    func testReplyPrivatelyIsNotInAOneToOne() {
        let one = Message(peer: "peer", id: "m1", out: false, ts: 1000,
                          status: .received, kind: .text, text: "hola")
        XCTAssertFalse(MessageActions.canReplyPrivately(message: one,
                                                         isGroup: false,
                                                         isContact: isContact))
    }

    /// Not on my own message: I am not answering myself alone.
    func testReplyPrivatelyIsNotOnMyOwnMessage() {
        XCTAssertFalse(MessageActions.canReplyPrivately(message: groupMessage(out: true),
                                                         isGroup: true,
                                                         isContact: isContact))
    }

    /// Not on the message of someone who is not a contact of mine.
    func testReplyPrivatelyIsNotOnTheMessageOfAStranger() {
        XCTAssertFalse(MessageActions.canReplyPrivately(message: groupMessage(from: "stranger"),
                                                         isGroup: true,
                                                         isContact: isContact))
    }

    /// Not on a deleted message, and not on a line about the group itself.
    func testReplyPrivatelyIsNotOnADeletedMessageNorOnALineOfTheGroup() {
        XCTAssertFalse(MessageActions.canReplyPrivately(message: groupMessage(deleted: true),
                                                         isGroup: true,
                                                         isContact: isContact))
        XCTAssertFalse(MessageActions.canReplyPrivately(message: groupMessage(sys: .create(by: "member")),
                                                         isGroup: true,
                                                         isContact: isContact))
    }

    /// The card of a shared contact: "Add" for a stranger, "Open chat" for a
    /// contact of mine, and the words "You" and "Blocked" for my own card and
    /// for someone I blocked.
    func testTheCardOfASharedContact() {
        XCTAssertEqual(MessageActions.contactAction(pub: "a", myPub: "me", status: nil), .add)
        XCTAssertEqual(MessageActions.contactAction(pub: "a", myPub: "me", status: .request), .add)
        XCTAssertEqual(MessageActions.contactAction(pub: "a", myPub: "me", status: .accepted), .openChat)
        XCTAssertEqual(MessageActions.contactAction(pub: "a", myPub: "me", status: .blocked), .blocked)
        XCTAssertEqual(MessageActions.contactAction(pub: "me", myPub: "me", status: .accepted), .you)
    }

    /// The coordinates go to the pasteboard in the web's text: five decimals,
    /// a comma and a space.
    func testTheCoordinatesAreCopiedAsTheWebCopiesThem() {
        let place = Payload.LocInfo(lat: 60.169524, lon: 24.935451, acc: 12)
        XCTAssertEqual(MessageActions.coordinatesText(place), "60.16952, 24.93545")
    }
}
