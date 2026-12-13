// The transport contract: the shape of every answer the server gives, and
// what the client must do about it. This file touches no sockets — URLSession
// hands bytes to `Transport`, and `Transport` turns them into a typed answer
// with these rules, so a retrying caller never parses HTTP itself.
//
// The rules are the web client's, not inventions: a send is one envelope
// (the answer is the status) or a batch (the answer is {"s": [statuses]}),
// 202 means accepted, anything else is a SendError with whether it is worth
// retrying, and a rotating-key lookup that answers 404 means "they haven't
// published a usable key yet" — the message belongs in the outbox, not in an
// error the user reads.

import Foundation

/// Headers that author a blob or rkey call. Named here because the signing is
/// over the same values: `Cha7-Ts` is in the signature, so the header and the
/// signed bytes must come from one place.
public enum Cha7Header {
    public static let from = "Cha7-From"
    public static let ts = "Cha7-Ts"
    public static let nonce = "Cha7-Nonce"
    public static let sig = "Cha7-Sig"
    /// The membership certificate: HMAC the registry issued at join.
    public static let member = "Cha7-Member"
    /// "1" on /send when the message should wake closed apps.
    public static let push = "Cha7-Push"
    /// "1" when the request carries an envelope the sender's app has tried to
    /// send before (its answer got lost, or the app was closed meanwhile).
    /// Only then does the inbox look whether it already holds a copy.
    public static let retry = "Cha7-Retry"
    /// A shared upload: the readers' keys, comma-separated.
    public static let readers = "Cha7-Readers"
    /// A link-drop GET answers with the part count here.
    public static let total = "Cha7-Total"
    /// The passkey backup's `/api/pkget` answers with the wrap here (the body
    /// is the account's sealed data blob).
    public static let wrap = "Cha7-Wrap"
}

/// The server said no. `retry`: asking again may help (the outbox keeps the
/// message and tries later); false means the user's problem, not the
/// network's. `status` is the HTTP status the server gave, 0 for "no
/// connection" — the web client's SendError, same two fields.
public struct SendError: Error, Sendable, Equatable {
    public var message: String
    public var retry: Bool
    public var status: Int
    /// 0: the request went out. Otherwise: until when the server asked this
    /// device to wait, and the request was NOT sent.
    public var until: Double

    public init(_ message: String, retry: Bool, status: Int = 0, until: Double = 0) {
        self.message = message
        self.retry = retry
        self.status = status
        self.until = until
    }

    /// They have no usable rotating key published: the message waits in the
    /// outbox and goes out by itself once they do.
    public static let noKey = SendError("They haven't opened the updated cha7 yet. It goes out by itself once they do.", retry: true, status: 404)

    /// Their published keys have no ML-KEM key: their app is from before
    /// hybrid sealing. The message waits; it is never sealed the old way.
    public static let needsUpdate = SendError("They need to update cha7. It goes out by itself once they do.", retry: true, status: 404)

    /// The web client's `outcome`: 202 is an accepted send (nil), anything
    /// else is its SendError.
    public static func outcome(_ status: Int) -> SendError? {
        status == 202 ? nil : statusError(status)
    }

    /// What an HTTP status means as an answer to anything. The web client's
    /// `statusError` (inbox.ts), word for word: 403, 413, 400, 429, 410, 507
    /// and 503 have their own sentences, and everything else is
    /// `Send failed (n).` — which is worth retrying only from 500 up.
    ///
    /// The retry half is the rule that matters: a 401 (the clock is wrong) or
    /// a 429 that is not a rate limit does not go away by itself, and a queue
    /// that keeps trying it never empties. The web's default is
    /// `status >= 500`, and 401 is not one of them.
    public static func statusError(_ status: Int) -> SendError {
        switch status {
        case 0: return SendError("No connection.", retry: true)
        case 403: return SendError("Your membership was not accepted. Restore your backup or ask for a new invite.", retry: false, status: status)
        case 413: return SendError("Too big for the server. Send a smaller photo or a shorter recording.", retry: false, status: status)
        case 400: return SendError("The server refused this message. Check that this device's date and time are right, then send it again.", retry: false, status: status)
        case 429: return SendError("Sending too fast. It goes out by itself in a moment.", retry: true, status: status)
        case 410: return SendError("Their key changed. It goes out by itself in a moment.", retry: true, status: status)
        case 507: return SendError("Their inbox is full: 1,000 of your messages are waiting for them to open cha7. It goes out by itself once they do.", retry: true, status: status)
        case 503: return SendError("The server is busy or reached its daily limit. It goes out by itself later.", retry: true, status: status)
        default: return SendError("Send failed (\(status)).", retry: status >= 500, status: status)
        }
    }

