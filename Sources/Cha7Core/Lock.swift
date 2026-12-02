// The app lock: what the device's inbox keeps for the PIN (see DOCS "App lock").
//
// The source of truth is shared/src/lock.ts; this is the 1:1 port. Pure
// functions only, like the web: the rules of an unlock try (the token that
// changes with every right PIN), the bytes a signed lock request signs, and
// the strict parse of a request body.
//
// The key that encrypts a device's local data is wrapped under a key made of
// two halves: one from the PIN (slow hash, on the device) and a random secret
// `S` that only the account's inbox holds. The inbox hands `S` out for the
// right PIN proof, counts wrong tries, and deletes `S` for good after
// LOCK_MAX_TRIES of them. A second proof (the panic PIN) makes it forget the
// device instead.
//
// The PIN context is Ctx.lock ("cha7-lock-v2"), already named in Bytes.swift.
// The base64url shapes are the FieldPattern rules (same as the web's regex
// literals, cheaper: no NSRegularExpression on a hot path).

import Foundation

/// The signature context of a signed lock request. v2: `set` answers with an
/// unlock token the app must keep. An app from before would not keep it, and
/// its PIN would be dead from the first try: so its requests don't verify.
/// The spelling lives in Ctx.lock ("cha7-lock-v2").

/// LOCK_ID_RE in shared/src/lock.ts (`/^[A-Za-z0-9_-]{22}$/`): 22 base64url characters.
public func isLockID(_ s: String) -> Bool { FieldPattern.matches(s, base64Len: 22) }
/// LOCK_PROOF_RE in shared/src/lock.ts (`/^[A-Za-z0-9_-]{43}$/`): 43 base64url characters.
public func isLockProof(_ s: String) -> Bool { FieldPattern.matches(s, base64Len: 43) }
/// LOCK_TOKEN_RE in shared/src/lock.ts: the same shape as the PIN proof.
public func isLockToken(_ s: String) -> Bool { isLockProof(s) }
/// The signature shape: 86 base64url characters.
public func isLockSig(_ s: String) -> Bool { FieldPattern.matches(s, base64Len: 86) }
public let LOCK_MAX_TRIES = 10
/// Lock records one inbox keeps (one per device, two for a moment while a PIN is changed).
public let MAX_LOCKS = 16
/// Unlock tries per minute for one lock record (each record has its own count).
public let LOCK_OPENS_PER_MINUTE = 12
/// Largest body of a lock request.
public let MAX_LOCK_BODY = 1024
/// Shortest PIN (digits).
public let MIN_PIN_DIGITS = 6
/// Longest PIN (digits).
public let MAX_PIN_DIGITS = 32

/// - set: a new record. The inbox makes `S` and answers with it. `from`: the record it
///   replaces (a changed PIN), whose panic proof is kept; the old one is removed with `del`.
/// - panic: sets or (null) removes the panic proof of a record.
/// - del: removes a record.
/// - open: asks for `S` with a proof and the device's current token. Not signed.
///   `tok` null: a record from before tokens, which gets its first one with this unlock.
/// - ack: the device has stored the token an `open` handed it; the one before stops working. Not signed.
public enum LockOp: String, Sendable, Equatable {
    case set, panic, del, open, ack
}

/// A complete lock request, parsed and checked. `SignedLockRequest` is the
/// subset that is signed by the account key (op != open/ack).
public enum LockRequest: Sendable, Equatable {
    case set(id: String, proof: String, panic: String?, from: String?, device: String, ts: Int64, nonce: String, sig: String)
    case panic(id: String, panic: String?, ts: Int64, nonce: String, sig: String)
    case del(id: String, ts: Int64, nonce: String, sig: String)
    case open(id: String, proof: String, tok: String?)
    case ack(id: String, tok: String)

    public var op: LockOp {
        switch self {
        case .set: return .set
        case .panic: return .panic
        case .del: return .del
        case .open: return .open
        case .ack: return .ack
        }
    }

    /// The operation name as the canonical encoding sees it ("set", ...).
    public var opRaw: String { op.rawValue }
}

