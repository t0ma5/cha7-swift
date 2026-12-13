// The size padding of a sealed payload (shared/src/protocol.ts: padPlain /
// unpadPlain, and the buckets). Mirrors scripts/padding-test.ts, the
// TypeScript's own test of the same thing: one payload, one frame, and a
// frame that is off by anything at all does not open.

import Foundation
import XCTest
@testable import Cha7Core

final class PaddingTests: XCTestCase {
    private let seedA = Data(hex: "1111111111111111111111111111111111111111111111111111111111111111")!
    private let seedB = Data(hex: "2222222222222222222222222222222222222222222222222222222222222222")!
    /// A fixed instant: 2023-11-14T22:13:20Z, in milliseconds.
    private let now: Double = 1_700_000_000_000
    private let epoch = Cha7Protocol.epochOf(1_700_000_000_000)

    // ---------- the sizes ----------

    func testTheBucketsAreTheWebClients() throws {
        XCTAssertEqual(Cha7Protocol.padBuckets, [512, 1024, 2048, 4096, 8192, 14340])
        XCTAssertEqual(Cha7Protocol.padMinBytes, 512)
        XCTAssertEqual(Cha7Protocol.padLenBytes, 4)
        XCTAssertEqual(Cha7Protocol.maxPaddedBytes, Cha7Protocol.maxPayloadBytes + Cha7Protocol.padLenBytes)
        XCTAssertEqual(Cha7Protocol.maxPaddedBytes, 14340)
    }

    func testTheCiphertextLengthsAreOnePerBucket() throws {
        XCTAssertEqual(Cha7Protocol.ctChars, [704, 1387, 2752, 5483, 10944, 19142])
        XCTAssertEqual(Cha7Protocol.maxCtChars, 19142)
        for (i, b) in Cha7Protocol.padBuckets.enumerated() {
            let text = Base64URL.encode(Data(repeating: 0, count: b + Cha7Protocol.aeadTagBytes))
            XCTAssertEqual(text.count, Cha7Protocol.ctChars[i], "bucket \(b)")
        }
    }

    // ---------- every bucket edge ----------

