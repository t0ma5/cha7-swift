// The frames of a P2P chat that carry a file: the header, the frame that
// goes out, and the file that comes in.
//
// The port of the web client's `web/src/lib/p2pwire.ts`: the file kinds,
// `fileHead` (the strict check of a header, with the name cleaned), the
// `file` case of `encodeFrame` and `parseFrame`, and the `FileAssembler`
// that puts the received bytes together.

import XCTest
@testable import Cha7Core

final class P2PWireTests: XCTestCase {
    /// A message id of the protocol's form (22 base64url characters).
    private let id = String(repeating: "a", count: 22)
    /// Another one, for the reply.
    private let other = String(repeating: "b", count: 22)

    // MARK: - The header

    /// A header of an image is good, and its name comes back cleaned.
    func testHeadOfAnImage() {
        guard let head = p2pFileHead(object([
            ("id", .string(id)),
            ("kind", .string("image")),
            ("mime", .string("image/jpeg")),
            ("size", .number(12_345)),
            ("name", .string("a/b/photo.jpg")),
            ("w", .number(800)),
            ("h", .number(600)),
        ])) else {
            XCTFail("a header of an image is good")
            return
        }
        XCTAssertEqual(head.id, id)
        XCTAssertEqual(head.kind, .image)
        XCTAssertEqual(head.mime, "image/jpeg")
        XCTAssertEqual(head.size, 12_345)
        XCTAssertEqual(head.name, "photo.jpg", "the name is cleaned")
        XCTAssertEqual(head.w, 800)
        XCTAssertEqual(head.h, 600)
        XCTAssertNil(head.dur)
        XCTAssertNil(head.wave)
        XCTAssertNil(head.re)
    }

    /// The name of a header is cleaned the same way everywhere.
    func testTheNameIsCleaned() {
        XCTAssertEqual(cleanedName("photo.jpg"), "photo.jpg")
        XCTAssertEqual(cleanedName("/etc/passwd"), "passwd")
        XCTAssertEqual(cleanedName("..\\..\\secret.txt"), "secret.txt")
        XCTAssertEqual(cleanedName("  spaced.txt  "), "spaced.txt")
    }

    /// A type that does not belong to the kind is refused.
    func testMimeOfTheWrongKind() {
        XCTAssertNil(head(kind: "image", mime: "audio/mpeg"))
        XCTAssertNil(head(kind: "audio", mime: "image/png"))
        XCTAssertNil(head(kind: "video", mime: "image/png"))
        // A file is only ever the one type that is never shown.
        XCTAssertNil(head(kind: "file", mime: "image/png"))
        XCTAssertNotNil(head(kind: "file", mime: Cha7Protocol.fileMime))
    }

    /// The size is one byte or more, and never over the limit.
    func testSizeLimits() {
        XCTAssertNil(head(size: 0))
        XCTAssertNil(head(size: -1))
        XCTAssertNil(head(size: Double(p2pMaxFileBytes) + 1))
        XCTAssertNotNil(head(size: Double(p2pMaxFileBytes)))
        XCTAssertNotNil(head(size: 1))
    }

    /// A header without a name is refused, and so is one with a huge name.
    func testTheName() {
        XCTAssertNil(head(name: nil))
        XCTAssertNil(head(name: String(repeating: "a", count: 1001)))
        XCTAssertNotNil(head(name: String(repeating: "a", count: 1000)))
    }

    /// The id is the protocol's form, and the reply is another one.
    func testTheId() {
        XCTAssertNil(head(id: "short"))
        XCTAssertNil(head(id: String(repeating: "a", count: 21)))
        XCTAssertNotNil(head(id: String(repeating: "a", count: 22)))
    }

    /// A video says its size on screen, within what the app encodes.
    func testAVideoSaysItsSize() {
        XCTAssertNil(head(kind: "video", mime: "video/mp4", w: nil, h: 720))
        XCTAssertNil(head(kind: "video", mime: "video/mp4", w: 1280, h: nil))
        XCTAssertNil(head(kind: "video", mime: "video/mp4", w: 1, h: 720), "too small")
        XCTAssertNil(head(kind: "video", mime: "video/mp4", w: 1921, h: 720), "too big")
        XCTAssertNotNil(head(kind: "video", mime: "video/mp4", w: 1280, h: 720))
    }

