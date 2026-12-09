// The admin panel's calls to the registry: the settings, the removal of a
// member and the deletion of an invite.
//
// The paths, the body's exact fields and the signature are the contract: the
// worker checks the signature over the strings the request carries verbatim
// (worker/src/registry.ts, the web's api.ts).

import XCTest
@testable import Cha7Core

final class AdminTransportTests: XCTestCase {
    private let seed = Data((0..<32).map { UInt8($0) })
    private let ts: Int64 = 1_700_000_000_000

    private func me() throws -> Identity { try Identity(seed: seed) }

    private func body(_ request: ApiRequest) throws -> JSONValue {
        let data = try XCTUnwrap(request.body)
        return try XCTUnwrap(JSONValue.tryParse(String(decoding: data, as: UTF8.self)))
    }

    /// The signature of a request, checked against the action and the
    /// fields the worker will use.
    private func checkSignature(_ request: ApiRequest, action: AdminAction, fields: [String]) throws {
        let json = try body(request)
        let signedTs = try XCTUnwrap(json["ts"]?.intValue)
        let nonce = try XCTUnwrap(json["nonce"]?.stringValue)
        let sig = try XCTUnwrap(json["sig"]?.stringValue)
        let bytes = adminSigningBytes(action: action, fields: fields, ts: signedTs, nonce: nonce)
        XCTAssertTrue(Identity.verify(signature: try XCTUnwrap(Base64URL.decode(sig)),
                                      message: bytes,
                                      publicKey: try me().publicKey))
    }

    // ---------- the members ----------

    func testMembersIsASignedActionWithNoFields() throws {
        let me = try me()
        let request = ApiRequest.admin(.members, fields: [], me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/members")
        let json = try body(request)
        XCTAssertEqual(json["by"]?.stringValue, me.publicKeyB64)
        try checkSignature(request, action: .members, fields: [])
    }

    func testRemoveMemberCarriesTheTargetAndIsSigned() throws {
        let me = try me()
        let target = String(repeating: "a", count: 43)
        let request = ApiRequest.removeMember(target: target, me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/remove")
        let json = try body(request)
        XCTAssertEqual(json["by"]?.stringValue, me.publicKeyB64)
        XCTAssertEqual(json["target"]?.stringValue, target)
        try checkSignature(request, action: .remove, fields: [target])
    }

    // ---------- the invites ----------

    func testInvitesIsASignedActionWithNoFields() throws {
        let me = try me()
        let request = ApiRequest.admin(.invites, fields: [], me: me, ts: ts)
        XCTAssertEqual(request.path, "/api/invites")
        try checkSignature(request, action: .invites, fields: [])
    }

    func testDeleteInviteCarriesTheIdAndIsSigned() throws {
        let me = try me()
        let id = String(repeating: "b", count: 43)
        let request = ApiRequest.deleteInvite(id: id, me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/uninvite")
        let json = try body(request)
        XCTAssertEqual(json["id"]?.stringValue, id)
        try checkSignature(request, action: .uninvite, fields: [id])
    }

    // ---------- the settings ----------

    func testServerConfigSignsTheVeryStringItSends() throws {
        let me = try me()
        let set = ServerConfig(maxFileMB: 5).jsonString()
        let request = ApiRequest.serverConfig(set: set, me: me, ts: ts)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/config")
        let json = try body(request)
        XCTAssertEqual(json["by"]?.stringValue, me.publicKeyB64)
        XCTAssertEqual(json["set"]?.stringValue, set)
        try checkSignature(request, action: .config, fields: [set])
    }

    /// Reading the settings sends no change: the string is empty, and it
    /// is the empty string that is signed.
    func testServerConfigWithNoSetReadsTheSettings() throws {
        let me = try me()
        let request = ApiRequest.serverConfig(set: "", me: me, ts: ts)
        let json = try body(request)
        XCTAssertEqual(json["set"]?.stringValue, "")
        try checkSignature(request, action: .config, fields: [""])
    }
}
