// Every signature in cha7 is over the same canonical encoding with a different
// context string and a different list of fields. This file is that list, in one
// place, so "did we sign the same thing?" is a question with one answer.
//
// The field order and the field names of the web client are the contract; each
// of these functions is pinned by vectors.json.

import Foundation

public enum Signing {
    /// `POST /api/auth`: proof of holding the inbox key, valid five minutes.
    public static func authBytes(inbox: String, origin: String, ts: Int64, nonce: String) -> Data {
        Canonical.bytes(context: Ctx.auth, fields: [inbox, origin, String(ts), nonce])
    }

    /// A contact asking `inbox` for its current rotating key.
    public static func rkeyGetBytes(inbox: String, from: String, ts: Int64) -> Data {
        Canonical.bytes(context: Ctx.rkeyGet, fields: [inbox, from, String(ts)])
    }

    /// The bytes an invite certificate is a MAC over: the key being certified.
    public static func certBytes(pub: String) -> Data {
        Canonical.bytes(context: Ctx.cert, fields: [pub])
    }

    /// Redeeming an invite (or a bootstrap secret) proves possession by signing
    /// the secret itself, so a token seen in transit afterwards is worthless.
    public static func joinBytes(kind: String, secret: String, pub: String, ts: Int64) -> Data {
        Canonical.bytes(context: Ctx.join, fields: [kind, secret, pub, String(ts)])
    }

    /// An admin action: the action name is inside the signature, so one action
    /// cannot be replayed as another. `fields` is empty for `config`, one entry
    /// for `remove`, and so on — see shared/src/membership.ts.
    public static func adminBytes(action: String, fields: [String], ts: Int64, nonce: String) -> Data {
        Canonical.bytes(context: Ctx.admin, fields: [action] + fields + [String(ts), nonce])
    }

    /// The state of a group, as the members see it: id, version, owner, name and
    /// the member list. A new state only counts if this is what the owner signed.
    public static func groupBytes(id: String, version: Int, owner: String, name: String, members: [String]) -> Data {
        Canonical.bytes(context: Ctx.group, fields: [id, String(version), owner, name, String(members.count)] + members)
    }

    /// What the account key signs to upload its data blob for the passkey
    /// backup (the web's pkDataSigningBytes).
    ///
    /// `first` is "1" while the account's first passkey is being saved (no
    /// wrap is stored yet), else "".
    public static func pkDataBytes(by: String, first: String, ts: Int64, bodyHash: String) -> Data {
        Canonical.bytes(context: Ctx.pkDataSig, fields: [by, first, String(ts), bodyHash])
    }

    /// Associated data of an uploaded file chunk.
    public static func linkAD(code: String) -> Data {
        Canonical.bytes(context: Ctx.linkAead, fields: [code])
    }

    /// One part of a device-link drop, which is read once and then deleted.
    public static func linkPutBytes(code: String, part: Int, total: Int, ts: Int64, bodyHash: String) -> Data {
        Canonical.bytes(context: Ctx.linkPut, fields: [code, String(part), String(total), String(ts), bodyHash])
    }
}

/// The two strings a link or an invite QR carries, and the two derived values
/// the registry checks. The labels are part of the protocol: `inviteRedeem` and
/// `inviteProof` come from the same token with different labels, which is what
/// keeps the server (holding the first) from forging the second.
public enum Membership {
    public static func inviteRedeem(_ token: String) -> String {
        Base64URL.encode(Kdf.sha256(Data("cha7-invite-redeem-v1:\(token)".utf8)))
    }

    public static func inviteProof(_ token: String) -> String {
        Base64URL.encode(Kdf.sha256(Data("cha7-invite-proof-v1:\(token)".utf8)))
    }

    /// The value the registry stores: the SHA-256 of the redeem string, not
    /// of the token. The token itself never goes to the server (the web's
    /// `createInvite`).
    public static func inviteHash(_ token: String) -> String {
        Base64URL.encode(Kdf.sha256(Data(inviteRedeem(token).utf8)))
    }

    /// `#c=<pub>.<b64url(name)>`: how a contact is handed over.
    public static func contactFragment(pub: String, name: String) -> String {
        "c=\(pub).\(Base64URL.encode(Data(Names.cleanName(name).utf8)))"
    }

    /// `#invite=<token>&c=…`: the inviter's contact rides along, so accepting an
    /// invite also adds the person who sent it.
    public static func inviteFragment(token: String, pub: String, name: String) -> String {
        "invite=\(token)&\(contactFragment(pub: pub, name: name))"
    }
}

public extension Envelope {
    /// Is the epoch an envelope names one a message may still be sealed to? The
    /// server refuses the rest (410), so a sender with a wrong clock or a stale
    /// key cannot leave a message the recipient has no key for. Epoch 0 is a key
    /// handoff between devices of one account, and only that.
    static func keyIsUsable(from: String, to: String, k: Int, now: Int64) -> Bool {
        if k == Cha7Time.handoffEpoch { return from == to }
        return k <= Cha7Time.epoch(ofMs: now) + 1 && now < Cha7Time.rkeyExpiry(k) + Cha7Time.maxFutureMs
    }
}
