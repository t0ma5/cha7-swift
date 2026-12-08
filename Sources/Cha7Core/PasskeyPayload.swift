// The passkey backup's payload: what the account's data blob holds, and what
// a restore makes of it.
//
// The web client has this in web/src/lib/backup.ts: `passkeyPayload` builds
// the blob's JSON, `parsePasskeyPayload` opens it, and `leanRow`,
// `cleanContacts`, `cleanGroups`, `validInvites` and `validLabels` are the
// rules that decide what of it is real. The chain of rotating keys travels as
// the "fs" field (web/src/lib/keys.ts: `packChain` and `unpackChain`).
//
// Two things are not negotiable here:
//
//   - The JSON is built with JSONValue, never with a Swift dictionary: the
//     order of the keys is part of the text (JSON.stringify prints the keys
//     in the order they were made), and the hash of this text is what says
//     whether there is anything new to upload. The same data must give the
//     same text every time.
//
//   - The payload is the web's, not the app's: the file backup
//     (Cha7App/AppModel+Backup.swift) has a format of its own, and this one
//     has to be the one the web client reads and writes.

import Foundation

/// The account as the passkey backup's payload carries it: the seed is not in
/// it (the passkey's wrap has it) and neither are the messages.
public struct PasskeyIdentity: Sendable, Equatable {
    /// The name other people see.
    public var name: String
    /// The membership certificate the registry issued.
    public var cert: String
    /// Whether this account is the admin's.
    public var admin: Bool
    /// When the account was made, in ms.
    public var created: Double

    public init(name: String, cert: String, admin: Bool, created: Double) {
        self.name = name; self.cert = cert; self.admin = admin; self.created = created
    }
}

/// The passkey backup's payload: the account's data blob, out and in.
public enum PasskeyPayload {

    // MARK: - The shapes

    /// What a data blob opens into: the account (with the seed the passkey
    /// gave), the chain of rotating keys, the chats and what goes with them.
    public struct Restored: Sendable, Equatable {
        /// The account, without its seed.
        public var identity: PasskeyIdentity
        /// The account's seed: the passkey's wrap gave it, the payload does
        /// not carry it.
        public var seed: Data
        /// The chain of rotating keys, as it was when the backup was made.
        public var chain: Chain
        /// The people: one row each.
        public var contacts: [Contact]
        /// The group chats: one row each.
        public var groups: [Contact]
        /// The proofs of the invites that were not answered yet.
        public var invites: [String: Double]
        /// The names the admin gave the members (on the admin's devices only).
        public var labels: [String: String]
    }

    /// Why a payload did not open.
    public enum Failure: Error, Equatable, Sendable {
        /// The payload is not this app's, or it was changed.
        case damaged

        /// The line the screen shows. The web says exactly this ("This
        /// passkey backup is damaged."); the file backup's line is another
        /// one ("Backup file is damaged.").
        public var message: String {
            switch self {
            case .damaged: return "This passkey backup is damaged."
            }
        }
    }

    // MARK: - The payload, out

    /// The data blob's JSON: the account (without its seed), its chain of
    /// rotating keys, the chats (the people and the group chats apart), the
    /// open invites and the members' names. Never the messages.
    ///
    /// The text is the same every time for the same data: its hash is what
    /// this device compares with the hash it stored, to know whether there is
    /// something new to upload.
    ///
    /// `contacts` is the whole chat list, as the app holds it: the group
    /// chats are the rows that carry a group.
    public static func makeJSON(identity: PasskeyIdentity, chain: Chain, contacts: [Contact],
                                invites: [String: Double] = [:], labels: [String: String] = [:]) -> String {
        let people = contacts.filter { $0.group == nil }
        let groups = contacts.filter { $0.group != nil }
        let kv: [(key: String, value: JSONValue)] = [
            ("fs", packChain(chain)),
            ("name", .string(identity.name)),
            ("cert", .string(identity.cert)),
            ("admin", .bool(identity.admin)),
            ("created", .number(identity.created)),
            ("contacts", .array(people.map { leanRow($0) })),
            ("groups", .array(groups.map { leanRow($0) })),
            // The keys of these two are sorted: the web's are in the order its
            // own store had them, and a Swift dictionary has none. Sorted is
            // the one order that is the same every time.
            ("invites", .object(invites.keys.sorted().map { ($0, .number(invites[$0] ?? 0)) })),
            ("labels", .object(labels.keys.sorted().map { ($0, .string(labels[$0] ?? "")) })),
        ]
        return JSONValue.stringify(.object(kv))
    }

