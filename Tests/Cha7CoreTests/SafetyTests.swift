// The safety number: the sixty digits both sides must see, the code that
// carries them, and the mark that says I compared them.
//
// The web client (`web/src/lib/safety.ts` and `safetyqr.ts`) is the
// reference. The numbers themselves come from `macos/Vectors/vectors.json`
// (the `safety` section, written by `npm run vectors`), so a port that
// drifts from the browser fails HERE, not on a phone.

import XCTest
@testable import Cha7Core

final class SafetyTests: XCTestCase {
    /// The `safety` section of the vectors file.
    private var section: [String: Any] { Vectors.shared.dict("safety") }

    /// A list inside that section.
    private func rows(_ key: String) -> [[String: Any]] {
        guard let list = section[key] as? [[String: Any]] else {
            fatalError("vectors: safety.\(key) is not a list of objects")
        }
        return list
    }

    /// A string inside one of those rows.
    private func string(_ row: [String: Any], _ key: String) -> String {
        guard let s = row[key] as? String else { fatalError("vectors: safety.\(key) is not a string") }
        return s
    }

    // ---------- the number ----------

    /// The number is the browser's number: the same sixty digits for the same
    /// two keys, in the same order, on both sides.
    func testTheNumberIsTheBrowsersNumber() {
        for row in rows("numbers") {
            let a = string(row, "a")
            let b = string(row, "b")
            XCTAssertEqual(Safety.number(a, b), string(row, "number"),
                           "the safety number of \(a) and \(b)")
        }
    }

    /// The order of the two keys does not matter: both sides compute the same
    /// number whoever is "first".
    func testTheNumberIsTheSameOnBothSides() {
        for row in rows("numbers") {
            let a = string(row, "a")
            let b = string(row, "b")
            XCTAssertEqual(Safety.number(a, b), Safety.number(b, a))
        }
    }

    /// A key that is not base64url has no number: the web says so too, and a
    /// half-number is worse than none.
    func testAKeyThatIsNotAKeyHasNoNumber() {
        XCTAssertEqual(Safety.number("not a key", "also not a key"), "")
        XCTAssertEqual(Safety.number("", "not a key"), "")
    }

    // ---------- the code ----------

    /// The code carries the sixty digits with no spaces, behind the tag that
    /// says what it is.
    func testTheCodeCarriesTheNumber() {
        XCTAssertEqual(Safety.qrPrefix, section["qr_prefix"] as? String)
        for row in rows("numbers") {
            XCTAssertEqual(Safety.qrText(string(row, "number")), string(row, "qr"))
        }
    }

    /// A number that is not one has no code: a scanner must never read
    /// anything else.
    func testANumberThatIsNotOneHasNoCode() {
        XCTAssertEqual(Safety.qrText(""), "")
        XCTAssertEqual(Safety.qrText("12345"), "")
        XCTAssertEqual(Safety.qrText("46244 35377"), "")
    }

    // ---------- what a scanned code says ----------

    /// The verdict is the browser's: the same code, the same answer — the
    /// same number, another number, or not a safety code at all.
    func testWhatAScannedCodeSays() {
        for row in rows("scans") {
            let verdict = Safety.judge(string(row, "scanned"), number: string(row, "number"))
            XCTAssertEqual(verdict.rawValue, string(row, "judge"),
                           "the verdict of \(string(row, "scanned"))")
        }
    }

    // ---------- the mark ----------

    /// The mark lives on the contact's row, and it stays there.
    func testTheMarkIsOnTheContactsRow() throws {
        let store = try Store(path: ":memory:")
        var contact = Contact(pub: "peerA", name: "Ann", status: .accepted, added: 1)
        XCTAssertFalse(contact.verified, "a contact nobody compared is not verified")
        try store.save(contact)
        XCTAssertEqual(try store.contact(pub: "peerA")?.verified, false)

        contact.verified = true
        try store.save(contact)
        XCTAssertEqual(try store.contact(pub: "peerA")?.verified, true)

        // And the rest of the row is untouched by the mark.
        XCTAssertEqual(try store.contact(pub: "peerA")?.name, "Ann")
    }

    /// The mark travels to my other devices: a sync frame from my own key
    /// marks the contact here, the web's way (`batch.ts:1131`).
    func testTheMarkComesFromMyOtherDevices() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: "ann", name: "Ann", status: .accepted, added: 1))
        let now: Double = 1_700_000_000_000
        let ctx = BatchCtx(me: "me", now: now, active: nil, hidden: false, autoOk: { _ in false })
        let sync = Incoming(id: "s1", from: "me", ts: now, at: now,
                            payload: .sync(.verify(peer: "ann", on: true)))
        _ = await store.store([sync], ctx: ctx)
        XCTAssertEqual(try store.contact(pub: "ann")?.verified, true,
                       "the mark from my other device is on the contact's row")

        // And taking it away there takes it away here.
        let undo = Incoming(id: "s2", from: "me", ts: now + 1, at: now + 1,
                            payload: .sync(.verify(peer: "ann", on: false)))
        _ = await store.store([undo], ctx: ctx)
        XCTAssertEqual(try store.contact(pub: "ann")?.verified, false)
    }
}
