// The unlink proof, the stored-messages bound and cursor, and the daily read
// budget of one sender (scripts/vectors.ts: unlink, stored, budget). The
// vectors carry the check order and the canonical bytes, so a port that only
// half matches fails here.

import XCTest
@testable import Cha7Core

final class UnlinkTests: XCTestCase {
    let v = Vectors.shared

    // ---------- the unlink proof ----------

    func testSigningBytes() throws {
        let u = v.dict("unlink")
        // The context and the device rule are pinned by the vectors.
        XCTAssertEqual(Ctx.unlink, u["ctx"] as? String)
        XCTAssertEqual(Unlink.devicePattern, u["device_re"] as? String)
        let device = v.string(u, "device")
        let ts = v.int64(u, "ts")
        XCTAssertEqual(
            Unlink.signingBytes(inbox: v.string(u, "inbox"), device: device, ts: ts).hexString,
            v.string(u, "signing_hex")
        )
    }

    func testParseProof() throws {
        let u = v.dict("unlink")
        let proofs = u["proofs"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(proofs.count, 4)
        for row in proofs {
            let rawProof = row["proof"] as Any?
            let json = (rawProof == nil || rawProof is NSNull) ? JSONValue.null : v.json(row, "proof")
            let parsed = Unlink.parse(json)
            let expected = row["parsed"] as? [String: Any]
            if let expected = expected {
                let p = try XCTUnwrap(parsed, "a well-formed proof must parse: \(row)")
                XCTAssertEqual(p.id, v.string(expected, "id"))
                XCTAssertEqual(p.ts, v.int64(expected, "ts"))
                XCTAssertEqual(p.sig, v.string(expected, "sig"))
            } else {
                XCTAssertNil(parsed, "a refused proof must not parse: \(row)")
            }
        }
    }

    func testChecks() throws {
        let u = v.dict("unlink")
        let inbox = v.string(u, "inbox")
        let checks = u["checks"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(checks.count, 2)
        // The web's own call: a proof whose id IS the device under test, a
        // fixed signature, and a verify that always passes — so only the
        // other rules (device id, future) can refuse, exactly as the web does.
        for (i, row) in checks.enumerated() {
            let device = v.string(row, "device")
            let ts = v.int64(row, "ts")
            let now = v.int64(row, "now")
            let expected = v.bool(row, "ok")
            let proof = JSONValue.object([
                ("id", .string(device)),
                ("ts", .number(Double(ts))),
                ("sig", .string(String(repeating: "C", count: 86))),
            ])
            let ok = Unlink.proofOk(proof, inbox: inbox, device: device, now: now) { _, _, _ in true }
            XCTAssertEqual(ok, expected, "check \(i): device=\(device) ts=\(ts) now=\(now)")
        }
    }

    func testFutureProofRefused() throws {
        // The refusal the vectors do not pin: a proof stamped in the future
        // beyond the skew is refused, and one at the skew edge is accepted.
        let inbox = "pub"
        let device = String(repeating: "d", count: 22)
        let now: Int64 = 1_700_000_000_000
        let proof = { (ts: Int64) in
            JSONValue.object([
                ("id", .string(device)),
                ("ts", .number(Double(ts))),
                ("sig", .string(String(repeating: "C", count: 86))),
            ])
        }
        // ts = now + skew - 1: inside the skew.
        XCTAssertTrue(Unlink.proofOk(proof(now + 119_999), inbox: inbox, device: device, now: now) { _, _, _ in true })
        // ts = now + skew + 1: beyond it.
        XCTAssertFalse(Unlink.proofOk(proof(now + 120_001), inbox: inbox, device: device, now: now) { _, _, _ in true })
        // Wrong device id: refused even with a valid timestamp.
        XCTAssertFalse(Unlink.proofOk(proof(now), inbox: inbox, device: String(repeating: "z", count: 22), now: now) { _, _, _ in true })
    }

    // ---------- stored messages ----------

    func testStoredBounds() throws {
        let s = v.dict("stored")
        for row in (s["bounds"] as? [[String: Any]]) ?? [] {
            let newest = (row["newest"] as? NSNumber)?.intValue
            let oldest = (row["oldest"] as? NSNumber)?.intValue
            let bound = Stored.bound(newestOrd: newest, oldestOrd: oldest)
            let expected = row["bound"] as? NSNumber
            XCTAssertEqual(bound, expected?.intValue, "bound(newest=\(String(describing: newest)), oldest=\(String(describing: oldest)))")
            XCTAssertEqual(Stored.boundIsEnough(bound), row["enough"] as? Bool ?? false, "enough for \(String(describing: bound))")
        }
    }

    func testStoredCursor() throws {
        let s = v.dict("stored")
        for (i, row) in ((s["cursor"] as? [[String: Any]]) ?? []).enumerated() {
            let minWaste = v.int(row, "minWaste")
            let rows = (row["rows"] as? [[String: Any]] ?? []).map { r -> (seq: Int, have: Bool) in
                (v.int(r, "seq"), v.bool(r, "have"))
            }
            let expected = row["advance"] as? NSNumber
            XCTAssertEqual(Stored.cursorAdvance(rows, minWaste: minWaste), expected?.intValue, "cursor \(i)")
        }
    }

    // ---------- the daily read budget of one sender ----------

    func testBudgets() throws {
        let b = v.dict("budget")
        let budgets = b["budgets"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(budgets.count, 2)
        for row in budgets {
            let reads = v.int(row, "reads")
            let share = v.int(row, "share")
            let budget = v.int(row, "budget")
            let step = v.int(row, "step")
            XCTAssertEqual(Budget.senderBudget(inboxDailyReads: reads, senderReadShare: share), budget, "\(reads)/\(share)")
            XCTAssertEqual(Budget.step(budget), step, "budget \(budget)")
        }
    }

    func testCharges() throws {
        let b = v.dict("budget")
        let charges = b["charges"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(charges.count, 2)
        for row in charges {
            let rows = v.int(row, "rows")
            let rand = (row["rand"] as? NSNumber)?.doubleValue ?? 0
            let charged = v.int(row, "charged")
            // The vectors charge with step 10 (the web's own call).
            XCTAssertEqual(Budget.charge(rows: rows, step: 10, rand: rand), charged, "rows=\(rows) rand=\(rand)")
        }
    }
}
