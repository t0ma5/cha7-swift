//
//  LockBiometricsTests.swift
//  cha7
//
//  The lock's two answers that are easy to confuse (a wrong PIN and a copy of
//  the data that is older than the last unlock), the secret the finger keeps
//  in the Keychain, and what the lock screen offers when this Mac has a
//  finger and when it has not.
//
//  No finger and no network are needed: the decisions are pure and live in
//  AppModel+LockBiometrics.swift.
//

import XCTest
@testable import Cha7App
import Cha7Core

final class LockBiometricsTests: XCTestCase {
    // ---------- the two answers ----------

    /// A stale answer is not a wrong PIN: the inbox no longer takes this
    /// copy's unlock token, so the PIN was not even looked at. The try was
    /// counted all the same.
    func testStaleIsNotAWrongPIN() {
        XCTAssertEqual(LockScreenState.state(for: .stale(left: 7)), .stale(left: 7))
        XCTAssertEqual(LockScreenState.state(for: .wrong(left: 7)), .wrong(left: 7))
        XCTAssertNotEqual(LockScreenState.state(for: .stale(left: 7)),
                          LockScreenState.state(for: .wrong(left: 7)))
    }

    /// The web's states: the last try used up is the gone state, and a stale
    /// answer stays the stale state whatever the count says.
    func testTheStatesOfTheAnswers() {
        XCTAssertEqual(LockScreenState.state(for: .ok(nextTok: "tok")), .pin)
        XCTAssertEqual(LockScreenState.state(for: .wrong(left: 0)), .gone)
        XCTAssertEqual(LockScreenState.state(for: .stale(left: 0)), .stale(left: 0))
        XCTAssertEqual(LockScreenState.state(for: .gone), .gone)
        XCTAssertEqual(LockScreenState.state(for: .wiped), .gone)
        // A message is not a state: the PIN field stays.
        XCTAssertEqual(LockScreenState.state(for: .error("No connection.")), .pin)
    }

    /// The words of the stale state are the web's, word for word (the web's
    /// LockScreen.svelte): the PIN cannot open this copy of the data, nothing
    /// was checked, the try was counted, and the way out is the data on this
    /// device.
    func testTheWordsOfTheStaleState() {
        XCTAssertEqual(LockScreenWording.stale,
                       "The PIN can't open this copy of cha7's data: it is older than the last PIN unlock (for example a restored browser profile or a copied phone). Nothing was checked, and the try was counted. Delete the data on this device, then restore a backup or link this device again.")
    }

    // ---------- the secret the finger keeps ----------

    /// The secret is the lock's id, the proof the PIN gives and the token the
    /// inbox handed out — and it comes back exactly as it went in.
    func testTheSecretRoundTrip() throws {
        let payload = LockBiometricPayload(id: "id-of-the-lock",
                                           proof: "proof-of-the-pin",
                                           tok: "token-of-the-lock")
        let back = try LockBiometricPayload.decoded(payload.encoded())
        XCTAssertEqual(back, payload)
        XCTAssertEqual(back.id, "id-of-the-lock")
        XCTAssertEqual(back.proof, "proof-of-the-pin")
        XCTAssertEqual(back.tok, "token-of-the-lock")
    }

