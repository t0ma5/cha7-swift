// Stage 2, part two: the transport contract. The shapes the server answers
// with, what each status means, and how the requests are built — paths,
// headers, and the body's exact bytes, because the registry's signature is
// over strings the request must carry verbatim.

import XCTest
@testable import Cha7Core

final class Stage2TransportTests: XCTestCase {
    private let pubA = String(repeating: "a", count: 42) + "A"
    private let pubB = String(repeating: "c", count: 42) + "w"
    private let msgId = String(repeating: "z", count: 21) + "y"

    // ---------- statuses ----------

    func testOutcomeIsTheWebClients() throws {
        XCTAssertNil(SendError.outcome(202), "202 is an accepted send")
        for status in [400, 401, 403, 409, 410, 413, 429, 500, 507] {
            let e = try XCTUnwrap(SendError.outcome(status))
            XCTAssertEqual(e.status, status)
        }
        // The retry half of the contract: what the outbox may try again.
        XCTAssertTrue(SendError.outcome(429)!.retry)
        XCTAssertTrue(SendError.outcome(507)!.retry, "a full inbox is a later, not a lost message")
        XCTAssertTrue(SendError.outcome(410)!.retry, "a stale key is re-looked-up and sent again")
        XCTAssertFalse(SendError.outcome(400)!.retry)
        XCTAssertFalse(SendError.outcome(403)!.retry, "a removed member does not retry into forever")
        XCTAssertTrue(SendError.noConnection.retry)
    }

    // ---------- the JSON answers ----------

