// Stage 2, part one: the rotating-key record and the WebSocket frames. The
// vectors pin the record's shape; the frames have no vector section, so the
// tests here are round-trips and the worker's own refusals — every frame the
// app writes must survive `parseClientFrame`, the same parser the server runs
// over it, and the shapes the server writes must survive ours.

import XCTest
@testable import Cha7Core

final class Stage2FramesTests: XCTestCase {
    let v = Vectors.shared
    /// A syntactically valid ML-KEM-768 public key (1579 characters) and
    /// ciphertext (1451): the frames check the shape, never the bytes.
    private var mKey: String { String(repeating: "m", count: 1579) }
    private var kc: String { String(repeating: "k", count: 1451) }

    // ---------- the rkey record (shared/src/rkey.ts) ----------

    func testRkeyRecordParsesTheVectors() throws {
        let rec = v.dict("rkey_record")
        // The same record the web client signed, read the way a client reads
        // it off a hello frame.
        let json = JSONValue.object([
            ("e", .number(Double(rec["e"] as? Int ?? 0))),
            ("x", .string(rec["x"] as? String ?? "")),
            ("m", .string(rec["m"] as? String ?? "")),
            ("sig", .string(rec["sig"] as? String ?? "")),
        ])
        let parsed = try XCTUnwrap(Rkey.parse(json))
        XCTAssertEqual(parsed.epoch, rec["e"] as? Int)
        XCTAssertEqual(parsed.x, rec["x"] as? String)
        XCTAssertEqual(parsed.m, rec["m"] as? String)
        XCTAssertEqual(parsed.sig, rec["sig"] as? String)
        // Its wire form is what we print: the same four keys, this order.
        XCTAssertEqual(JSONValue.stringify(parsed.json), JSONValue.stringify(json))

        // The record re-encoded and re-read is itself, and the RkeyState's
        // `to` must not be before its epoch.
        let state = try XCTUnwrap(RkeyState.parse(.object([
            ("e", .number(7)), ("x", .string("x".padding(toLength: 43, withPad: "x", startingAt: 0))),
            ("m", .string(mKey)),
            ("sig", .string("s".padding(toLength: 86, withPad: "s", startingAt: 0))), ("to", .number(9)),
        ])))
        XCTAssertEqual(state.key.epoch, 7)
        XCTAssertEqual(state.to, 9)
        XCTAssertNil(RkeyState.parse(.object([
            ("e", .number(7)), ("x", .string("x".padding(toLength: 43, withPad: "x", startingAt: 0))),
            ("m", .string(mKey)),
            ("sig", .string("s".padding(toLength: 86, withPad: "s", startingAt: 0))), ("to", .number(6)),
        ])), "a state that ends before its own epoch is nonsense")
    }

    func testRkeyRecordRejects() throws {
        // The `parsed` column of rkey_record_rejects: shape rules only.
        // "epoch 0" is the one the signature alone would not catch.
        let good = JSONValue.object([
            ("e", .number(20_002)),
            ("x", .string(String(repeating: "A", count: 43))),
            ("m", .string(mKey)),
            ("sig", .string(String(repeating: "B", count: 86))),
        ])
        XCTAssertNotNil(Rkey.parse(good))
        XCTAssertNil(Rkey.parse(.object([("e", .number(0)), ("x", good["x"]!), ("m", good["m"]!), ("sig", good["sig"]!)])), "epoch 0 is a handoff, never a published key")
        XCTAssertNil(Rkey.parse(.object([("e", .number(1.5)), ("x", good["x"]!), ("m", good["m"]!), ("sig", good["sig"]!)])), "a fraction is not an epoch")
        XCTAssertNil(Rkey.parse(.object([("e", .number(20_002)), ("x", .string("short")), ("m", good["m"]!), ("sig", good["sig"]!)])))
        XCTAssertNil(Rkey.parse(.object([("e", .number(20_002)), ("x", good["x"]!), ("m", good["m"]!), ("sig", .string("tooshort"))])))
        // A record from before hybrid sealing is not a record: nothing may be
        // sealed to X25519 alone, so it is refused here (and `withoutPq` is
        // what tells the sender why).
        XCTAssertNil(Rkey.parse(.object([("e", .number(20_002)), ("x", good["x"]!), ("sig", good["sig"]!)])), "no ML-KEM key at all")
        XCTAssertNil(Rkey.parse(.object([("e", .number(20_002)), ("x", good["x"]!), ("m", .null), ("sig", good["sig"]!)])), "m: null is not an m")
        XCTAssertNil(Rkey.parse(.object([("e", .number(20_002)), ("x", good["x"]!), ("m", .string(String(repeating: "m", count: 1578))), ("sig", good["sig"]!)])), "an m of the wrong length")
        XCTAssertTrue(Rkey.withoutPq(.object([("e", .number(20_002)), ("x", good["x"]!), ("sig", good["sig"]!)])))
        XCTAssertFalse(Rkey.withoutPq(good), "a v2 record is not one from before hybrid sealing")
        XCTAssertNil(Rkey.parse(.string("nope")))
    }