/// The requests signed by the account key.
public enum SignedLockRequest: Sendable, Equatable {
    case set(id: String, proof: String, panic: String?, from: String?, device: String, ts: Int64, nonce: String, sig: String)
    case panic(id: String, panic: String?, ts: Int64, nonce: String, sig: String)
    case del(id: String, ts: Int64, nonce: String, sig: String)

    public var opRaw: String {
        switch self {
        case .set: return "set"
        case .panic: return "panic"
        case .del: return "del"
        }
    }
}

/// "What a signed lock request signs: the inbox, the operation and every field of it."
public func lockSigningBytes(inbox: String, _ r: SignedLockRequest) -> Data {
    let fields: [String]
    let ts: Int64
    let nonce: String
    let op: String
    switch r {
    case let .set(id, proof, panic, from, device, tsValue, nonceValue, _):
        op = "set"
        fields = [id, proof, panic ?? "", from ?? "", device]
        ts = tsValue
        nonce = nonceValue
    case let .panic(id, panic, tsValue, nonceValue, _):
        op = "panic"
        fields = [id, panic ?? ""]
        ts = tsValue
        nonce = nonceValue
    case let .del(id, tsValue, nonceValue, _):
        op = "del"
        fields = [id]
        ts = tsValue
        nonce = nonceValue
    }
    return Canonical.bytes(context: Ctx.lock, fields: [inbox, op] + fields + [String(ts), nonce])
}

/// Strict shape check of a lock request body. Returns a clean copy or nil.
/// `x` is a JSON tree; the request's own keys are `op`, `id` and the fields of
/// that operation (`tok` for open/ack, `proof` for set/open, `panic` for
/// set/panic, `from`/`device` for set).
public func parseLockRequest(_ x: JSONValue?) -> LockRequest? {
    guard case .object(let kv)? = x else { return nil }
    func lookup(_ key: String) -> JSONValue? {
        for pair in kv where pair.key == key { return pair.value }
        return nil
    }
    guard let opValue = lookup("op")?.stringValue, let op = LockOp(rawValue: opValue) else { return nil }
    guard let id = lookup("id")?.stringValue, isLockID(id) else { return nil }

    if op == .open {
        guard let proof = lookup("proof")?.stringValue, isLockProof(proof) else { return nil }
        // Missing or null tok: a record from before tokens. Any other shape rejects.
        let tok: String?
        if let tokValue = lookup("tok") {
            if case .null = tokValue { tok = nil }
            else if case .string(let s) = tokValue {
                guard isLockToken(s) else { return nil }
                tok = s
            } else { return nil }
        } else { tok = nil }
        return .open(id: id, proof: proof, tok: tok)
    }
    if op == .ack {
        guard let tokValue = lookup("tok"), case .string(let tok) = tokValue,
              isLockToken(tok) else { return nil }
        return .ack(id: id, tok: tok)
    }

    guard let tsValue = lookup("ts")?.intValue, tsValue > 0 else { return nil }
    guard let nonce = lookup("nonce")?.stringValue, isLockID(nonce) else { return nil }
    guard let sig = lookup("sig")?.stringValue, isLockSig(sig) else { return nil }

    switch op {
    case .set:
        guard let proof = lookup("proof")?.stringValue, isLockProof(proof) else { return nil }
        // The panic PIN must differ from the PIN. Missing panic rejects (the web
        // reads undefined, which is neither null nor a string).
        let panic: String?
        if let panicValue = lookup("panic") {
            if case .null = panicValue { panic = nil }
            else if case .string(let s) = panicValue {
                guard isLockProof(s) else { return nil }
                panic = s
            } else { return nil }
        } else { return nil }
        guard let device = lookup("device")?.stringValue, isLockID(device) else { return nil }
        if panic == proof { return nil }
        let from: String?
        if let fromValue = lookup("from") {
            if case .null = fromValue { from = nil }
            else if case .string(let s) = fromValue {
                guard isLockID(s), s != id else { return nil }
                from = s
            } else { return nil }
        } else { from = nil }
        return .set(id: id, proof: proof, panic: panic, from: from, device: device, ts: tsValue, nonce: nonce, sig: sig)
    case .panic:
        // Missing panic rejects too.
        if let panicValue = lookup("panic") {
            if case .null = panicValue {
                return .panic(id: id, panic: nil, ts: tsValue, nonce: nonce, sig: sig)
            } else if case .string(let s) = panicValue {
                guard isLockProof(s) else { return nil }
                return .panic(id: id, panic: s, ts: tsValue, nonce: nonce, sig: sig)
            } else { return nil }
        } else { return nil }
    case .del:
        return .del(id: id, ts: tsValue, nonce: nonce, sig: sig)
    case .open, .ack:
        return nil
    }
}