    func testKeyAnswer() throws {
        // Canonical spellings, so the parse is about the shape and not about
        // the spare bits of the last character.
        let x = Base64URL.encode(Data(repeating: 7, count: 32))
        let m = Base64URL.encode(Data(repeating: 7, count: MLKEM.publicKeyBytes))
        let sig = Base64URL.encode(Data(repeating: 7, count: 64))
        let good = #"{"e":20002,"x":"\#(x)","m":"\#(m)","sig":"\#(sig)"}"#
        // The lookup hands the record over as it came — raw, so a record from
        // before hybrid sealing still reaches the key ring, which is what tells
        // the sender the other side has to update.
        guard case .answer(let raw) = Net.KeyLookup.read(body: Data(good.utf8), status: 200) else {
            return XCTFail("a 200 with a JSON body is the record as the inbox wrote it")
        }
        let parsed = try XCTUnwrap(Rkey.parse(raw))
        XCTAssertEqual(parsed.epoch, 20_002)
        // The answer the inbox writes re-prints as itself, key order included.
        XCTAssertEqual(JSONValue.stringify(parsed.json), good)
        XCTAssertNil(Rkey.parse(JSONValue.tryParse(#"{"e":20002,"x":"\#(x)","sig":"\#(sig)"}"#)), "half a record")
        XCTAssertNil(Rkey.parse(.null))
        // Nothing published is a 404, and a body that is not JSON is nothing
        // either; any other status is the reason.
        if case .none = Net.KeyLookup.read(body: Data(), status: 404) {} else { XCTFail("404: nothing published") }
        if case .none = Net.KeyLookup.read(body: Data("nope".utf8), status: 200) {} else { XCTFail("a 200 that is not JSON is nothing") }
        guard case .error(let e) = Net.KeyLookup.read(body: Data(), status: 500) else { return XCTFail("500 is an error") }
        XCTAssertEqual(e.status, 500)
    }

    func testBatchAnswer() throws {
        let v = try XCTUnwrap(JSONValue.tryParse(#"{"s":[202,202,507]}"#))
        XCTAssertEqual(BatchAnswer.parse(v, expecting: 3)?.statuses, [202, 202, 507])
        XCTAssertNil(BatchAnswer.parse(v, expecting: 2), "one answer per envelope, or the answer is junk")
        XCTAssertNil(BatchAnswer.parse(JSONValue.tryParse(#"{"s":[202,"x"]}"#), expecting: 2))
        XCTAssertNil(BatchAnswer.parse(JSONValue.tryParse(#"{"s":202}"#), expecting: 1), "an array, not a bare number")
        XCTAssertNil(BatchAnswer.parse(JSONValue.tryParse("{}"), expecting: 1))
        // Each entry must read as an HTTP status: a float or a nonsense number
        // is the server saying something this client cannot act on.
        XCTAssertNil(BatchAnswer.parse(JSONValue.tryParse(#"{"s":[202.5]}"#), expecting: 1))
    }

    func testJoinAnswer() throws {
        let cert = Base64URL.encode(Data(repeating: 7, count: 32))
        let good = #"{"cert":"\#(cert)","admin":true}"#
        let parsed = try XCTUnwrap(JoinAnswer.parse(JSONValue.tryParse(good)))
        XCTAssertTrue(parsed.admin)
        XCTAssertEqual(parsed.cert, cert)
        XCTAssertNil(JoinAnswer.parse(JSONValue.tryParse(#"{"cert":"\#(cert)"}"#)), "no admin flag")
        XCTAssertNil(JoinAnswer.parse(JSONValue.tryParse(#"{"cert":"short","admin":false}"#)))
        // A non-canonical spelling is not a certificate. The rule is the web
        // client's `canonB64url`: decode, re-encode, and the string must come
        // back identical. 32 bytes need 256 bits, and the 43rd character
        // carries 6, so only the 16 values whose low 4 bits are clear
        // (A, Q, g, w …) survive — "_" is 63 and does not.
        var nonCanonical = String(repeating: "A", count: 42) + "_"
        XCTAssertNotNil(Base64URL.canonical(String(repeating: "A", count: 42) + "8", bytes: 32), "8 is 60: the spare bits are clear")
        XCTAssertNil(JoinAnswer.parse(JSONValue.tryParse(#"{"cert":"\#(nonCanonical)","admin":false}"#)))
        nonCanonical = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA_"
        XCTAssertNil(JoinAnswer.parse(JSONValue.tryParse(#"{"cert":"\#(nonCanonical)","admin":false}"#)))
    }

    func testInviteAnswer() throws {
        XCTAssertEqual(InviteAnswer.parse(JSONValue.tryParse(#"{"exp":1700086400000}"#))?.exp, 1_700_086_400_000)
        XCTAssertNil(InviteAnswer.parse(JSONValue.tryParse("{}")))
        XCTAssertNil(InviteAnswer.parse(JSONValue.tryParse(#"{"exp":1.5}"#)))
    }

    func testMemberRows() throws {
        let text = #"{"members":[{"pub":"\#(pubA)","joined":1,"admin":true},{"pub":"\#(pubB)","joined":2,"admin":false,"invitedBy":"\#(pubA)"}]}"#
        let root = try XCTUnwrap(JSONValue.tryParse(text))
        guard case .array(let items)? = root["members"] else { return XCTFail("the fixture is the worker's own shape") }
        let rows = try items.map { try XCTUnwrap(MemberRow.parse($0)) }
        XCTAssertNil(rows[0].invitedBy, "absent for the admin")
        XCTAssertEqual(rows[1].invitedBy, pubA)
        XCTAssertEqual(rows.map { JSONValue.stringify($0.json) }, [
            #"{"pub":"\#(pubA)","joined":1,"admin":true}"#,
            #"{"pub":"\#(pubB)","joined":2,"admin":false,"invitedBy":"\#(pubA)"}"#,
        ], "re-printed the way the worker wrote it: invitedBy only when there is one")
        // A junk key inside is the whole row's fault, not the list's to guess at.
        XCTAssertNil(MemberRow.parse(JSONValue.tryParse(#"{"pub":"nope","joined":1,"admin":false}"#)))
    }

    func testInviteRowsPrintNullBy() throws {
        // The worker writes `by: r.created_by` — the key is there even when the
        // value is null, so a round trip must keep it. (The id ends in "w":
        // 32 canonical bytes, the way a real hash comes out of toB64url.)
        let row = InviteRow(id: String(repeating: "h", count: 42) + "w", created: 5, exp: 9, by: nil)
        XCTAssertEqual(JSONValue.stringify(row.json), #"{"id":"\#(String(repeating: "h", count: 42) + "w")","created":5,"exp":9,"by":null}"#)
        let back = try XCTUnwrap(InviteRow.parse(row.json))
        XCTAssertEqual(back, row)
    }

    func testTurnAnswer() throws {
        let good = #"{"iceServers":[{"urls":["turn:relay.example:3478?transport=udp"],"username":"u:me","credential":"pw"}],"exp":1700003600000}"#
        let parsed = try XCTUnwrap(TurnAnswer.parse(JSONValue.tryParse(good)))
        XCTAssertEqual(parsed.iceServers.count, 1)
        XCTAssertEqual(parsed.iceServers[0].urls, ["turn:relay.example:3478?transport=udp"])
        XCTAssertEqual(parsed.iceServers[0].username, "u:me")
        XCTAssertEqual(parsed.exp, 1_700_003_600_000)
        XCTAssertEqual(JSONValue.stringify(parsed.iceServers[0].json),
                       #"{"urls":["turn:relay.example:3478?transport=udp"],"username":"u:me","credential":"pw"}"#)
        // "No TURN set up" is an empty list and exp 0, not a missing field.
        let none = try XCTUnwrap(TurnAnswer.parse(JSONValue.tryParse(#"{"iceServers":[],"exp":0}"#)))
        XCTAssertTrue(none.iceServers.isEmpty)
        XCTAssertEqual(none.exp, 0)
        XCTAssertNil(TurnAnswer.parse(JSONValue.tryParse(#"{"iceServers":[{}],"exp":0}"#)), "a server with no urls")
    }

    func testConfigAnswer() throws {
        let text = #"{"config":{"connectsPerMinute":99999,"strangerMessages":4},"defaults":{"connectsPerMinute":30}}"#
        let parsed = try XCTUnwrap(ConfigAnswer.parse(JSONValue.tryParse(text)))
        // The clamps are parseConfig's, and they run on the way through an answer:
        // 99999 connects per minute becomes the range's top, and unknown keys
        // (and missing ones) become defaults.
        XCTAssertEqual(parsed.config.connectsPerMinute, 120, "clamped")
        XCTAssertEqual(parsed.config.strangerMessages, 4, "kept")
        XCTAssertEqual(parsed.config.retentionDays, 30, "missing takes the default")
        XCTAssertEqual(parsed.defaults, ServerConfig.defaultConfig)
        XCTAssertNil(ConfigAnswer.parse(JSONValue.tryParse(#"{"config":{}}"#)), "defaults is not optional")
    }

    // ---------- building requests ----------

    func testSendRequest() throws {
        let env = Envelope(v: Cha7Protocol.protocolVersion, id: msgId, from: pubA, to: pubB, ts: 1_700_000_000_000, k: 20_001,
                           ek: String(repeating: "e", count: 43), kc: String(repeating: "k", count: 1451), re: 20_000,
                           rk: String(repeating: "r", count: 43), ct: String(repeating: "A", count: Cha7Protocol.ctChars[0]), sig: String(repeating: "s", count: 86))
        let one = ApiRequest.send(to: pubB, envs: [env], push: true, cert: "cert")
        XCTAssertEqual(one.path, "/inbox/\(pubB)/send")
        XCTAssertEqual(one.method, .post)
        XCTAssertEqual(one.header("cha7-push"), "1", "headers match like HTTP: case-insensitively")
        XCTAssertEqual(one.header("Cha7-Member"), "cert")
        // One envelope is an object, not a one-element array: that is what
        // decides whether the answer is a status or a JSON body.
        let body = try XCTUnwrap(one.body)
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("{\"v\":\(Cha7Protocol.protocolVersion),"), "a lone envelope prints as the envelope itself")
        let two = ApiRequest.send(to: pubB, envs: [env, env], push: false, cert: "cert")
        XCTAssertTrue(String(decoding: two.body!, as: UTF8.self).hasPrefix("[{\"v\":\(Cha7Protocol.protocolVersion),"))
        XCTAssertEqual(two.header(Cha7Header.push), "0")
    }

    func testKeyLookupAndBlobRequests() throws {
        let k = ApiRequest.keyLookup(to: pubB, from: pubA, ts: 1_700_000_000_000, sig: "sig", cert: "cert")
        XCTAssertEqual(k.path, "/inbox/\(pubB)/key")
        XCTAssertEqual(k.header(Cha7Header.ts), "1700000000000", "the header is the same number the signature covers")
        XCTAssertNil(k.body)

        let put = ApiRequest.blobPut(to: pubB, id: msgId, index: 2, total: 7, n: 7, from: pubA, ts: 5, sig: "s", cert: "c", readers: [pubA, "x".padding(toLength: 43, withPad: "x", startingAt: 0)], body: Data([1, 2, 3]))
        XCTAssertEqual(put.path, "/inbox/\(pubB)/blob/\(msgId)/2?n=7")
        XCTAssertEqual(put.method, .put)
        XCTAssertEqual(put.header(Cha7Header.readers)?.split(separator: ",").count, 2)
        XCTAssertEqual(put.body, Data([1, 2, 3]))
        let plain = ApiRequest.blobPut(to: pubB, id: msgId, index: 0, total: 1, n: 1, from: pubA, ts: 5, sig: "s", cert: "c", readers: nil, body: Data())
        XCTAssertNil(plain.header(Cha7Header.readers), "no readers header on a plain upload")

        let mine = ApiRequest.blobGet(at: pubA, id: msgId, index: 1, ts: 5, nonce: "n", sig: "s", from: nil, cert: nil)
        XCTAssertEqual(mine.path, "/inbox/\(pubA)/blob/\(msgId)/1")
        XCTAssertNil(mine.header(Cha7Header.from), "the owner's GET carries no From")
        let theirs = ApiRequest.blobGet(at: pubB, id: msgId, index: 1, ts: 5, nonce: "n", sig: "s", from: pubA, cert: "c")
        XCTAssertEqual(theirs.header(Cha7Header.from), pubA)
        XCTAssertEqual(theirs.header(Cha7Header.member), "c")
    }

    func testRegistryBodiesAreTheSignedShape() throws {
        let join = ApiRequest.join(kind: "invite", secret: "sec", pub: pubA, ts: 7, sig: "sg")
        XCTAssertEqual(join.path, "/api/join")
        XCTAssertEqual(String(decoding: join.body!, as: UTF8.self),
                       #"{"kind":"invite","secret":"sec","pub":"\#(pubA)","ts":7,"sig":"sg"}"#)
        XCTAssertEqual(ApiRequest.join(kind: "bootstrap", secret: "sec", pub: pubA, ts: 7, sig: "sg").path, "/api/bootstrap")

        // The config action's `set` is a STRING holding JSON — the signature
        // is over that string verbatim, so the request must print it as a
        // string, not splice it in as an object.
        let cfg = ApiRequest.serverConfig(by: pubA, ts: 7, nonce: "nn", sig: "sg", set: #"{"maxFileMB":5}"#)
        let body = String(decoding: cfg.body!, as: UTF8.self)
        XCTAssertTrue(body.hasPrefix(#"{"by":"\#(pubA)","ts":7,"nonce":"nn","sig":"sg","set":""#))
        XCTAssertTrue(body.contains(#"\"maxFileMB\":5}"#), "the inner quotes are escaped: it is one string")
        let empty = ApiRequest.serverConfig(by: pubA, ts: 7, nonce: "nn", sig: "sg", set: "")
        XCTAssertTrue(String(decoding: empty.body!, as: UTF8.self).hasSuffix(#","set":""}"#))

        let remove = ApiRequest.registryAction("/api/remove", by: pubA, ts: 7, nonce: "nn", sig: "sg", extra: [("target", .string(pubB))])
        XCTAssertEqual(String(decoding: remove.body!, as: UTF8.self),
                       #"{"by":"\#(pubA)","ts":7,"nonce":"nn","sig":"sg","target":"\#(pubB)"}"#)
    }

    func testLinkRequestsAndWsUrl() throws {
        let put = ApiRequest.linkPut(id: msgId, part: 1, total: 3, from: pubA, ts: 9, sig: "sg", body: Data([0xFF]))
        XCTAssertEqual(put.path, "/api/linkput?id=\(msgId)&part=1&n=3")
        XCTAssertNil(put.header(Cha7Header.member), "a link drop needs no certificate: the signature is the login")
        XCTAssertEqual(ApiRequest.linkGet(id: msgId, part: 0).path, "/api/linkget?id=\(msgId)&part=0")
        XCTAssertEqual(ApiRequest.linkDone(id: msgId).path, "/api/linkdone?id=\(msgId)")

        // The socket URL: what the worker verifies is ts+n+s, and the sig
        // covers the Origin — the server's own origin, which is where this
        // client is pointed.
        let url = ApiRequest.wsURL(server: "https://cha7.example", pub: pubA, ts: 11, nonce: "abc", sig: "sg", device: msgId)
        XCTAssertEqual(url, "wss://cha7.example/inbox/\(pubA)/ws?ts=11&n=abc&s=sg&d=\(msgId)")
        XCTAssertEqual(ApiRequest.wsURL(server: "http://localhost:8787", pub: pubA, ts: 11, nonce: "abc", sig: "sg", device: msgId),
                       "ws://localhost:8787/inbox/\(pubA)/ws?ts=11&n=abc&s=sg&d=\(msgId)")
    }

    func testQueryEncoding() throws {
        // Ids are base64url and pass untouched; the odd byte gets %XX'd the
        // way URLSearchParams would write it.
        XCTAssertEqual(ApiRequest.queryValue("\(msgId)-_"), "\(msgId)-_")
        XCTAssertEqual(ApiRequest.queryValue("a b"), "a%20b")
    }
}
