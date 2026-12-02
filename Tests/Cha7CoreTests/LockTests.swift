// The byte-exactness and the strict parsing of the app lock, against the
// web client's vectors (shared/src/lock.ts). The expected values in the lock
// section were written by `npm run vectors`, which runs the real code.

import XCTest
@testable import Cha7Core

final class LockTests: XCTestCase {
    let v = Vectors.shared

    private func str(_ c: Character, _ n: Int) -> String { String(repeating: c, count: n) }

    // ---------- the constants ----------

    func testConstantsMatchTheWebClient() throws {
        let lock = v.dict("lock")
        XCTAssertEqual(lock["ctx"] as? String, "cha7-lock-v2")
        XCTAssertEqual(Ctx.lock, "cha7-lock-v2", "CTX_LOCK is Ctx.lock")
        XCTAssertTrue(isLockID(str("a", 22)))
        XCTAssertFalse(isLockID(str("a", 43)))
        XCTAssertTrue(isLockProof(str("a", 43)))
        XCTAssertTrue(isLockToken(str("a", 43)))
        XCTAssertEqual(LOCK_MAX_TRIES, 10)
        XCTAssertEqual(MAX_LOCKS, 16)
        XCTAssertEqual(LOCK_OPENS_PER_MINUTE, 12)
        XCTAssertEqual(MAX_LOCK_BODY, 1024)
        XCTAssertEqual(MIN_PIN_DIGITS, 6)
        XCTAssertEqual(MAX_PIN_DIGITS, 32)
    }

    // ---------- the signing bytes ----------

    func testSigningBytesPinned() throws {
        // The pinned bytes sign the inbox AND every field of the request, in
        // the web's order (context, inbox, op, fields..., ts, nonce).
        let lock = v.dict("lock")
        let id = v.string(lock, "id")
        let proof = v.string(lock, "proof")
        let panic = v.string(lock, "panic")
        let device = v.string(lock, "device")
        let ts = v.int64(lock, "ts")
        let nonce = v.string(lock, "nonce")
        let signingHex = lock["signing_hex"] as? [String: Any]
        let inbox = v.dict("unlink")["inbox"] as? String
        let inboxValue = try XCTUnwrap(inbox, "the unlink vector's inbox field is the same account key the lock signs")

        // pubB: what the `set_with_panic` request names as `from` (a different
        // device's record being replaced). Not a named field in the lock
        // section; it is the second Ed25519 key in the file, and it is what
        // the pinned hex carries as the 5th signed field.
        let pubB = "gTl3Dqh9F19Wo1Rmw0x-zMuNipG07jeiXfYPW4_Js5Q"

        let setRequest = SignedLockRequest.set(
            id: id, proof: proof, panic: nil, from: nil, device: device,
            ts: ts, nonce: nonce, sig: str("D", 86))
        XCTAssertEqual(lockSigningBytes(inbox: inboxValue, setRequest).hexString,
                       signingHex?["set"] as? String ?? "")

        let setWithPanicRequest = SignedLockRequest.set(
            id: id, proof: proof, panic: panic, from: pubB, device: device,
            ts: ts, nonce: nonce, sig: str("D", 86))
        XCTAssertEqual(lockSigningBytes(inbox: inboxValue, setWithPanicRequest).hexString,
                       signingHex?["set_with_panic"] as? String ?? "")

        let panicRequest = SignedLockRequest.panic(
            id: id, panic: panic, ts: ts, nonce: nonce, sig: str("D", 86))
        XCTAssertEqual(lockSigningBytes(inbox: inboxValue, panicRequest).hexString,
                       signingHex?["panic"] as? String ?? "")

        let delRequest = SignedLockRequest.del(id: id, ts: ts, nonce: nonce, sig: str("D", 86))
        XCTAssertEqual(lockSigningBytes(inbox: inboxValue, delRequest).hexString,
                       signingHex?["del"] as? String ?? "")
    }

    // ---------- requests: strict parse ----------

    /// The parsed shape: key-by-key (the file's own dict keys come back in sorted order).
    private func unorderedObject(_ value: JSONValue?) -> [String: JSONValue] {
        guard case .object(let pairs)? = value else { return [:] }
        var d: [String: JSONValue] = [:]
        for (k, val) in pairs { d[k] = val }
        return d
    }

