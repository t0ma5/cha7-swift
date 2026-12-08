// The passkey backup's payload (Cha7Core/PasskeyPayload.swift) and the state
// this device remembers of it (Cha7Core/PasskeyState.swift), checked against
// the web client's own rules: web/src/lib/backup.ts (passkeyPayload,
// parsePasskeyPayload, leanRow, cleanContacts, cleanGroups, validInvites,
// validLabels) and web/src/lib/passkey.ts (isState, passkeyOk, passkeyStale,
// passkeyRestored).

import XCTest
@testable import Cha7Core

final class PasskeyPayloadTests: XCTestCase {

    // ---------- the vectors ----------

    /// The chain key of the payload below: 32 bytes, fixed.
    private let ck = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
    /// The epoch of that chain.
    private let epoch = 20000
    /// A contact's key (43 characters).
    private let pubAna = "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA"
    /// Another contact's key.
    private let pubBob = "AgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fICE"
    /// A third one: the key of an invite and of a member's name.
    private let pubCarl = "AwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISI"
    /// A group's id (22 characters).
    private let gid = "BwgJCgsMDQ4PEBESExQVFg"
    /// The owner's signature over the group's state (86 characters).
    private let sig = "CQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0-P0BBQkNERUZHSA"
    /// The account's seed: 32 bytes, fixed.
    private let seedB64 = "ERITFBUWFxgZGhscHR4fICEiIyQlJicoKSorLC0uLzA"

    /// A payload written by hand, in the web's shape: the account without its
    /// seed, its chain, one person, one group chat, an open invite and a
    /// member's name.
    private let payload = """
    {"fs":{"e":20000,"ck":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"},
    "name":"Ana","cert":"cert-token","admin":false,"created":1700000000000,
    "contacts":[{"pub":"AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA","name":"Bob","alias":"",
    "status":"accepted","added":1700000000001,"lastTs":1700000000002,"lastText":"","unread":0}],
    "groups":[{"pub":"BwgJCgsMDQ4PEBESExQVFg","name":"Team","alias":"","status":"accepted",
    "added":1700000000003,"lastTs":1700000000004,"lastText":"","unread":0,
    "group":{"members":["AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA","AgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fICE"],
    "owner":"AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA","ver":3,
    "sig":"CQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0-P0BBQkNERUZHSA"}}],
    "invites":{"AwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISI":4102444800000},
    "labels":{"AwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISI":"Carl"}}
    """

    private var seed: Data { Base64URL.decode(seedB64)! }

    /// The chain of the payload above.
    private var chain: Chain {
        Chain(epoch: epoch, chainKey: Base64URL.decode(ck)!)
    }

    /// The account of the payload above.
    private var identity: PasskeyIdentity {
        PasskeyIdentity(name: "Ana", cert: "cert-token", admin: false, created: 1700000000000)
    }

    /// The person of the payload above.
    private var contact: Contact {
        Contact(pub: pubAna, name: "Bob", alias: "", status: .accepted,
                added: 1700000000001, lastTs: 1700000000002, lastText: "", lastOut: false, unread: 0)
    }

    /// The group chat of the payload above.
    private var group: Contact {
        Contact(pub: gid, name: "Team", alias: "", status: .accepted,
                added: 1700000000003, lastTs: 1700000000004, lastText: "", lastOut: false, unread: 0,
                group: GroupInfo(id: gid, name: "Team",
                                 members: [pubAna, pubBob], owner: pubAna, ver: 3, sig: sig))
    }

    /// Why a payload did not open (the web's message).
    private func why(_ body: () throws -> Any) -> String {
        do {
            _ = try body()
            return ""
        } catch let fail as PasskeyPayload.Failure {
            return fail.message
        } catch {
            return "other"
        }
    }

    // ---------- the payload, in ----------