/// Are two base64url values of the same length equal? Compared in constant time.
public func sameB64(_ a: String, _ b: String) -> Bool {
    guard let x = Base64URL.decode(a), let y = Base64URL.decode(b), x.count == y.count else { return false }
    var d = 0
    for i in 0..<x.count { d |= Int(x[i]) ^ Int(y[i]) }
    return d == 0
}

/// A lock record as the inbox stores it. Everything but `s` is a SHA-256 hash.
/// `tok`: the token the device has confirmed it holds (null: a record from
/// before tokens that has none yet). `next`: one handed out with the last
/// right PIN that the device hasn't confirmed yet.
public struct LockRow: Sendable, Equatable {
    /// `s`: the secret handed out only for the right PIN. null: the secret was deleted.
    public var s: String?
    public var proof: String
    public var panic: String?
    public var tries: Int
    public var tok: String?
    public var next: String?

    public init(s: String?, proof: String, panic: String?, tries: Int, tok: String?, next: String?) {
        self.s = s
        self.proof = proof
        self.panic = panic
        self.tries = tries
        self.tok = tok
        self.next = next
    }
}

/// What to answer and what to write back. `drop`: delete `s` (the last try was used).
public enum LockOpenStep: Sendable, Equatable {
    case wiped
    case gone
    case ok(tok: String?, next: String)
    case wrong(tries: Int, drop: Bool, tok: String?, next: String?)
    case stale(tries: Int, drop: Bool, tok: String?, next: String?)
}

/// One unlock try. `proofHash`, `tokHash`: SHA-256 of what the request showed
/// (`tokHash` null: it showed no token). `freshHash`: SHA-256 of a new random
/// token, handed out if the PIN is right.
///
/// The rule: the PIN is only looked at for a request that shows the record's
/// token, the confirmed one (`tok`) or the one handed out last (`next`).
/// - Right PIN: the count goes to 0 and a fresh token becomes `next`. `tok`
///   still works until the device confirms the new one (an `ack`, or simply
///   showing it): a device that crashed between the answer and saving it is
///   not locked out.
/// - Showing `next` confirms it: it becomes `tok`, and the one before is dead.
/// - Any other token (or none, once the record has one): `stale`. The PIN is
///   not compared, so the answer says nothing about it, and the count goes up,
///   never down.
/// The panic PIN is compared for every request: it only ever deletes.
public func lockOpenStep(row: LockRow, proofHash: String, tokHash: String?, freshHash: String) -> LockOpenStep {
    // All are always compared; what matched shows only in what is done.
    let panic = row.panic != nil && sameB64(proofHash, row.panic!)
    let pin = sameB64(proofHash, row.proof)
    let viaNext = tokHash != nil && row.next != nil && sameB64(tokHash!, row.next!)
    let viaTok = row.tok == nil ? tokHash == nil : (tokHash != nil && sameB64(tokHash!, row.tok!))
    if panic { return .wiped }
    if row.s == nil { return .gone }
    let tok = viaNext ? row.next : row.tok
    if !viaNext && !viaTok {
        let tries = row.tries + 1
        return .stale(tries: tries, drop: tries >= LOCK_MAX_TRIES, tok: row.tok, next: row.next)
    }
    if pin { return .ok(tok: tok, next: freshHash) }
    let tries = row.tries + 1
    return .wrong(tries: tries, drop: tries >= LOCK_MAX_TRIES, tok: tok, next: viaNext ? nil : row.next)
}

/// An `ack`: the device stored the token handed out last. Returns the new `tok`,
/// or null when it isn't that token.
public func lockAckStep(row: LockRow, tokHash: String) -> String? {
    row.next != nil && sameB64(tokHash, row.next!) ? row.next : nil
}
