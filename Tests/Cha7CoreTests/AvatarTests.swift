// The profile photo: the check on its bytes (shared/src/avatar.ts) and the
// payload that carries them (shared/src/payload.ts).

import XCTest
@testable import Cha7Core

final class AvatarTests: XCTestCase {
    private let now: Double = 1_700_000_000_000

    /// The bytes as they travel: base64url.
    private func b64(_ bytes: [UInt8]) -> String { Base64URL.encode(Data(bytes)) }

    /// A still WebP (lossy, VP8) of the given size: the first thirty bytes
    /// are all the check reads.
    private func webp(_ w: Int = 64, _ h: Int = 64) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 32)
        let riff = Array("RIFF".utf8), webp = Array("WEBP".utf8), vp8 = Array("VP8 ".utf8)
        for i in 0..<4 { b[i] = riff[i]; b[8 + i] = webp[i]; b[12 + i] = vp8[i] }
        b[23] = 0x9d; b[24] = 0x01; b[25] = 0x2a          // a key frame
        b[26] = UInt8(w & 0xff); b[27] = UInt8((w >> 8) & 0xff)
        b[28] = UInt8(h & 0xff); b[29] = UInt8((h >> 8) & 0xff)
        return b
    }

    /// An extended WebP (VP8X): the canvas is twenty-four bits per side, and
    /// bit 1 of the flags says it moves.
    private func webpX(_ w: Int, _ h: Int, animated: Bool) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 32)
        let riff = Array("RIFF".utf8), webp = Array("WEBP".utf8), vp8x = Array("VP8X".utf8)
        for i in 0..<4 { b[i] = riff[i]; b[8 + i] = webp[i]; b[12 + i] = vp8x[i] }
        if animated { b[20] = 0x02 }
        b[24] = UInt8((w - 1) & 0xff); b[25] = UInt8(((w - 1) >> 8) & 0xff); b[26] = UInt8(((w - 1) >> 16) & 0xff)
        b[27] = UInt8((h - 1) & 0xff); b[28] = UInt8(((h - 1) >> 8) & 0xff); b[29] = UInt8(((h - 1) >> 16) & 0xff)
        return b
    }

    /// A JPEG of the given size: the frame header is all the check reads.
    private func jpeg(_ w: Int = 64, _ h: Int = 64) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 16)
        b[0] = 0xff; b[1] = 0xd8; b[2] = 0xff; b[3] = 0xc0   // SOI, then SOF0
        b[4] = 0x00; b[5] = 0x11                            // the length
        b[6] = 0x08                                        // the precision
        b[7] = UInt8((h >> 8) & 0xff); b[8] = UInt8(h & 0xff)
        b[9] = UInt8((w >> 8) & 0xff); b[10] = UInt8(w & 0xff)
        return b
    }

    // ---------- the bytes ----------

    /// A still WebP and a JPEG are photos; the bytes say which, never a name.
    func testTheBytesSayWhatThePhotoIs() {
        let w = Avatar.info(webp())
        XCTAssertEqual(w?.mime, "image/webp")
        XCTAssertEqual(w?.w, 64)
        XCTAssertEqual(w?.h, 64)
        let j = Avatar.info(jpeg())
        XCTAssertEqual(j?.mime, "image/jpeg")
        XCTAssertEqual(j?.w, 64)
        XCTAssertEqual(j?.h, 64)
    }

    /// A photo that moves is not a photo: a still one only.
    func testAMovingWebPIsNotAPhoto() {
        XCTAssertNil(Avatar.info(webpX(64, 64, animated: true)))
        XCTAssertNotNil(Avatar.info(webpX(64, 64, animated: false)), "a still one is fine")
    }

    /// A tiny file must not unpack into a huge picture.
    func testAPhotoThatIsTooBigIsNotAPhoto() {
        XCTAssertNil(Avatar.info(webp(600, 600)), "a side over 512 is refused")
        XCTAssertNil(Avatar.info(jpeg(600, 600)))
        XCTAssertNotNil(Avatar.info(webp(512, 512)), "512 on a side is the limit")
    }

    /// Anything that is not a photo is refused: a PNG, junk, nothing.
    func testJunkIsNotAPhoto() {
        XCTAssertNil(Avatar.info([]))
        XCTAssertNil(Avatar.info([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
        XCTAssertNil(Avatar.info(Array(webp().prefix(20))), "a WebP shorter than its header")
    }

    /// The form it travels in: base64url, checked the same way.
    func testTheBase64FormIsChecked() {
        XCTAssertTrue(Avatar.isAvatar(b64(webp())))
        XCTAssertTrue(Avatar.isAvatar(b64(jpeg())))
        XCTAssertFalse(Avatar.isAvatar(""))
        XCTAssertFalse(Avatar.isAvatar("not base64!"))
        XCTAssertFalse(Avatar.isAvatar(b64([0x01, 0x02, 0x03])))
    }

    // ---------- the payload ----------

    /// The payload is read: `t` is `avatar`, `at` is when, `img` is the photo.
    func testThePayloadIsRead() {
        let decoded = Payload.decode(json: #"{"t":"avatar","at":123,"img":""}"#)
        XCTAssertEqual(decoded.payload, .avatar(.init(at: 123, img: "")))
        XCTAssertFalse(decoded.unknownType, "a photo is a type this app knows")
        XCTAssertTrue(Payload.knownTypes.contains("avatar"))
    }

    /// The wire form is byte-exact: three fields, in this order.
    func testTheWireForm() {
        XCTAssertEqual(Payload.avatar(.init(at: 7, img: "x")).jsonString(),
                       #"{"t":"avatar","at":7,"img":"x"}"#)
    }

    /// An empty photo is the photo removed; a picture that is not a photo is
    /// refused outright.
    func testThePhotoMustBeAPhotoOrNothing() {
        let good = b64(webp())
        XCTAssertEqual(Payload.decode(json: #"{"t":"avatar","at":1,"img":"\#(good)"}"#).payload,
                       .avatar(.init(at: 1, img: good)))
        XCTAssertNil(Payload.decode(json: #"{"t":"avatar","at":1,"img":"AAAA"}"#).payload)
        XCTAssertNil(Payload.decode(json: #"{"t":"avatar","at":1,"img":123}"#).payload)
        XCTAssertNil(Payload.decode(json: #"{"t":"avatar","at":1}"#).payload)
    }

    /// `at` is the sender's clock: a whole number of milliseconds, not zero.
    func testTheTimeMustBeAWholeNumberInThePast() {
        for at in ["0", "-1", "1.5", "null"] {
            XCTAssertNil(Payload.decode(json: #"{"t":"avatar","at":\#(at),"img":""}"#).payload,
                         "at = \(at) is not a time")
        }
        XCTAssertNotNil(Payload.decode(json: #"{"t":"avatar","at":1,"img":""}"#).payload)
    }

    // ---------- what it becomes ----------

    /// A photo is never a message: no row, no receipt, no pop-up. It is kept
    /// on the chat's row, the way the web keeps it on the contact's row.
    func testThePhotoIsNotAMessage() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: "ann", name: "Ann", status: .accepted, added: now))
        let img = b64(webp())
        let taken = await store.store([
            Incoming(id: "av1", from: "ann", ts: now - 1000, at: now - 999,
                     payload: .avatar(.init(at: 1000, img: img)))
        ], now: now)
        XCTAssertEqual(taken, [.done], "a photo is acked: it does not stay on the server")
        XCTAssertEqual(try store.messageCount(peer: "ann"), 0, "a photo is never a message")
        let state = store.chatState("ann")
        XCTAssertEqual(state["avImg"]?.stringValue, img)
        XCTAssertEqual(state["avAt"]?.numberValue, 1000)
    }

    /// The newest change wins: a photo that is older than the one here is
    /// ignored, even when it arrives later.
    func testTheNewestPhotoWins() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: "ann", name: "Ann", status: .accepted, added: now))
        let old = b64(webp(32, 32))
        let new = b64(webp(64, 64))
        _ = await store.store([
            Incoming(id: "av1", from: "ann", ts: now - 1000, at: now - 999,
                     payload: .avatar(.init(at: 2000, img: new)))
        ], now: now)
        _ = await store.store([
            Incoming(id: "av2", from: "ann", ts: now - 900, at: now - 899,
                     payload: .avatar(.init(at: 1000, img: old)))
        ], now: now)
        let state = store.chatState("ann")
        XCTAssertEqual(state["avImg"]?.stringValue, new, "the older one does not win")
        XCTAssertEqual(state["avAt"]?.numberValue, 2000)
    }

    /// The photo of somebody who is not here is not kept.
    func testThePhotoOfAStrangerIsNotKept() async throws {
        let store = try Store(path: ":memory:")
        let taken = await store.store([
            Incoming(id: "av1", from: "nobody", ts: now - 1000, at: now - 999,
                     payload: .avatar(.init(at: 1000, img: b64(webp()))))
        ], now: now)
        XCTAssertEqual(taken, [.done])
        XCTAssertTrue(store.chatState("nobody").isEmpty)
    }
}