    /// The fixed payload opens: the account, the chain, the chats.
    func testTheFixedPayloadOpens() throws {
        let r = try PasskeyPayload.parse(json: payload, seed: seed)
        XCTAssertEqual(r.identity.name, "Ana")
        XCTAssertEqual(r.identity.cert, "cert-token")
        XCTAssertEqual(r.identity.admin, false)
        XCTAssertEqual(r.identity.created, 1700000000000)
        XCTAssertEqual(r.seed, seed)
        XCTAssertEqual(r.chain.epoch, epoch)
        XCTAssertEqual(r.chain.chainKey, Base64URL.decode(ck))
        XCTAssertEqual(r.contacts.count, 1)
        XCTAssertEqual(r.contacts.first?.pub, pubAna)
        XCTAssertEqual(r.contacts.first?.name, "Bob")
        XCTAssertEqual(r.contacts.first?.alias, "")
        XCTAssertEqual(r.contacts.first?.status, .accepted)
        XCTAssertEqual(r.contacts.first?.added, 1700000000001)
        XCTAssertEqual(r.contacts.first?.lastTs, 1700000000002)
        XCTAssertEqual(r.groups.count, 1)
        XCTAssertEqual(r.groups.first?.pub, gid)
        XCTAssertEqual(r.groups.first?.name, "Team")
        XCTAssertEqual(r.groups.first?.group?.members, [pubAna, pubBob])
        XCTAssertEqual(r.groups.first?.group?.owner, pubAna)
        XCTAssertEqual(r.groups.first?.group?.ver, 3)
        XCTAssertEqual(r.groups.first?.group?.sig, sig)
        XCTAssertEqual(r.invites, [pubCarl: 4102444800000])
        XCTAssertEqual(r.labels, [pubCarl: "Carl"])
    }

    /// A payload that is not one is refused with the web's line.
    func testADamagedPayloadIsRefused() {
        XCTAssertEqual(why { try PasskeyPayload.parse(json: "not json", seed: seed) },
                       "This passkey backup is damaged.")
        XCTAssertEqual(why { try PasskeyPayload.parse(json: "[]", seed: seed) },
                       "This passkey backup is damaged.")
        // A chain that is not one.
        let noChain = payload.replacingOccurrences(of: "\"e\":20000", with: "\"e\":0")
        XCTAssertEqual(why { try PasskeyPayload.parse(json: noChain, seed: seed) },
                       "This passkey backup is damaged.")
        // No certificate.
        let noCert = payload.replacingOccurrences(of: "\"cert\":\"cert-token\",", with: "")
        XCTAssertEqual(why { try PasskeyPayload.parse(json: noCert, seed: seed) },
                       "This passkey backup is damaged.")
        // A seed that is not the account's.
        XCTAssertEqual(why { try PasskeyPayload.parse(json: payload, seed: Data(repeating: 7, count: 31)) },
                       "This passkey backup is damaged.")
    }

    /// The messages of a payload, if it has any, are ignored: a passkey
    /// backup holds no messages.
    func testTheMessagesAreIgnored() throws {
        let withMessages = payload.replacingOccurrences(
            of: "\"labels\":", with: "\"messages\":[{\"peer\":\"\(pubAna)\",\"id\":\"BwgJCgsMDQ4PEBESExQVFg\",\"text\":\"hi\",\"ts\":1,\"out\":true}],\"labels\":")
        let r = try PasskeyPayload.parse(json: withMessages, seed: seed)
        XCTAssertEqual(r.contacts.count, 1)
        XCTAssertEqual(r.groups.count, 1)
    }

    // ---------- the payload, out ----------

