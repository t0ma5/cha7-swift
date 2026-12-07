// The ID3 tags of an mp3: the rules of the web's `stripId3` (`lib/media.ts`).
//
// The vectors in Id3Vectors.json are the web's own answers: the file
// macos/scripts/id3-parity/main.swift runs the web's own stripId3 inside
// node and compares it with this port, case by case. The JSON is what that
// comparison froze.

import XCTest
@testable import Cha7Core

final class Id3Tests: XCTestCase {
    /// One case: the type of the file, its bytes, and what the web did with
    /// them.
    private struct Vector: Decodable {
        let mime: String
        let bytes: String
        let answer: String
    }

    /// The frozen vectors, next to this file.
    private static let vectors: [Vector] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Id3Vectors.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let out = try? JSONDecoder().decode([Vector].self, from: data) else {
            fatalError("Id3Vectors.json can not be read")
        }
        return out
    }()

    /// The bytes, in hex.
    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// The bytes, from hex.
    private func unhex(_ text: String) -> Data {
        var out = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
            if let byte = UInt8(text[index..<next], radix: 16) { out.append(byte) }
            index = next
        }
        return out
    }

    /// Every vector gives the same answer the web gives.
    func testTheVectorsAreTheWebsOwn() {
        XCTAssertFalse(Self.vectors.isEmpty, "the vectors were not read")
        var checked = 0
        for v in Self.vectors {
            XCTAssertEqual(hex(Id3.strip(unhex(v.bytes), mime: v.mime)), v.answer, v.mime)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 300, "the corpus is too small to be the web's")
    }

    /// The list of the app's audio types is the protocol's own.
    func testTheListIsTheProtocols() {
        XCTAssertEqual(Set(Id3.audioMimes), Set(Cha7Protocol.audioMimes))
    }

    /// The type is normalized the way the web normalizes it.
    func testTheType() {
        XCTAssertEqual(Id3.normalizeAudioMime("audio/mpeg"), "audio/mpeg")
        XCTAssertEqual(Id3.normalizeAudioMime("audio/mp3"), "audio/mpeg")
        XCTAssertEqual(Id3.normalizeAudioMime("audio/m4a"), "audio/x-m4a")
        XCTAssertEqual(Id3.normalizeAudioMime("audio/webm;codecs=opus"), "audio/webm")
        XCTAssertNil(Id3.normalizeAudioMime("video/mp4"))
        XCTAssertNil(Id3.normalizeAudioMime(""))
    }

    /// An mp3 loses its tags; another format does not.
    func testTheTags() {
        // An ID3v2 block of ten bytes and an ID3v1 block at the end.
        var bytes = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0a])
        bytes.append(contentsOf: [UInt8](repeating: 0x41, count: 10))
        bytes.append(contentsOf: [UInt8](repeating: 0x42, count: 10))
        var tag = Data([0x54, 0x41, 0x47])
        tag.append(contentsOf: [UInt8](repeating: 0x20, count: 125))
        bytes.append(tag)
        let stripped = Id3.strip(bytes, mime: "audio/mpeg")
        XCTAssertEqual(stripped.count, 10, "the ID3v1 block and the ID3v2 block go")
        XCTAssertEqual(stripped, Data([UInt8](repeating: 0x42, count: 10)),
                       "the ID3v1 block is out, and the ID3v2 block with it")
        // Another format comes back as it was.
        XCTAssertEqual(Id3.strip(bytes, mime: "audio/x-m4a"), bytes)
    }

    /// A file whose header says more than it has ends up empty: the web does
    /// the same (the block covers the whole file).
    func testAHeaderThatLies() {
        var bytes = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x7f, 0x7f, 0x7f, 0x7f])
        bytes.append(contentsOf: [UInt8](repeating: 0x41, count: 10))
        XCTAssertEqual(Id3.strip(bytes, mime: "audio/mpeg").count, 0)
    }
}
