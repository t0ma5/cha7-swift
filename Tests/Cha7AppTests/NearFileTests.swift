// Nearby: a file over the data channel, checked with two chats on this Mac.
//
// The same handshake as NearwireTests (the codes go back and forth, the two
// find each other over the local network), and then a file: the header goes
// out as a frame of text, the bytes go out in 16 KB binary frames, and the
// other side puts them back together.

import XCTest
import Cha7Core
@testable import Cha7App

final class NearFileTests: XCTestCase {
    /// The two accounts of the chat, and the key they share.
    private func pair() throws -> (Identity, Identity, Data) {
        let mine = try Identity(seed: Data((0..<32).map { UInt8($0) }))
        let theirs = try Identity(seed: Data((0..<32).map { UInt8(255 - $0) }))
        let key = nearKey(mySecret: mine.x25519Secret!, theirEdPub: theirs.publicKey)!
        return (mine, theirs, key)
    }

    /// A file goes out and comes back, byte for byte.
    @MainActor
    func testAFileGoesAndArrivesWhole() async throws {
        let (mine, theirs, key) = try pair()
        let caller = NearChat(peer: theirs.publicKeyB64, peerName: "Ana", key: key, myPub: mine.publicKeyB64)
        let answerer = NearChat(peer: mine.publicKeyB64, peerName: "Beto", key: key, myPub: theirs.publicKeyB64)

        // The two find each other, as in NearwireTests.
        let offer = await caller.myOfferText()
        XCTAssertNotNil(offer, "the code is made")
        let answer = try await answerer.takeOffer(offer!)
        try await caller.takeAnswer(answer)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, caller.state != .open || answerer.state != .open {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.state, .open, "the chat opens")
        XCTAssertEqual(answerer.state, .open, "the chat opens on both sides")

        // The file that goes: big enough to need more than one frame.
        let bytes = Data((0..<100_000).map { UInt8($0 % 251) })
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cha7-near-test-\(UUID().uuidString).bin")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        await caller.sendFile(url)

        // The other side puts it back together.
        let until = Date().addingTimeInterval(20)
        while Date() < until, answerer.messages.first?.file?.bytes == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let file = answerer.messages.first?.file
        XCTAssertNotNil(file, "the file arrives")
        XCTAssertEqual(file?.kind, .file)
        XCTAssertEqual(file?.mime, Cha7Protocol.fileMime)
        XCTAssertEqual(file?.name, url.lastPathComponent, "the name comes as it was cleaned")
        XCTAssertEqual(file?.size, bytes.count)
        XCTAssertEqual(file?.failed, false, "the transfer did not break off")
        XCTAssertEqual(file?.bytes, bytes, "the bytes are the ones that were sent")

        // And the other side is told the whole file arrived.
        let mark = Date().addingTimeInterval(10)
        while Date() < mark, !(caller.messages.first?.delivered ?? false) {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(caller.messages.first?.delivered, true, "the arrival is known")
    }
}
