// The export of a group chat: the names of its members and its lines about
// itself (the web's `GroupNames` in `lib/export.ts`).

import XCTest
@testable import Cha7Core

final class GroupExportTests: XCTestCase {
    private static let gid = "aaaaaaaaaaaaaaaaaaaaaa"
    private static let alice = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    private static let bob = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

    /// The names a group's export uses: Alice and Bob by their keys.
    private var names: ChatExportNames {
        let names = [Self.alice: "Alice", Self.bob: "Bob"]
        return ChatExportNames(
            member: { names[$0] ?? Groups.shortKey($0) },
            sys: { line in Groups.sysText(line, nameOf: { names[$0] ?? Groups.shortKey($0) }, me: Self.alice) })
    }

    /// A message of a member, with the row the store keeps.
    private func message(_ id: String, _ from: String?, _ text: String, ts: Double = 1000) -> Message {
        Message(peer: Self.gid, id: id, out: from == nil, sender: from, ts: ts, status: .received, text: text)
    }

    /// The text export says it is a group chat, and says who wrote each
    /// message.
    func testTheTextExportSaysItIsAGroup() {
        let rows = [message("m1", Self.alice, "hola"), message("m2", nil, "buenas")]
        let text = ChatExport.text(rows, peerName: "Familia", myName: "Yo", names: names)
        XCTAssertTrue(text.hasPrefix("cha7 group chat Familia"), text)
        XCTAssertTrue(text.contains("] Alice: hola"), text)
        XCTAssertTrue(text.contains("] Yo: buenas"), text)
    }

    /// A 1:1 chat is still a 1:1 chat: its first line says who it is with.
    func testAOneToOneChatIsStillAOneToOneChat() {
        let rows = [Message(peer: Self.alice, id: "m1", out: false, ts: 1000, status: .received, text: "hola")]
        let text = ChatExport.text(rows, peerName: "Alice", myName: "Yo")
        XCTAssertTrue(text.hasPrefix("cha7 chat with Alice"), text)
    }

    /// A line about the group itself is a line of its own: nobody wrote it.
    func testTheLinesOfTheGroupAreLinesOfTheirOwn() {
        var line = message("sys1", nil, "")
        line.sys = .join(who: Self.bob)
        let rows = [message("m1", Self.alice, "hola"), line]
        let text = ChatExport.text(rows, peerName: "Familia", myName: "Yo", names: names)
        XCTAssertTrue(text.contains("] * Bob joined"), text)
    }

    /// The reactions of the other members are exported with their names.
    func testTheReactionsOfTheMembersAreExported() {
        var m = message("m1", Self.alice, "hola")
        m.reacts = [Self.bob: "\u{1F44D}"]
        let text = ChatExport.text([m], peerName: "Familia", myName: "Yo", names: names)
        XCTAssertTrue(text.contains("(reactions: Bob \u{1F44D})"), text)
    }

    /// The JSON export says the chat is a group, who wrote each message and
    /// who reacted.
    func testTheJsonExportSaysItIsAGroup() {
        var m = message("m1", Self.alice, "hola")
        m.reacts = [Self.bob: "\u{1F44D}"]
        let json = ChatExport.json([m], peerName: "Familia", myName: "Yo", names: names)
        XCTAssertTrue(json.contains("\"group\": \"Familia\""), json)
        XCTAssertTrue(json.contains("\"sender\": \"Alice\""), json)
        XCTAssertTrue(json.contains("\"Bob\": \"\u{1F44D}\""), json)
    }
}