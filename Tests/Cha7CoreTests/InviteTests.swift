// The invite's three derived values: what the registry stores (the hash),
// what the joining app sends (the redeem) and what recognises the new
// member's hello (the proof). The web's inviteRedeem, inviteProof and
// createInvite (shared/src/membership.ts, web/src/lib/api.ts).

import XCTest
@testable import Cha7Core

final class InviteTests: XCTestCase {
    private let token = "abcdefghijklmnopqrst"

    /// The three are three different things, and none of them is the token.
    func testTheThreeValuesAreDifferent() {
        let redeem = Membership.inviteRedeem(token)
        let proof = Membership.inviteProof(token)
        let hash = Membership.inviteHash(token)
        XCTAssertNotEqual(redeem, proof)
        XCTAssertNotEqual(redeem, hash)
        XCTAssertNotEqual(proof, hash)
        XCTAssertNotEqual(redeem, token)
        XCTAssertNotEqual(proof, token)
        XCTAssertNotEqual(hash, token)
    }

    /// All three are 43 characters of base64url: what the registry checks.
    func testTheThreeValuesAreKeys() {
        for value in [Membership.inviteRedeem(token), Membership.inviteProof(token), Membership.inviteHash(token)] {
            XCTAssertEqual(value.count, 43)
            XCTAssertTrue(value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        }
    }

    /// The hash is the SHA-256 of the redeem string, not of the token: the
    /// server never sees the token.
    func testTheHashIsTheShaOfTheRedeem() {
        XCTAssertEqual(Membership.inviteHash(token),
                       Base64URL.encode(Kdf.sha256(Data(Membership.inviteRedeem(token).utf8))))
        XCTAssertNotEqual(Membership.inviteHash(token),
                          Base64URL.encode(Kdf.sha256(Data(token.utf8))))
    }

    /// The labels are what keep the three apart.
    func testTheLabelsAreTheOnesOfTheProtocol() {
        XCTAssertEqual(Membership.inviteRedeem(token),
                       Base64URL.encode(Kdf.sha256(Data("cha7-invite-redeem-v1:\(token)".utf8))))
        XCTAssertEqual(Membership.inviteProof(token),
                       Base64URL.encode(Kdf.sha256(Data("cha7-invite-proof-v1:\(token)".utf8))))
    }

    /// The fragment of the link carries the token and my contact.
    func testTheFragmentCarriesTheTokenAndTheContact() {
        let pub = String(repeating: "a", count: 43)
        let fragment = Membership.inviteFragment(token: token, pub: pub, name: "Ana")
        XCTAssertTrue(fragment.hasPrefix("invite=\(token)&c=\(pub)."))
    }
}
