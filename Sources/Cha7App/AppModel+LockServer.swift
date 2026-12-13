// The lock's HTTP half: every call the lock makes to the inbox.
//
// The web client's lock.svelte.ts is the reference — `registerLock` (signed
// `set`, the inbox's answer carries the secret `s` and the first unlock
// token), `unlockWithPin` (unauthenticated `open`, the server's answer
// decides), `lockSetPanic` (signed `panic`), `lockRemove` (signed `del`),
// and the `ack` that tells the inbox a new token was stored. `del` and
// `panic` are fire-and-forget for callers that don't care about the answer;
// `set` is the one the lock really depends on.
//
// Requests and answers are built with Cha7Core's own Lock.swift —
// `lockSigningBytes`, `SignedLockRequest` and the shape patterns — so the
// wire is exactly what the server parses. Nothing here touches the kv record;
// callers own it, and a failure is only ever a message.

import Foundation
import Cha7Core

/// An answer that doesn't carry anything but a message.
struct LockFailure: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The answer to an `open` — what the server decided, not what this device did.
enum LockOpenAnswer: Equatable {
    /// The right PIN: the inbox handed out a fresh token to show next time.
    case ok(nextTok: String)
    case wrong(left: Int)
    case stale(left: Int)
    /// No such record, or its secret was deleted.
    case gone
    /// The inbox forgot this device (the panic PIN — a local wipe happens).
    case wiped
    /// No answer at all, the clock, too many lock changes, 429/409 or a junk answer.
    case error(String)

    var gone: Bool {
        switch self {
        case .gone, .wiped: return true
        default: return false
        }
    }
}

/// A guard ensuring exactly one racing Task resumes the continuation; an
/// unlock that outlives its timeout resumes with (Data(), 0) — the same
/// spelling a transport failure uses ("no connection").
private final class LockGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

private let noConnectionWords = "No connection. The PIN is checked with the server: connect to the internet and try again."

/// One POST to the lock endpoint, with the web's 15 s patience on the unlock.
private func lockPost(_ net: Net, _ pub: String, _ body: JSONValue, timeout: TimeInterval) async -> (body: Data, status: Int, held: Double) {
    let request = ApiRequest(
        method: .post,
        path: "/inbox/\(pub)/lock",
        headers: [("Content-Type", "application/json"), ("Cache-Control", "no-store")],
        body: Data(JSONValue.stringifyBytes(body))
    )
    let guard_ = LockGuard()
    return await withCheckedContinuation { (cont: CheckedContinuation<(Data, Int, Double), Never>) in
        Task {
            let result = await net.perform(request)
            if guard_.claim() { cont.resume(returning: result) }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if guard_.claim() { cont.resume(returning: (Data(), 0, 0)) }
        }
    }
}

/// The exact request the signed ops (`set`/`panic`/`del`) send: `ts` from this
/// clock, a random `nonce`, the signature over Cha7Core's `lockSigningBytes`.
private func signedBody(identity: Identity, op: String, id: String, proof: String?, panic: String?, from: String?, device: String, ts: Int64) throws -> JSONValue {
    let pub = identity.publicKeyB64
    let nonce = Base64URL.encode(cha7RandomBytes(16))
    let signed: SignedLockRequest
    switch op {
    case "set":
        guard let proof else { throw LockFailure("Bad lock set request.") }
        signed = .set(id: id, proof: proof, panic: nil, from: from, device: device, ts: ts, nonce: nonce, sig: "")
    case "panic":
        signed = .panic(id: id, panic: panic, ts: ts, nonce: nonce, sig: "")
    case "del":
        signed = .del(id: id, ts: ts, nonce: nonce, sig: "")
    default: throw LockFailure("Unknown lock op.")
    }
    let sig = Base64URL.encode(identity.signature(for: lockSigningBytes(inbox: pub, signed)))
    var pairs: [(key: String, value: JSONValue)] = [("op", .string(op)), ("id", .string(id))]
    if op == "set", let proof {
        pairs.append(("proof", .string(proof)))
        pairs.append(("panic", .null))
        pairs.append(("from", from.map { .string($0) } ?? .null))
        pairs.append(("device", .string(device)))
    } else if op == "panic" {
        pairs.append(("panic", panic.map { .string($0) } ?? .null))
    }
    pairs.append(("ts", .number(Double(ts))))
    pairs.append(("nonce", .string(nonce)))
    pairs.append(("sig", .string(sig)))
    return .object(pairs)
}

/// The signed ops' error wording: the web's 401/429/409 words, in the web's order.
private func signedFailure(status: Int, serverText: String) -> LockFailure {
    if status == 0 { return LockFailure(noConnectionWords) }
    if status == 401 { return LockFailure("Your device clock looks wrong. Fix the time and try again.") }
    if status == 429 { return LockFailure(serverText.isEmpty ? "Too many lock changes. Wait a minute and try again." : serverText) }
    if status == 409 { return LockFailure(serverText.isEmpty ? "Not possible. Try again." : serverText) }
    return LockFailure("Server error (\(status)). Try again.")
}

extension AppModel {
    // MARK: - the signed ops