    func testEveryBucketEdge() throws {
        for (i, b) in Cha7Protocol.padBuckets.enumerated() {
            let next = i + 1 < Cha7Protocol.padBuckets.count ? Cha7Protocol.padBuckets[i + 1] : nil
            let prev = i > 0 ? Cha7Protocol.padBuckets[i - 1] : 0
            let fits = b - Cha7Protocol.padLenBytes
            // The largest payload that fits stays in this bucket; one byte
            // more moves up.
            XCTAssertEqual(Cha7Padding.padBucket(fits), b, "bucket \(b)")
            XCTAssertEqual(Cha7Padding.padBucket(fits + 1), next, "bucket \(b)")
            // And the smallest payload that belongs in it.
            XCTAssertEqual(Cha7Padding.padBucket(prev > 0 ? prev - Cha7Protocol.padLenBytes + 1 : 0), b,
                           "bucket \(b)")
            for n in [prev > 0 ? prev - Cha7Protocol.padLenBytes + 1 : 0, (prev + b) / 2, fits - 1, fits] {
                let plain = Data((0..<n).map { UInt8($0 % 251) })
                guard let frame = Cha7Padding.pad(plain) else {
                    return XCTFail("bucket \(b): \(n) bytes did not pad")
                }
                XCTAssertEqual(frame.count, b, "bucket \(b): \(n) bytes")
                XCTAssertEqual(lengthBytes(frame), Data([UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff),
                                                          UInt8((n >> 8) & 0xff), UInt8(n & 0xff)]),
                               "bucket \(b): the length in front, big-endian")
                XCTAssertEqual(frame.suffix(from: Cha7Protocol.padLenBytes + n),
                               Data(repeating: 0, count: b - n - Cha7Protocol.padLenBytes),
                               "bucket \(b): the padding is zeros")
                XCTAssertEqual(Cha7Padding.unpad(frame), plain, "bucket \(b): \(n) bytes back")
            }
        }
    }

    // ---------- the largest payload ----------

    func testTheLargestPayload() throws {
        let max = Data(repeating: 7, count: Cha7Protocol.maxPayloadBytes)
        let frame = try XCTUnwrap(Cha7Padding.pad(max))
        XCTAssertEqual(frame.count, Cha7Protocol.maxPaddedBytes)
        XCTAssertEqual(Cha7Padding.unpad(frame), max)
        // One byte over is refused.
        XCTAssertNil(Cha7Padding.padBucket(Cha7Protocol.maxPayloadBytes + 1))
        XCTAssertNil(Cha7Padding.pad(Data(repeating: 7, count: Cha7Protocol.maxPayloadBytes + 1)))
        // No length at all is no bucket.
        XCTAssertNil(Cha7Padding.padBucket(-1))
    }

    // ---------- frames that are refused ----------

    func testFramesThatAreRefused() throws {
        let plain = Data("{\"t\":\"text\",\"text\":\"hi\",\"name\":\"A\"}".utf8)
        let frame = try XCTUnwrap(Cha7Padding.pad(plain))
        XCTAssertEqual(Cha7Padding.unpad(frame), plain, "a good frame comes back")

        // Truncated: no bytes, or fewer than the length takes.
        for n in [0, 1, 2, 3, Cha7Protocol.padLenBytes] {
            XCTAssertNil(Cha7Padding.unpad(frame.prefix(n)), "\(n) bytes")
        }
        // One byte short, one byte long.
        XCTAssertNil(Cha7Padding.unpad(frame.dropLast()))
        XCTAssertNil(Cha7Padding.unpad(frame + Data([0])))
        // A size between two buckets.
        for n in [513, 768, 1000, 1023, 1025, 14339, 14341, 16384] {
            XCTAssertNil(Cha7Padding.unpad(withLength(Data(repeating: 0, count: n), 10)), "\(n)")
        }
        // A length larger than the buffer.
        for n in [frame.count - Cha7Protocol.padLenBytes + 1, frame.count, frame.count + 1, 14336, 65536,
                  0x7fffffff, 0xffffffff] {
            XCTAssertNil(Cha7Padding.unpad(withLength(frame, n)), "\(n)")
        }
        // A corrupt length: a high byte changed.
        for i in [0, 1] {
            var bad = frame
            bad[i] = bad[i] ^ 0x01
            XCTAssertNil(Cha7Padding.unpad(bad), "byte \(i) of the length")
        }
        // Padding that is not zeros.
        for i in [Cha7Protocol.padLenBytes + plain.count, 300, frame.count - 1] {
            var bad = frame
            bad[i] = 1
            XCTAssertNil(Cha7Padding.unpad(bad), "byte \(i)")
        }
        // One payload, one frame: a short payload in a bigger bucket than it
        // needs is refused.
        for b in Cha7Protocol.padBuckets.dropFirst() {
            var big = Data(repeating: 0, count: b)
            big.replaceSubrange(0..<(Cha7Protocol.padLenBytes + plain.count),
                                with: frame.prefix(Cha7Protocol.padLenBytes + plain.count))
            XCTAssertNil(Cha7Padding.unpad(big), "\(b)")
        }
        // The largest length in each bucket, and one more.
        for b in Cha7Protocol.padBuckets {
            XCTAssertEqual(Cha7Padding.unpad(withLength(Data(repeating: 0, count: b), b - Cha7Protocol.padLenBytes))?.count,
                           b - Cha7Protocol.padLenBytes, "\(b)")
            XCTAssertNil(Cha7Padding.unpad(withLength(Data(repeating: 0, count: b), b - Cha7Protocol.padLenBytes + 1)))
        }
    }

    // ---------- sealed envelopes ----------

    func testSealedEnvelopesArePadded() throws {
        let p = try makePair()
        let payload = Data("{\"t\":\"text\",\"text\":\"ok\",\"name\":\"Ann\"}".utf8)
        let env = try seal(p, payload)
        let ct = try XCTUnwrap(Base64URL.decode(env.ct))
        XCTAssertEqual(ct.count, 512 + Cha7Protocol.aeadTagBytes, "the frame is 512 bytes and the tag 16")
        XCTAssertEqual(env.ct.count, Cha7Protocol.ctChars[0])
        XCTAssertNotNil(Envelope.parse(env.jsonString()), "a padded envelope is an envelope")
        XCTAssertEqual(try open(env, p).get(), payload, "and it opens to the payload")
    }

    func testWhatTheServerSees() throws {
        let p = try makePair()
        let payloads = [
            "{\"t\":\"receipt\",\"kind\":\"delivered\",\"ids\":[\"rrrrrrrrrrrrrrrrrrrrrr\"]}",
            "{\"t\":\"text\",\"text\":\"ok\",\"name\":\"Ann\"}",
            "{\"t\":\"text\",\"text\":\"See you at the station at half past seven.\",\"name\":\"Ann\"}",
            "{\"t\":\"react\",\"id\":\"mmmmmmmmmmmmmmmmmmmmmm\",\"e\":\"x\"}",
        ]
        let envs = try payloads.map { try seal(p, Data($0.utf8)) }
        XCTAssertEqual(Set(envs.map { $0.jsonString().count }).count, 1,
                       "a receipt, a reaction, \"ok\" and a sentence are exactly the same size")
        XCTAssertEqual(Set(envs.map { $0.ct.count }).count, 1)
        XCTAssertEqual(Set(envs.map { $0.ct }).count, envs.count, "and none of them the same ciphertext")
    }

    func testTheSameTextTwiceIsTheSameSizeAndAnotherCiphertext() throws {
        let p = try makePair()
        let payload = Data("{\"t\":\"text\",\"text\":\"ok\",\"name\":\"Ann\"}".utf8)
        let a = try seal(p, payload)
        let b = try seal(p, payload)
        XCTAssertEqual(a.ct.count, b.ct.count)
        XCTAssertNotEqual(a.ct, b.ct)
    }

    func testTheLimits() throws {
        let p = try makePair()
        // A payload over the limit is not sealed: there is no frame for it.
        XCTAssertNil(Envelope.seal(payload: Data(repeating: 0, count: Cha7Protocol.maxPayloadBytes + 1),
                                    sender: p.sender, to: p.recipient.publicKeyB64,
                                    id: Base64URL.encode(Data(repeating: 3, count: 16)), ts: Int(now),
                                    epoch: epoch, toKeys: p.recipientKeys.pub, senderEpoch: epoch,
                                    senderRotating: p.senderKeys.pub.x,
                                    oneTimeSecret: Data(repeating: 5, count: 32)))
        // The largest payload is.
        let env = try seal(p, Data(repeating: 7, count: Cha7Protocol.maxPayloadBytes))
        XCTAssertEqual(env.ct.count, Cha7Protocol.ctChars.last)
        XCTAssertNotNil(Envelope.parse(env.jsonString()))
    }

    func testEnvelopesThatAreNotPaddedAreNotEnvelopes() throws {
        let p = try makePair()
        let env = try seal(p, Data("{\"t\":\"text\",\"text\":\"ok\"}".utf8))
        for n in [1, 24, 100, 703, 705, 1386, 19141, 19143, 20480] {
            XCTAssertNil(Envelope.parse(withCiphertext(env, String(repeating: "A", count: n))), "\(n)")
        }
        XCTAssertNil(Envelope.parse(withCiphertext(env, "")))
        for n in Cha7Protocol.ctChars {
            XCTAssertNotNil(Envelope.parse(withCiphertext(env, String(repeating: "A", count: n))), "\(n)")
        }
        // The version before padding is refused, and so is the one after.
        XCTAssertNil(Envelope.parse(withVersion(env, 4)))
        XCTAssertNil(Envelope.parse(withVersion(env, 6)))
        XCTAssertNotNil(Envelope.parse(withVersion(env, 5)))
    }

    func testCiphertextsThatDoNotOpen() throws {
        let p = try makePair()
        let env = try seal(p, Data("{\"t\":\"text\",\"text\":\"ok\",\"name\":\"Ann\"}".utf8))
        let ct = try XCTUnwrap(Base64URL.decode(env.ct))
        // Cut short, cut long, emptied.
        for c in [ct.dropLast(), ct.prefix(100), ct + Data([0]), Data()] {
            var bad = env
            bad.ct = Base64URL.encode(Data(c))
            XCTAssertEqual(open(bad, p), .failure(.cannotDecrypt))
        }
        // A changed byte in the padding.
        var changed = ct
        changed[400] = changed[400] ^ 1
        var bad = env
        bad.ct = Base64URL.encode(changed)
        XCTAssertEqual(open(bad, p), .failure(.cannotDecrypt))
    }

    /// The cipher accepts the frame and the padding check is what refuses it:
    /// the order the web client uses, so there is nothing to probe before the
    /// cipher has accepted all of it.
    func testAPaddingThatIsNotZerosDoesNotOpen() throws {
        let p = try makePair()
        let payload = Data("{\"t\":\"text\",\"text\":\"ok\",\"name\":\"Ann\"}".utf8)
        let env = try sealWithBrokenPadding(p, payload)
        // The cipher did accept it.
        XCTAssertEqual(env.ct.count, Cha7Protocol.ctChars[0])
        // And it does not open.
        XCTAssertEqual(open(env, p), .failure(.cannotDecrypt))
    }

    // ---------- the helpers ----------

    private struct Pair {
        let sender: Identity
        let recipient: Identity
        let senderKeys: KeyPair
        let recipientKeys: KeyPair
    }

    private func makePair() throws -> Pair {
        let sender = try Identity(seed: seedA)
        let recipient = try Identity(seed: seedB)
        let senderKeys = try XCTUnwrap(RotatingKeys.keyPair(Chain(epoch: epoch, chainKey: Data(repeating: 11, count: 32)), epoch))
        let recipientKeys = try XCTUnwrap(RotatingKeys.keyPair(Chain(epoch: epoch, chainKey: Data(repeating: 9, count: 32)), epoch))
        return Pair(sender: sender, recipient: recipient, senderKeys: senderKeys, recipientKeys: recipientKeys)
    }

    private func seal(_ p: Pair, _ payload: Data) throws -> Envelope {
        try XCTUnwrap(Envelope.seal(payload: payload, sender: p.sender, to: p.recipient.publicKeyB64,
                                     id: Base64URL.encode(Data(repeating: 3, count: 16)), ts: Int(now),
                                     epoch: epoch, toKeys: p.recipientKeys.pub, senderEpoch: epoch,
                                     senderRotating: p.senderKeys.pub.x,
                                     oneTimeSecret: Data(repeating: 5, count: 32)))
    }

    private func open(_ env: Envelope, _ p: Pair) -> Result<Data, Envelope.OpenError> {
        env.open(recipient: p.recipient, recipientPub: p.recipient.publicKeyB64,
                 keysFor: { _ in p.recipientKeys })
    }

    /// An envelope sealed with a frame the padding rules do not allow: the
    /// padding is not zeros. The cipher accepts it, the padding check does not.
    private func sealWithBrokenPadding(_ p: Pair, _ payload: Data) throws -> Envelope {
        let oneTime = Data(repeating: 5, count: 32)
        let ek = try XCTUnwrap(Montgomery.publicKey(secret: oneTime))
        let account = try XCTUnwrap(Envelope.accountSecret(p.sender, peerEdB64: p.recipient.publicKeyB64))
        let shared = try XCTUnwrap(Montgomery.sharedSecret(secret: oneTime,
                                                          u: try XCTUnwrap(Base64URL.decode(p.recipientKeys.pub.x))))
        let kem = try MLKEM.encapsulate(to: try XCTUnwrap(Base64URL.decode(p.recipientKeys.pub.m)))
        let header = Envelope(v: Cha7Protocol.protocolVersion,
                              id: Base64URL.encode(Data(repeating: 3, count: 16)),
                              from: p.sender.publicKeyB64, to: p.recipient.publicKeyB64, ts: Int(now),
                              k: epoch, ek: Base64URL.encode(ek), kc: Base64URL.encode(kem.ciphertext),
                              re: epoch, rk: p.senderKeys.pub.x, rm: nil, ct: "", sig: "")
        let derived = Envelope.messageKey(oneTime: shared, kem: kem.sharedSecret, account: account,
                                          from: header.from, to: header.to, k: header.k,
                                          ekB64: header.ek, kcB64: header.kc, toKeys: p.recipientKeys.pub)
        var frame = try XCTUnwrap(Cha7Padding.pad(payload))
        frame[Cha7Protocol.padLenBytes + payload.count] = 1
        let sealed = try XChaCha20Poly1305.seal(frame, key: derived.key, nonce: derived.nonce, ad: header.aeadAD)
        // The cipher accepted the whole frame: it is the padding that is off.
        XCTAssertNotNil(XChaCha20Poly1305.open(sealed, key: derived.key, nonce: derived.nonce, ad: header.aeadAD))
        var env = header
        env.ct = Base64URL.encode(sealed)
        env.sig = Base64URL.encode(p.sender.signature(for: env.signingBytes))
        return env
    }

    /// The four bytes in front of a frame: the length of the payload, big-endian.
    private func lengthBytes(_ frame: Data) -> Data {
        Data(frame.prefix(Cha7Protocol.padLenBytes))
    }

    /// A frame with this length written in front, whatever its size.
    private func withLength(_ frame: Data, _ n: Int) -> Data {
        var out = frame
        out.replaceSubrange(0..<Cha7Protocol.padLenBytes,
                            with: [UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff),
                                   UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        return out
    }

    /// The same envelope with another ciphertext.
    private func withCiphertext(_ env: Envelope, _ ct: String) -> String {
        guard case .object(let kv) = env.jsonValue else { return "" }
        let out = kv.map { $0.key == "ct" ? (key: "ct", value: JSONValue.string(ct)) : $0 }
        return JSONValue.stringify(.object(out))
    }

    /// The same envelope with another version.
    private func withVersion(_ env: Envelope, _ v: Int) -> String {
        guard case .object(let kv) = env.jsonValue else { return "" }
        let out = kv.map { $0.key == "v" ? (key: "v", value: JSONValue.number(Double(v))) : $0 }
        return JSONValue.stringify(.object(out))
    }
}
