// The model gaps: the rules the app layer now leans on.
//
// Three things are pinned here, because a wrong answer in each of them costs
// something the user can see:
//
//  * what an HTTP status means (the web client own sentences, and which of
//    them are worth retrying - a 401 is not one of them);
//  * the state a chat carries besides its messages (the pinned message and
//    the "marked as unread" dot), and the badge they add up to;
//  * the search over the whole stored history, and the delete that takes a
//    message off this device.

import Foundation
import XCTest
@testable import Cha7Core

final class ModelGapsTests: XCTestCase {
    private var files: [URL] = []
    private let now: Double = 1_700_000_000_000

    override func tearDown() {
        for url in files {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
        }
        files.removeAll()
    }

    private func fileStore() throws -> Store {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cha7-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("gaps-\(UUID().uuidString).sqlite")
        files.append(url)
        return try Store(path: url.path)
    }

    // ---------- the statuses ----------

    /// The web client own words, and the retry half of the rule: only a 5xx
    /// (and the two the web names) is worth trying again.
    func testTheStatusesAreTheWebClients() throws {
        XCTAssertEqual(SendError.statusError(403).message,
                       "Your membership was not accepted. Restore your backup or ask for a new invite.")
        XCTAssertEqual(SendError.statusError(413).message,
                       "Too big for the server. Send a smaller photo or a shorter recording.")
        XCTAssertEqual(SendError.statusError(400).message,
                       "The server refused this message. Check that this device's date and time are right, then send it again.")
        XCTAssertEqual(SendError.statusError(429).message,
                       "Sending too fast. It goes out by itself in a moment.")
        XCTAssertEqual(SendError.statusError(410).message,
                       "Their key changed. It goes out by itself in a moment.")
        XCTAssertEqual(SendError.statusError(507).message,
                       "Their inbox is full: 1,000 of your messages are waiting for them to open cha7. It goes out by itself once they do.")
        XCTAssertEqual(SendError.statusError(503).message,
                       "The server is busy or reached its daily limit. It goes out by itself later.")
        // Everything else is the default: "Send failed (n).".
        XCTAssertEqual(SendError.statusError(401).message, "Send failed (401).")
        XCTAssertEqual(SendError.statusError(404).message, "Send failed (404).")
        // The retry half: 500 up, and the two the web names.
        XCTAssertFalse(SendError.statusError(401).retry, "a wrong clock does not go away by itself")
        XCTAssertFalse(SendError.statusError(400).retry)
        XCTAssertFalse(SendError.statusError(403).retry)
        XCTAssertFalse(SendError.statusError(413).retry)
        XCTAssertTrue(SendError.statusError(429).retry)
        XCTAssertTrue(SendError.statusError(410).retry)
        XCTAssertTrue(SendError.statusError(503).retry)
        XCTAssertTrue(SendError.statusError(507).retry)
        XCTAssertTrue(SendError.statusError(500).retry)
        XCTAssertFalse(SendError.statusError(409).retry)
        // The status is in every answer, and the outcome is the web one.
        for status in [400, 401, 403, 409, 410, 413, 429, 500, 507] {
            XCTAssertEqual(SendError.outcome(status)?.status, status)
        }
        XCTAssertNil(SendError.outcome(202))
    }

    // ---------- the state of a chat ----------

