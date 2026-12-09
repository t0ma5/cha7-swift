import XCTest
@testable import Cha7App
@testable import Cha7Core

/// The lock's database key: the rows of this device are sealed with it
/// while the lock is on, and the PIN (or the finger) opens it.
@MainActor
final class LockSealingTests: XCTestCase {
    /// A lock record as the app keeps it, with the inbox's secret.
    private func record() -> LockRecord {
        LockRecord(id: Base64URL.encode(Data(repeating: 7, count: 16)),
                   pub: "pub",
                   salt: Base64URL.encode(Data(repeating: 3, count: 16)),
                   proof: Base64URL.encode(Data(repeating: 5, count: 32)),
                   after: 60_000, tries: 0,
                   s: Base64URL.encode(Data(repeating: 9, count: 32)))
    }

    /// The key is wrapped for the PIN, and the same PIN opens it.
    func testTheKeyIsWrappedForThePinAndComesBack() {
        let model = AppModel()
        let rec = record()
        guard let made = model.newSealedKey(pin: "123456", rec: rec) else {
            return XCTFail("the key could not be made")
        }
        XCTAssertEqual(made.dk.count, 32)
        // The record carries the wrapped key, and the same PIN opens it.
        var withKey = rec
        withKey.dkWrap = made.wrapped
        XCTAssertEqual(model.sealedKey(pin: "123456", rec: withKey), made.dk)
        // Another PIN does not open it.
        XCTAssertNil(model.sealedKey(pin: "654321", rec: withKey))
    }

    /// The wrapped key names the lock it belongs to: a record with another
    /// id (the PIN changed) needs the key wrapped again.
    func testTheKeyIsWrappedAgainForAnotherLock() {
        let model = AppModel()
        let rec = record()
        guard let made = model.newSealedKey(pin: "123456", rec: rec) else {
            return XCTFail("the key could not be made")
        }
        var next = rec
        next.id = Base64URL.encode(Data(repeating: 11, count: 16))
        guard let wrapped = model.rewrapSealedKey(dk: made.dk, pin: "123456", rec: next) else {
            return XCTFail("the key could not be wrapped again")
        }
        var moved = next
        moved.dkWrap = wrapped
        XCTAssertEqual(model.sealedKey(pin: "123456", rec: moved), made.dk)
        // The old record does not open the key of the new one.
        var old = rec
        old.dkWrap = wrapped
        XCTAssertNil(model.sealedKey(pin: "123456", rec: old))
    }

    /// The record carries the wrapped key and the flag of an interrupted
    /// sealing, and a record from before the sealing still loads.
    func testTheRecordCarriesTheWrappedKeyAndTheFlag() {
        var rec = record()
        rec.dkWrap = Base64URL.encode(Data(repeating: 4, count: 48))
        rec.mig = "on"
        let back = LockRecord.fromJSON(rec.kvValue)
        XCTAssertEqual(back?.dkWrap, rec.dkWrap)
        XCTAssertEqual(back?.mig, "on")
        // And the old record: no key, no flag.
        let plain = LockRecord.fromJSON(record().kvValue)
        XCTAssertNil(plain?.dkWrap)
        XCTAssertNil(plain?.mig)
    }
}