    /// The size in px belongs to an image or a video only.
    func testTheSizeInPx() {
        XCTAssertNil(head(kind: "file", mime: Cha7Protocol.fileMime, w: 100))
        XCTAssertNil(head(kind: "audio", mime: "audio/mpeg", w: 100))
        XCTAssertNil(head(kind: "image", mime: "image/png", w: 0))
        XCTAssertNil(head(kind: "image", mime: "image/png", w: 20_001))
        XCTAssertNotNil(head(kind: "image", mime: "image/png", w: 20_000))
    }

    /// The length belongs to an audio or a video only.
    func testTheLength() {
        XCTAssertNil(head(kind: "image", mime: "image/png", dur: 10))
        XCTAssertNil(head(kind: "file", mime: Cha7Protocol.fileMime, dur: 10))
        XCTAssertNil(head(kind: "audio", mime: "audio/mpeg", dur: -1))
        XCTAssertNil(head(kind: "audio", mime: "audio/mpeg", dur: 24 * 3600 + 1))
        XCTAssertNotNil(head(kind: "audio", mime: "audio/mpeg", dur: 0))
        XCTAssertNotNil(head(kind: "audio", mime: "audio/mpeg", dur: 24 * 3600))
    }

    /// The waveform belongs to an audio only, and it is one of the protocol's.
    func testTheWaveform() {
        let wave = String(repeating: "u", count: 48)
        XCTAssertNil(head(kind: "image", mime: "image/png", wave: wave))
        XCTAssertNil(head(kind: "audio", mime: "audio/mpeg", wave: "short"))
        XCTAssertNotNil(head(kind: "audio", mime: "audio/mpeg", wave: wave))
    }

    /// The reply is another message, not this one.
    func testTheReply() {
        XCTAssertNil(head(re: id), "a message can not reply to itself")
        XCTAssertNil(head(re: "nope"))
        XCTAssertNotNil(head(re: other))
    }

    // MARK: - The frame

    /// The frame goes out and comes back the same.
    func testFrameRoundTrip() {
        let head = P2pFileHead(id: id, kind: .image, mime: "image/jpeg", size: 12_345,
                               name: "photo.jpg", w: 800, h: 600)
        guard let text = p2pEncodeFrame(.file(head)) else {
            XCTFail("the frame of a file goes out")
            return
        }
        XCTAssertEqual(text, "{\"t\":\"file\",\"id\":\"\(id)\",\"kind\":\"image\","
                       + "\"mime\":\"image/jpeg\",\"size\":12345,\"name\":\"photo.jpg\","
                       + "\"w\":800,\"h\":600}")
        guard let frame = p2pParseFrame(text) else {
            XCTFail("the frame of a file comes back")
            return
        }
        guard case .file(let back) = frame else {
            XCTFail("the frame is a file")
            return
        }
        XCTAssertEqual(back, head)
    }

    /// The name that goes out is the cleaned one.
    func testTheFrameCleansTheName() {
        let head = P2pFileHead(id: id, kind: .file, mime: Cha7Protocol.fileMime, size: 10,
                               name: "/tmp/some file.txt")
        guard let text = p2pEncodeFrame(.file(head)) else {
            XCTFail("the frame of a file goes out")
            return
        }
        XCTAssertTrue(text.contains("\"name\":\"some file.txt\""), text)
    }

    /// A header that is not good does not go out.
    func testABadHeaderDoesNotGoOut() {
        let bad = P2pFileHead(id: id, kind: .image, mime: "audio/mpeg", size: 10, name: "x.jpg")
        XCTAssertNil(p2pEncodeFrame(.file(bad)))
        let tooBig = P2pFileHead(id: id, kind: .file, mime: Cha7Protocol.fileMime,
                                 size: p2pMaxFileBytes + 1, name: "x.bin")
        XCTAssertNil(p2pEncodeFrame(.file(tooBig)))
    }