    /// "No connection": a fetch that never reached the server.
    public static let noConnection = SendError("No connection.", retry: true)
    /// The server said to wait: the request was not sent (the web's
    /// `HeldError`). `until` is when the device clock says the wait ends.
    public static func held(until: Double) -> SendError {
        SendError(Cha7Wait.text(until), retry: true, status: 0, until: until)
    }
    /// The account is gone (the app ran `delete`); nothing more can be sent.
    public static let ended = SendError("Account removed, sorry.", retry: false, status: 403)
}

/// One part of an encrypted file the server holds (shared/src/blob.ts). The
/// bytes are ciphertext; decrypting them is media's job, not the transport's.
public struct BlobChunk: Sendable, Equatable {
    public var bytes: Data
    public init(bytes: Data) { self.bytes = bytes }
}

/// A binary body that came back whole, or nothing (with the reason).
public enum BinaryResponse: Sendable, Equatable {
    case data(Data)
    case notFound
    case error(SendError)
}

// The JSON answers of the server, as Swift shapes. The parsing here is the
// strict half of the contract: an answer that is not exactly what the worker
// writes is an error, never a guess. A vector cannot pin these (they are not
// on the crypto path), so the tests pin the shapes with hand-written JSON.

/// `POST /inbox/<to>/send` with a batch: one status per envelope, in order.
public struct BatchAnswer: Sendable, Equatable {
    public var statuses: [Int]
    public init(statuses: [Int]) { self.statuses = statuses }

    /// `{"s": [...]}`: the array must be there, be all integers, and have one
    /// answer per envelope the POST carried, or the whole answer is junk.
    public static func parse(_ v: JSONValue?, expecting count: Int) -> BatchAnswer? {
        guard case .object = v, let s = v?["s"], case .array(let items) = s else { return nil }
        guard items.count == count else { return nil }
        var out = [Int]()
        for item in items {
            guard let n = item.intValue, n >= 100, n <= 599 else { return nil }
            out.append(Int(n))
        }
        return BatchAnswer(statuses: out)
    }
}

/// `POST /api/bootstrap` / `/api/join`: the membership certificate to send in
/// every later `Cha7-Member` header, and whether this account is the admin.
public struct JoinAnswer: Sendable, Equatable {
    public var cert: String
    public var admin: Bool
    public init(cert: String, admin: Bool) {
        self.cert = cert
        self.admin = admin
    }

    /// The certificate is HMAC-SHA256, base64url: 43 characters, and only the
    /// canonical spelling of those 32 bytes (the worker's `issueCert` is the
    /// only thing that ever wrote one).
    public static func parse(_ v: JSONValue?) -> JoinAnswer? {
        guard case .object = v else { return nil }
        guard let cert = v?["cert"]?.stringValue, canonicalPub(cert) else { return nil }
        guard let admin = v?["admin"]?.boolValue else { return nil }
        return JoinAnswer(cert: cert, admin: admin)
    }
}

/// `POST /api/invite`: when the invite dies.
public struct InviteAnswer: Sendable, Equatable {
    public var exp: Int
    public init(exp: Int) { self.exp = exp }

    public static func parse(_ v: JSONValue?) -> InviteAnswer? {
        guard case .object = v, let exp = v?["exp"]?.intValue else { return nil }
        return InviteAnswer(exp: Int(exp))
    }
}

/// One row of `POST /api/members`.
public struct MemberRow: Sendable, Equatable {
    public var pub: String
    public var joined: Int
    public var admin: Bool
    public var invitedBy: String?
    public init(pub: String, joined: Int, admin: Bool, invitedBy: String?) {
        self.pub = pub
        self.joined = joined
        self.admin = admin
        self.invitedBy = invitedBy
    }

