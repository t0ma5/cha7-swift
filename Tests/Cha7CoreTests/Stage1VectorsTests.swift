// Stage 1: the payload codec, the envelope parser, the config. The vectors
// that drive them are the web client's own answers — `payloads` is
// "JSON.stringify(decodePayload(encodePayload(p))) === the wire JSON", which
// is exactly what a byte-exact port has to reproduce.

import XCTest
@testable import Cha7Core

final class Stage1VectorsTests: XCTestCase {
    let v = Vectors.shared

    // ---------- the payloads that must round-trip ----------

    func testPayloadsRoundTrip() throws {
        var seen = 0
        for row in v.rows("payloads") {
            seen += 1
            let json = v.string(row, "json")
            let wireHex = v.string(row, "hex")
            let decoded = v.string(row, "decoded")

            // decode: the wire bytes must produce the clean copy, and its
            // re-encoding must be the same bytes the web client's produced.
            let wire = Data(hex: wireHex)!
            let got = try XCTUnwrap(Payload.decode(bytes: [UInt8](wire)).payload, "decode failed: \(json)")
            XCTAssertEqual(got.jsonString(), decoded, "clean copy of \(json)")
            XCTAssertEqual(Data(try got.encoded()).hexString, wireHex, "encode of \(json)")
        }
        XCTAssertEqual(seen, 48, "the vectors promise 48 payload rows")
    }

    // ---------- what the decoder refuses, and what it rewrites ----------

    func testPayloadRejects() throws {
        var seen = 0
        for row in v.rows("payload_rejects") {
            seen += 1
            let name = v.string(row, "name")
            let json = v.string(row, "json")
            // The vectors' "json" is what JSON.stringify wrote, and
            // decodePayload reads the UTF-8 bytes of exactly that string —
            // bytes first, like every caller does, not a pre-parsed text.
            let answer = Payload.decode(bytes: Array(json.utf8))
            if row["decoded"] is NSNull {
                XCTAssertNil(answer.payload, "\(name): must be refused")
            } else {
                let expected = v.string(row, "decoded")
                let got = try XCTUnwrap(answer.payload, "\(name): must decode")
                XCTAssertEqual(got.jsonString(), expected, "\(name): the rewrite is the contract")
            }
        }
        XCTAssertGreaterThan(seen, 15)
    }

    // ---------- the third answer: a type from a newer cha7 ----------

    func testUnknownPayloadType() throws {
        for row in v.rows("unknown_payload") {
            let name = v.string(row, "name")
            let json = v.string(row, "json")
            let unknown = (row["unknown"] as? Bool) ?? false
            let answer = Payload.decode(bytes: Array(json.utf8))
            XCTAssertNil(answer.payload, "\(name)")
            XCTAssertEqual(answer.unknownType, unknown, "\(name): newer-client vs junk")
        }
    }

    // ---------- the strict envelope parser ----------