    func testCurrentRkey() throws {
        let x = String(repeating: "A", count: 43)
        let sig = String(repeating: "B", count: 86)
        let mk = { (e: Int) in Rkey(epoch: e, x: x, m: self.mKey, sig: sig) }
        // The chain of days the record names: now must be inside an epoch for
        // a key to be "usable", so pick now = epoch 100.5 days.
        let now = Cha7Protocol.rotateMs * 100.5
        XCTAssertEqual(Rkey.current([mk(99), mk(100), mk(101)], now: now)?.epoch, 100, "the newest key that is due, not the one from tomorrow")
        XCTAssertNil(Rkey.current([mk(101)], now: now), "the future is not usable")
        // epoch 1 of a long-dead chain is past its expiry, so nothing is usable.
        XCTAssertNil(Rkey.current([mk(1)], now: now))
    }

    // ---------- the frames the client writes ----------

    private var pubA: String { String(repeating: "a", count: 42) + "b" }
    private var pubB: String { String(repeating: "c", count: 42) + "d" }
    private var msgId: String { String(repeating: "z", count: 21) + "y" }

    func testClientFramesRoundTrip() throws {
        let env = Envelope(v: Cha7Protocol.protocolVersion, id: msgId, from: pubA, to: pubA, ts: 1_700_000_000_000, k: 0,
                           ek: String(repeating: "e", count: 43), kc: kc, re: 20_000,
                           rk: String(repeating: "r", count: 43), ct: String(repeating: "A", count: Cha7Protocol.ctChars[0]), sig: String(repeating: "s", count: 86))
        let cases: [ClientFrame] = [
            .ack(keys: [AckKey(from: pubA, id: msgId), AckKey(from: pubB, id: msgId, k: 7)]),
            .away, .here, .pushtest,
            .blobdone(id: msgId),
            .push(endpoint: "https://push.example/endpoint",
                  p256dh: String(repeating: "p", count: 87), auth: String(repeating: "q", count: 22)),
            .pushStop,
            .unlink(id: msgId, ts: 1_700_000_000_000, sig: String(repeating: "s", count: 86)),
            .contacts(accepted: [pubA], blocked: [pubB], group: []),
            .contacts(accepted: [], blocked: [], group: [pubA]),
            .contact(pub: pubA, state: .group),
            .contact(pub: pubA, state: nil),
            .selfEnvelope(env, retry: false),
            .selfEnvelope(env, retry: true),
            .rkeys(mode: .add, keys: [Rkey(epoch: 20_001, x: String(repeating: "x", count: 43), m: mKey, sig: String(repeating: "s", count: 86))]),
        ]
        for frame in cases {
            let text = frame.jsonString
            let back = try XCTUnwrap(ClientFrame.parse(text), "the server would refuse: \(text)")
            XCTAssertEqual(back, frame, "a frame the app writes must read back as itself")
            // And its wire form is stable: parse of our own bytes re-prints
            // them (key order, and the fields the TypeScript omits).
            XCTAssertEqual(back.jsonString, text, "the wire form is the contract")
        }
        // A self frame whose envelope is not from-me-to-me is refused, like
        // the worker refuses it.
        var other = env
        other.to = pubB
        XCTAssertNil(ClientFrame.parse(ClientFrame.selfEnvelope(other, retry: false).jsonString))
        // An empty contacts list is not printed, and reads back empty.
        XCTAssertEqual(ClientFrame.contacts(accepted: [], blocked: [], group: []).jsonString,
                       "{\"t\":\"contacts\",\"accepted\":[],\"blocked\":[]}")
        // ack with a 0 seq drops the key the way the TypeScript's `k ?` does.
        XCTAssertEqual(ClientFrame.ack(keys: [AckKey(from: pubA, id: msgId, k: 0)]).jsonString,
                       "{\"t\":\"ack\",\"keys\":[{\"from\":\"\(pubA)\",\"id\":\"\(msgId)\"}]}")
    }

