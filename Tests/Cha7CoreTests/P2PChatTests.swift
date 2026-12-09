// The P2P chat: the pure part — the quote of a message, the line the chat
// shows when a P2P chat ends, and the id of a message.

import XCTest
@testable import Cha7Core

final class P2PChatTests: XCTestCase {

    /// A photo says "Photo", a video says "Video", and any other file says
    /// its name (the web's `p2pQuote`).
    func testTheSnippetOfAMessage() {
        XCTAssertEqual(p2pSnippet(text: "hello there", kind: nil, name: nil), "hello there")
        XCTAssertEqual(p2pSnippet(text: "", kind: .image, name: "photo.jpg"), "Photo")
        XCTAssertEqual(p2pSnippet(text: "", kind: .video, name: "clip.mov"), "Video")
        XCTAssertEqual(p2pSnippet(text: "", kind: .audio, name: "note.opus"), "note.opus")
        XCTAssertEqual(p2pSnippet(text: "", kind: .file, name: "doc.pdf"), "doc.pdf")
    }

    /// The snippet is cut (the web's MAX_SNIPPET_CHARS).
    func testTheSnippetIsCut() {
        let long = String(repeating: "a", count: 500)
        XCTAssertEqual(p2pSnippet(text: long, kind: nil, name: nil).count,
                       Cha7Protocol.maxSnippetChars)
    }

    /// The lines the chat shows when the P2P chat ended (the web's own).
    func testTheLinesAfterAP2PChat() {
        XCTAssertEqual(p2pNoteLine(.ended, name: "Ann"), "P2P chat ended.")
        XCTAssertEqual(p2pNoteLine(.declined, name: "Ann"), "Ann declined the P2P chat.")
        XCTAssertEqual(p2pNoteLine(.noanswer, name: "Ann"), "Ann didn't join the P2P chat.")
        XCTAssertEqual(p2pNoteLine(.nosend, name: "Ann"),
                       "Couldn't start the P2P chat. Check your connection.")
    }

    /// The id of a message is base64url of exactly 22 characters.
    func testTheIdOfAMessage() {
        XCTAssertTrue(p2pValidId("abcdefghijklmnopqrstuv"))
        XCTAssertFalse(p2pValidId("short"))
        XCTAssertFalse(p2pValidId("abcdefghijklmnopqrstuvw"))
        XCTAssertFalse(p2pValidId("abcdefghijklmnopqrstu+"))
    }
}