    func testEnvelopeRejects() throws {
        // The vectors' `envelope_rejects` is a table of names and answers:
        // "version 3" must not parse, "k 0 (a device handoff)" must. The rows
        // were built by breaking one field of the sealed envelope at a time,
        // and the mutation is spelled out here — the file pins the answer,
        // the code pins how the question was made.
        let sealed = v.dict("sealed")
        // The mutations start from the row that carries `rm` (thirteen
        // fields); the other row is the same message without it.
        let sealedRows = sealed["rows"] as? [[String: Any]] ?? []
        let withRm = sealedRows.first { ($0["env"] as? [String: Any])?["rm"] != nil } ?? sealedRows[0]
        let issued = try XCTUnwrap(JSONValue.tryParse(v.string(withRm, "envelope_json")))
        let sig = issued["sig"]!.stringValue!
        let rm = issued["rm"]!.stringValue!
        let kc = issued["kc"]!.stringValue!
        let mutations: [(name: String, json: String)] = [
            ("as issued", JSONValue.stringify(issued)),
            ("without rm (12 keys)", dropped(issued, key: "rm")),
            ("version 3", mutate(issued, [("v", .number(3))])),
            ("version 2", mutate(issued, [("v", .number(2))])),
            ("version 5", mutate(issued, [("v", .number(5))])),
            // The shape of the version before hybrid sealing: eleven fields.
            ("11 keys (a v3 envelope)", mutate(droppedAll(issued, keys: ["kc", "rm"]), [("v", .number(3))])),
            ("extra key", appended(issued, key: "extra", value: .number(1))),
            ("missing sig", dropped(issued, key: "sig")),
            ("missing kc", dropped(issued, key: "kc")),
            ("kc of the wrong length", mutate(issued, [("kc", .string(String(kc.prefix(Cha7Protocol.mctChars - 1))))])),
            ("kc not base64url", mutate(issued, [("kc", .string("AAAA="))])),
            ("rm of the wrong length", mutate(issued, [("rm", .string(String(rm.prefix(Cha7Protocol.mkeyChars - 1))))])),
            ("rm null", mutate(issued, [("rm", .null)])),
            ("rm empty", mutate(issued, [("rm", .string(""))])),
            ("short id", mutate(issued, [("id", .string("abc"))])),
            ("id with +", mutate(issued, [("id", .string("ab+defghijklmnopqrstuv"))])),
            ("bad pub", mutate(issued, [("from", .string("nope"))])),
            ("ts as string", mutate(issued, [("ts", .string("1700000000000"))])),
            ("ts zero", mutate(issued, [("ts", .number(0))])),
            ("ts negative", mutate(issued, [("ts", .number(-1))])),
            // k: 0 is legal — envKeyOk, not the parser, is what demands
            // from === to. Both rows parse; the note says so.
            ("k 0 (a device handoff)", mutate(issued, [("k", .number(0))])),
            ("k 0, from === to", mutate(issued, [("k", .number(0)), ("to", issued["from"] ?? .null)])),
            ("re 0", mutate(issued, [("re", .number(0))])),
            ("ct empty", mutate(issued, [("ct", .string(""))])),
            ("ct too long", mutate(issued, [("ct", .string(String(repeating: "A", count: Cha7Protocol.maxCtChars + 1)))])),
            ("ct not base64url", mutate(issued, [("ct", .string("AAAA="))])),
            ("sig 85 chars", mutate(issued, [("sig", .string(String(sig.prefix(85))))])),
            ("sig with +", mutate(issued, [("sig", .string(String(sig.prefix(85)) + "+"))])),
            ("null", "null"),
            ("an array", "[" + JSONValue.stringify(issued) + "]"),
        ]

        let rows = v.rows("envelope_rejects")
        XCTAssertEqual(rows.count, mutations.count, "one vector row per mutation")
        for (row, case_) in zip(rows, mutations) {
            XCTAssertEqual(v.string(row, "name"), case_.name, "the vectors changed shape: \(case_.name)")
            let parsed = Envelope.parse(case_.json) != nil
            XCTAssertEqual(parsed, v.bool(row, "parsed"), "\(case_.name)")
        }
    }

    // ---------- the server config ----------

    func testConfig() throws {
        let c = v.dict("config")
        // The default config, printed by the app, must be the registry's JSON
        // — same keys, same order, no spaces.
        XCTAssertEqual(ServerConfig.defaultConfig.jsonString(),
                       JSONValue.stringify(JSONValue.tryParse(v.string(c, "minimal"))!),
                       "the default config's wire form")
        XCTAssertEqual(ServerConfig.parse(json: "{}").jsonString(), v.string(c, "minimal"),
                       "an empty object reads as the defaults")
        // The file's own clamp case: retentionDays 999, maxGroupSize 0,
        // joinsPaused "yes" — the answer is the minimal string, because
        // 999 clamps to 30, 0 to 3, and "yes" is not a bool.
        XCTAssertEqual(ServerConfig.parse(json: JSONValue.stringify(.object([
            ("retentionDays", .number(999)), ("maxGroupSize", .number(0)), ("joinsPaused", .string("yes")),
        ] as [(key: String, value: JSONValue)]))).jsonString(), v.string(c, "out_of_range"))
        // The default config, run through parse, is the same JSON printed
        // small: the key order of the TypeScript object is the interface's.
        // (`config.default` is the object itself, not a string.)
        let defaultObject = v.json(c, "default")
        XCTAssertEqual(ServerConfig.parse(defaultObject).jsonString(),
                       v.string(c, "minimal"), "a full default config parses to itself, printed minimal")
    }

    // ---------- a fresh chain ----------