    /// A row that goes into the payload has nothing of the last message in
    /// it: no photo, no text, no "who sent it", no album.
    ///
    /// The web's `leanRow` drops `av`, `lastText`, `lastOut`, `lastAl`
    /// and `lastAlN`, and puts back an empty `lastText` and an `unread` of
    /// zero: the field is kept, it just has nothing in it.
    func testTheLeanRowDropsTheHeavyParts() throws {
        let heavy = Contact(pub: pubAna, name: "Bob", alias: "Bobe", status: .accepted,
                            added: 1700000000001, lastTs: 1700000000002,
                            lastText: "hola", lastOut: true, unread: 3,
                            pinned: true, muted: true, verified: true, archived: true)
        let json = PasskeyPayload.makeJSON(identity: identity, chain: chain, contacts: [heavy])
        let value = try JSONValue.parse(json)
        let row = try XCTUnwrap(value["contacts"]?.arrayValue?.first)
        XCTAssertNil(row["av"])
        XCTAssertNil(row["lastOut"])
        XCTAssertNil(row["lastAl"])
        XCTAssertNil(row["lastAlN"])
        XCTAssertEqual(row["unread"]?.numberValue, 0)
        XCTAssertEqual(row["lastText"]?.stringValue, "")
        // The flags of the chat are still there.
        XCTAssertEqual(row["pinned"]?.boolValue, true)
        XCTAssertEqual(row["archived"]?.boolValue, true)
        XCTAssertEqual(row["muted"]?.boolValue, true)
        XCTAssertEqual(row["verified"]?.boolValue, true)
    }

    /// The keys of the payload come out in the web's order, and the people
    /// and the group chats are in their own lists.
    func testTheKeysKeepTheirOrder() throws {
        let json = PasskeyPayload.makeJSON(identity: identity, chain: chain,
                                           contacts: [contact, group],
                                           invites: [pubCarl: 4102444800000],
                                           labels: [pubCarl: "Carl"])
        let value = try JSONValue.parse(json)
        let keys = value.object?.map { $0.key }
        XCTAssertEqual(keys, ["fs", "name", "cert", "admin", "created",
                               "contacts", "groups", "invites", "labels"])
        XCTAssertEqual(value["contacts"]?.arrayValue?.count, 1)
        XCTAssertEqual(value["groups"]?.arrayValue?.count, 1)
        XCTAssertEqual(value["fs"]?["e"]?.numberValue, Double(epoch))
        XCTAssertEqual(value["fs"]?["ck"]?.stringValue, ck)
    }

    /// The same data gives the same text every time: its hash is what says
    /// whether there is something new to upload.
    func testTheJSONIsDeterministic() {
        let first = PasskeyPayload.makeJSON(identity: identity, chain: chain,
                                            contacts: [contact, group],
                                            invites: [pubCarl: 4102444800000, pubBob: 4102444800001],
                                            labels: [pubCarl: "Carl", pubAna: "Ana"])
        let second = PasskeyPayload.makeJSON(identity: identity, chain: chain,
                                             contacts: [contact, group],
                                             invites: [pubBob: 4102444800001, pubCarl: 4102444800000],
                                             labels: [pubAna: "Ana", pubCarl: "Carl"])
        XCTAssertEqual(first, second)
        XCTAssertEqual(PasskeyBackup.dataHash(json: first), PasskeyBackup.dataHash(json: second))
    }

    /// What goes out comes back: the payload this app writes is one this app
    /// opens.
    func testThePayloadRoundTrips() throws {
        let json = PasskeyPayload.makeJSON(identity: identity, chain: chain,
                                           contacts: [contact, group],
                                           invites: [pubCarl: 4102444800000],
                                           labels: [pubCarl: "Carl"])
        let r = try PasskeyPayload.parse(json: json, seed: seed)
        XCTAssertEqual(r.identity, identity)
        XCTAssertEqual(r.chain, chain)
        XCTAssertEqual(r.contacts, [contact])
        XCTAssertEqual(r.groups, [group])
        XCTAssertEqual(r.invites, [pubCarl: 4102444800000])
        XCTAssertEqual(r.labels, [pubCarl: "Carl"])
    }