    /// `invitedBy` is absent for the admin — absent, not null: the worker
    /// writes the key only when there is one.
    public var json: JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("pub", .string(pub)), ("joined", .number(Double(joined))), ("admin", .bool(admin)),
        ]
        if let invitedBy { kv.append(("invitedBy", .string(invitedBy))) }
        return .object(kv)
    }

    public static func parse(_ v: JSONValue?) -> MemberRow? {
        guard case .object = v else { return nil }
        guard let pub = v?["pub"]?.stringValue, canonicalPub(pub) else { return nil }
        guard let joined = v?["joined"]?.intValue else { return nil }
        guard let admin = v?["admin"]?.boolValue else { return nil }
        var invitedBy: String?
        if let x = v?["invitedBy"], x != .null {
            guard let s = x.stringValue, canonicalPub(s) else { return nil }
            invitedBy = s
        }
        return MemberRow(pub: pub, joined: Int(joined), admin: admin, invitedBy: invitedBy)
    }
}

/// A base64url value in the one spelling that names its bytes — the worker's
/// `isCanonicalPub`: the regex is not enough, a 43-char key has four legal-
/// looking spellings whose last character carries junk bits.
private func canonicalPub(_ s: String) -> Bool {
    FieldPattern.isPubkey(s) && Base64URL.canonical(s, bytes: 32) == s
}

/// One row of `POST /api/invites`. `id` is the invite's server-side hash (43
/// chars), what `/api/uninvite` deletes it by.
public struct InviteRow: Sendable, Equatable {
    public var id: String
    public var created: Int
    public var exp: Int
    public var by: String?
    public init(id: String, created: Int, exp: Int, by: String?) {
        self.id = id
        self.created = created
        self.exp = exp
        self.by = by
    }

    public var json: JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("id", .string(id)), ("created", .number(Double(created))), ("exp", .number(Double(exp))),
        ]
        // `by` is printed even when null: the worker writes `by: r.created_by`.
        kv.append(("by", by.map { JSONValue.string($0) } ?? .null))
        return .object(kv)
    }

    public static func parse(_ v: JSONValue?) -> InviteRow? {
        guard case .object = v else { return nil }
        guard let id = v?["id"]?.stringValue, canonicalPub(id) else { return nil }
        guard let created = v?["created"]?.intValue, let exp = v?["exp"]?.intValue else { return nil }
        var by: String?
        if let x = v?["by"], x != .null {
            guard let s = x.stringValue, canonicalPub(s) else { return nil }
            by = s
        }
        return InviteRow(id: id, created: Int(created), exp: Int(exp), by: by)
    }
}

/// One ICE server of a TURN answer, the fields this client uses.
public struct IceServer: Sendable, Equatable {
    public var urls: [String]
    public var username: String?
    public var credential: String?
    public init(urls: [String], username: String?, credential: String?) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }

    public var json: JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("urls", .array(urls.map { .string($0) })),
        ]
        if let username { kv.append(("username", .string(username))) }
        if let credential { kv.append(("credential", .string(credential))) }
        return .object(kv)
    }

    public static func parse(_ v: JSONValue?) -> IceServer? {
        guard case .object = v else { return nil }
        // Cloudflare writes `urls` as an array; the WebRTC config also takes a
        // single string, which the web client never sees from this server.
        var urls = [String]()
        if case .array(let items)? = v?["urls"] {
            for item in items {
                guard case .string(let s) = item else { return nil }
                urls.append(s)
            }
        } else if case .string(let s)? = v?["urls"] {
            urls = [s]
        } else {
            return nil
        }
        guard !urls.isEmpty else { return nil }
        var username: String?
        if let x = v?["username"], x != .null { guard case .string(let s) = x else { return nil }; username = s }
        var credential: String?
        if let x = v?["credential"], x != .null { guard case .string(let s) = x else { return nil }; credential = s }
        return IceServer(urls: urls, username: username, credential: credential)
    }
}