    /// A chat's row as it goes into a passkey backup: no profile photo (the
    /// web's `av`) and nothing of the last message (its text, who sent it,
    /// its album); the unread count goes with it, at zero.
    ///
    /// The web's `leanRow`: it drops `av`, `lastText`, `lastOut`,
    /// `lastAl` and `lastAlN`, and puts back an empty `lastText` and an
    /// `unread` of zero. The empty text is there on purpose: the row keeps
    /// the field, it just has nothing in it.
    public static func leanRow(_ c: Contact) -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("pub", .string(c.pub)),
            ("name", .string(c.name)),
            ("alias", .string(c.alias)),
            ("status", .string(c.status.rawValue)),
            ("added", .number(c.added)),
            ("lastTs", .number(c.lastTs)),
            ("unread", .number(0)),
        ]
        if c.pinned { kv.append(("pinned", .bool(true))) }
        if c.archived { kv.append(("archived", .bool(true))) }
        if c.verified { kv.append(("verified", .bool(true))) }
        if c.muted { kv.append(("muted", .bool(true))) }
        if let g = c.group { kv.append(("group", groupJSON(g))) }
        kv.append(("lastText", .string("")))
        return .object(kv)
    }

    /// The chain of rotating keys as it travels in the payload (the web's
    /// `packChain`).
    public static func packChain(_ c: Chain) -> JSONValue {
        .object([("e", .number(Double(c.epoch))), ("ck", .string(Base64URL.encode(c.chainKey)))])
    }

    /// The chain out of the payload (the web's `unpackChain`). nil when it is
    /// not one.
    public static func unpackChain(_ v: JSONValue?) -> Chain? {
        guard let e = v?["e"]?.intValue, e > 0,
              let ck = v?["ck"]?.stringValue,
              let bytes = Base64URL.decode(ck), bytes.count == 32
        else { return nil }
        return Chain(epoch: Int(e), chainKey: bytes)
    }

    // MARK: - The payload, in

    /// An opened data blob, with the seed its passkey gave: checked and
    /// cleaned like a backup file.
    ///
    /// Throws `Failure.damaged` (with the web's line) when the payload is
    /// not one: it is not JSON, it is not an object, its chain is not a chain
    /// or it has no certificate. The messages, if the payload carries any, are
    /// ignored: a passkey backup holds no messages.
    public static func parse(json: String, seed: Data) throws -> Restored {
        // The web re-encodes the seed and reads it back: a seed that is not
        // 32 bytes is not the account's, and the payload is refused.
        guard seed.count == 32 else { throw Failure.damaged }
        guard let value = JSONValue.tryParse(json), value.object != nil else { throw Failure.damaged }
        guard let chain = unpackChain(value["fs"]) else { throw Failure.damaged }
        guard let cert = value["cert"]?.stringValue else { throw Failure.damaged }
        let created = jsNumber(value["created"]) ?? 0
        let identity = PasskeyIdentity(name: jsString(value["name"]),
                                       cert: cert,
                                       admin: value["admin"]?.boolValue == true,
                                       created: created == 0 ? Date().millisSinceEpoch : created)
        return Restored(identity: identity,
                        seed: seed,
                        chain: chain,
                        contacts: cleanContacts(value["contacts"]),
                        groups: cleanGroups(value["groups"]),
                        invites: validInvites(value["invites"]),
                        labels: validLabels(value["labels"]))
    }

    // MARK: - The chats

    /// The people from a payload: the rows that are well-formed, with the
    /// keys in their canonical spelling and the names cleaned like any other
    /// untrusted name (the web's `cleanContacts`).
    public static func cleanContacts(_ list: JSONValue?) -> [Contact] {
        guard let rows = list?.arrayValue else { return [] }
        var out: [Contact] = []
        for row in rows {
            guard let c = cleanContact(row) else { continue }
            out.append(c)
        }
        return out
    }

    private static func cleanContact(_ row: JSONValue) -> Contact? {
        guard case .object = row else { return nil }
        guard let pub = row["pub"]?.stringValue, FieldPattern.isPubkey(pub) else { return nil }
        guard let status = row["status"]?.stringValue,
              let parsed = ContactStatus(rawValue: status) else { return nil }
        guard let name = row["name"]?.stringValue, let alias = row["alias"]?.stringValue else { return nil }
        // The row's group, if it has one, is not this one's business: the
        // group chats are the rows of the other list.
        return Contact(pub: Base64URL.canonical(pub, bytes: 32) ?? pub,
                       name: Names.cleanName(name),
                       alias: Names.cleanName(alias),
                       status: parsed,
                       added: num(row["added"]),
                       lastTs: num(row["lastTs"]),
                       lastText: "",
                       lastOut: false,
                       unread: 0,
                       pinned: row["pinned"]?.boolValue == true,
                       muted: row["muted"]?.boolValue == true,
                       verified: row["verified"]?.boolValue == true,
                       archived: row["archived"]?.boolValue == true,
                       group: nil)
    }

    /// The group chats from a payload: only the rows whose state is
    /// well-formed (the sizes, no duplicates, an owner who is a member, a
    /// clean name), with the names cleaned and everything else reduced to
    /// what a group row may hold (the web's `cleanGroups`).
    ///
    /// The signatures are not checked again here: the payload is my own, like
    /// the contact list in it.
    public static func cleanGroups(_ list: JSONValue?) -> [Contact] {
        guard let rows = list?.arrayValue else { return [] }
        var out: [Contact] = []
        var seen = Set<String>()
        for row in rows.prefix(2000) {
            guard let c = cleanGroup(row), !seen.contains(c.pub) else { continue }
            seen.insert(c.pub)
            out.append(c)
        }
        return out
    }

    private static func cleanGroup(_ row: JSONValue) -> Contact? {
        guard case .object = row else { return nil }
        guard let g = row["group"], case .object = g else { return nil }
        let name = Names.cleanName(jsString(row["name"]))
        guard let state = strictGroupState(id: row["pub"]?.stringValue, name: name,
                                           members: g["members"]?.arrayValue?.compactMap { $0.stringValue },
                                           owner: g["owner"]?.stringValue,
                                           ver: g["ver"]?.intValue,
                                           sig: g["sig"]?.stringValue)
        else { return nil }

        // The names the members gave themselves: current and former ones
        // (the former ones name the "removed" / "left" lines).
        var names: [(key: String, value: String)] = []
        if let entries = g["names"]?.object {
            for pair in entries.prefix(4 * Cha7Protocol.maxGroupMembers) {
                guard FieldPattern.isPubkey(pair.key), let raw = pair.value.stringValue else { continue }
                let clean = Names.cleanName(raw)
                if !clean.isEmpty { names.append((pair.key, clean)) }
            }
        }

        let gone = (g["gone"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
            .filter { state.members.contains($0) && $0 != state.owner }
        let pending = (g["pending"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
            .filter { state.members.contains($0) && $0 != state.owner }
        var early: [String] = []
        for p in g["early"]?.arrayValue?.compactMap({ $0.stringValue }) ?? [] {
            guard FieldPattern.isPubkey(p), !state.members.contains(p) else { continue }
            if !early.contains(p) { early.append(p) }
            if early.count >= 10 { break }
        }

        let out = g["out"]?.stringValue
        let outOf = (out == "left" || out == "removed" || out == "invited") ? out : nil
        let invite = outOf != nil ? cleanInvite(g["invite"], state.id) : nil
        // A row that is only an invitation is nothing without it.
        if outOf == "invited" && invite == nil { return nil }

        var via: GroupState?
        if let v = g["via"], let parsed = strictGroupState(id: v["id"]?.stringValue,
                                                         name: jsString(v["name"]),
                                                         members: v["members"]?.arrayValue?.compactMap { $0.stringValue },
                                                         owner: v["owner"]?.stringValue,
                                                         ver: v["ver"]?.intValue,
                                                         sig: v["sig"]?.stringValue),
           parsed.id == state.id {
            via = parsed
        }

        let mentions = num(g["mentions"])
        let declined = num(g["declined"])
        let group = GroupInfo(id: state.id,
                              name: state.name,
                              members: state.members,
                              owner: state.owner,
                              ver: state.ver,
                              sig: state.sig,
                              gone: gone.isEmpty ? nil : gone,
                              out: outOf,
                              pending: (pending.isEmpty || outOf != nil) ? nil : pending,
                              names: names.isEmpty ? nil : names,
                              mentions: mentions > 0 ? Int(mentions) : nil,
                              via: via,
                              invite: invite,
                              declined: (outOf != nil && declined > 0) ? Int(declined) : nil,
                              early: (early.isEmpty || outOf != nil) ? nil : early)
        return Contact(pub: state.id,
                       name: state.name,
                       alias: Names.cleanName(jsString(row["alias"])),
                       status: .accepted,
                       added: num(row["added"]),
                       lastTs: num(row["lastTs"]),
                       lastText: "",
                       lastOut: false,
                       unread: 0,
                       pinned: row["pinned"]?.boolValue == true,
                       muted: row["muted"]?.boolValue == true,
                       verified: false,
                       archived: row["archived"]?.boolValue == true,
                       group: group)
    }

    /// A waiting invitation back into a group: its state well-formed and of
    /// this group, the rest reduced to what it may hold (the web's
    /// `cleanInvite`).
    private static func cleanInvite(_ x: JSONValue?, _ gid: String) -> GroupInvite? {
        guard let x, case .object = x else { return nil }
        guard let state = strictGroupState(id: x["state"]?["id"]?.stringValue,
                                           name: jsString(x["state"]?["name"]),
                                           members: x["state"]?["members"]?.arrayValue?.compactMap { $0.stringValue },
                                           owner: x["state"]?["owner"]?.stringValue,
                                           ver: x["state"]?["ver"]?.intValue,
                                           sig: x["state"]?["sig"]?.stringValue),
              state.id == gid else { return nil }
        guard let by = x["by"]?.stringValue, FieldPattern.isPubkey(by) else { return nil }
        var names: [(key: String, value: String)] = []
        if let entries = x["names"]?.object {
            for pair in entries.prefix(Cha7Protocol.maxGroupMembers) {
                guard FieldPattern.isPubkey(pair.key), let raw = pair.value.stringValue else { continue }
                let clean = Names.cleanName(raw)
                if !clean.isEmpty { names.append((pair.key, clean)) }
            }
        }
        let pending = (x["pending"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
            .filter { state.members.contains($0) && $0 != state.owner }
        let at = num(x["at"])
        return GroupInvite(state: state,
                           by: by,
                           at: at > 0 ? at : 0,
                           names: names.isEmpty ? nil : names,
                           pending: pending.isEmpty ? nil : pending)
    }

    /// A group's state, strictly (shared/src/groups.ts's `parseGroupState`):
    /// a clean name, no duplicate member, an owner who is a member.
    private static func strictGroupState(id: String?, name: String, members: [String]?,
                                         owner: String?, ver: Int64?, sig: String?) -> GroupState? {
        guard let id, FieldPattern.isMsgId(id) else { return nil }
        guard !name.isEmpty, name.utf16.count <= 200, Names.cleanName(name) == name else { return nil }
        guard let members, !members.isEmpty, members.count <= Cha7Protocol.maxGroupMembers else { return nil }
        guard members.allSatisfy({ FieldPattern.isPubkey($0) }),
              Set(members).count == members.count else { return nil }
        guard let owner, members.contains(owner) else { return nil }
        guard let ver, ver >= 1, ver <= Int64(Cha7Protocol.maxGroupVer) else { return nil }
        guard let sig, FieldPattern.isSignature(sig) else { return nil }
        return GroupState(id: id, name: name, members: members, owner: owner, ver: Int(ver), sig: sig)
    }

    /// The group's part of a row, in the web's shape: the signed member list
    /// and what this device knows about it. The group's id and its name are
    /// not here: they are the row's `pub` and `name`.
    private static func groupJSON(_ g: GroupInfo) -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("members", .array(g.members.map { .string($0) })),
            ("owner", .string(g.owner)),
            ("ver", .number(Double(g.ver))),
            ("sig", .string(g.sig)),
        ]
        if let gone = g.gone, !gone.isEmpty {
            kv.append(("gone", .array(gone.map { .string($0) })))
        }
        if let pending = g.pending, !pending.isEmpty, g.out == nil {
            kv.append(("pending", .array(pending.map { .string($0) })))
        }
        if let early = g.early, !early.isEmpty, g.out == nil {
            kv.append(("early", .array(early.map { .string($0) })))
        }
        if let out = g.out {
            kv.append(("out", .string(out)))
        }
        if let invite = g.invite {
            kv.append(("invite", inviteJSON(invite)))
        }
        if let declined = g.declined, declined > 0, g.out != nil {
            kv.append(("declined", .number(Double(declined))))
        }
        if let names = g.names, !names.isEmpty {
            kv.append(("names", .object(names.map { ($0.key, .string($0.value)) })))
        }
        if let mentions = g.mentions, mentions > 0 {
            kv.append(("mentions", .number(Double(mentions))))
        }
        if let via = g.via, via.id == g.id {
            kv.append(("via", via.json()))
        }
        return .object(kv)
    }

    /// A waiting invitation, in the web's shape.
    private static func inviteJSON(_ i: GroupInvite) -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("state", i.state.json()),
            ("by", .string(i.by)),
            ("at", .number(i.at)),
        ]
        if let names = i.names, !names.isEmpty {
            kv.append(("names", .object(names.map { ($0.key, .string($0.value)) })))
        }
        if let pending = i.pending, !pending.isEmpty {
            kv.append(("pending", .array(pending.map { .string($0) })))
        }
        return .object(kv)
    }

    // MARK: - The invites and the names

    /// The invite proofs that are well-formed and have not expired (the web's
    /// `validInvites`): a 43-character key and the time it runs out.
    public static func validInvites(_ x: JSONValue?, now: Double = Date().millisSinceEpoch) -> [String: Double] {
        guard let pairs = x?.object else { return [:] }
        var out: [String: Double] = [:]
        for (key, value) in pairs.prefix(500) {
            guard FieldPattern.isPubkey(key), let expiry = value.numberValue, expiry > now else { continue }
            out[key] = expiry
        }
        return out
    }

    /// The names the admin gave the members: only the well-formed ones (the
    /// web's `validLabels`): a 43-character key and a name that is something.
    public static func validLabels(_ x: JSONValue?) -> [String: String] {
        guard let pairs = x?.object else { return [:] }
        var out: [String: String] = [:]
        for (key, value) in pairs.prefix(5000) {
            guard FieldPattern.isPubkey(key), let raw = value.stringValue else { continue }
            let name = Names.cleanName(raw)
            if !name.isEmpty { out[key] = name }
        }
        return out
    }

    // MARK: - The little readers

    /// What JavaScript's `Number(x)` would say of a value: the fields the
    /// web reads with it.
    private static func jsNumber(_ v: JSONValue?) -> Double? {
        switch v {
        case .number(let d): return d
        case .string(let s): return Double(s)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    /// What JavaScript's `String(x)` would say of a value: the name of the
    /// account, which the web reads that way.
    private static func jsString(_ v: JSONValue?) -> String {
        switch v {
        case .string(let s): return s
        case .number(let d): return JSONValue.numberString(d)
        case .bool(let b): return b ? "true" : "false"
        default: return ""
        }
    }

    /// A number of a row: what the web's `num` says of it (a real time, or
    /// nothing).
    private static func num(_ v: JSONValue?) -> Double {
        guard case .number(let d) = v, d.isFinite, d >= 0 else { return 0 }
        return d
    }
}