    func testClientFrameRefusals() throws {
        // The same refusals parseClientFrame performs: a frame with a bad key
        // inside is refused whole, never repaired.
        XCTAssertNil(ClientFrame.parse("nope"))
        XCTAssertNil(ClientFrame.parse("[1]"))
        XCTAssertNil(ClientFrame.parse("{}"), "no t at all")
        XCTAssertNil(ClientFrame.parse("{\"t\":\"from-the-future\"}"))
        XCTAssertNil(ClientFrame.parse("{\"t\":\"ack\",\"keys\":[{\"from\":\"\(pubA)\",\"id\":\"short\"}]}"))
        XCTAssertNil(ClientFrame.parse("{\"t\":\"ack\",\"keys\":[{\"from\":\"nope\",\"id\":\"\(msgId)\"}]}"))
        XCTAssertNil(ClientFrame.parse("{\"t\":\"ack\",\"keys\":[{\"from\":\"\(pubA)\",\"id\":\"\(msgId)\",\"k\":-1}]}"))
        XCTAssertNil(ClientFrame.parse("{\"t\":\"ack\"}"), "keys has to be there, even empty")
        XCTAssertNotNil(ClientFrame.parse("{\"t\":\"ack\",\"keys\":[]}"), "an empty ack is legal")
        XCTAssertNil(ClientFrame.parse("{\"t\":\"contact\",\"pub\":\"\(pubA)\",\"state\":\"maybe\"}"))
        XCTAssertNil(ClientFrame.parse("{\"t\":\"rkeys\",\"mode\":\"add\",\"keys\":[]}"), "the worker refuses an empty rkeys")
        // The caps the worker enforces: one over is a refusal.
        let many = (0..<Cha7Protocol.maxContacts + 1).map { _ in "\"\(pubA)\"" }.joined(separator: ",")
        XCTAssertNil(ClientFrame.parse("{\"t\":\"contacts\",\"accepted\":[\(many)],\"blocked\":[]}"))
        // push: a 1025-character endpoint is too long, null is a stop.
        XCTAssertNotNil(ClientFrame.parse("{\"t\":\"push\",\"endpoint\":null}"))
        XCTAssertNil(ClientFrame.parse("{\"t\":\"push\",\"endpoint\":\"\(String(repeating: "e", count: 1025))\"}"))
    }

    // ---------- the frames the server writes ----------

