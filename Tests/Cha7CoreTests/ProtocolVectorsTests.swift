// The parts of the protocol that are strings and field lists rather than
// arithmetic: names, file names, the link code, the signing bytes of every
// request, and how a file is cut into chunks.

import XCTest
@testable import Cha7Core

final class ProtocolVectorsTests: XCTestCase {
    let v = Vectors.shared

    // ---------- names ----------

    func testCleanName() throws {
        var seen = 0
        for row in v.rows("names") {
            seen += 1
            let raw = v.string(row, "raw")
            let clean = Names.cleanName(raw)
            XCTAssertEqual(clean, v.string(row, "clean"), "cleanName(\(raw.debugDescription))")
            // The cap counts code points, the way JavaScript's [...s] does.
            XCTAssertEqual(clean.unicodeScalars.count, v.int(row, "chars"), "characters of \(clean.debugDescription)")
            XCTAssertEqual(Data(clean.utf8).count, v.int(row, "bytes"), "utf8 bytes of \(clean.debugDescription)")
        }
        XCTAssertGreaterThan(seen, 8, "the name vectors have to cover NFC, RTL and a cap")
    }

    func testCleanFileName() throws {
        for row in v.rows("file_names") {
            let raw = v.string(row, "raw")
            let clean = Names.cleanFileName(raw)
            XCTAssertEqual(clean, v.string(row, "clean"), "cleanFileName(\(raw.debugDescription))")
            XCTAssertEqual(clean.unicodeScalars.count, v.int(row, "chars"))
        }
    }

    func testLinkCode() throws {
        let link = v.dict("link")
        XCTAssertEqual(link["code_alphabet"] as? String, "0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        for row in (link["normalize"] as? [[String: Any]]) ?? [] {
            let raw = v.string(row, "raw")
            XCTAssertEqual(Names.normalizeLinkCode(raw), v.string(row, "out"), raw.debugDescription)
        }
    }

    // ---------- signing bytes ----------

    func testAuthBytes() throws {
        let a = v.dict("auth_bytes")
        XCTAssertEqual(
            Signing.authBytes(
                inbox: a["inbox"] as? String ?? "",
                origin: a["origin"] as? String ?? "",
                ts: (a["ts"] as? NSNumber)?.int64Value ?? 0,
                nonce: a["nonce"] as? String ?? ""
            ).hexString,
            a["hex"] as? String
        )
    }

    func testRkeyGetBytes() throws {
        let g = v.dict("rkey_get_bytes")
        XCTAssertEqual(
            Signing.rkeyGetBytes(
                inbox: g["inbox"] as? String ?? "",
                from: g["from"] as? String ?? "",
                ts: (g["ts"] as? NSNumber)?.int64Value ?? 0
            ).hexString,
            g["hex"] as? String
        )
    }

    func testMembershipBytes() throws {
        let m = v.dict("membership")
        XCTAssertEqual(Signing.certBytes(pub: m["cert_pub_b64"] as? String ?? "").hexString, m["cert_bytes_hex"] as? String)
        XCTAssertEqual(Kdf.hmacSha256(key: Data(hex: m["cert_key_hex"] as? String ?? "")!, message: Signing.certBytes(pub: m["cert_pub_b64"] as? String ?? "")).base64URL, m["cert_b64"] as? String)

        for (key, hexKey) in [("join", "join_bytes_hex"), ("join_bootstrap", "join_bytes_bootstrap_hex")] {
            let j = m[key] as? [String: Any] ?? [:]
            XCTAssertEqual(
                Signing.joinBytes(
                    kind: j["kind"] as? String ?? "",
                    secret: j["secret"] as? String ?? "",
                    pub: j["pub"] as? String ?? "",
                    ts: (j["ts"] as? NSNumber)?.int64Value ?? 0
                ).hexString,
                m[hexKey] as? String,
                key
            )
        }
        for (key, hexKey) in [("admin", "admin_bytes_hex"), ("admin_no_fields", "admin_bytes_no_fields_hex")] {
            let a = m[key] as? [String: Any] ?? [:]
            XCTAssertEqual(
                Signing.adminBytes(
                    action: a["action"] as? String ?? "",
                    fields: (a["fields"] as? [String]) ?? [],
                    ts: (a["ts"] as? NSNumber)?.int64Value ?? 0,
                    nonce: a["nonce"] as? String ?? ""
                ).hexString,
                m[hexKey] as? String,
                key
            )
        }
        // The fragments are what a QR carries, so their shape matters as much as
        // the bytes inside: `invite=<token>&c=<pub>.<name>`.
        let token = m["token"] as? String ?? ""
        let fragPub = m["fragment_pub"] as? String ?? ""
        let fragName = m["fragment_name"] as? String ?? ""
        XCTAssertEqual(Membership.contactFragment(pub: fragPub, name: fragName), m["contact_fragment"] as? String)
        XCTAssertEqual(Membership.inviteFragment(token: token, pub: fragPub, name: fragName), m["invite_fragment"] as? String)
        XCTAssertEqual(Membership.inviteRedeem(token), m["redeem_b64"] as? String)
        XCTAssertEqual(Membership.inviteProof(token), m["proof_b64"] as? String)
    }