    /// The pinned message and the "marked as unread" dot live in the chat own
    /// kv row, and the badge counts the dot.
    func testTheChatStateAndTheBadge() throws {
        let store = try fileStore()
        try store.save(Contact(pub: "peerA", name: "Ann", status: .accepted, added: now, lastTs: now))
        XCTAssertNil(store.pinnedMessageId(peer: "peerA"))
        XCTAssertFalse(store.isMarkedUnread(peer: "peerA"))
        try store.setChatState("peerA", [("pinMsg", .string("m1")), ("pinMsgAt", .number(42))])
        XCTAssertEqual(store.pinnedMessageId(peer: "peerA"), "m1")
        XCTAssertEqual(store.pinnedMessageAt(peer: "peerA"), 42)
        // Another field of the same row is kept.
        try store.setChatState("peerA", [("marked", .bool(true))])
        XCTAssertEqual(store.pinnedMessageId(peer: "peerA"), "m1")
        XCTAssertTrue(store.isMarkedUnread(peer: "peerA"))
        // The dot counts as one in the badge, with no unread message of its
        // own (the web unreadTotal).
        XCTAssertEqual(try store.unreadTotal(), 1)
        // A chat with unread messages of its own counts those, and not the dot
        // a second time.
        try store.save(Contact(pub: "peerB", name: "Bo", status: .accepted, added: now, lastTs: now, unread: 3))
        try store.setChatState("peerB", [("marked", .bool(true))])
        XCTAssertEqual(try store.unreadTotal(), 4)
        // A muted chat does not nag: neither its messages nor its dot.
        try store.save(Contact(pub: "peerC", name: "Cy", status: .accepted, added: now, lastTs: now, muted: true))
        try store.setChatState("peerC", [("marked", .bool(true))])
        XCTAssertEqual(try store.unreadTotal(), 4)
        // Nor does a blocked one.
        try store.save(Contact(pub: "peerD", name: "Di", status: .blocked, added: now, lastTs: now, unread: 2))
        XCTAssertEqual(try store.unreadTotal(), 4)
        // Taking the dot away takes the count with it.
        try store.setChatState("peerA", [("marked", .bool(false))])
        XCTAssertEqual(try store.unreadTotal(), 3)
    }

    // ---------- the search over the whole history ----------

    /// The search finds what the loaded page does not, and in the order the
    /// chat has (oldest first).
    func testTheSearchOverTheWholeHistory() throws {
        let store = try fileStore()
        for i in 0 ..< 600 {
            let text = i == 599 ? "the needle is here" : "nothing to see"
            try store.save(Message(peer: "peerA", id: "m\(i)", out: false, ts: now + Double(i),
                                   status: .received, type: "text", kind: .text, text: text))
        }
        // The loaded page is the newest 200; the hit is in it.
        let page = try store.listMessages(peer: "peerA", limit: 200)
        XCTAssertEqual(page.count, 200)
        XCTAssertTrue(page.contains { $0.id == "m599" })
        // The whole history is searched, not the page.
        let hits = try store.searchMessages(peer: "peerA", query: "needle")
        XCTAssertEqual(hits, ["m599"])
        // A deleted message and a view-once one are never found.
        try store.save(Message(peer: "peerB", id: "d1", out: false, ts: now, status: .received,
                               type: "text", kind: .text, text: "needle", deleted: true))
        try store.save(Message(peer: "peerB", id: "o1", out: false, ts: now, status: .received,
                               type: "text", kind: .text, text: "needle", once: OnceInfo(st: .closed, k: .text)))
        XCTAssertTrue(try store.searchMessages(peer: "peerB", query: "needle").isEmpty)
        // The words are found in the text as it is read, too (the markers are
        // taken out before the search).
        try store.save(Message(peer: "peerC", id: "f1", out: false, ts: now, status: .received,
                               type: "text", kind: .text, text: "a *big* deal"))
        XCTAssertEqual(try store.searchMessages(peer: "peerC", query: "big deal"), ["f1"])
        // An empty search finds nothing.
        XCTAssertTrue(try store.searchMessages(peer: "peerC", query: "  ").isEmpty)
    }

    // ---------- deleting one message ----------

    /// A message deleted on this device is gone from the row, and the rest
    /// of the chat is untouched.
    func testDeletingOneMessage() throws {
        let store = try fileStore()
        try store.save(Message(peer: "peerA", id: "m1", out: false, ts: now, status: .received,
                               type: "text", kind: .text, text: "one"))
        try store.save(Message(peer: "peerA", id: "m2", out: false, ts: now + 1, status: .received,
                               type: "text", kind: .text, text: "two"))
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 2)
        _ = try store.deleteMessage(peer: "peerA", id: "m1")
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 1)
        XCTAssertNil(try store.message(peer: "peerA", id: "m1"))
        XCTAssertNotNil(try store.message(peer: "peerA", id: "m2"))
    }

    // ---------- the local name of a contact ----------

    /// The alias is cleaned like a name, but it may be 64 characters long.
    func testTheAliasIsCleanedAndCappedAt64() {
        XCTAssertEqual(Names.cleanName("  Ann\u{202E}  B  ", max: 64), "Ann B")
        XCTAssertEqual(Names.cleanName(String(repeating: "x", count: 100), max: 64).count, 64)
        // A name that travels is still capped at 32.
        XCTAssertEqual(Names.cleanName(String(repeating: "x", count: 100)).count, 32)
    }
}