    func testChainFresh() throws {
        // newChain(now) = { e: epochOf(now), ck: randomBytes(32) }. The vector
        // pins the shape (a Chain is exactly its epoch and its key — which is
        // why the Swift struct needs no third field) and the epoch the test
        // chain starts on; the fresh Chain's key is random, so the only thing
        // to reproduce here is what epoch "fresh" means.
        let cf = v.dict("chain_fresh")
        let e0 = try XCTUnwrap(cf["epoch"] as? Int)
        XCTAssertEqual(cf["shape"] as? [String], ["ck", "e"], "a chain is its epoch and its key")
        // A chain made at any millisecond of day e0 starts at e0 — the epoch
        // is a floor, and the vectors' chain is day E0.
        let dayStart = Double(e0) * Cha7Protocol.rotateMs
        XCTAssertEqual(Cha7Protocol.epochOf(dayStart), e0)
        XCTAssertEqual(Cha7Protocol.epochOf(dayStart + Cha7Protocol.rotateMs - 1), e0)
        // And fresh(), run now, agrees: the chain starts on today's day.
        let made = Chain.fresh()
        XCTAssertEqual(made.epoch, Cha7Protocol.epochOf(Date().millisSinceEpoch))
        XCTAssertEqual(made.chainKey.count, 32, "a chain key is 32 bytes")
    }

    // ---------- the small JSON codec itself ----------

    func testJsonRoundTripsTheWire() throws {
        // Every payload's JSON must survive parse -> stringify unchanged:
        // the payload codec reads objects, and a stringify that drifted would
        // corrupt the bytes the vectors compare.
        for row in v.rows("payloads") {
            let json = v.string(row, "json")
            let reparsed = JSONValue.tryParse(json).map { JSONValue.stringify($0) }
            XCTAssertEqual(reparsed, json, "stringify(parse(x)) must be x")
        }
    }

    func testJsonEscapesLikeStringify() throws {
        // The escapes JSON.stringify uses, and the ones it does not.
        XCTAssertEqual(JSONValue.stringify(.string("a\"b\\c\nd\te\u{08}f\u{0C}g")), "\"a\\\"b\\\\c\\nd\\te\\u0008f\\u000cg\"")
        // Non-ASCII stays raw: a literal ó, not \u00f3.
        XCTAssertEqual(JSONValue.stringify(.string("Ana Gómez")), "\"Ana Gómez\"")
        XCTAssertEqual(JSONValue.stringify(.object([("a", .bool(true)), ("b", .number(-7)), ("c", .null)])), "{\"a\":true,\"b\":-7,\"c\":null}")
        // Strict: trailing garbage, a duplicate key keeps the last, lone control chars are refused.
        XCTAssertNil(JSONValue.tryParse("{\"a\":1}x"))
        XCTAssertEqual(JSONValue.tryParse("{\"a\":1,\"a\":2}")?.object?.count, 1)
        XCTAssertEqual(JSONValue.tryParse("{\"a\":1,\"a\":2}")?["a"]?.intValue, 2)
        XCTAssertNil(JSONValue.tryParse("\"a\u{01}b\""))
        XCTAssertNil(JSONValue.tryParse("[1,2,]"))
        XCTAssertNil(JSONValue.tryParse(""))
        XCTAssertEqual(JSONValue.tryParse(" \"x\" ")?.stringValue, "x")
    }
}

// MARK: - The mutation helpers for the envelope_rejects table

/// `replace(signed, {field: value})`, key order kept.
private func replaced(_ root: JSONValue, key: String, value: JSONValue) -> String {
    mutate(root, [(key, value)])
}

/// `{...signed, field: value}` for a few fields at once. A pair list, not a
/// dictionary: the TypeScript writes the changes in order, and the test wants
/// the same object it wrote.
private func mutate(_ root: JSONValue, _ changes: [(String, JSONValue)]) -> String {
    guard case .object(let kv) = root else { return "{}" }
    var out = kv
    for (key, value) in changes {
        if let at = out.firstIndex(where: { $0.key == key }) { out[at].value = value }
        else { out.append((key, value)) }
    }
    return JSONValue.stringify(.object(out))
}

/// `{...signed, extra: 1}` — a key the parser has no room for.
private func appended(_ root: JSONValue, key: String, value: JSONValue) -> String {
    guard case .object(var kv) = root else { return "{}" }
    kv.append((key, value))
    return JSONValue.stringify(.object(kv))
}

/// `delete signed.sig` — one field short of the envelope.
private func dropped(_ root: JSONValue, key: String) -> String {
    guard case .object(let kv) = root else { return "{}" }
    return JSONValue.stringify(.object(kv.filter { $0.key != key }))
}

/// `delete signed.kc; delete signed.rm` — the eleven fields of v3.
private func droppedAll(_ root: JSONValue, keys: [String]) -> JSONValue {
    guard case .object(let kv) = root else { return root }
    return .object(kv.filter { !keys.contains($0.key) })
}
