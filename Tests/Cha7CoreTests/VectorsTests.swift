// The byte-exactness of Cha7Core against the web client itself.
//
// Every expectation here was written by `npm run vectors`, which runs the real
// shared/ and web/src/lib code. So this is not a re-implementation agreeing with
// itself: it is the Swift code being measured against the client that has to
// read its messages.

import XCTest
@testable import Cha7Core

final class VectorsTests: XCTestCase {
    let v = Vectors.shared

    // ---------- the drift detector ----------

    func testConstantsMatchTheWebClient() throws {
        let c = v.constants
        func i(_ k: String) -> Int { (c[k] as? NSNumber)?.intValue ?? Int.min }
        func s(_ k: String) -> String { c[k] as? String ?? "\u{0}" }
        XCTAssertEqual(i("PROTOCOL_VERSION"), 4)
        XCTAssertEqual(i("MAX_BATCH"), 16)
        XCTAssertEqual(i("MAX_CT_CHARS"), 20 * 1024)
        XCTAssertEqual(Int64(i("ROTATE_MS")), Cha7Time.rotateMs)
        XCTAssertEqual(Int64(i("RKEY_GRACE_MS")), Cha7Time.rkeyGraceMs)
        XCTAssertEqual(Int64(i("RKEY_MARGIN_MS")), Cha7Time.rkeyMarginMs)
        XCTAssertEqual(Int64(i("MAX_FUTURE_MS")), Cha7Time.maxFutureMs)
        XCTAssertEqual(i("HANDOFF_EPOCH"), Cha7Time.handoffEpoch)
        XCTAssertEqual(i("MAX_STEPS"), RotatingKeys.maxSteps)
        XCTAssertEqual(i("CHUNK_BYTES"), Blob.chunkBytes)
        XCTAssertEqual(i("MAX_CHUNKS"), Blob.maxChunks)
        XCTAssertEqual(i("MSGKEY_OUTPUT_LEN"), 56)
        XCTAssertEqual(i("AEAD_NONCE_LEN"), 24)
        XCTAssertEqual(s("CHAIN_STEP"), Ctx.chainStep)
        XCTAssertEqual(s("CHAIN_KEY"), Ctx.chainKey)
        XCTAssertEqual(s("CHAIN_KEM"), Ctx.chainKem)
        XCTAssertEqual(i("KEM_PUB_BYTES"), MLKEM.publicKeyBytes)
        XCTAssertEqual(i("KEM_CT_BYTES"), MLKEM.ciphertextBytes)
        XCTAssertEqual(i("KEM_SEED_BYTES"), MLKEM.seedBytes)
        XCTAssertEqual(s("CTX_AUTH"), Ctx.auth)
        XCTAssertEqual(s("CTX_MSG"), Ctx.msg)
        XCTAssertEqual(s("CTX_AEAD"), Ctx.aead)
        XCTAssertEqual(s("CTX_KDF"), Ctx.kdf)
        XCTAssertEqual(s("CTX_RKEY"), Ctx.rkey)
        XCTAssertEqual(s("CTX_BLOB_AEAD"), Ctx.blobAead)
        XCTAssertEqual(s("CTX_BLOB_PUT"), Ctx.blobPut)
        XCTAssertEqual(s("CTX_BLOB_SHARE"), Ctx.blobShare)
        XCTAssertEqual(s("CTX_BLOB_GET"), Ctx.blobGet)
    }

    // ---------- base64url ----------

    func testBase64UrlEncode() throws {
        for row in v.rows("b64url") {
            XCTAssertEqual(Base64URL.encode(v.hex(row, "hex")), v.string(row, "b64"), row.description)
            XCTAssertEqual(Base64URL.decode(v.string(row, "b64")), v.hex(row, "hex"), "round trip of \(v.string(row, "b64"))")
        }
    }

    func testBase64UrlStrictness() throws {
        for row in v.rows("b64url_canonical") {
            let input = v.string(row, "in")
            let expected = v.optionalHex(row, "decoded")
            XCTAssertEqual(Base64URL.decode(input), expected, "decode \(input)")
            let expectedCanonical = v.optionalString(row, "canonical")
            XCTAssertEqual(
                Base64URL.canonical(input, bytes: v.int(row, "bytes")),
                expectedCanonical,
                "canonical \(input)"
            )
        }
    }

    // ---------- the canonical encoding, hashes and HKDF ----------

    func testCanonical() throws {
        for row in v.rows("canonical") {
            let fields = (row["fields"] as? [String]) ?? []
            XCTAssertEqual(
                Canonical.bytes(context: v.string(row, "context"), fields: fields).hexString,
                v.string(row, "hex"),
                row.description
            )
        }
    }

    func testHashes() throws {
        for row in v.rows("sha256") {
            XCTAssertEqual(Kdf.sha256(Data(v.string(row, "text").utf8)).hexString, v.string(row, "hex"))
        }
        for row in v.rows("sha512") {
            XCTAssertEqual(Kdf.sha512(Data(v.string(row, "text").utf8)).hexString, v.string(row, "hex"))
        }
        for row in v.rows("hmac_sha256") {
            XCTAssertEqual(Kdf.hmacSha256(key: v.hex(row, "key"), message: v.hex(row, "msg")).hexString, v.string(row, "hex"))
        }
    }