    func testServerFramesRoundTrip() throws {
        let env = Envelope(v: Cha7Protocol.protocolVersion, id: msgId, from: pubA, to: pubB, ts: 1_700_000_000_000, k: 20_001,
                           ek: String(repeating: "e", count: 43), kc: kc, re: 20_000,
                           rk: String(repeating: "r", count: 43), ct: String(repeating: "A", count: Cha7Protocol.ctChars[0]), sig: String(repeating: "s", count: 86))
        let device = Hello.Device(id: msgId, added: 1_700_000_000_000, seen: 1_700_000_001_000, push: true)
        // `rk` is the raw record, the way the server writes it and the key
        // ring reads it.
        let rk = RkeyState(key: Rkey(epoch: 20_000, x: String(repeating: "x", count: 43), m: mKey, sig: String(repeating: "s", count: 86)), to: 20_035).json
        let cases: [ServerFrame] = [
            .messages(envs: [env.jsonValue], keys: [0, 41]),
            .messages(envs: [], keys: nil),
            .hello(Hello(device: msgId, devices: [device], vapid: "BPub", maxFile: 10_485_760, keep: 2_592_000_000, maxGroup: 10, rk: rk)),
            .hello(Hello(device: msgId, devices: [], vapid: "", rk: nil)),
            .rkeys(s: 200, rk: rk),
            .rkeys(s: 409, rk: nil),
            .error(code: "too-many"),
            .sent(id: msgId, s: 202),
            .pushtest(s: 200, results: [PushResult(device: msgId, host: "fcm.googleapis.com", status: 201)]),
            .pushtest(s: 429, results: []),
        ]
        for frame in cases {
            let text = frame.jsonString
            let back = try XCTUnwrap(ServerFrame.parse(text), "the app would drop its own server's frame: \(text)")
            XCTAssertEqual(back, frame)
            XCTAssertEqual(back.jsonString, text, "the wire form is the contract")
        }
        // An envelope this app cannot read does NOT refuse the frame: the
        // TypeScript's `onFrame` works on the raw array and acks the unreadable
        // ones by the from/id they carried, so the server stops offering
        // them. The frame arrives whole, and the app decides per envelope.
        let mixed = "{\"t\":\"msgs\",\"envs\":[{\"v\":1},\(JSONValue.stringify(env.jsonValue))],\"ks\":[7,8]}"
        if case .messages(let envs, let ks)? = ServerFrame.parse(mixed) {
            XCTAssertEqual(envs.count, 2, "both envelopes arrive, the unreadable one included")
            XCTAssertEqual(ks, [7, 8], "the seqs arrive as the server wrote them")
            XCTAssertNotNil(Envelope.parse(envs[1]), "the readable envelope is still readable")
            XCTAssertNil(Envelope.parse(envs[0]), "the unreadable one stays unreadable")
        } else { XCTFail("a frame with one old envelope must still parse") }
        // A hello whose rk is half a record still ARRIVES: the key ring is
        // the place that knows what to make of it (a record published before
        // hybrid sealing has no `m`), and dropping the whole hello for it
        // would leave the app without its devices or its limits.
        let halfHello = "{\"t\":\"hello\",\"device\":\"\(msgId)\",\"devices\":[],\"vapid\":\"\",\"rk\":{\"e\":1,\"x\":\"\(String(repeating: "x", count: 43))\"}}"
        if case .hello(let h)? = ServerFrame.parse(halfHello) {
            XCTAssertNotNil(h.rk, "the raw record arrives")
            XCTAssertNil(RkeyState.parse(h.rk), "and it is not a record this app can use")
            XCTAssertTrue(Rkey.withoutPq(h.rk), "it is one from before hybrid sealing")
        } else { XCTFail("a hello with a record it cannot parse must still arrive") }
        // The worker's null rk reads as "nothing published".
        let nullRk = "{\"t\":\"hello\",\"device\":\"\(msgId)\",\"devices\":[],\"vapid\":\"\",\"rk\":null}"
        if case .hello(let h)? = ServerFrame.parse(nullRk) { XCTAssertNil(h.rk) } else { XCTFail("null rk must parse") }
    }

    func testLenientReadIsStrictAboutEverythingElse() throws {
        // A frame with no envs array is still nonsense. But an envelope that
        // is not even an object stays in the batch: the app acks it by
        // whatever from/id the frame carried, and for that it needs it raw
        // (the TypeScript's `junkKey` reads the raw object).
        XCTAssertNil(ServerFrame.parse("{\"t\":\"msgs\"}", droppingJunk: true))
        if case .messages(let envs, let ks)? = ServerFrame.parse("{\"t\":\"msgs\",\"envs\":[null,3],\"ks\":[]}", droppingJunk: true) {
            XCTAssertEqual(envs.count, 2, "the junk envelopes arrive raw")
            XCTAssertEqual(ks, [])
        } else { XCTFail("all-junk is still a msgs frame") }
    }