    /// The web's clean copy: keys in the same order, same value shapes.
    private func asJSON(_ r: LockRequest) -> JSONValue {
        switch r {
        case let .set(id, proof, panic, from, device, ts, nonce, sig):
            return .object([
                ("op", .string("set")), ("id", .string(id)), ("proof", .string(proof)),
                ("panic", panic.map(JSONValue.string) ?? .null),
                ("from", from.map(JSONValue.string) ?? .null),
                ("device", .string(device)),
                ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
            ])
        case let .panic(id, panic, ts, nonce, sig):
            return .object([
                ("op", .string("panic")), ("id", .string(id)),
                ("panic", panic.map(JSONValue.string) ?? .null),
                ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
            ])
        case let .del(id, ts, nonce, sig):
            return .object([
                ("op", .string("del")), ("id", .string(id)),
                ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
            ])
        case let .open(id, proof, tok):
            return .object([
                ("op", .string("open")), ("id", .string(id)), ("proof", .string(proof)),
                ("tok", tok.map(JSONValue.string) ?? .null),
            ])
        case let .ack(id, tok):
            return .object([("op", .string("ack")), ("id", .string(id)), ("tok", .string(tok))])
        }
    }

    func testRequestsParseExactly() throws {
        let lock = v.dict("lock")
        let requests = lock["requests"] as? [[String: Any]] ?? []
        XCTAssertEqual(requests.count, 10, "the lock section has ten requests")
        for (i, row) in requests.enumerated() {
            let parsed = parseLockRequest(v.json(row, "request"))
            if row["parsed"] is NSNull {
                XCTAssertNil(parsed, "request \(i) must be refused")
            } else {
                let expected = v.json(row, "parsed")
                XCTAssertEqual(unorderedObject(parsed.map(asJSON)), unorderedObject(expected), "request \(i) parses to the web's clean copy")
            }
        }
    }