    func testHkdfSha256() throws {
        for row in v.rows("hkdf_sha256") {
            let salt: Data
            if let hex = v.optionalString(row, "salt") {
                salt = Data(hex: hex) ?? Data()
            } else {
                // "none" is the RFC's empty salt, which HMAC pads to 64 zero
                // bytes: an empty one and 32 zero bytes are the same thing.
                salt = Data()
            }
            let got = Kdf.hkdfSha256(ikm: v.hex(row, "ikm"), info: v.hex(row, "info"), length: v.int(row, "len"), salt: salt)
            XCTAssertEqual(got.hexString, v.string(row, "hex"), row.description)
        }
    }

    // ---------- the two curve uses of one seed ----------

    func testEd25519() throws {
        for row in v.rows("ed25519") {
            let id = try Identity(seed: v.hex(row, "seed"))
            XCTAssertEqual(id.publicKey.hexString, v.string(row, "pub"))
            XCTAssertEqual(id.signature(for: v.hex(row, "msg")).hexString, v.string(row, "sig"))
        }
    }

    func testEd25519Verify() throws {
        for row in v.rows("ed25519_verify") {
            let got = Identity.verify(signature: v.hex(row, "sig"), message: v.hex(row, "msg"), publicKey: v.hex(row, "pub"))
            if let expected = row["verified"] as? Bool {
                XCTAssertEqual(got, expected, row.description)
            } else {
                // The web client throws on a wrong length where CryptoKit says
                // false; both refuse, which is the part that matters.
                XCTAssertFalse(got, "a case the web client throws on must still be refused here: \(row["name"] ?? "")")
            }
        }
    }

    func testX25519PublicKeys() throws {
        for row in v.rows("x25519_pub") {
            XCTAssertEqual(Montgomery.publicKey(secret: v.hex(row, "secret"))?.hexString, v.string(row, "pub"))
        }
    }

    /// The group order is the one constant in the signer with no vector of its
    /// own, so here is its defining property instead: the base point times it is
    /// the identity, and reducing it by itself is zero. A wrong digit here shows
    /// up as a wrong public key and nothing else.
    func testScalarOrderIsTheCurveOrder() throws {
        // Projective coordinates: the identity is any (0 : c : c : 0), so the
        // comparison belongs on the encoded point, which is all anyone sees.
        XCTAssertEqual(EdwardsPoint.basePoint.multiplied(byScalar: ScalarModL.order).compressed(),
                       EdwardsPoint.identity.compressed(),
                       "the base point times the group order is the identity")
        let orderLE = "edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010"
        XCTAssertEqual(ScalarModL.reduce(Data(hex: orderLE)!), [0, 0, 0, 0], "the order by itself is zero")
        let big = ScalarModL.reduce(Data(repeating: 0xff, count: 32))
        XCTAssertEqual(ScalarModL.leBytes(big).last!, 0x0f, "2^256 - 1 mod the order: below 2^252 + 16")
    }

    /// CryptoKit's Ed25519 on this OS is the randomized variant: the same key
    /// and message give a different signature each call, all of them valid.
    /// cha7 compares signature bytes, so it signs the deterministic way, and
    /// these are RFC 8032's own two first vectors, plus a 213-byte message,
    /// because an envelope's signing bytes are that long and a hashing mistake
    /// only shows up past the first block.
    func testEd25519IsDeterministic() throws {
        let cases: [(seed: String, msg: String, pub: String, sig: String)] = [
            ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb", "72",
             "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
             "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
            ("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7", "af82",
             "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
             "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"),
            ("f5e52f0986c0bd00d0b821534de7c32ce9bad117d0bd06665745fe3e98dee9a5",
             "5083213490321076c1834be0851b3c1bfae5ba6a939f425826b48f4d86f78b9c6d540f5bbb29c1eb17161b6b6b6f9f6a4d5c5b5d6c8d9ea0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7",
             "3b6d1d7b692b237bfc81b3d57f2a009770b8fd84a384623775b99332581f1aa3",
             "4ca39a50169a2424cbc58a3d6ab95b5f418877c2bc8bc499fc5a1e52739293de49d8b64308f1a58cd0ffad573fdd293171662699a8a10dc414e05f8d31f00e00"),
        ]
        for c in cases {
            let id = try Identity(seed: Data(hex: c.seed)!)
            XCTAssertEqual(id.publicKey.hexString, c.pub, c.seed)
            let message = Data(hex: c.msg)!
            XCTAssertEqual(id.signature(for: message).hexString, c.sig, c.seed)
            XCTAssertEqual(id.signature(for: message), id.signature(for: message), "signing twice must give the same bytes")
            // And the web client's verifier accepts what this produced.
            XCTAssertTrue(Identity.verify(signature: Data(hex: c.sig)!, message: message, publicKey: Data(hex: c.pub)!), c.seed)
        }
    }