    /// `set`: register this device's lock record at the inbox. `from` is the
    /// record this one replaces (a changed PIN); its panic proof survives at
    /// the inbox. Answers with the inbox's secret and the first unlock token.
    func lockSet(id: String, proof: String, device: String, from: String?) async throws -> (s: String, tok: String) {
        guard let identity, let net else { throw LockFailure("The app is not ready yet.") }
        let ts = Int64(DeviceClock.now())
        let body = try signedBody(identity: identity, op: "set", id: id, proof: proof, panic: nil, from: from, device: device, ts: ts)
        let (data, status, _) = await lockPost(net, identity.publicKeyB64, body, timeout: 15)
        let text = String(decoding: data, as: UTF8.self)
        switch status {
        case 200:
            guard let json = JSONValue.tryParse(text),
                  let s = json["s"]?.stringValue, Base64URL.decode(s)?.count == 32,
                  let tok = json["tok"]?.stringValue, isLockToken(tok)
            else { throw LockFailure("The server answered with something unexpected. Try again.") }
            return (s, tok)
        default:
            throw signedFailure(status: status, serverText: text)
        }
    }

    /// `del`: answers with whether the inbox took it. Fire-and-forget for
    /// callers that don't care about the answer; the ones that keep the lock
    /// clean queue a retry in the kv when it fails.
    @discardableResult
    func lockDel(id: String) async -> Bool {
        do { try await lockDelOrThrow(id: id); return true } catch { return false }
    }

    /// `panic` (signed): set the panic proof (or null to remove it).
    func lockPanic(id: String, proof: String?) async throws {
        guard let identity, let net else { throw LockFailure("The app is not ready yet.") }
        let ts = Int64(DeviceClock.now())
        let body = try signedBody(identity: identity, op: "panic", id: id, proof: nil, panic: proof, from: nil, device: "", ts: ts)
        let (data, status, _) = await lockPost(net, identity.publicKeyB64, body, timeout: 15)
        if (200...299).contains(status) { return }
        throw signedFailure(status: status, serverText: String(decoding: data, as: UTF8.self))
    }

    /// The panic PIN is taken away: the same signed `panic`, with no proof
    /// (the web's `lockRemovePanic`).
    func lockRemovePanic(id: String) async throws {
        try await lockPanic(id: id, proof: nil)
    }

    private func lockDelOrThrow(id: String) async throws {
        guard let identity, let net else { throw LockFailure("The app is not ready yet.") }
        let ts = Int64(DeviceClock.now())
        let body = try signedBody(identity: identity, op: "del", id: id, proof: nil, panic: nil, from: nil, device: "", ts: ts)
        let (data, status, _) = await lockPost(net, identity.publicKeyB64, body, timeout: 15)
        if (200...299).contains(status) { return }
        throw signedFailure(status: status, serverText: String(decoding: data, as: UTF8.self))
    }

    // MARK: - the unlock half

    /// The unlock attempt. Not signed: the account key is locked on this device.
    /// `tok` is the record's current token — an older copy of the record is
    /// rejected as stale. Always answers, never throws.
    ///
    /// `tok` is the token this device shows: the record's own one, unless
    /// another one is given (the finger's secret carries the token it was
    /// saved with).
    func lockOpen(rec: LockRecord, proof: String, tok: String? = nil, timeout: TimeInterval = 15) async -> LockOpenAnswer {
        guard let net else { return .error("The app is not ready yet.") }
        let pub = rec.pub
        let body = JSONValue.object([
            ("op", .string("open")),
            ("id", .string(rec.id)),
            ("proof", .string(proof)),
            ("tok", (tok ?? rec.tok).map { .string($0) } ?? .null),
        ])
        let (data, status, _) = await lockPost(net, pub, body, timeout: timeout)
        if status == 0 { return .error(noConnectionWords) }
        if status == 429 { return .error("Too many tries. Wait a minute.") }
        if status != 200 { return .error("Server error (\(status)). Try again.") }
        guard let json = JSONValue.tryParse(String(decoding: data, as: UTF8.self)) else {
            return .error("The server answered with something unexpected. Try again.")
        }
        switch json["r"]?.stringValue {
        case "ok":
            guard let next = json["next"]?.stringValue, isLockToken(next) else {
                return .error("The server answered with something unexpected. Try again.")
            }
            return .ok(nextTok: next)
        case "wrong":
            return .wrong(left: leftOf(json))
        case "stale":
            return .stale(left: leftOf(json))
        case "gone": return .gone
        case "wiped": return .wiped
        default:
            return .error("The server answered with something unexpected. Try again.")
        }
    }

    /// `ack`: fire-and-forget. The inbox only takes the token it was acked with;
    /// the one before dies. A lost ack does no harm.
    func lockAck(rec: LockRecord, tok: String) async {
        guard let net else { return }
        let pub = rec.pub
        let body = JSONValue.object([
            ("op", .string("ack")),
            ("id", .string(rec.id)),
            ("tok", .string(tok)),
        ])
        let (_, _, _) = await lockPost(net, pub, body, timeout: 15)
    }
}

private func leftOf(_ json: JSONValue) -> Int {
    json["left"]?.intValue.map { Int($0) } ?? 0
}