    /// The PIN is never in the secret: a proof is not a PIN, and the secret
    /// of a record is made of its id, its proof and its token — nothing else.
    func testTheSecretNeverHoldsThePIN() throws {
        let pin = "123456"
        let rec = LockRecord(id: String(repeating: "a", count: 22),
                             pub: "pub-of-the-account",
                             salt: String(repeating: "b", count: 22),
                             proof: "proof-of-the-pin",
                             after: 60_000,
                             tries: 0,
                             tok: "token-of-the-lock")
        let data = try LockBiometricPayload(rec: rec).encoded()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(pin))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["id", "proof", "tok"])
    }

    /// A record without a token (one from before tokens) is a secret too.
    func testTheSecretOfARecordWithoutAToken() throws {
        let rec = LockRecord(id: String(repeating: "a", count: 22),
                             pub: "pub-of-the-account",
                             salt: String(repeating: "b", count: 22),
                             proof: "proof-of-the-pin",
                             after: 60_000,
                             tries: 0)
        let payload = LockBiometricPayload(rec: rec)
        XCTAssertNil(payload.tok)
        XCTAssertEqual(try LockBiometricPayload.decoded(payload.encoded()), payload)
    }

    // ---------- the finger ----------

    /// The finger is offered when this Mac has one, and only then.
    func testTheFingerIsOfferedOnlyWhenItIsThere() {
        XCTAssertEqual(LockBiometryAvailability.decide(kind: .touchID, enrolled: true),
                       .available(.touchID))
        XCTAssertEqual(LockBiometryAvailability.decide(kind: .faceID, enrolled: true),
                       .available(.faceID))
        XCTAssertEqual(LockBiometryAvailability.decide(kind: .touchID, enrolled: false),
                       .notEnrolled)
        XCTAssertEqual(LockBiometryAvailability.decide(kind: nil, enrolled: true),
                       .unavailable)
    }

    /// Without a finger there is no button at all: the PIN is the way in.
    func testNoButtonWithoutAFinger() {
        XCTAssertEqual(LockBiometryButton.button(availability: .notEnrolled, setUp: false), .none)
        XCTAssertEqual(LockBiometryButton.button(availability: .notEnrolled, setUp: true), .none)
        XCTAssertEqual(LockBiometryButton.button(availability: .unavailable, setUp: false), .none)
        XCTAssertEqual(LockBiometryButton.button(availability: .unavailable, setUp: true), .none)
    }

    /// With a finger there is one: to unlock when the secret is kept, to turn
    /// it on when it is not. The system's own name for the finger is used.
    func testTheButtonWithAFinger() {
        XCTAssertEqual(LockBiometryButton.button(availability: .available(.touchID), setUp: true),
                       .unlock(.touchID))
        XCTAssertEqual(LockBiometryButton.button(availability: .available(.faceID), setUp: true),
                       .unlock(.faceID))
        XCTAssertEqual(LockBiometryButton.button(availability: .available(.touchID), setUp: false),
                       .turnOn(.touchID))
        XCTAssertEqual(LockBiometryKind.touchID.title, "Touch ID")
        XCTAssertEqual(LockBiometryKind.faceID.title, "Face ID")
    }

    /// A refused finger loses nothing: the PIN field is still there, and the
    /// words say so.
    func testARefusedFingerKeepsThePIN() {
        XCTAssertEqual(LockScreenState.state(for: LockBiometricOutcome.refused), .pin)
        XCTAssertEqual(LockScreenState.state(for: LockBiometricOutcome.notSetUp), .pin)
        XCTAssertEqual(LockScreenState.state(for: LockBiometricOutcome.olderSecret), .pin)
        XCTAssertTrue(LockScreenWording.refused(.touchID).contains("The PIN still works"))
        XCTAssertTrue(LockScreenWording.notSetUp(.touchID).contains("The PIN still works"))
        XCTAssertTrue(LockScreenWording.olderSecret(.touchID).contains("The PIN still works"))
    }

    /// The finger's answer is the lock's answer: the inbox decides, as it
    /// does for the PIN.
    func testTheFingerGoesThroughTheInbox() {
        XCTAssertEqual(LockScreenState.state(for: LockBiometricOutcome.answered(.wrong(left: 4))),
                       .wrong(left: 4))
        XCTAssertEqual(LockScreenState.state(for: LockBiometricOutcome.answered(.stale(left: 4))),
                       .stale(left: 4))
        XCTAssertEqual(LockScreenState.state(for: LockBiometricOutcome.answered(.gone)),
                       .gone)
    }
}