    func testEdwardsToMontgomery() throws {
        for row in v.rows("ed_to_montgomery") {
            XCTAssertEqual(
                Montgomery.uCoordinate(ofEdwardsKey: v.hex(row, "ed_pub"))?.hexString,
                v.string(row, "mont_pub"),
                row.description
            )
        }
        for row in v.rows("to_montgomery_secret") {
            // The account's X25519 secret is the Ed25519 scalar: seed, hashed,
            // clamped. And its public key is the conversion of the Ed25519 one.
            let secret = Montgomery.secret(fromEd25519Seed: v.hex(row, "seed"))
            XCTAssertEqual(secret?.hexString, v.string(row, "secret"))
            XCTAssertEqual(Montgomery.publicKey(secret: secret!)?.hexString, v.string(row, "pub_of_secret"))
        }
    }

    func testSharedSecretsIncludingAwkwardPoints() throws {
        for row in v.rows("x25519_shared") {
            let got = Montgomery.sharedSecret(secret: v.hex(row, "secret"), u: v.hex(row, "u"))
            let expected = v.optionalHex(row, "shared")
            XCTAssertEqual(got, expected, row.description)
            if expected == nil {
                XCTAssertNotNil(row["error"], "the web client refused it, so say why: \(row["name"] ?? "")")
            }
        }
    }

    // ---------- XChaCha20-Poly1305 ----------

    func testXChaCha20Poly1305() throws {
        for row in v.rows("xchacha20poly1305") {
            let key = v.hex(row, "key")
            let nonce = v.hex(row, "nonce")
            let ad = v.hex(row, "ad")
            let pt = v.hex(row, "pt")
            let sealed = try XChaCha20Poly1305.seal(pt, key: key, nonce: nonce, ad: ad)
            XCTAssertEqual(sealed.hexString, v.string(row, "ct"), row.description)
            XCTAssertEqual(XChaCha20Poly1305.open(sealed, key: key, nonce: nonce, ad: ad), pt, "open \(row["name"] ?? "")")
        }
    }

    func testXChaCha20Poly1305Refuses() throws {
        for row in v.rows("xchacha20poly1305_reject") {
            let got = XChaCha20Poly1305.open(v.hex(row, "ct"), key: v.hex(row, "key"), nonce: v.hex(row, "nonce"), ad: v.hex(row, "ad"))
            XCTAssertNil(got, "should not decrypt: \(row["name"] ?? "")")
        }
    }

    /// One box written out in full instead of as a table: what `ct` is made of
    /// (the ciphertext, then the 16-byte tag) and that the associated data is
    /// really bound into it, since dropping the ad must break the tag.
    func testAeadReferenceShape() throws {
        let row = v.dict("aead_reference")
        let key = v.hex(row, "key")
        let nonce = v.hex(row, "nonce")
        let ad = v.hex(row, "ad")
        let pt = v.hex(row, "pt")
        let sealed = try XChaCha20Poly1305.seal(pt, key: key, nonce: nonce, ad: ad)
        XCTAssertEqual(sealed.hexString, v.string(row, "ct"))
        XCTAssertEqual(sealed.count, pt.count + 16, "the tag is 16 bytes and goes last")
        XCTAssertNil(XChaCha20Poly1305.open(sealed, key: key, nonce: nonce, ad: Data()), "no ad, no decryption")
    }