    /// A frame that arrives with something off is not read.
    func testABadFrameIsNotRead() {
        XCTAssertNil(p2pParseFrame("{\"t\":\"file\",\"id\":\"\(id)\",\"kind\":\"image\","
                        + "\"mime\":\"image/jpeg\",\"size\":10}"))
        XCTAssertNil(p2pParseFrame("not json"))
        XCTAssertNil(p2pParseFrame("[]"))
    }

    // MARK: - The file that comes in

    /// The bytes fill the file in order, and the last one closes it.
    func testTheFileIsPutTogether() {
        let head = P2pFileHead(id: id, kind: .file, mime: Cha7Protocol.fileMime, size: 10, name: "x.bin")
        guard let asm = P2pFileAssembler(head: head) else {
            XCTFail("the file can be held")
            return
        }
        XCTAssertEqual(asm.add(Data([1, 2, 3, 4, 5])), .more)
        XCTAssertEqual(asm.got, 5)
        XCTAssertEqual(asm.add(Data([6, 7, 8, 9, 10])), .done)
        XCTAssertEqual(asm.got, 10)
        XCTAssertEqual(Array(asm.data), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    }

    /// A chunk that is empty, too big, or past the announced size is bad.
    func testABadChunk() {
        let head = P2pFileHead(id: id, kind: .file, mime: Cha7Protocol.fileMime, size: 10, name: "x.bin")
        guard let asm = P2pFileAssembler(head: head) else {
            XCTFail("the file can be held")
            return
        }
        XCTAssertEqual(asm.add(Data()), .bad, "an empty chunk")
        XCTAssertEqual(asm.add(Data(repeating: 7, count: p2pChunkBytes + 1)), .bad, "a chunk over 16 KB")
        XCTAssertEqual(asm.add(Data(repeating: 7, count: 11)), .bad, "more than was announced")
        XCTAssertEqual(asm.got, 0, "a bad chunk is not kept")
    }

    /// A chunk of exactly 16 KB is a good one.
    func testAChunkOfSixteenKB() {
        let head = P2pFileHead(id: id, kind: .file, mime: Cha7Protocol.fileMime,
                               size: p2pChunkBytes, name: "x.bin")
        guard let asm = P2pFileAssembler(head: head) else {
            XCTFail("the file can be held")
            return
        }
        XCTAssertEqual(asm.add(Data(repeating: 7, count: p2pChunkBytes)), .done)
    }

    /// The limits are the ones of the web.
    func testTheLimits() {
        XCTAssertEqual(p2pMaxFileBytes, 25 * 1024 * 1024)
        XCTAssertEqual(p2pChunkBytes, 16 * 1024)
    }

    // MARK: - The helpers

    /// The object a header is read from.
    private func object(_ kv: [(key: String, value: JSONValue)]) -> JSONValue {
        .object(kv)
    }

    /// A header, with everything right but what the test says.
    private func head(id: String? = nil, kind: String = "image", mime: String = "image/jpeg",
                      size: Double = 1_000, name: String? = "photo.jpg", w: Double? = nil,
                      h: Double? = nil, dur: Double? = nil, wave: String? = nil,
                      re: String? = nil) -> P2pFileHead? {
        var kv: [(key: String, value: JSONValue)] = []
        kv.append(("id", .string(id ?? self.id)))
        kv.append(("kind", .string(kind)))
        kv.append(("mime", .string(mime)))
        kv.append(("size", .number(size)))
        if let name { kv.append(("name", .string(name))) }
        if let w { kv.append(("w", .number(w))) }
        if let h { kv.append(("h", .number(h))) }
        if let dur { kv.append(("dur", .number(dur))) }
        if let wave { kv.append(("wave", .string(wave))) }
        if let re { kv.append(("re", .string(re))) }
        return p2pFileHead(object(kv))
    }

    /// The name of a header, cleaned.
    private func cleanedName(_ raw: String) -> String? {
        head(name: raw)?.name
    }
}
