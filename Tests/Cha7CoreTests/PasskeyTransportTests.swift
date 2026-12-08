// The passkey backup's transport: the five calls the registry answers.
// The paths, the headers and the body's exact fields are the contract: the
// registry checks the signature over the strings the request carries
// verbatim (shared/src/passkey.ts, the web's api.ts).

import XCTest
@testable import Cha7Core

final class PasskeyTransportTests: XCTestCase {
    private let seed = Data((0..<32).map { UInt8($0) })
    private let ts: Int64 = 1_700_000_000_000

    private func me() throws -> Identity { try Identity(seed: seed) }

    private func body(_ request: ApiRequest) throws -> JSONValue {
        let data = try XCTUnwrap(request.body)
        return try XCTUnwrap(JSONValue.tryParse(String(decoding: data, as: UTF8.self)))
    }

    // ---------- pkput, pkdel, pklist: signed registry actions ----------

    func testPkPutCarriesItsFieldsAndIsSigned() throws {
        let me = try me()
        let id = String(repeating: "a", count: 22)
        let wrap = String(repeating: "b", count: 98)
        let meta = String(repeating: "c", count: 60)
        let request = ApiRequest.pkPut(id: id, wrap: wrap, meta: meta, me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/pkput")
        let json = try body(request)
        XCTAssertEqual(json["by"]?.stringValue, me.publicKeyB64)
        XCTAssertEqual(json["id"]?.stringValue, id)
        XCTAssertEqual(json["wrap"]?.stringValue, wrap)
        XCTAssertEqual(json["meta"]?.stringValue, meta)
        let signedTs = try XCTUnwrap(json["ts"]?.intValue)
        let nonce = try XCTUnwrap(json["nonce"]?.stringValue)
        let sig = try XCTUnwrap(json["sig"]?.stringValue)
        // The signature is over the action, its fields, the time and the nonce.
        let bytes = adminSigningBytes(action: .pkput, fields: [id, wrap, meta], ts: signedTs, nonce: nonce)
        XCTAssertTrue(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(sig)),
                                      message: bytes,
                                      publicKey: me.publicKey))
        // Another action's signature does not open this one.
        let other = adminSigningBytes(action: .pkdel, fields: [id], ts: signedTs, nonce: nonce)
        XCTAssertFalse(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(sig)),
                                       message: other,
                                       publicKey: me.publicKey))
    }

    func testPkDelCarriesOnlyItsId() throws {
        let me = try me()
        let id = String(repeating: "a", count: 22)
        let request = ApiRequest.pkDel(id: id, me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/pkdel")
        let json = try body(request)
        XCTAssertEqual(json["id"]?.stringValue, id)
        XCTAssertNil(json["wrap"], "removing a wrap does not carry one")
        let signedTs = try XCTUnwrap(json["ts"]?.intValue)
        let nonce = try XCTUnwrap(json["nonce"]?.stringValue)
        let sig = try XCTUnwrap(json["sig"]?.stringValue)
        let bytes = adminSigningBytes(action: .pkdel, fields: [id], ts: signedTs, nonce: nonce)
        XCTAssertTrue(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(sig)),
                                      message: bytes,
                                      publicKey: me.publicKey))
    }

    func testPkListHasNoFieldsOfItsOwn() throws {
        let me = try me()
        let request = ApiRequest.pkList(me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/pklist")
        let json = try body(request)
        XCTAssertEqual(json["by"]?.stringValue, me.publicKeyB64)
        XCTAssertNil(json["id"])
        let signedTs = try XCTUnwrap(json["ts"]?.intValue)
        let nonce = try XCTUnwrap(json["nonce"]?.stringValue)
        let sig = try XCTUnwrap(json["sig"]?.stringValue)
        let bytes = adminSigningBytes(action: .pklist, fields: [], ts: signedTs, nonce: nonce)
        XCTAssertTrue(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(sig)),
                                      message: bytes,
                                      publicKey: me.publicKey))
    }

    // ---------- pkdata: a binary upload signed in the headers ----------

    func testPkDataIsSignedOverTheHashOfItsBody() throws {
        let me = try me()
        let data = Data((0..<64).map { UInt8($0) })
        let request = ApiRequest.pkData(data: data, first: true, me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/pkdata?first=1")
        XCTAssertEqual(request.body, data)
        XCTAssertEqual(request.header(Cha7Header.from), me.publicKeyB64)
        XCTAssertEqual(request.header(Cha7Header.ts), String(ts))
        let sig = try XCTUnwrap(request.header(Cha7Header.sig))
        let hash = Base64URL.encode(Kdf.sha256(data))
        let bytes = Signing.pkDataBytes(by: me.publicKeyB64, first: "1", ts: ts, bodyHash: hash)
        XCTAssertTrue(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(sig)),
                                      message: bytes,
                                      publicKey: me.publicKey))
        // Without the "first" flag the path has no query and the signature
        // says "" where it said "1".
        let again = ApiRequest.pkData(data: data, first: false, me: me, ts: ts)
        XCTAssertEqual(again.path, "/api/pkdata")
        let againSig = try XCTUnwrap(again.header(Cha7Header.sig))
        let againBytes = Signing.pkDataBytes(by: me.publicKeyB64, first: "", ts: ts, bodyHash: hash)
        XCTAssertTrue(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(againSig)),
                                      message: againBytes,
                                      publicKey: me.publicKey))
    }

    // ---------- pkget: no login at all ----------

    func testPkGetIsAnUnsignedGet() throws {
        let id = String(repeating: "a", count: 22)
        let request = ApiRequest.pkGet(id: id)
        XCTAssertEqual(request.method, .get)
        XCTAssertEqual(request.path, "/api/pkget?id=\(id)")
        XCTAssertNil(request.body)
        XCTAssertNil(request.header(Cha7Header.sig), "a device that restores has no account yet")
    }

    // ---------- the answers ----------

    func testPkListAnswerKeepsOnlyWellFormedRows() throws {
        let id = String(repeating: "a", count: 22)
        let meta = String(repeating: "c", count: 60)
        let good = #"{"keys":[{"id":"\#(id)","meta":"\#(meta)","at":1700000000000}],"dataAt":1700000000000}"#
        let answer = try XCTUnwrap(PkListAnswer.parse(JSONValue.tryParse(good)))
        XCTAssertEqual(answer.keys.count, 1)
        XCTAssertEqual(answer.keys.first?.id, id)
        XCTAssertEqual(answer.keys.first?.meta, meta)
        XCTAssertEqual(answer.dataAt, 1_700_000_000_000)
        // A row that is not well formed is left out, not guessed at.
        let short = #"{"keys":[{"id":"short","meta":"\#(meta)","at":1}]}"#
        let half = try XCTUnwrap(PkListAnswer.parse(JSONValue.tryParse(short)))
        XCTAssertTrue(half.keys.isEmpty)
        XCTAssertNil(half.dataAt, "no data blob yet")
        let junk = try XCTUnwrap(PkListAnswer.parse(JSONValue.tryParse(#"{"keys":"no"}"#)))
        XCTAssertTrue(junk.keys.isEmpty, "a list that is not a list is an empty list")
    }

    func testPkDataAnswerIsTheNumberOfPasskeys() throws {
        XCTAssertEqual(PkDataAnswer.parse(JSONValue.tryParse(#"{"keys":3}"#))?.keys, 3)
        XCTAssertNil(PkDataAnswer.parse(JSONValue.tryParse(#"{}"#)))
        XCTAssertNil(PkDataAnswer.parse(JSONValue.tryParse(#"{"keys":"3"}"#)))
    }

    // ---------- the lines for a refused call ----------

    func testRefusalLinesAreTheWebs() {
        XCTAssertEqual(PasskeyFailure.words(status: 0, serverText: ""),
                       "No connection. Check your internet and try again.")
        XCTAssertEqual(PasskeyFailure.words(status: 401, serverText: ""),
                       "The server refused this device's signature. Check its date and time and try again.")
        XCTAssertEqual(PasskeyFailure.words(status: 403, serverText: ""),
                       "This account is no longer a member here.")
        XCTAssertEqual(PasskeyFailure.words(status: 413, serverText: ""),
                       "Too many contacts and groups for a passkey backup. Use a backup file.")
        XCTAssertEqual(PasskeyFailure.words(status: 429, serverText: ""),
                       "Too many tries. Wait a minute.")
        XCTAssertEqual(PasskeyFailure.words(status: 500, serverText: ""),
                       "Server error (500). Try again.")
        // The server's own words win where it gives some.
        XCTAssertEqual(PasskeyFailure.words(status: 409, serverText: "A newer copy is already stored."),
                       "A newer copy is already stored.")
        XCTAssertEqual(PasskeyFailure.words(status: 410, serverText: "No passkey is saved for this account."),
                       "No passkey is saved for this account.")
        XCTAssertEqual(PasskeyFailure.words(status: 429, serverText: "Too many passkey backup changes today."),
                       "Too many passkey backup changes today.")
        // Where it does not, the sentence is the app's own.
        XCTAssertEqual(PasskeyFailure.words(status: 400, serverText: "whatever"),
                       "Server error (400). Try again.")
    }
}