    /// The devices of the hello say which ones are connected right now,
    /// and the server says how many days a device may go without connecting
    /// before it is forgotten by itself.
    ///
    /// A server that does not send them (one from before) means "not
    /// connected" and "the rule is not told", and a value this app cannot
    /// use never costs the whole hello.
    func testTheHelloSaysWhichDevicesAreConnected() throws {
        let withBoth = "{\"t\":\"hello\",\"device\":\"\(msgId)\",\"devices\":[{\"id\":\"\(msgId)\",\"added\":1,\"seen\":2,\"push\":false,\"on\":true}],\"vapid\":\"\",\"forgetDays\":30}"
        guard case .hello(let hello)? = ServerFrame.parse(withBoth) else {
            XCTFail("the hello did not arrive")
            return
        }
        XCTAssertEqual(hello.devices.first?.on, true, "the device is connected right now")
        XCTAssertEqual(hello.forgetDays, 30, "the server forgets a device not seen for 30 days")

        // A server from before: no `on` and no `forgetDays`.
        let old = "{\"t\":\"hello\",\"device\":\"\(msgId)\",\"devices\":[{\"id\":\"\(msgId)\",\"added\":1,\"seen\":2,\"push\":false}],\"vapid\":\"\"}"
        guard case .hello(let before)? = ServerFrame.parse(old) else {
            XCTFail("the hello did not arrive")
            return
        }
        XCTAssertEqual(before.devices.first?.on, false, "no `on` means not connected")
        XCTAssertNil(before.forgetDays, "no `forgetDays` means the rule is not told")

        // A value this app cannot use leaves the rule out; it never costs the
        // whole hello (the devices and the limits are in the same frame).
        for bad in ["0", "-1", "\"thirty\""] {
            let text = "{\"t\":\"hello\",\"device\":\"\(msgId)\",\"devices\":[],\"vapid\":\"\",\"forgetDays\":\(bad)}"
            guard case .hello(let h)? = ServerFrame.parse(text) else {
                XCTFail("a forgetDays of \(bad) cost the whole hello")
                return
            }
            XCTAssertNil(h.forgetDays, "a forgetDays of \(bad) is not a rule")
        }
    }

    /// The `devseen` frame: another device of the account just connected, so
    /// the list this device holds is out of date.
    func testTheDevSeenFrameArrives() throws {
        let text = "{\"t\":\"devseen\",\"id\":\"\(msgId)\",\"seen\":1700000000000}"
        guard case .devseen(let id, let seen)? = ServerFrame.parse(text) else {
            XCTFail("the frame did not arrive")
            return
        }
        XCTAssertEqual(id, msgId, "it is a device id")
        XCTAssertEqual(seen, 1_700_000_000_000, "and the time the server wrote")
        // The wire form is the contract.
        XCTAssertEqual(ServerFrame.parse(text)?.jsonString, text)
        // An id that is not a device id, or a time that is not one, costs the
        // frame (and nothing else: the socket keeps working).
        XCTAssertNil(ServerFrame.parse("{\"t\":\"devseen\",\"id\":\"short\",\"seen\":1700000000000}"))
        XCTAssertNil(ServerFrame.parse("{\"t\":\"devseen\",\"id\":\"\(msgId)\",\"seen\":-1}"))
    }

    func testUnknownServerFrameIsDropped() throws {
        // A frame from a newer server: the socket keeps working, the app acts
        // on nothing. That is a nil, not a crash.
        XCTAssertNil(ServerFrame.parse("{\"t\":\"what's that\"}"))
        XCTAssertNil(ServerFrame.parse("[\"t\",\"msgs\"]"))
    }
}
