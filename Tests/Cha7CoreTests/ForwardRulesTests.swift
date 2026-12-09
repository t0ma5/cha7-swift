// The two rules a forward needs on top of the plan: who reads a file in a
// chat, and where a file goes (the web client: `fileReaders` and the middle
// of `payloadFor`, chats.svelte.ts:3343 and :3399).

import XCTest
@testable import Cha7Core

final class ForwardRulesTests: XCTestCase {
    /// A group of three, me among them.
    private func group(out: String? = nil) -> GroupInfo {
        GroupInfo(id: "G", name: "Team", members: ["me", "A", "B"], owner: "me",
                  ver: 1, sig: "s", out: out)
    }

    // ---------- who reads a file ----------

    func testMyNotesHaveNoReader() {
        XCTAssertEqual(ForwardRules.readers(peer: "me", isNotes: true, group: nil, me: "me"), [])
    }

    func testAContactReadsTheFile() {
        XCTAssertEqual(ForwardRules.readers(peer: "A", isNotes: false, group: nil, me: "me"), ["A"])
    }

    func testAGroupIsReadByItsOtherMembers() {
        XCTAssertEqual(ForwardRules.readers(peer: "G", isNotes: false, group: group(), me: "me"),
                       ["A", "B"])
    }

    func testAGroupIAmOutOfHasNoReader() {
        XCTAssertEqual(ForwardRules.readers(peer: "G", isNotes: false, group: group(out: "me"), me: "me"),
                       [])
    }

    // ---------- where a file goes ----------

    func testAPlainFileGoesToTheRecipient() {
        let where_ = ForwardRules.destination(peer: "A", at: nil, myPub: "me", readers: nil,
                                              group: nil, me: "me")
        XCTAssertEqual(where_.to, "A")
        XCTAssertNil(where_.readers, "a plain upload names no readers")
    }

    func testAFileInMyOwnInboxIsSharedWithItsReaders() {
        let where_ = ForwardRules.destination(peer: "A", at: "me", myPub: "me", readers: ["A", "B"],
                                              group: nil, me: "me")
        XCTAssertEqual(where_.to, "me")
        XCTAssertEqual(where_.readers, ["A", "B"])
    }

    func testAGroupFileIsReadByTheMembersWhenTheRowNamesNone() {
        let where_ = ForwardRules.destination(peer: "G", at: "me", myPub: "me", readers: nil,
                                              group: group(), me: "me")
        XCTAssertEqual(where_.to, "me")
        XCTAssertEqual(where_.readers, ["A", "B"])
    }

    func testTheReadersOfTheRowWinOverTheGroupsMembers() {
        // A file shared by several chats: the readers are the people of every
        // one of them, not the members of the group it is in.
        let where_ = ForwardRules.destination(peer: "G", at: "me", myPub: "me", readers: ["C", "D"],
                                              group: group(), me: "me")
        XCTAssertEqual(where_.readers, ["C", "D"])
    }

    func testAFileOfSomebodyElsesInboxIsNotShared() {
        let where_ = ForwardRules.destination(peer: "A", at: "somebody", myPub: "me", readers: ["A"],
                                              group: nil, me: "me")
        XCTAssertEqual(where_.to, "A")
        XCTAssertNil(where_.readers)
    }

    // ---------- the readers stay on this device ----------

    func testTheReadersAreKeptInTheRowAndNotInTheBlob() {
        let meta = MediaMeta(id: "own", key: "k", nb: "n", n: 1, size: 1, at: "me", src: "shared",
                             rd: ["A", "B"], kind: .image, mime: "image/jpeg")
        // The blob that goes to the other side: the id the chunks are stored
        // under, and no `src` (that one is this device's own bookkeeping).
        XCTAssertEqual(meta.wireBlob.id, "shared")
        XCTAssertNil(meta.wireBlob.src)
        XCTAssertEqual(meta.wireBlob.at, "me")
        // The blob this device uses keeps it: the chunks are sealed with the
        // shared id.
        XCTAssertEqual(meta.blob.src, "shared")
        XCTAssertEqual(Blob.key(meta.blob), "shared")
    }

    func testTheReadersSurviveTheRow() {
        let meta = MediaMeta(id: "own", key: "k", nb: "n", n: 1, size: 1, at: "me", src: "shared",
                             rd: ["A", "B"], kind: .image, mime: "image/jpeg")
        guard let back = MediaMeta.parse(meta.json()) else {
            XCTFail("the row does not come back")
            return
        }
        XCTAssertEqual(back.rd, ["A", "B"])
        XCTAssertEqual(back.src, "shared")
    }

    func testARowWithoutReadersIsStillARow() {
        let meta = MediaMeta(id: "own", key: "k", nb: "n", n: 1, size: 1, kind: .image, mime: "image/jpeg")
        guard let back = MediaMeta.parse(meta.json()) else {
            XCTFail("the row does not come back")
            return
        }
        XCTAssertNil(back.rd)
        XCTAssertEqual(back.id, "own")
    }

    // ---------- the words ----------

    func testWhatWentIsSaid() {
        XCTAssertEqual(ForwardWords.done(sent: 1, skipped: 0, names: ["Alice"]),
                       "Forwarded to Alice.")
        XCTAssertEqual(ForwardWords.done(sent: 3, skipped: 1, names: ["Alice", "Bob"]),
                       "Forwarded 3 messages to 2 chats. 1 skipped (deleted or not loaded on this device).")
    }

    func testWhyNothingWentIsSaid() {
        XCTAssertEqual(ForwardWords.nothing([]), "That message can't be forwarded.")
        XCTAssertEqual(ForwardWords.nothing([Message(peer: "A", id: "1", out: true, ts: 0,
                                                status: .sent, kind: .text, text: "hi")]),
                       "That message can't be forwarded.")
        let file = Message(peer: "A", id: "2", out: true, ts: 0, status: .sent, kind: .file,
                           text: "",
                           media: MediaMeta(id: "b", key: "k", nb: "n", n: 1, size: 1,
                                           kind: .file, mime: "application/octet-stream"))
        XCTAssertEqual(ForwardWords.nothing([file]), "Load the file first, then forward it.")
    }
}