    func testGroupSigningBytes() throws {
        let g = v.dict("groups")
        // The state as signed, read out of the vector rather than restated here.
        guard let data: Data = jsonBytes(g["unsigned_json"] as? String ?? ""),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return XCTFail("groups.unsigned_json is not a JSON object")
        }
        XCTAssertEqual(
            Signing.groupBytes(
                id: obj["id"] as? String ?? "",
                version: (obj["ver"] as? NSNumber)?.intValue ?? 0,
                owner: obj["owner"] as? String ?? "",
                name: obj["name"] as? String ?? "",
                members: (obj["members"] as? [String]) ?? []
            ).hexString,
            g["signing_bytes_hex"] as? String
        )
    }

    func testBlobBytes() throws {
        let b = v.dict("blob")
        let id = b["file_id"] as? String ?? ""
        let ad = b["ad"] as? [String: Any] ?? [:]
        XCTAssertEqual(
            Blob.ad(id: id, index: (ad["idx"] as? NSNumber)?.intValue ?? 0, total: (ad["total"] as? NSNumber)?.intValue ?? 0).hexString,
            b["ad_hex"] as? String
        )
        let put = b["put"] as? [String: Any] ?? [:]
        XCTAssertEqual(
            Blob.putSigningBytes(
                to: put["to"] as? String ?? "",
                id: put["id"] as? String ?? "",
                index: (put["idx"] as? NSNumber)?.intValue ?? 0,
                total: (put["total"] as? NSNumber)?.intValue ?? 0,
                ts: (put["ts"] as? NSNumber)?.int64Value ?? 0,
                bodyHash: put["body_hash"] as? String ?? ""
            ).hexString,
            b["put_bytes_hex"] as? String
        )
        let share = b["share_put"] as? [String: Any] ?? [:]
        XCTAssertEqual(
            Blob.sharePutSigningBytes(
                to: share["to"] as? String ?? "",
                id: share["id"] as? String ?? "",
                index: (share["idx"] as? NSNumber)?.intValue ?? 0,
                total: (share["total"] as? NSNumber)?.intValue ?? 0,
                ts: (share["ts"] as? NSNumber)?.int64Value ?? 0,
                bodyHash: share["body_hash"] as? String ?? "",
                readers: (share["readers"] as? [String]) ?? []
            ).hexString,
            b["share_put_bytes_hex"] as? String
        )
        let get = b["get"] as? [String: Any] ?? [:]
        XCTAssertEqual(
            Blob.getSigningBytes(
                inbox: get["inbox"] as? String ?? "",
                id: get["id"] as? String ?? "",
                index: (get["idx"] as? NSNumber)?.intValue ?? 0,
                ts: (get["ts"] as? NSNumber)?.int64Value ?? 0,
                nonce: get["nonce"] as? String ?? ""
            ).hexString,
            b["get_bytes_hex"] as? String
        )
        let link = v.dict("link")
        XCTAssertEqual(Signing.linkAD(code: link["ad_nonce"] as? String ?? "").hexString, link["ad_hex"] as? String)
        let lput = link["put"] as? [String: Any] ?? [:]
        XCTAssertEqual(
            Signing.linkPutBytes(
                code: lput["code"] as? String ?? "",
                part: (lput["part"] as? NSNumber)?.intValue ?? 0,
                total: (lput["total"] as? NSNumber)?.intValue ?? 0,
                ts: (lput["ts"] as? NSNumber)?.int64Value ?? 0,
                bodyHash: lput["body_hash"] as? String ?? ""
            ).hexString,
            link["put_bytes_hex"] as? String
        )
    }

    func testChunkMasks() throws {
        let b = v.dict("blob")
        for row in (b["masks"] as? [[String: Any]]) ?? [] {
            let total = (row["total"] as? NSNumber)?.intValue ?? 0
            if let all = row["all"] as? NSNumber {
                XCTAssertEqual(Blob.chunkMaskAll(total: total), all.intValue, "mask of \(total) chunks")
            }
            if let added = row["added"] as? NSNumber {
                XCTAssertEqual(Blob.chunkMaskAdd(Blob.chunkMaskAdd(0, 0), 2), added.intValue)
            }
        }
        for row in (b["readers_done"] as? [[String: Any]]) ?? [] {
            let masks = ((row["masks"] as? [Int]) ?? []).map { $0 }
            let total = (row["total"] as? NSNumber)?.intValue ?? 0
            XCTAssertEqual(Blob.readersDone(masks: masks, total: total), v.bool(row, "done"), row.description)
        }
    }

    // ---------- whether a key may still be used ----------

    func testEnvelopeKeyUsable() throws {
        for row in v.rows("env_key_ok") {
            let from = v.string(row, "from"), to = v.string(row, "to")
            XCTAssertEqual(
                Envelope.keyIsUsable(from: from, to: to, k: v.int(row, "k"), now: v.int64(row, "now")),
                v.bool(row, "ok"),
                "\(row["note"] as? String ?? "") (from == to: \(from == to))"
            )
        }
    }

    // ---------- one AEAD vector that does not come from vectors.json ----------

    /// The RFC draft's XChaCha20-Poly1305 key, nonce and associated data, with
    /// the ciphertext @noble/ciphers produces for a 36-byte plaintext. It sits
    /// here as an anchor: if vectors.json were ever regenerated by a broken
    /// generator, this would still say whether HChaCha20 is right.
    func testXChaChaKnownAnswer() throws {
        let key = Data(hex: "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")!
        let nonce = Data(hex: "404142434445464748494a4b4c4d4e4f5051525354555657")!
        let ad = Data(hex: "50515253c0c1c2c3c4c5c6c7")!
        let pt = Data(hex: "5468652064756c6365206d617920636f6d6520746f6f206c61746520666f72207468697320706c61696e74657874")!
        let ct = Data(hex: "a56416d43f8598399e321ab28f8efe3a5f22521a6a2bbc80abce902c243a7fe87454790e0b1df31c58bd952c16e74c9eed23b415382874592d293d3c14ba")!
        XCTAssertEqual(try XChaCha20Poly1305.seal(pt, key: key, nonce: nonce, ad: ad).hexString, ct.hexString)
        XCTAssertEqual(XChaCha20Poly1305.open(ct, key: key, nonce: nonce, ad: ad), pt)
        // HChaCha20 on its own. One wrong word in its state stays invisible
        // until ChaCha20 has mixed it, so the subkey gets its own anchor.
        let sub = try XChaCha20Poly1305.hchacha20(key: key, input: nonce.subdata(in: 0..<16))
        XCTAssertEqual(sub.hexString, "4a8ac0c0296222bafe959faabe06a45b89a3cee444fef6e3d77659a53f49ee32", "the subkey @noble/ciphers derives for this key and nonce prefix")
        var other = Data(nonce.subdata(in: 0..<16))
        other[15] ^= 1
        XCTAssertNotEqual(try XChaCha20Poly1305.hchacha20(key: key, input: other), sub)
    }

    // ---------- helpers ----------

    private func jsonBytes(_ s: String) -> Data? { Data(s.utf8) }
}

private extension Data {
    /// base64url, for the places a vector holds base64url rather than hex.
    var base64URL: String { Base64URL.encode(self) }
}