    /// The chats that are not well-formed do not come back: a key that is not
    /// a key, a state that is not one, a name that is not a name.
    func testTheBadRowsAreLeftOut() throws {
        let bad = """
        {"fs":{"e":20000,"ck":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"},
        "name":"Ana","cert":"c","admin":false,"created":1,
        "contacts":[{"pub":"short","name":"Bob","alias":"","status":"accepted","added":1,"lastTs":1,"lastText":"","unread":0},
                    {"pub":"\(pubBob)","name":"Bob","alias":"","status":"weird","added":1,"lastTs":1,"lastText":"","unread":0},
                    {"pub":"\(pubBob)","name":"Bob","alias":"","status":"accepted","added":1,"lastTs":1,"lastText":"","unread":0}],
        "groups":[{"pub":"\(gid)","name":"Team","alias":"","status":"accepted","added":1,"lastTs":1,"lastText":"","unread":0,
        "group":{"members":["\(pubAna)"],"owner":"\(pubBob)","ver":3,"sig":"\(sig)"}}]}
        """
        let r = try PasskeyPayload.parse(json: bad, seed: seed)
        XCTAssertEqual(r.contacts.count, 1)
        XCTAssertEqual(r.contacts.first?.pub, pubBob)
        // The group's owner is not a member: the row is not a group.
        XCTAssertEqual(r.groups.count, 0)
    }

    // ---------- the state ----------

    /// The state this device remembers: the web's row, and the check that
    /// says what is one.
    func testTheStateIsChecked() {
        let good = JSONValue.object([
            ("v", .number(1)), ("n", .number(2)), ("hash", .string("abc")),
            ("at", .number(1700000000000)), ("seen", .number(1700000000001)),
        ])
        XCTAssertTrue(PasskeyState.isState(good))
        XCTAssertEqual(PasskeyState.load(good)?.n, 2)
        XCTAssertEqual(PasskeyState.load(good)?.hash, "abc")

        // The version, the count, the hash and the two times are what makes a
        // state.
        XCTAssertFalse(PasskeyState.isState(JSONValue.object([
            ("v", .number(2)), ("n", .number(2)), ("hash", .string("abc")),
            ("at", .number(0)), ("seen", .number(0)),
        ])))
        XCTAssertFalse(PasskeyState.isState(JSONValue.object([
            ("v", .number(1)), ("n", .string("2")), ("hash", .string("abc")),
            ("at", .number(0)), ("seen", .number(0)),
        ])))
        XCTAssertFalse(PasskeyState.isState(JSONValue.object([
            ("v", .number(1)), ("n", .number(2)), ("hash", .number(3)),
            ("at", .number(0)), ("seen", .number(0)),
        ])))
        XCTAssertFalse(PasskeyState.isState(JSONValue.object([
            ("v", .number(1)), ("n", .number(2)), ("hash", .string("abc")),
            ("seen", .number(0)),
        ])))
        XCTAssertFalse(PasskeyState.isState(nil))
        // No passkeys saved: there is no state.
        XCTAssertNil(PasskeyState.load(JSONValue.object([
            ("v", .number(1)), ("n", .number(0)), ("hash", .string("")),
            ("at", .number(0)), ("seen", .number(0)),
        ])))
    }

    /// A passkey backup is on and its data is being kept fresh.
    func testPasskeyOk() {
        XCTAssertTrue(PasskeyState.ok(PasskeyState(n: 1, hash: "", at: 0, seen: 0)))
        XCTAssertFalse(PasskeyState.ok(nil))
        XCTAssertFalse(PasskeyState.ok(PasskeyState(n: 0, hash: "", at: 0, seen: 0)))
        XCTAssertFalse(PasskeyState.ok(PasskeyState(n: 1, hash: "", at: 0, seen: 0, error: "offline")))
    }

    /// The account's keys changed: the data at the server is refreshed at the
    /// next chance.
    func testStale() {
        let s = PasskeyState(n: 1, hash: "abc", at: 10, seen: 20)
        XCTAssertEqual(PasskeyState.stale(s)?.stale, true)
        XCTAssertEqual(PasskeyState.stale(s)?.hash, "abc")
        XCTAssertNil(PasskeyState.stale(nil))
    }

    /// This device was just restored from a passkey.
    func testRestored() {
        let s = PasskeyState.restored()
        XCTAssertEqual(s.n, 1)
        XCTAssertEqual(s.hash, "")
        XCTAssertEqual(s.at, 0)
        XCTAssertEqual(s.seen, 0)
        XCTAssertNil(s.stale)
        // The row it is kept as is a state.
        XCTAssertTrue(PasskeyState.isState(s.json()))
        XCTAssertEqual(PasskeyState.load(s.json())?.n, 1)
    }
}