    func testBlobChunking() throws {
        let blob = v.dict("blob")
        let prefix = Data(hex: blob["nonce_prefix_hex"] as? String ?? "")!
        let rows = blob["chunk_nonce"] as? [[String: Any]] ?? []
        for row in rows {
            XCTAssertEqual(Blob.chunkNonce(prefix: prefix, index: v.int(row, "idx")).hexString, v.string(row, "hex"))
        }
        let chunks = blob["chunk_aead"] as? [String: Any] ?? [:]
        let key = Data(hex: chunks["key"] as? String ?? "")!
        let id = chunks["id"] as? String ?? ""
        let total = (chunks["total"] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(Data(hex: chunks["prefix"] as? String ?? "")!, prefix)
        for row in (chunks["chunks"] as? [[String: Any]]) ?? [] {
            let idx = v.int(row, "idx")
            XCTAssertEqual(Blob.chunkNonce(prefix: prefix, index: idx).hexString, v.string(row, "nonce"))
            XCTAssertEqual(Blob.ad(id: id, index: idx, total: total).hexString, v.string(row, "ad"))
            let sealed = try XChaCha20Poly1305.seal(
                v.hex(row, "pt"),
                key: key,
                nonce: Blob.chunkNonce(prefix: prefix, index: idx),
                ad: Blob.ad(id: id, index: idx, total: total)
            )
            XCTAssertEqual(sealed.hexString, v.string(row, "ct"), "chunk \(idx)")
        }
        XCTAssertEqual(Blob.putSigningBytes(to: "", id: id, index: 1, total: 7, ts: 0, bodyHash: "").isEmpty, false)
    }

    // ---------- epochs and the chain of rotating keys ----------

    func testEpochMath() throws {
        let e = v.dict("epochs")
        for row in (e["epoch_of"] as? [[String: Any]]) ?? [] {
            XCTAssertEqual(Cha7Time.epoch(ofMs: v.int64(row, "ms")), v.int(row, "e"), row.description)
        }
        for row in (e["rkey_expiry"] as? [[String: Any]]) ?? [] {
            XCTAssertEqual(Cha7Time.rkeyExpiry(v.int(row, "e")), v.int64(row, "expiry"), row.description)
        }
        for row in (e["usable"] as? [[String: Any]]) ?? [] {
            XCTAssertEqual(Cha7Time.rkeyUsable(v.int(row, "e"), now: v.int64(row, "now")), v.bool(row, "usable"), row.description)
        }
        for row in (e["oldest_needed"] as? [[String: Any]]) ?? [] {
            XCTAssertEqual(Cha7Time.oldestNeeded(now: v.int64(row, "now"), keepMs: v.int64(row, "keep")), v.int(row, "oldest"), row.description)
        }
        for row in (e["current"] as? [[String: Any]]) ?? [] {
            let epochs = ((row["epochs"] as? [Int]) ?? []).map { $0 }
            let expected = row["chosen"] is NSNull ? nil : v.int(row, "chosen")
            XCTAssertEqual(Cha7Time.currentRkey(epochs, now: v.int64(row, "now")), expected, row.description)
        }
    }

    func testRotatingKeyChain() throws {
        let chain = v.dict("chain")
        let seed = Data(hex: chain["seed"] as? String ?? "")!
        let epoch = (chain["epoch"] as? NSNumber)?.intValue ?? 0
        var steps = 0
        for row in (chain["steps"] as? [[String: Any]]) ?? [] {
            steps += 1
            let e = v.int(row, "e")
            let at = RotatingKeys.chain(Chain(epoch: epoch, chainKey: seed), at: e)
            XCTAssertNotNil(at, "epoch \(e)")
            XCTAssertEqual(at?.chainKey.hexString, v.string(row, "chain_key"), "chain key of \(e)")
            XCTAssertEqual(RotatingKeys.secret(Chain(epoch: epoch, chainKey: seed), e)?.hexString, v.string(row, "rotating_secret"), "secret of \(e)")
            XCTAssertEqual(RotatingKeys.publicKey(Chain(epoch: epoch, chainKey: seed), e), v.string(row, "rotating_pub_b64"), "pub of \(e)")
            if let want = v.optionalString(row, "kem_seed") {
                let kem = RotatingKeys.kemSeed(Chain(epoch: epoch, chainKey: seed), e)
                XCTAssertEqual(kem?.hexString, want, "the ML-KEM seed of \(e)")
                XCTAssertEqual(kem.flatMap { try? MLKEM.keyPair(seed: $0) }.map { Base64URL.encode($0.publicKey) },
                               v.optionalString(row, "kem_pub_b64"), "the ML-KEM key of \(e)")
            }
        }
        XCTAssertGreaterThan(steps, 0)
        let c = Chain(epoch: epoch, chainKey: seed)
        XCTAssertNil(RotatingKeys.secret(c, epoch - 1), "a key the chain walked past is gone")
        XCTAssertEqual(RotatingKeys.chain(c, at: epoch), c, "asking for the current epoch changes nothing")
        XCTAssertNil(RotatingKeys.chain(c, at: epoch + RotatingKeys.maxSteps + 1), "too far ahead")
        XCTAssertNotNil(RotatingKeys.chain(c, at: epoch + RotatingKeys.maxSteps), "the last step that is allowed")
        XCTAssertNil(RotatingKeys.secret(c, 1 << 53), "an absurd epoch")
    }

    func testRotatingKeyRecord() throws {
        let rec = v.dict("rkey_record")
        let pub = v.string(rec, "pub")
        let e = v.int(rec, "e")
        let x = v.string(rec, "x")
        let m = v.string(rec, "m")
        let sig = v.string(rec, "sig")
        // One signature over the account, the epoch and BOTH keys.
        XCTAssertEqual(RotatingKeys.signingBytes(pub: pub, epoch: e, x: x, m: m).hexString, v.string(rec, "hex"))
        XCTAssertTrue(RotatingKeys.verifyRkey(pub: pub, e: e, x: x, m: m, sig: sig))
        XCTAssertTrue(v.bool(rec, "verifies"))
        // The record as the app reads it off a hello frame, and prints back.
        let parsed = try XCTUnwrap(Rkey.parse(anyJSON(rec)))
        XCTAssertEqual(parsed.epoch, e)
        XCTAssertEqual(parsed.x, x)
        XCTAssertEqual(parsed.m, m)
        XCTAssertEqual(parsed.sig, sig)
        XCTAssertEqual(JSONValue.stringify(parsed.json), JSONValue.stringify(.object([
            ("e", .number(Double(e))), ("x", .string(x)), ("m", .string(m)), ("sig", .string(sig)),
        ])))

        // And the ways a record is refused: the shape (parseRkey) and the
        // signature (verifyRkey). A record this app cannot parse is still one
        // the sender has to be told about, so both columns are pinned. (The
        // signature covers String(e), so an epoch spelled as a string still
        // verifies — only the parser refuses it.)
        for row in v.rows("rkey_record_rejects") {
            let name = v.string(row, "name")
            let r = row["r"] as? [String: Any] ?? [:]
            XCTAssertEqual(Rkey.parse(anyJSON(row["r"])) != nil, v.bool(row, "parsed"), "\(name): parseRkey")
            let epoch = (r["e"] as? NSNumber)?.intValue ?? (r["e"] as? String).flatMap { Int($0) } ?? 0
            // The account the signature is checked against is the row's own
            // `pub` when it has one ("other account"), else the issuer's.
            let against = v.optionalString(row, "pub") ?? pub
            let got = RotatingKeys.verifyRkey(pub: against, e: epoch, x: r["x"] as? String ?? "",
                                             m: r["m"] as? String ?? "", sig: r["sig"] as? String ?? "")
            XCTAssertEqual(got, v.bool(row, "verifies"), "\(name): the signature")
        }
    }

    // ---------- ML-KEM-768, the post-quantum half of every envelope ----------

    /// A key pair made from its 64-byte seed is the one @noble/post-quantum
    /// makes from the same seed: the same 1184-byte public key.
    func testMlkemKeygenMatchesTheWebClient() throws {
        var seen = 0
        for row in v.rows("mlkem768_keygen") {
            seen += 1
            let pair = try MLKEM.keyPair(seed: v.hex(row, "seed"))
            XCTAssertEqual(pair.publicKey.hexString, v.string(row, "pk"), v.string(row, "name"))
            XCTAssertEqual(pair.publicKey.count, MLKEM.publicKeyBytes)
            XCTAssertTrue(MLKEM.isPublicKey(pair.publicKey))
        }
        XCTAssertEqual(seen, 4)
        // A seed of the wrong length is refused, never padded.
        XCTAssertThrowsError(try MLKEM.keyPair(seed: Data(repeating: 1, count: MLKEM.seedBytes - 1)))
    }

    /// The recorded ciphertexts come from noble's deterministic encapsulation
    /// (CryptoKit's is always randomized), so what is pinned here is the
    /// DECAPSULATION: the secret the recipient derives is the web client's.
    func testMlkemDecapsulationMatchesTheWebClient() throws {
        var seen = 0
        for row in v.rows("mlkem768_decaps") {
            seen += 1
            let pair = try MLKEM.keyPair(seed: v.hex(row, "seed"))
            let secret = try MLKEM.decapsulate(v.hex(row, "kc"), with: pair)
            XCTAssertEqual(secret.hexString, v.string(row, "ss"), v.string(row, "name"))
            XCTAssertEqual(secret.count, MLKEM.sharedSecretBytes)
            // A ciphertext of the wrong length is refused outright.
            XCTAssertThrowsError(try MLKEM.decapsulate(Data(repeating: 0, count: MLKEM.ciphertextBytes - 1), with: pair))
        }
        XCTAssertEqual(seen, 4)
    }

    /// Every epoch has TWO keys, from the same chain key under different
    /// labels: an X25519 one and an ML-KEM-768 one.
    func testTheChainsDailyKeyPair() throws {
        var seen = 0
        for row in v.rows("chain_keys") {
            seen += 1
            let chain = Chain(epoch: v.int(row, "chain_epoch"), chainKey: v.hex(row, "chain_seed"))
            let e = v.int(row, "e")
            guard let pair = RotatingKeys.keyPair(chain, e) else {
                // The one row the chain has walked past: both keys are gone.
                XCTAssertNil(v.optionalString(row, "x"), "only a dead epoch has no key")
                XCTAssertNil(v.optionalString(row, "m"))
                XCTAssertNil(RotatingKeys.secret(chain, e))
                XCTAssertNil(RotatingKeys.kemSeed(chain, e))
                continue
            }
            XCTAssertEqual(pair.pub.x, v.string(row, "x"), "the X25519 key of \(e)")
            XCTAssertEqual(pair.pub.m, v.string(row, "m"), "the ML-KEM key of \(e)")
            XCTAssertEqual(pair.x.hexString, v.string(row, "x_secret"), "the X25519 secret of \(e)")
            XCTAssertEqual(pair.kem.seed.hexString, v.string(row, "kem_seed"), "the ML-KEM seed of \(e)")
            XCTAssertEqual(Base64URL.encode(pair.kem.publicKey), v.string(row, "m"))
        }
        XCTAssertEqual(seen, 4)
    }

    /// `rkeyWithoutPq`: a record from before hybrid sealing has a valid
    /// X25519 key and NO `m` at all — an `m` that is present but null is not
    /// this, and neither is junk.
    func testRkeyWithoutPq() throws {
        for row in v.rows("rkey_without_pq") {
            XCTAssertEqual(Rkey.withoutPq(anyJSON(row["raw"])), v.bool(row, "without"), v.string(row, "name"))
        }
    }

    // ---------- one envelope, both directions ----------

    func testEnvelopeFromTheWebClientOpens() throws {
        let block = v.dict("envelope")
        let recipient = try Identity(seed: Data(hex: block["recipient_seed"] as? String ?? "")!)
        let chain = Chain(
            epoch: (block["chain_epoch"] as? NSNumber)?.intValue ?? 0,
            chainKey: Data(hex: block["chain_seed"] as? String ?? "")!
        )
        let cases = block["cases"] as? [[String: Any]] ?? []
        XCTAssertEqual(cases.count, 2, "the same message, with and without the sender's ML-KEM key")
        for row in cases {
            let name = v.string(row, "name")
            let env = try envelope(from: row["env"] as? [String: Any] ?? [:])
            XCTAssertNotNil(Envelope.parse(v.json(row, "env")), "\(name): the web client's own envelope must parse")
            XCTAssertTrue(env.signatureIsValid, "\(name): the sender's signature must check out")
            XCTAssertEqual(env.signingBytes.hexString, v.string(row, "signing_bytes_hex"),
                           "\(name): the signature covers exactly these bytes")
            XCTAssertEqual(env.aeadAD.hexString, v.string(row, "ad_hex"), "\(name): the associated data")
            // The canonical field lists, in order: `rm` is in both when it
            // rides along, and is the empty string when it does not.
            XCTAssertEqual(row["signing_fields"] as? [String],
                           [String(env.v), env.id, env.from, env.to, String(env.ts), String(env.k), env.ek, env.kc, String(env.re), env.rk, env.rm ?? "", env.ct],
                           "\(name): the signed fields")
            XCTAssertEqual(row["ad_fields"] as? [String],
                           [String(env.v), env.id, env.from, env.to, String(env.ts), String(env.k), env.ek, env.kc, String(env.re), env.rk, env.rm ?? ""],
                           "\(name): the associated fields")
            if case .object(let kv) = env.jsonValue {
                XCTAssertEqual(kv.map { $0.key }, row["fields"] as? [String], "\(name): the wire key order")
            } else { XCTFail("an envelope prints as an object") }
            let opened = env.open(recipient: recipient, recipientPub: block["recipient_pub_b64"] as? String ?? "",
                                  keysFor: { RotatingKeys.keyPair(chain, $0) })
            switch opened {
            case let .success(plain):
                XCTAssertEqual(plain.hexString, block["payload_hex"] as? String, "\(name): the payload must come out byte for byte")
                XCTAssertEqual(String(data: plain, encoding: .utf8), block["payload_json"] as? String)
            case let .failure(error):
                XCTFail("\(name): could not open: \(error)")
            }
        }
        // The block's own envelope is the one that carries `rm`, and the web
        // client checked its signature.
        let issued = try envelope(from: block["env"] as? [String: Any] ?? [:])
        XCTAssertNotNil(issued.rm)
        XCTAssertTrue(v.bool(block, "sig_check"))
        XCTAssertEqual(issued.jsonString(), v.string(block, "envelope_json"))
    }

    func testSealingIsByteForByte() throws {
        let block = v.dict("sealed")
        let sender = try Identity(seed: Data(hex: block["sender_seed"] as? String ?? "")!)
        let recipient = try Identity(seed: Data(hex: block["recipient_seed"] as? String ?? "")!)
        let chain = Chain(
            epoch: (block["chain_epoch"] as? NSNumber)?.intValue ?? 0,
            chainKey: Data(hex: block["chain_seed"] as? String ?? "")!
        )
        let theirs = block["recipient_keys_b64"] as? [String: Any] ?? [:]
        let toKeys = PubKeys(x: theirs["x"] as? String ?? "", m: theirs["m"] as? String ?? "")
        let oneTime = Data(hex: block["onetime_secret"] as? String ?? "")!
        let payload = Data(hex: block["payload_hex"] as? String ?? "")!
        // The encapsulation is pinned in the file (noble's deterministic one;
        // CryptoKit's is always randomized), so the secret it carries is what
        // the derivation below is checked against.
        let kemCiphertext = Data(hex: block["kem_ciphertext_hex"] as? String ?? "")!
        let kemSecret = Data(hex: block["kem_shared_secret_hex"] as? String ?? "")!
        let header = try envelope(from: block["env"] as? [String: Any] ?? [:])

        // The recipient's keys of the epoch sealed to are the chain's.
        let pair = try XCTUnwrap(RotatingKeys.keyPair(chain, v.int(block, "epoch_sealed_to")))
        XCTAssertEqual(pair.pub.x, toKeys.x, "their X25519 key")
        XCTAssertEqual(pair.pub.m, toKeys.m, "their ML-KEM key")
        XCTAssertEqual(Base64URL.encode(kemCiphertext), header.kc, "the ciphertext on the wire is the recorded one")

        // The three secrets that key the envelope, in order.
        let dhOneTime = try XCTUnwrap(Montgomery.sharedSecret(secret: oneTime, u: Base64URL.decode(toKeys.x)!))
        XCTAssertEqual(dhOneTime.hexString, block["dh_onetime_x_rotating"] as? String, "one-time x rotating")
        let account = try XCTUnwrap(Envelope.accountSecret(sender, peerEdB64: recipient.publicKeyB64))
        XCTAssertEqual(account.hexString, block["dh_accounts"] as? String, "account x account")
        var ikm = dhOneTime
        ikm.append(kemSecret)
        ikm.append(account)
        XCTAssertEqual(ikm.hexString, block["ikm"] as? String, "the IKM is the three secrets, in order")

        let derived = Envelope.messageKey(oneTime: dhOneTime, kem: kemSecret, account: account,
                                          from: header.from, to: header.to, k: header.k,
                                          ekB64: header.ek, kcB64: header.kc, toKeys: toKeys)
        XCTAssertEqual(
            Canonical.bytes(context: Ctx.kdf, fields: [header.from, header.to, String(header.k), header.ek, toKeys.x, header.kc, toKeys.m]).hexString,
            block["kdf_info_hex"] as? String,
            "the HKDF info is the envelope header, in order"
        )
        XCTAssertEqual(Base64URL.encode(try XCTUnwrap(Montgomery.publicKey(secret: oneTime))), block["onetime_pub_b64"] as? String)

        // Both rows derive the SAME key and nonce (`rm` is not in the KDF
        // info; it is in the associated data and under the signature).
        let rows = block["rows"] as? [[String: Any]] ?? []
        XCTAssertEqual(rows.count, 2, "with rm and without rm")
        for row in rows {
            let name = v.string(row, "name")
            let env = try envelope(from: row["env"] as? [String: Any] ?? [:])
            XCTAssertEqual(derived.key.hexString, v.string(row, "key"), "\(name): the message key")
            XCTAssertEqual(derived.nonce.hexString, v.string(row, "nonce"), "\(name): the nonce")
            XCTAssertEqual(env.aeadAD.hexString, v.string(row, "ad"), "\(name): the associated data")
            let sealedBytes = try XChaCha20Poly1305.seal(payload, key: derived.key, nonce: derived.nonce, ad: env.aeadAD)
            XCTAssertEqual(Base64URL.encode(sealedBytes), v.string(row, "ct"), "\(name): the ciphertext")
            XCTAssertEqual(env.sig, v.string(row, "sig"), "\(name): the signature")
            XCTAssertEqual(env.jsonString(), v.string(row, "envelope_json"), "\(name): the wire form")

            // Seal it ourselves with the same one-time key and the recorded
            // encapsulation: everything must match, signature included.
            let mine = try XCTUnwrap(Envelope.seal(
                payload: payload, sender: sender, to: env.to, id: env.id, ts: env.ts, epoch: env.k,
                toKeys: toKeys, senderEpoch: env.re, senderRotating: env.rk, senderRotatingKem: env.rm,
                oneTimeSecret: oneTime, kem: (ciphertext: kemCiphertext, sharedSecret: kemSecret)
            ))
            XCTAssertEqual(mine.ek, env.ek, name)
            XCTAssertEqual(mine.kc, env.kc, name)
            XCTAssertEqual(mine.rm, env.rm, name)
            XCTAssertEqual(mine.ct, env.ct, "\(name): the ciphertext is the whole point of this test")
            XCTAssertEqual(mine.sig, env.sig, "\(name): the signature over the header")

            // And the recipient opens it with the chain, epoch k.
            XCTAssertEqual(recipient.publicKeyB64, env.to, "the envelope is addressed to this identity")
            let opened = env.open(recipient: recipient, recipientPub: recipient.publicKeyB64,
                                  keysFor: { RotatingKeys.keyPair(chain, $0) })
            XCTAssertEqual(try opened.get().hexString, payload.hexString, "\(name): opened")
        }
    }

    /// A field of an `env` object is missing, which means vectors.json and this
    /// test have drifted apart: a failure to read is a failure, not a skip.
    private struct MissingField: Error, CustomStringConvertible {
        let description: String
    }

    /// An `env` object from vectors.json. The base64url fields stay strings:
    /// that is the wire form, and the canonical encoding signs those strings.
    private func envelope(from obj: [String: Any]) throws -> Envelope {
        func str(_ k: String) throws -> String {
            guard let s = obj[k] as? String else { throw MissingField(description: "envelope.\(k) is not a string") }
            return s
        }
        func int(_ k: String) throws -> Int {
            guard let n = obj[k] as? NSNumber else { throw MissingField(description: "envelope.\(k) is not a number") }
            return n.intValue
        }
        return Envelope(
            v: try int("v"),
            id: try str("id"),
            from: try str("from"),
            to: try str("to"),
            ts: try int("ts"),
            k: try int("k"),
            ek: try str("ek"),
            kc: try str("kc"),
            re: try int("re"),
            rk: try str("rk"),
            rm: obj["rm"] as? String,
            ct: try str("ct"),
            sig: try str("sig")
        )
    }

    /// Any JSON value from vectors.json as a `JSONValue`: the rows hold
    /// strings, numbers, objects and nulls, and `JSONSerialization` refuses a
    /// bare fragment at the top level, so this walks it. Objects lose their
    /// key order (nothing that reads one here depends on it).
    private func anyJSON(_ any: Any?) -> JSONValue? {
        switch any {
        case nil, is NSNull: return nil
        case let s as String: return .string(s)
        case let n as NSNumber: return .number(n.doubleValue)
        case let list as [Any]: return .array(list.compactMap { anyJSON($0) })
        case let obj as [String: Any]:
            return .object(obj.keys.sorted().map { (key: $0, value: anyJSON(obj[$0]) ?? .null) })
        default: return nil
        }
    }

    // ---------- the version before hybrid sealing (REMOVE AFTER 2026-12-17) ----------

    /// The window: a v3 envelope that was already waiting is opened for seven
    /// days after the cutoff; then it is junk like any other old version.
    func testLegacyWindow() throws {
        let w = v.dict("legacy_window")
        XCTAssertEqual(Cha7Protocol.legacyCutoffMs, Double(v.int64(w, "cutoff")))
        XCTAssertEqual(Cha7Protocol.legacyWindowMs, Double(v.int64(w, "window_ms")))
        XCTAssertEqual(Cha7Protocol.legacyEndMs, Double(v.int64(w, "end")))
        XCTAssertTrue(LegacyEnvelope.isOpen(now: Cha7Protocol.legacyEndMs - 1))
        XCTAssertFalse(LegacyEnvelope.isOpen(now: Cha7Protocol.legacyEndMs))
    }

    /// A v3 envelope, opened the v3 way: X25519 alone, the old contexts, the
    /// old eleven fields — and only while the window is open.
    func testLegacyEnvelopeOpens() throws {
        let block = v.dict("legacy_envelope")
        let recipient = try Identity(seed: Data(hex: block["recipient_seed"] as? String ?? "")!)
        let chain = Chain(
            epoch: (block["chain_epoch"] as? NSNumber)?.intValue ?? 0,
            chainKey: Data(hex: block["chain_seed"] as? String ?? "")!
        )
        let env = try XCTUnwrap(LegacyEnvelope.parse(v.json(block, "env")))
        XCTAssertEqual(JSONValue.stringify(.object([
            ("v", .number(Double(LegacyEnvelope.version))), ("id", .string(env.id)), ("from", .string(env.from)),
            ("to", .string(env.to)), ("ts", .number(Double(env.ts))), ("k", .number(Double(env.k))),
            ("ek", .string(env.ek)), ("re", .number(Double(env.re))), ("rk", .string(env.rk)),
            ("ct", .string(env.ct)), ("sig", .string(env.sig)),
        ])), v.string(block, "envelope_json"), "the wire form is the eleven v3 fields, in order")
        XCTAssertEqual(env.ct, block["ct"] as? String)
        XCTAssertEqual(env.sig, block["sig"] as? String)
        XCTAssertEqual(env.aeadAD.hexString, block["ad"] as? String, "the v3 associated data")

        // The v3 derivation, step by step.
        let pair = try XCTUnwrap(RotatingKeys.keyPair(chain, env.k))
        XCTAssertEqual(pair.pub.x, block["rotating_pub_b64"] as? String, "the rotating key of the epoch")
        let dh = try XCTUnwrap(Montgomery.sharedSecret(secret: pair.x, u: Base64URL.decode(env.ek)!))
        XCTAssertEqual(dh.hexString, block["dh_rotating"] as? String, "one-time x rotating")
        let account = try XCTUnwrap(Envelope.accountSecret(recipient, peerEdB64: env.from))
        XCTAssertEqual(account.hexString, block["dh_accounts"] as? String, "account x account")
        var ikm = dh
        ikm.append(account)
        XCTAssertEqual(ikm.hexString, block["ikm"] as? String, "the v3 IKM is the two secrets")
        let info = Canonical.bytes(context: Ctx.kdfV3, fields: [env.from, env.to, String(env.k), env.ek, pair.pub.x])
        XCTAssertEqual(info.hexString, block["kdf_info_hex"] as? String, "the v3 HKDF info")
        let out = Kdf.hkdfSha256(ikm: ikm, info: info, length: 56)
        XCTAssertEqual(out.subdata(in: 0..<32).hexString, block["key"] as? String)
        XCTAssertEqual(out.subdata(in: 32..<56).hexString, block["nonce"] as? String)
        let sealedBytes = try XChaCha20Poly1305.seal(Data(hex: block["payload_hex"] as? String ?? "")!,
                                                     key: out.subdata(in: 0..<32), nonce: out.subdata(in: 32..<56), ad: env.aeadAD)
        XCTAssertEqual(Base64URL.encode(sealedBytes), env.ct, "the v3 ciphertext")

        // What the driver does with each case: the window, the signature, the
        // shape and the epoch.
        for row in (block["opens"] as? [[String: Any]]) ?? [] {
            let name = v.string(row, "name")
            let opened = openLegacy(v.json(row, "env"), recipient: recipient, chain: chain, now: Double(v.int64(row, "now")))
            XCTAssertEqual(opened != nil, v.bool(row, "opened"), name)
            if let expected = row["payload"], !(expected is NSNull) {
                let text = String(decoding: try! JSONSerialization.data(withJSONObject: expected), as: UTF8.self)
                XCTAssertEqual(opened?.jsonString(), Payload.decode(json: text).payload?.jsonString(), "\(name): the payload")
            } else {
                XCTAssertNil(opened, name)
            }
        }
    }

    /// The driver's `openOld`, spelled out here (it is private there): a v3
    /// envelope addressed to me, opened while the window is.
    private func openLegacy(_ raw: JSONValue, recipient: Identity, chain: Chain, now: Double) -> Payload? {
        guard LegacyEnvelope.isOpen(now: now), let old = LegacyEnvelope.parse(raw),
              old.to == recipient.publicKeyB64, old.signatureIsValid,
              let pair = RotatingKeys.keyPair(chain, old.k),
              let plain = old.open(recipient: recipient, keys: pair)
        else { return nil }
        return Payload.decode(bytes: [UInt8](plain)).payload
    }
}