/// `POST /api/turn`: the credentials and the second they expire at
/// (0 when the server has no TURN at all — then the answer is an empty list).
public struct TurnAnswer: Sendable, Equatable {
    public var iceServers: [IceServer]
    public var exp: Int
    /// The server's free relay allowance for the month is used up: no video
    /// over a relayed path (the web's `turnRelayFull`).
    public var relayFull: Bool
    public init(iceServers: [IceServer], exp: Int, relayFull: Bool = false) {
        self.iceServers = iceServers
        self.exp = exp
        self.relayFull = relayFull
    }

    public static func parse(_ v: JSONValue?) -> TurnAnswer? {
        guard case .object = v, case .array(let items)? = v?["iceServers"], let exp = v?["exp"]?.intValue else { return nil }
        var servers = [IceServer]()
        for item in items {
            guard let s = IceServer.parse(item) else { return nil }
            servers.append(s)
        }
        return TurnAnswer(iceServers: servers, exp: Int(exp), relayFull: v?["relayFull"]?.boolValue == true)
    }
}

/// `POST /api/config`: the settings as they are, and what a reset would set
/// them to (the admin panel offers both).
public struct ConfigAnswer: Sendable, Equatable {
    public var config: ServerConfig
    public var defaults: ServerConfig
    public init(config: ServerConfig, defaults: ServerConfig) {
        self.config = config
        self.defaults = defaults
    }

    public static func parse(_ v: JSONValue?) -> ConfigAnswer? {
        guard case .object = v, let c = v?["config"], let d = v?["defaults"] else { return nil }
        // parseConfig clamps and defaults rather than refusing, so "cannot
        // parse" is only "not an object".
        guard case .object = c, case .object = d else { return nil }
        return ConfigAnswer(config: ServerConfig.parse(c), defaults: ServerConfig.parse(d))
    }
}

// MARK: - Building requests

/// The signed actions of the registry (shared/src/membership.ts). The action
/// is inside the signature, so one cannot be replayed as another.
public enum AdminAction: String, Sendable, CaseIterable {
    case invite, members, remove, delete, config, turn, invites, uninvite, usage
    /// The passkey backup's calls (shared/src/passkey.ts): the same signed
    /// shape as the rest, with the action name inside the signature.
    case pkput, pkdel, pklist
}

/// The bytes an admin action is signed over: the action, its own fields, the
/// time and the nonce.
public func adminSigningBytes(action: AdminAction, fields: [String], ts: Int64, nonce: String) -> Data {
    Canonical.bytes(context: Ctx.admin, fields: [action.rawValue] + fields + [String(ts), nonce])
}

/// The client's side of one HTTP call, already signed: what URLSession (or a
/// test's fake) needs to issue it. Built apart from the network so every
/// request can be checked — path, headers, body — without a socket.
public struct ApiRequest: Sendable, Equatable {
    public enum Method: String, Sendable { case get = "GET", post = "POST", put = "PUT" }

    public var method: Method
    /// Path plus query, relative to the server's origin ("https://host").
    public var path: String
    public var headers: [(name: String, value: String)]
    public var body: Data?