    /// The strict checks the vectors do not isolate (shape, timestamps, ids).
    func testParseLockRequestChecks() throws {
        let lock = v.dict("lock")
        let id = v.string(lock, "id")
        let proof = v.string(lock, "proof")
        let device = v.string(lock, "device")
        let nonce = v.string(lock, "nonce")
        let sig = str("D", 86)
        let ts = v.int64(lock, "ts")

        func baseSetWith(_ extras: [String: JSONValue]) -> JSONValue? {
            let base: [(String, JSONValue)] = [
                ("op", .string("set")),
                ("id", .string(id)),
                ("proof", .string(proof)),
                ("device", .string(device)),
                ("ts", .number(Double(ts))),
                ("nonce", .string(nonce)),
                ("sig", .string(sig)),
            ]
            // Extras win over the defaults (same keys).
            var kv = base.filter { extras[$0.0] == nil }
            for (k, val) in extras { kv.append((k, val)) }
            return .object(kv)
        }

        // Timestamp: must be a safe integer > 0 (the file's ts=0 case is a vector; here ts=1.5 and ts=-1).
        XCTAssertNil(parseLockRequest(baseSetWith(["panic": .null, "from": .null, "ts": .number(1700000000000.5)])))
        XCTAssertNil(parseLockRequest(baseSetWith(["panic": .null, "from": .null, "ts": .number(-1)])))

        // Device id: exactly 22 base64url characters, like id/nonce.
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .null, "from": .null, "device": .string("nope"),
        ])))
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .null, "from": .null, "device": .string(str("a", 21)),
        ])))

        // A panic that equals the PIN is refused.
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .string(proof), "from": .null,
        ])))

        // `from` must be an id that is not this record's id.
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .null, "from": .string(id),
        ])))
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .null, "from": .string("nope"),
        ])))

        // A set without an explicit panic (null or a proof) is refused.
        XCTAssertNil(parseLockRequest(baseSetWith(["from": .null])))

        // The `set` with explicit nulls is the vector's clean copy (already covered, here for shape).
        let set = parseLockRequest(baseSetWith(["panic": .null, "from": .null]))
        XCTAssertEqual(set, .set(id: id, proof: proof, panic: nil, from: nil, device: device, ts: ts, nonce: nonce, sig: sig))

        // A signed `panic` request: proof is NOT required (no proof field); the
        // panic must be a 43-char base64url string or explicit null.
        let panicReq = parseLockRequest(.object([
            ("op", .string("panic")), ("id", .string(id)),
            ("panic", .string(proof)),
            ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
        ]))
        XCTAssertEqual(panicReq, .panic(id: id, panic: proof, ts: ts, nonce: nonce, sig: sig))
        XCTAssertNil(parseLockRequest(.object([
            ("op", .string("panic")), ("id", .string(id)),
            ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
        ])))

        // The signed `del` op is the same shape as in the vectors.
        let del = parseLockRequest(.object([
            ("op", .string("del")), ("id", .string(id)),
            ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
        ]))
        XCTAssertEqual(del, .del(id: id, ts: ts, nonce: nonce, sig: sig))

        // nonce/sig shapes.
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .null, "from": .null, "nonce": .string(str("a", 42)),
        ])))
        XCTAssertNil(parseLockRequest(baseSetWith([
            "panic": .null, "from": .null, "sig": .string(str("a", 85)),
        ])))

        // A non-object is refused.
        XCTAssertNil(parseLockRequest(.string("hello")))
        XCTAssertNil(parseLockRequest(.array([.null])))
        XCTAssertNil(parseLockRequest(.null))
        XCTAssertNil(parseLockRequest(nil))
    }

    // ---------- the unlock step ----------


    func testLockOpenStepVector() throws {
        let lock = v.dict("lock")
        let steps = lock["steps"] as? [[String: Any]] ?? []
        let defRow = LockRow(s: str("E", 43), proof: str("A", 43), panic: nil, tries: 0, tok: str("C", 43), next: nil)
        let cases: [(name: String, row: LockRow, proofHash: String, tokHash: String?, freshHash: String)] = [
            ("the right PIN", defRow, str("A", 43), str("C", 43), str("F", 43)),
            ("the right PIN with the fresh token", defRow, str("A", 43), str("F", 43), str("G", 43)),
            ("a wrong PIN", defRow, str("H", 43), str("C", 43), str("F", 43)),
            ("a wrong PIN with the fresh token", defRow, str("H", 43), str("F", 43), str("G", 43)),
            ("the panic PIN", LockRow(s: str("E", 43), proof: str("A", 43), panic: str("B", 43), tries: 0, tok: str("C", 43), next: nil), str("B", 43), str("C", 43), str("F", 43)),
            ("a stale token", defRow, str("A", 43), str("I", 43), str("F", 43)),
            ("no token on a record that has one", defRow, str("A", 43), nil, str("F", 43)),
            ("no token on a record from before tokens", LockRow(s: str("E", 43), proof: str("A", 43), panic: nil, tries: 0, tok: nil, next: nil), str("A", 43), nil, str("F", 43)),
            ("the last try", LockRow(s: str("E", 43), proof: str("A", 43), panic: nil, tries: 9, tok: str("C", 43), next: nil), str("H", 43), str("C", 43), str("F", 43)),
            ("the secret is gone", LockRow(s: nil, proof: str("A", 43), panic: nil, tries: 0, tok: str("C", 43), next: nil), str("A", 43), str("C", 43), str("F", 43)),
        ]

        XCTAssertEqual(cases.count, steps.count, "expected the same number of cases as the vectors")
        for (entry, row) in zip(cases, steps) {
            let vectorStep = row["step"] as? [String: Any] ?? [:]
            let got = lockOpenStep(row: entry.row, proofHash: entry.proofHash, tokHash: entry.tokHash, freshHash: entry.freshHash)
            XCTAssertEqual(got, expectedStep(vectorStep), "case '\(entry.name)'")
        }
    }

    private func expectedStep(_ step: [String: Any]) -> LockOpenStep {
        let r = step["r"] as? String
        switch r {
        case "wiped": return .wiped
        case "gone": return .gone
        case "ok":
            let tok = step["tok"] as? String
            let next = step["next"] as! String
            return .ok(tok: tok, next: next)
        case "wrong", "stale":
            let tries = (step["tries"] as! NSNumber).intValue
            let drop = (step["drop"] as! NSNumber).boolValue
            let tok = step["tok"] as? String
            let next = step["next"] as? String
            return r == "wrong"
                ? .wrong(tries: tries, drop: drop, tok: tok, next: next)
                : .stale(tries: tries, drop: drop, tok: tok, next: next)
        default:
            fatalError("unknown step \(step.description)")
        }
    }

    func testLockAckStepVector() throws {
        let lock = v.dict("lock")
        let ack = lock["ack"] as? [[String: Any]] ?? []
        let cases: [(name: String, next: String?, tokHash: String)] = [
            ("the token handed out last", str("C", 43), str("C", 43)),
            ("another token", str("C", 43), str("D", 43)),
            ("no token handed out", nil, str("C", 43)),
        ]
        XCTAssertEqual(cases.count, ack.count)
        for (entry, row) in zip(cases, ack) {
            let expected = row["ack"] as? String
            let row_ = LockRow(s: str("E", 43), proof: str("A", 43), panic: nil, tries: 0, tok: nil, next: entry.next)
            XCTAssertEqual(lockAckStep(row: row_, tokHash: entry.tokHash), expected, "case '\(entry.name)'")
        }
    }

    func testSameB64Vector() throws {
        let lock = v.dict("lock")
        let expected = lock["same_b64"] as? [Bool] ?? []
        let cases: [(String, String)] = [
            (str("A", 43), str("A", 43)),
            (str("A", 43), str("B", 43)),
            (str("A", 43), str("A", 42)),
            ("not base64", str("A", 43)),
        ]
        XCTAssertEqual(expected.count, cases.count)
        for (i, (a, b)) in cases.enumerated() {
            XCTAssertEqual(sameB64(a, b), expected[i], "case \(i)")
        }
    }
}