    public init(method: Method, path: String, headers: [(name: String, value: String)] = [], body: Data? = nil) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    /// Headers are matched case-insensitively, like HTTP itself.
    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveEqual(name) }?.value
    }

    /// Two requests are equal when method, path, headers (in order) and body
    /// are. Written by hand: a tuple array is not Equatable.
    public static func == (lhs: ApiRequest, rhs: ApiRequest) -> Bool {
        lhs.method == rhs.method && lhs.path == rhs.path && lhs.body == rhs.body
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }

    /// Percent-encoding the way `URLSearchParams` and the worker's `URL` read
    /// it back: only the base64url alphabet and digits go through untouched,
    /// everything else becomes %XX. (The ids are all base64url, so in
    /// practice this only matters for a hostile caller.)
    static func queryValue(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            if FieldPattern.isBase64URLChar(b) || b == 0x2E /* . */ {
                out.unicodeScalars.append(UnicodeScalar(b))
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    /// A path segment: the same rule; a pubkey or blob id never changes here.
    static func pathSegment(_ s: String) -> String { queryValue(s) }
}

/// `A == a` in ASCII, the HTTP header rule.
extension String {
    func caseInsensitiveEqual(_ other: String) -> Bool {
        guard utf8.count == other.utf8.count else { return false }
        for (x, y) in zip(utf8, other.utf8) {
            func lower(_ b: UInt8) -> UInt8 { (0x41...0x5A).contains(b) ? b + 32 : b }
            if lower(x) != lower(y) { return false }
        }
        return true
    }
}

extension ApiRequest {
    // ---------- The inbox (worker/src/inbox.ts) ----------

    /// A `send`: one envelope, or a batch. The body is `JSON.stringify(envs)`:
    /// a lone envelope is printed as an object, several as an array — which
    /// decides whether the answer is a status or `{"s":[…]}`, so the client
    /// that batches a backlog must send the array and read the array.
    public static func send(to: String, envs: [Envelope], push: Bool, cert: String, retry: Bool = false) -> ApiRequest {
        let body: JSONValue = envs.count == 1 ? envs[0].jsonValue : .array(envs.map { $0.jsonValue })
        var headers: [(name: String, value: String)] = [
            ("Content-Type", "application/json"),
            (Cha7Header.member, cert),
            (Cha7Header.push, push ? "1" : "0"),
        ]
        // Only when the envelope may already be there.
        if retry { headers.append((Cha7Header.retry, "1")) }
        return ApiRequest(
            method: .post,
            path: "/inbox/\(pathSegment(to))/send",
            headers: headers,
            body: Data(JSONValue.stringify(body).utf8)
        )
    }

    /// A signed registry action: the body the worker checks (`by`, `ts`,
    /// `nonce`, `sig`), signed with the caller's own key.
    public static func admin(_ action: AdminAction, fields: [String], me: Identity, ts: Int64) -> ApiRequest {
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(me.signature(for: adminSigningBytes(action: action, fields: fields, ts: ts, nonce: nonce)))
        let body = JSONValue.object([
            ("by", .string(me.publicKeyB64)),
            ("ts", .number(Double(ts))),
            ("nonce", .string(nonce)),
            ("sig", .string(sig)),
        ])
        return ApiRequest(method: .post, path: "/api/\(action.rawValue)",
                          headers: [("Content-Type", "application/json")],
                          body: Data(JSONValue.stringify(body).utf8))
    }

    /// The rotating-key lookup, signed by the asker: `Cha7-Sig` is over
    /// `(to, from, ts)` — the inbox asked, who asks, and when.
    public static func keyLookup(to: String, from: String, ts: Int64, sig: String, cert: String) -> ApiRequest {
        ApiRequest(
            method: .get,
            path: "/inbox/\(pathSegment(to))/key",
            headers: [(Cha7Header.from, from), (Cha7Header.ts, String(ts)), (Cha7Header.sig, sig), (Cha7Header.member, cert)]
        )
    }

    /// One chunk up. `readers` (a shared upload, to my own inbox only) rides in
    /// a header and is part of the signature.
    public static func blobPut(to: String, id: String, index: Int, total: Int, n: Int, from: String, ts: Int64, sig: String, cert: String, readers: [String]?, body: Data) -> ApiRequest {
        var headers: [(name: String, value: String)] = [
            ("Content-Type", "application/octet-stream"),
            (Cha7Header.from, from), (Cha7Header.ts, String(ts)), (Cha7Header.sig, sig), (Cha7Header.member, cert),
        ]
        if let readers, !readers.isEmpty { headers.append((Cha7Header.readers, readers.joined(separator: ","))) }
        return ApiRequest(
            method: .put,
            path: "/inbox/\(pathSegment(to))/blob/\(pathSegment(id))/\(index)?n=\(n)",
            headers: headers,
            body: body
        )
    }

    /// One chunk down. Only a reader who is not the owner sends `From` and a
    /// membership certificate; the owner's GET has neither.
    public static func blobGet(at: String, id: String, index: Int, ts: Int64, nonce: String, sig: String, from: String?, cert: String?) -> ApiRequest {
        var headers: [(name: String, value: String)] = [(Cha7Header.ts, String(ts)), (Cha7Header.nonce, nonce), (Cha7Header.sig, sig)]
        if let from, let cert {
            headers.append((Cha7Header.from, from))
            headers.append((Cha7Header.member, cert))
        }
        return ApiRequest(method: .get, path: "/inbox/\(pathSegment(at))/blob/\(pathSegment(id))/\(index)", headers: headers)
    }

    // ---------- The registry (worker/src/registry.ts) ----------

    /// A body the registry reads as JSON, printed by JSONValue — which is the
    /// only way to keep the field order the signature was made over.
    static func registryBody(_ fields: [(key: String, value: JSONValue)]) -> Data {
        Data(JSONValue.stringify(.object(fields)).utf8)
    }

    /// join / bootstrap: `{kind, secret, pub, ts, sig}`.
    public static func join(kind: String, secret: String, pub: String, ts: Int64, sig: String) -> ApiRequest {
        ApiRequest(
            method: .post,
            path: kind == "bootstrap" ? "/api/bootstrap" : "/api/join",
            headers: [("Content-Type", "application/json")],
            body: registryBody([
                ("kind", .string(kind)), ("secret", .string(secret)), ("pub", .string(pub)),
                ("ts", .number(Double(ts))), ("sig", .string(sig)),
            ])
        )
    }

    /// A member creates an invite: `{by, hash, ts, nonce, sig}`.
    public static func createInvite(by: String, hash: String, ts: Int64, nonce: String, sig: String) -> ApiRequest {
        ApiRequest(
            method: .post, path: "/api/invite",
            headers: [("Content-Type", "application/json")],
            body: registryBody([
                ("by", .string(by)), ("hash", .string(hash)), ("ts", .number(Double(ts))),
                ("nonce", .string(nonce)), ("sig", .string(sig)),
            ])
        )
    }

    /// One signed admin/member action: `{by, ts, nonce, sig}` plus whatever
    /// the action names (`set`, `id`, `target`).
    public static func registryAction(_ path: String, by: String, ts: Int64, nonce: String, sig: String, extra: [(key: String, value: JSONValue)] = []) -> ApiRequest {
        var fields: [(key: String, value: JSONValue)] = [
            ("by", .string(by)), ("ts", .number(Double(ts))), ("nonce", .string(nonce)), ("sig", .string(sig)),
        ]
        fields.append(contentsOf: extra)
        return ApiRequest(method: .post, path: path, headers: [("Content-Type", "application/json")], body: registryBody(fields))
    }

    /// `/api/config`'s `set`: a JSON *string* (possibly empty) inside the
    /// request — the signature covers that string verbatim, so the serializer
    /// that produced it is the one hashing it, too.
    public static func serverConfig(by: String, ts: Int64, nonce: String, sig: String, set: String) -> ApiRequest {
        registryAction("/api/config", by: by, ts: ts, nonce: nonce, sig: sig, extra: [("set", .string(set))])
    }

    /// `/api/config`, signed here: the settings to change as the JSON the
    /// signature covers. The string that goes in the body is the very one
    /// that was signed (the worker hashes it verbatim), so it is built once
    /// and used twice.
    ///
    /// An empty `set` reads the settings without changing them.
    public static func serverConfig(set: String, me: Identity, ts: Int64) -> ApiRequest {
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(me.signature(for: adminSigningBytes(action: .config, fields: [set], ts: ts, nonce: nonce)))
        return registryAction("/api/config", by: me.publicKeyB64, ts: ts, nonce: nonce, sig: sig,
                              extra: [("set", .string(set))])
    }

    /// `/api/remove`: the member to remove. The key is in the body and in
    /// the signature, as the worker's check wants.
    public static func removeMember(target: String, me: Identity, ts: Int64) -> ApiRequest {
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(me.signature(for: adminSigningBytes(action: .remove, fields: [target], ts: ts, nonce: nonce)))
        return registryAction("/api/remove", by: me.publicKeyB64, ts: ts, nonce: nonce, sig: sig,
                              extra: [("target", .string(target))])
    }

    /// `/api/uninvite`: the open invite to delete, by its id.
    public static func deleteInvite(id: String, me: Identity, ts: Int64) -> ApiRequest {
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(me.signature(for: adminSigningBytes(action: .uninvite, fields: [id], ts: ts, nonce: nonce)))
        return registryAction("/api/uninvite", by: me.publicKeyB64, ts: ts, nonce: nonce, sig: sig,
                              extra: [("id", .string(id))])
    }

    /// `/api/usage`: how much of the Free plan is used today (the admin's
    /// own view). `fresh` asks for numbers that are not older than half a
    /// minute; the answer is reused for five minutes otherwise.
    ///
    /// The signature covers the `fresh` field, so it travels as a field of the
    /// request and not as a header.
    public static func usage(by: String, ts: Int64, nonce: String, sig: String, fresh: Bool) -> ApiRequest {
        registryAction("/api/usage", by: by, ts: ts, nonce: nonce, sig: sig,
                       extra: [("fresh", .string(fresh ? "1" : ""))])
    }

    /// One part of a link drop up: a binary body with three signing headers
    /// and no membership certificate (the header `H_*` set is the same, but
    /// linkput checks only From/Ts/Sig — any member may post a drop, and the
    /// signature is the login).
    public static func linkPut(id: String, part: Int, total: Int, from: String, ts: Int64, sig: String, body: Data) -> ApiRequest {
        ApiRequest(
            method: .post,
            path: "/api/linkput?id=\(queryValue(id))&part=\(part)&n=\(total)",
            headers: [
                ("Content-Type", "application/octet-stream"),
                (Cha7Header.from, from), (Cha7Header.ts, String(ts)), (Cha7Header.sig, sig),
            ],
            body: body
        )
    }

    /// One part down: no login at all (the id is the secret, the content is
    /// already encrypted, everything expires in 10 minutes).
    public static func linkGet(id: String, part: Int) -> ApiRequest {
        ApiRequest(method: .get, path: "/api/linkget?id=\(queryValue(id))&part=\(part)")
    }

    /// "I have the bundle, delete it" — fire and forget, the worker answers 204.
    public static func linkDone(id: String) -> ApiRequest {
        ApiRequest(method: .post, path: "/api/linkdone?id=\(queryValue(id))")
    }

    // ---------- The WebSocket ----------

    /// The socket URL. Browsers could not set headers on a WebSocket, so the
    /// auth rides in the query; a native client keeps it anyway — the server
    /// route did not change, and neither does the signature: it covers the
    /// Origin, which is the *server's* origin here, not the app's.
    public static func wsURL(server: String, pub: String, ts: Int64, nonce: String, sig: String, device: String) -> String {
        let scheme = server.hasPrefix("https") ? "wss" : "ws"
        let host = server.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        return "\(scheme)://\(host)/inbox/\(pathSegment(pub))/ws?ts=\(ts)&n=\(queryValue(nonce))&s=\(queryValue(sig))&d=\(queryValue(device))"
    }
}

// MARK: - The passkey backup (shared/src/passkey.ts)

/// A saved passkey at the server: its id, its sealed label and when it was
/// stored.
public struct PkListRow: Sendable, Equatable {
    public var id: String
    public var meta: String
    public var at: Double
    public init(id: String, meta: String, at: Double) {
        self.id = id; self.meta = meta; self.at = at
    }
}

/// The answer to `/api/pklist`: my saved passkeys and when the account's data
/// blob was last replaced.
public struct PkListAnswer: Sendable, Equatable {
    public var keys: [PkListRow]
    public var dataAt: Double?
    public init(keys: [PkListRow], dataAt: Double?) {
        self.keys = keys; self.dataAt = dataAt
    }

    /// Only the rows that are well formed come back (the web's `pkList`): an
    /// id of 22 base64url characters, a sealed label and a time.
    public static func parse(_ v: JSONValue?) -> PkListAnswer? {
        guard case .object = v else { return nil }
        var keys: [PkListRow] = []
        if case .array(let items)? = v?["keys"] {
            for item in items {
                guard case .object = item,
                      let id = item["id"]?.stringValue, PasskeyBackup.isId(id),
                      let meta = item["meta"]?.stringValue, PasskeyBackup.isMeta(meta),
                      let at = item["at"]?.numberValue else { continue }
                keys.append(PkListRow(id: id, meta: meta, at: at))
            }
        }
        var dataAt: Double?
        if let x = v?["dataAt"], x != .null { dataAt = x.numberValue }
        return PkListAnswer(keys: keys, dataAt: dataAt)
    }
}

/// The answer to `/api/pkdata`: how many passkeys this account has saved.
public struct PkDataAnswer: Sendable, Equatable {
    public var keys: Int
    public init(keys: Int) { self.keys = keys }

    public static func parse(_ v: JSONValue?) -> PkDataAnswer? {
        guard let n = v?["keys"]?.numberValue else { return nil }
        return PkDataAnswer(keys: Int(n))
    }
}

/// What `/api/pkget` answers: the wrap (in the header) and the account's
/// sealed data blob (the body).
public struct PkGetAnswer: Sendable, Equatable {
    public var wrap: String
    public var data: Data
    public init(wrap: String, data: Data) {
        self.wrap = wrap; self.data = data
    }
}

extension ApiRequest {
    /// The passkey backup's calls: the web's api.ts, one for one.
    ///
    /// pkput, pkdel and pklist are signed registry actions (the same shape as
    /// every other one, with the action name inside the signature); pkdata is
    /// a binary upload signed in the headers, like a link part; pkget has no
    /// login at all, because a device that restores has no account yet.

    /// The signed part of a passkey call: a new nonce each time, and the
    /// signature over the action, its fields, the time and the nonce.
    private static func pkSigned(_ action: AdminAction, fields: [String], me: Identity, ts: Int64) -> (nonce: String, sig: String) {
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(me.signature(for: adminSigningBytes(action: action, fields: fields, ts: ts, nonce: nonce)))
        return (nonce, sig)
    }

    /// Saves a passkey's wrap and its sealed label.
    public static func pkPut(id: String, wrap: String, meta: String, me: Identity, ts: Int64) -> ApiRequest {
        let s = pkSigned(.pkput, fields: [id, wrap, meta], me: me, ts: ts)
        return registryAction("/api/pkput", by: me.publicKeyB64, ts: ts, nonce: s.nonce, sig: s.sig,
                              extra: [("id", .string(id)), ("wrap", .string(wrap)), ("meta", .string(meta))])
    }

    /// Removes one of my wraps (with the last one, the data blob goes too).
    public static func pkDel(id: String, me: Identity, ts: Int64) -> ApiRequest {
        let s = pkSigned(.pkdel, fields: [id], me: me, ts: ts)
        return registryAction("/api/pkdel", by: me.publicKeyB64, ts: ts, nonce: s.nonce, sig: s.sig,
                              extra: [("id", .string(id))])
    }

    /// My saved passkeys (their sealed labels) and when the data blob was last
    /// replaced.
    public static func pkList(me: Identity, ts: Int64) -> ApiRequest {
        let s = pkSigned(.pklist, fields: [], me: me, ts: ts)
        return registryAction("/api/pklist", by: me.publicKeyB64, ts: ts, nonce: s.nonce, sig: s.sig)
    }

    /// Replaces my account's sealed data blob. `first`: my first passkey is
    /// being saved (no wrap is stored yet). The signature covers the hash of
    /// the body, like a link part's.
    public static func pkData(data: Data, first: Bool, me: Identity, ts: Int64) -> ApiRequest {
        let hash = Base64URL.encode(Kdf.sha256(data))
        let f = first ? "1" : ""
        let sig = Base64URL.encode(me.signature(for: Signing.pkDataBytes(by: me.publicKeyB64, first: f, ts: ts, bodyHash: hash)))
        return ApiRequest(
            method: .post,
            path: "/api/pkdata\(first ? "?first=1" : "")",
            headers: [
                ("Content-Type", "application/octet-stream"),
                (Cha7Header.from, me.publicKeyB64), (Cha7Header.ts, String(ts)), (Cha7Header.sig, sig),
            ],
            body: data
        )
    }

    /// Fetches a wrap and its account's data blob by the wrap's id. No
    /// signature: a device that restores has no account yet.
    public static func pkGet(id: String) -> ApiRequest {
        ApiRequest(method: .get, path: "/api/pkget?id=\(queryValue(id))")
    }
}
