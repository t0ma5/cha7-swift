// Stage 2, part four: the one URLSession that serves the whole app, and the
// one HTTP call the client makes over and over — issue an ApiRequest, get a
// typed answer, with the web client's rules baked in: a request that never
// reached the server is SendError.noConnection (retry: true), and the status
// is what carries the rest of the meaning.
//
// The session is configured once and shared (that is what URLSession's
// connection pooling is for — a fresh session per call would rebuild a TCP/
// TLS connection per request and make the Free-plan bill worse, not better).
// No delegate queue is threaded through: the completion handlers run on
// URLSession's own delegate queue, off the main thread, which is exactly
// where the crypto wants to run anyway.

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Every HTTP call, and the one WebSocket the app keeps open. This is the
/// whole networking surface of the app: everything above it is frames,
/// payloads and keys.
public final class Net: Sendable {
    /// "https://host" with no trailing slash: paths are appended as-is
    /// (`/inbox/…`), the way the web client's fetch calls are written.
    public let origin: URL

    let session: URLSession

    /// The refusals of this device (the web’s `signedRefusals`).
    public let refusals = RefusalCounter()

    /// The waits the server asked for (the web’s `holds`): until when
    /// each inbox (or each action of the registry) must be left alone.
    public let holds = Holds()

    public init(origin: URL, sessionConfiguration: URLSessionConfiguration = .default) {
        self.origin = origin
        let config = sessionConfiguration
        // The timeouts the browser's fetch effectively had, made explicit.
        // A connect that hangs 10 s is a phone waking up: give up and retry.
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        // The web client reads what it needs; nothing here caches, and the
        // blob answers already say no-store.
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        // cha7 talks to exactly one host; eight parallel connections is
        // plenty (a media upload is serial by design — one chunk, its answer,
        // the next chunk).
        config.httpMaximumConnectionsPerHost = 8
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config)
    }

    /// The full URL for a built request.
    public func url(for request: ApiRequest) -> URL? {
        URL(string: origin.absoluteString + request.path)
    }

    /// Asks the server what time it is, the cheapest way: a plain file that
    /// costs no Function request (the web's syncClock).
    ///
    /// The answer's headers carry the server's time, and that is the
    /// correction this device signs with from now on. A server that does not
    /// answer costs nothing: the connect that follows says so.
    @discardableResult
    public func syncClock() async -> Bool {
        var request = URLRequest(url: origin.appendingPathComponent("version.json"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let sent = Date().millisSinceEpoch
        let answer: (String?, String?, Int) = await withCheckedContinuation {
            (k: CheckedContinuation<(String?, String?, Int), Never>) in
            let task = session.dataTask(with: request) { _, response, _ in
                let http = response as? HTTPURLResponse
                k.resume(returning: (http?.value(forHTTPHeaderField: "Date"),
                                     http?.value(forHTTPHeaderField: Cha7Clock.header),
                                     http?.statusCode ?? 0))
            }
            task.resume()
        }
        let got = Date().millisSinceEpoch
        DeviceClock.noteAnswer(date: answer.0, cha7Now: answer.1, status: answer.2,
                               sent: sent, got: got)
        return answer.2 != 0
    }

    /// Runs one ApiRequest, returns its body and status. A transport failure
    /// (DNS, refused, timeout) is status 0 — the same spelling the web
    /// client's no-connection SendError uses — never a thrown error, because
    /// every caller already handles SendError.
    public func perform(_ request: ApiRequest, person: Bool = false) async -> (body: Data, status: Int, held: Double) {
        // The server may have asked this device to leave this inbox (or this
        // action of the registry) alone: the request is NOT sent (the web's
        // `heldFetch`). `person`: someone is waiting for this very
        // request, so it may go once a minute all the same.
        let scope = Cha7Wait.scope(of: request.path)
        // The device clock, not the corrected one: the wait ends at a moment
        // the person's own clock shows (the web uses Date.now() too).
        let now = Date().millisSinceEpoch
        if let scope {
            if person { holds.resume(scope: scope, now: now) }
            if !holds.pass(scope: scope, now: now) {
                return (Data(), 0, holds.until(scope: scope, now: now))
            }
        }
        // The device clock when the request left: the correction is measured
        // against it (the web's noteReply).
        let sent = Date().millisSinceEpoch
        let answer: (Data, Int, String?, String?, String?) = await withCheckedContinuation {
            (k: CheckedContinuation<(Data, Int, String?, String?, String?), Never>) in
            guard let url = url(for: request) else {
                k.resume(returning: (Data(), 0, nil, nil, nil))
                return
            }
            var req = URLRequest(url: url)
            req.httpMethod = request.method.rawValue
            req.httpBody = request.body
            for (name, value) in request.headers { req.setValue(value, forHTTPHeaderField: name) }
            let task = session.dataTask(with: req) { data, response, error in
                if error != nil {
                    k.resume(returning: (Data(), 0, nil, nil, nil))
                    return
                }
                // A body is NOT required: the send's answer is the STATUS
                // alone (`POST /inbox/<to>/send` answers 202 with nothing in
                // it), and a request that answered with no bytes is a
                // request that was ANSWERED. Reading "no data" as "no
                // connection" made every send fail with "No connection." and
                // the outbox retry it forever.
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                // The server's time, when it says it: the "Cha7-Now" header
                // (exact) or the "Date" one (whole seconds).
                let date = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date")
                let now = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: Cha7Clock.header)
                // The wait the server asks for, when it asks for one.
                let retry = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: Cha7Wait.header)
                k.resume(returning: (data ?? Data(), status, date, now, retry))
            }
            task.resume()
        }
        // The clock of this device, corrected by what the server just said.
        let got = Date().millisSinceEpoch
        DeviceClock.noteAnswer(date: answer.2, cha7Now: answer.3, status: answer.1,
                               sent: sent, got: got)
        // A 401 for a request this device signed: the server does not take
        // this device’s signature (a clock that is off). Five in a row and
        // the app stops asking by itself (the web’s `signedRefusals`).
        if answer.1 == 401 {
            refusals.refused(now: got)
        } else if answer.1 != 0 {
            refusals.accepted()
        }
        // The answer's wait starts (or renews) the wait of this target; an
        // answer without one ends it (the web's `holds.note`). A request
        // that never reached the server says nothing: the wait stays.
        if let scope, answer.1 != 0 {
            holds.note(scope: scope, retryAfter: Cha7Wait.retryAfter(answer.4), now: got)
        }
        return (answer.0, answer.1, 0)
    }
}

// MARK: - The typed calls (inbox.ts's fetches, one per function)

extension Net {
    /// `POST /inbox/<to>/send`: one envelope, or a batch up to MAX_BATCH
    /// (16) — the caller chunks before calling (see `batched`). 202 =
    /// accepted. A batch's body answer is `{"s": [...]}`, and a junk answer
    /// counts as a retryable failure for every envelope, like `post`'s
    /// "Send failed (bad answer)".
    public func send(to: String, envs: [Envelope], push: Bool, cert: String, retry: Bool = false, person: Bool = false) async -> [SendError?] {
        let (body, status, held) = await perform(.send(to: to, envs: envs, push: push, cert: cert, retry: retry), person: person)
        // The server asked to leave this inbox alone: nothing was sent.
        if held > 0 { return envs.map { _ in SendError.held(until: held) } }
        if envs.count == 1 || status != 200 { return envs.map { _ in SendError.outcome(status) } }
        guard let json = JSONValue.tryParse(String(decoding: body, as: UTF8.self)),
              let answer = BatchAnswer.parse(json, expecting: envs.count) else {
            let bad = SendError("Send failed (bad answer).", retry: true)
            return envs.map { _ in bad }
        }
        return answer.statuses.map { SendError.outcome($0) }
    }

    /// The rotating-key lookup (GET /key). The caller's `learn` decides
    /// whether the record is usable; this only moves bytes: nil answer + the
    /// reason, or the record the inbox handed over.
    public enum KeyLookup: Sendable {
        /// The record as it came: the caller decides whether it is usable, and
        /// whether it is one from before hybrid sealing (nothing may be sealed
        /// to that, and the sender is told so).
        case answer(JSONValue)
        /// 404 (nothing published / removed asker) — the caller's noKey
        /// cooldown decides the retry.
        case none
        case error(SendError)

        /// What a status and a body mean, without the network: this only moves
        /// bytes, so the transport test can pin it. What the record is worth —
        /// usable, stale, or one from before hybrid sealing — is the key
        /// ring's call.
        public static func read(body: Data, status: Int) -> KeyLookup {
            switch status {
            case 200:
                guard let json = JSONValue.tryParse(String(decoding: body, as: UTF8.self)) else { return .none }
                return .answer(json)
            case 404: return .none
            default: return .error(SendError.statusError(status))
            }
        }
    }

    public func keyLookup(to: String, me: Identity, cert: String) async -> KeyLookup {
        // A lookup the app makes by itself: while the server keeps refusing
        // this device, it does not go out (the web’s `gated` requests).
        guard refusals.mayTry(now: DeviceClock.now()) else {
            return .error(SendError("The server keeps refusing this device. cha7 tries again by itself later.", retry: true))
        }
        let ts = Int64(DeviceClock.now())
        let sig = me.signature(for: Signing.rkeyGetBytes(inbox: to, from: me.publicKeyB64, ts: ts)).base64URL
        let req = ApiRequest.keyLookup(to: to, from: me.publicKeyB64, ts: ts, sig: sig, cert: cert)
        let (body, status, held) = await perform(req)
        if held > 0 { return .error(SendError.held(until: held)) }
        return KeyLookup.read(body: body, status: status)
    }

    /// One chunk up (PUT). 202 is the only good answer, exactly like
    /// `uploadChunks`' loop; 429 gets the file-space wording.
    public func blobPut(to: String, from: Identity, cert: String, id: String, index: Int, total: Int, readers: [String]?, body chunk: Data, bodyHash: String) async -> SendError? {
        let ts = Int64(DeviceClock.now())
        let sig = from.signature(for: readers == nil
            ? Blob.putSigningBytes(to: to, id: id, index: index, total: total, ts: ts, bodyHash: bodyHash)
            : Blob.sharePutSigningBytes(to: to, id: id, index: index, total: total, ts: ts, bodyHash: bodyHash, readers: readers!)).base64URL
        let req = ApiRequest.blobPut(to: to, id: id, index: index, total: total, n: total, from: from.publicKeyB64,
                                     ts: ts, sig: sig, cert: cert, readers: readers, body: chunk)
        let (_, status, held) = await perform(req)
        if held > 0 { return SendError.held(until: held) }
        if status == 202 { return nil }
        if status == 429 {
            return SendError(to == from.publicKeyB64
                ? "Your file space on the server is full for now; will retry."
                : "Their inbox is full for now; will retry.", retry: true, status: status)
        }
        var e = SendError.statusError(status)
        if status != 0 { e.message = "Upload failed (\(status))." }
        return e
    }

    /// One part of a device link's bundle.
    ///
    /// The link's parts are dropped on the server by the other device and
    /// read once: the first part says how many there are (`Cha7-Total`), and
    /// the reader keeps what it got so a mistyped code needs no second
    /// download. This is the whole `/api/linkget` (the web client's
    /// `download`).
    public func linkGet(id: String, part: Int) async -> (data: Data?, total: Int, status: Int) {
        guard let url = URL(string: origin.absoluteString + "/api/linkget?id=\(id)&part=\(part)") else {
            return (nil, 0, 0)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = await withCheckedContinuation { (k: CheckedContinuation<(Data, URLResponse), Never>) in
            session.dataTask(with: request) { data, response, _ in
                k.resume(returning: (data ?? Data(), response ?? URLResponse()))
            }.resume()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let total = Int((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Cha7-Total") ?? "") ?? part + 1
        return (status == 200 ? data : nil, max(total, part + 1), status)
    }

    /// One chunk down (GET). A 404 is GoneError in the web client — the file
    /// is no longer on the server — which is `.gone` here.
    public enum BlobFetch: Sendable {
        case chunk(Data)
        case gone
        case error(SendError)
    }

    public func blobGet(me: Identity, cert: String, at: String, id: String, index: Int) async -> BlobFetch {
        let ts = Int64(DeviceClock.now())
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let mine = at == me.publicKeyB64
        let sig = me.signature(for: Blob.getSigningBytes(inbox: at, id: id, index: index, ts: ts, nonce: nonce)).base64URL
        let req = ApiRequest.blobGet(at: at, id: id, index: index, ts: ts, nonce: nonce, sig: sig,
                                     from: mine ? nil : me.publicKeyB64, cert: mine ? nil : cert)
        let (body, status, held) = await perform(req)
        if held > 0 { return .error(SendError.held(until: held)) }
        switch status {
        case 200: return .chunk(body)
        case 404: return .gone
        default: return .error(SendError.statusError(status))
        }
    }

    /// The registry's JSON POSTs, all of them the same shape: POST a body,
    /// the status says everything, and on 2xx the body is the answer.
    /// `post` in web/src/lib/api.ts, with its exact error wording.
    public func registryCall(_ request: ApiRequest) async -> (json: JSONValue?, status: Int, text: String, held: Double) {
        let (body, status, held) = await perform(request)
        let text = String(decoding: body, as: UTF8.self)
        guard (200...299).contains(status) else { return (nil, status, text, held) }
        // 204 and the fire-and-forget calls answer with no body at all.
        guard let json = JSONValue.tryParse(text) else { return (nil, status, text, held) }
        return (json, status, text, held)
    }

    /// A binary POST with no JSON answer at all (linkput, linkdone): ok is
    /// 2xx, nothing else to read.
    public func binaryCall(_ request: ApiRequest) async -> (body: Data, status: Int, total: Int?, held: Double) {
        let (body, status, held) = await perform(request)
        return (body, status, nil, held)
    }

    // ---------- the registry, endpoint by endpoint ----------

    /// `/api/bootstrap` or `/api/join`. The wording is api.ts's: a 403 is the
    /// invite, a 401 is the clock, a 409 is "not allowed" with the server's
    /// own sentence when it sent one.
    public func join(_ request: ApiRequest) async -> Result<JoinAnswer, RegistryFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        if status == 200, let json, let answer = JoinAnswer.parse(json) { return .success(answer) }
        return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
    }

    public func createInvite(_ request: ApiRequest) async -> Result<InviteAnswer, RegistryFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        if status == 200, let json, let answer = InviteAnswer.parse(json) { return .success(answer) }
        return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
    }

    public func members(_ request: ApiRequest) async -> Result<[MemberRow], RegistryFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        guard status == 200, let json, case .array(let items)? = json["members"] else {
            return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
        }
        var rows = [MemberRow]()
        for item in items {
            guard let row = MemberRow.parse(item) else { return .failure(RegistryFailure("Server answer unreadable.")) }
            rows.append(row)
        }
        return .success(rows)
    }

    public func invites(_ request: ApiRequest) async -> Result<[InviteRow], RegistryFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        guard status == 200, let json, case .array(let items)? = json["invites"] else {
            return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
        }
        var rows = [InviteRow]()
        for item in items {
            guard let row = InviteRow.parse(item) else { return .failure(RegistryFailure("Server answer unreadable.")) }
            rows.append(row)
        }
        return .success(rows)
    }

    public func turn(_ request: ApiRequest) async -> Result<TurnAnswer, RegistryFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        if status == 200, let json, let answer = TurnAnswer.parse(json) { return .success(answer) }
        return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
    }

    public func serverConfig(_ request: ApiRequest) async -> Result<ConfigAnswer, RegistryFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        if status == 200, let json, let answer = ConfigAnswer.parse(json) { return .success(answer) }
        return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
    }

    /// The calls with no body worth reading (uninvite, remove, delete): the
    /// status is the whole answer, and 2xx means done.
    public func registryNoContent(_ request: ApiRequest) async -> Result<Void, RegistryFailure> {
        let (_, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(RegistryFailure(Cha7Wait.text(held))) }
        if (200...299).contains(status) { return .success(()) }
        return .failure(RegistryFailure(RegistryError.words(status: status, serverText: text)))
    }
}

/// api.ts's error wording for a registry answer, kept verbatim: these
/// sentences are the ones a user reads when joining. A plain message that is
/// also a thrown Error (`Result`'s failure wants one, and the UI wants the
/// sentence itself, not an enum to switch on).
public struct RegistryFailure: Error, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public enum RegistryError {
    public static func words(status: Int, serverText: String) -> String {
        switch status {
        case 0: return "No connection. Check your internet and try again."
        case 409: return serverText.isEmpty ? "Not allowed." : serverText
        case 403: return "This invite is invalid, expired or already used. Ask for a new one."
        case 401: return "Your device clock looks wrong. Fix the time and try again."
        case 429: return serverText.isEmpty ? "Too many open invites. Wait until some are used or expire." : serverText
        default: return "Server error (\(status)). Try again."
        }
    }
}



extension Net {
    /// Admin: how much of the Free plan is used today (the whole account, the
    /// UTC day of `at`). The server reuses an answer for 5 minutes; `fresh`
    /// asks for numbers not older than half a minute (the web client's
    /// `usageToday`). The signature covers the `fresh` field, the way the
    /// registry checks it.
    ///
    /// The answer is the registry's own JSON, parsed into `TodayUsage` — no
    /// network rules beyond one call and the 200 check.
    public struct TodayUsage: Sendable, Equatable {
        public var setup: Bool
        public var at: Int64
        public var lines: [UsageLine]
        public var parts: UsageParts
        public var turn: UsageTurn
        public var own: UsageOwn
        /// What the inboxes hold, asked from each (nil: none answered).
        public var store: UsageStore?
        /// Today's rows written, by who and by hour (nil: the server sent no breakdown).
        public var rows: UsageRows?

        public init(setup: Bool, at: Int64, lines: [UsageLine], parts: UsageParts, turn: UsageTurn,
                    own: UsageOwn, store: UsageStore? = nil, rows: UsageRows? = nil) {
            self.setup = setup
            self.at = at
            self.lines = lines
            self.parts = parts
            self.turn = turn
            self.own = own
            self.store = store
            self.rows = rows
        }

        /// The whole answer; a missing/garbled field is a null, never a crash.
        static func parse(_ x: JSONValue) -> TodayUsage? {
            guard case .object(let fields) = x else { return nil }
            func get(_ name: String) -> JSONValue? { fields.first { $0.0 == name }?.1 }
            func int(_ v: JSONValue?) -> Int? { v?.intValue.map { Int($0) } }
            guard let setup = get("setup")?.boolValue,
                  let at = get("at")?.intValue else { return nil }
            let lines: [UsageLine] = {
                guard case .array(let rows)? = get("lines") else { return [] }
                return rows.compactMap { row -> UsageLine? in
                    guard case .object(let r) = row,
                          let key = r.first(where: { $0.0 == "key" })?.1.stringValue,
                          let usageKey = UsageKey(rawValue: key) else { return nil }
                    return UsageLine(key: usageKey,
                                     used: int(r.first(where: { $0.0 == "used" })?.1),
                                     limit: int(r.first(where: { $0.0 == "limit" })?.1) ?? 0)
                }
            }()
            let partsKV = get("parts").flatMap { p -> [(String, JSONValue)]? in
                if case .object(let kv) = p { return kv }
                return nil
            }
            func partInt(_ name: String) -> Int? {
                int(partsKV?.first(where: { $0.0 == name })?.1)
            }
            let scripts: [UsageScript] = {
                guard case .array(let rows)? = partsKV?.first(where: { $0.0 == "scripts" })?.1 else { return [] }
                return rows.compactMap { row -> UsageScript? in
                    guard case .object(let r) = row,
                          let name = r.first(where: { $0.0 == "name" })?.1.stringValue else { return nil }
                    return UsageScript(name: name, requests: int(r.first(where: { $0.0 == "requests" })?.1) ?? 0)
                }
            }()
            let parts = UsageParts(worker: partInt("worker"), pages: partInt("pages"), own: partInt("own"),
                                   scripts: scripts,
                                   ownScript: partsKV?.first(where: { $0.0 == "ownScript" })?.1.stringValue ?? "")
            let turnKV = get("turn").flatMap { t -> [(String, JSONValue)]? in
                if case .object(let kv) = t { return kv }
                return nil
            }
            let turn = UsageTurn(used: int(turnKV?.first(where: { $0.0 == "used" })?.1),
                                 limit: int(turnKV?.first(where: { $0.0 == "limit" })?.1) ?? TURN_FREE_BYTES)
            let ownParts = get("own").flatMap { o -> [(String, JSONValue)]? in
                if case .object(let kv) = o { return kv }
                return nil
            }
            func ownInt(_ name: String) -> Int {
                int(ownParts?.first(where: { $0.0 == name })?.1) ?? 0
            }
            let own = UsageOwn(members: ownInt("members"),
                               registryReads: ownInt("registryReads"),
                               registryReadLimit: ownInt("registryReadLimit"),
                               inboxReadLimit: ownInt("inboxReadLimit"),
                               deviceForgetDays: ownInt("deviceForgetDays"))
            let store: UsageStore? = {
                guard case .object(let kv)? = get("store") else { return nil }
                func n(_ name: String) -> Int { int(kv.first(where: { $0.0 == name })?.1) ?? 0 }
                let oldest = Int64(int(kv.first(where: { $0.0 == "oldest" })?.1) ?? 0)
                return UsageStore(db: n("db"), msgs: n("msgs"), msgBytes: n("msgBytes"),
                                  files: n("files"), fileBytes: n("fileBytes"),
                                  oldest: oldest, idle: n("idle"),
                                  asked: n("asked"), answered: n("answered"))
            }()
            let rows: UsageRows? = get("rows").flatMap { UsageRows.parse($0) }
            return TodayUsage(setup: setup, at: at, lines: lines, parts: parts, turn: turn, own: own, store: store, rows: rows)
        }
    }

    public func usageToday(me: Identity, fresh: Bool) async -> TodayUsage? {
        let ts = Int64(DeviceClock.now())
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let f = fresh ? "1" : ""
        let sig = me.signature(for: Signing.adminBytes(action: "usage", fields: [f], ts: ts, nonce: nonce)).base64URL
        let req = ApiRequest.usage(by: me.publicKeyB64, ts: ts, nonce: nonce, sig: sig, fresh: fresh)
        let (body, status, _) = await perform(req)
        guard status == 200,
              let json = JSONValue.tryParse(String(decoding: body, as: UTF8.self)) else { return nil }
        return TodayUsage.parse(json)
    }
}

// MARK: - Batching

/// The chunks `sendMany` cuts a backlog into: at most MAX_BATCH envelopes,
/// at most MAX_BATCH × MAX_BODY_BYTES per POST. The size of an envelope is
/// its printed length plus the comma (the TypeScript's `+1`), and the batch
/// starts at 2 for the brackets.
public func batched(_ envs: [Envelope]) -> [[Envelope]] {
    var out = [[Envelope]]()
    var chunk = [Envelope]()
    var bytes = 2
    for env in envs {
        let size = JSONValue.stringify(env.jsonValue).utf8.count + 1
        if chunk.count >= Cha7Protocol.maxBatch || bytes + size > Cha7Protocol.maxBatchBodyBytes {
            if !chunk.isEmpty { out.append(chunk) }
            chunk = []
            bytes = 2
        }
        chunk.append(env)
        bytes += size
    }
    if !chunk.isEmpty { out.append(chunk) }
    return out
}

// MARK: - The passkey backup (shared/src/passkey.ts)

/// A refused passkey call: the HTTP status the server gave and the line for
/// the screen (the web's PkApiError).
public struct PasskeyFailure: Error, Sendable, Equatable {
    public var status: Int
    public var message: String
    public init(status: Int, message: String) {
        self.status = status; self.message = message
    }

    /// The line for a refused call: the server's own words where it gives
    /// some (409, 410, 429 and 503), and the web's own sentences for the rest.
    public static func words(status: Int, serverText: String) -> String {
        let said = [409, 410, 429, 503].contains(status) ? serverText : ""
        if !said.isEmpty { return said }
        switch status {
        case 0: return "No connection. Check your internet and try again."
        case 401: return "The server refused this device's signature. Check its date and time and try again."
        case 403: return "This account is no longer a member here."
        case 413: return "Too many contacts and groups for a passkey backup. Use a backup file."
        case 429: return "Too many tries. Wait a minute."
        default: return "Server error (\(status)). Try again."
        }
    }
}

extension Net {
    /// Saves a passkey's wrap and its sealed label. The answer is 204: no
    /// body to read.
    public func pkPut(_ request: ApiRequest) async -> Result<Void, PasskeyFailure> {
        let (_, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(PasskeyFailure(status: 429, message: Cha7Wait.text(held))) }
        if (200...299).contains(status) { return .success(()) }
        return .failure(PasskeyFailure(status: status, message: PasskeyFailure.words(status: status, serverText: text)))
    }

    /// Removes one of my wraps (with the last one, the data blob goes too).
    public func pkDel(_ request: ApiRequest) async -> Result<Void, PasskeyFailure> {
        let (_, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(PasskeyFailure(status: 429, message: Cha7Wait.text(held))) }
        if (200...299).contains(status) { return .success(()) }
        return .failure(PasskeyFailure(status: status, message: PasskeyFailure.words(status: status, serverText: text)))
    }

    /// My saved passkeys (their sealed labels) and when the data blob was
    /// last replaced.
    public func pkList(_ request: ApiRequest) async -> Result<PkListAnswer, PasskeyFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(PasskeyFailure(status: 429, message: Cha7Wait.text(held))) }
        if status == 200, let json, let answer = PkListAnswer.parse(json) { return .success(answer) }
        return .failure(PasskeyFailure(status: status, message: PasskeyFailure.words(status: status, serverText: text)))
    }

    /// Replaces the account's sealed data blob. The answer says how many
    /// passkeys the account has saved.
    public func pkData(_ request: ApiRequest) async -> Result<Int, PasskeyFailure> {
        let (json, status, text, held) = await registryCall(request)
        if held > 0 { return .failure(PasskeyFailure(status: 429, message: Cha7Wait.text(held))) }
        if status == 200, let json, let answer = PkDataAnswer.parse(json) { return .success(answer.keys) }
        return .failure(PasskeyFailure(status: status, message: PasskeyFailure.words(status: status, serverText: text)))
    }

    /// Fetches a wrap and its account's data blob. nil: the server holds
    /// nothing under this id.
    ///
    /// No signature, and no clock either: a device that restores has no
    /// account yet. The wrap travels in a header, so this call does not go
    /// through the usual perform (which reads bodies and statuses only).
    public func pkGet(id: String) async -> Result<PkGetAnswer?, PasskeyFailure> {
        guard let url = URL(string: origin.absoluteString + "/api/pkget?id=" + ApiRequest.queryValue(id)) else {
            return .failure(PasskeyFailure(status: 0, message: PasskeyFailure.words(status: 0, serverText: "")))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = await withCheckedContinuation { (k: CheckedContinuation<(Data, URLResponse), Never>) in
            session.dataTask(with: request) { data, response, _ in
                k.resume(returning: (data ?? Data(), response ?? URLResponse()))
            }.resume()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return .success(nil) }
        guard (200...299).contains(status) else {
            let text = String(decoding: data, as: UTF8.self)
            return .failure(PasskeyFailure(status: status, message: PasskeyFailure.words(status: status, serverText: text)))
        }
        let wrap = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: Cha7Header.wrap) ?? ""
        guard PasskeyBackup.isWrap(wrap), data.count <= PasskeyBackup.maxDataBytes else {
            return .failure(PasskeyFailure(status: 502, message: "The server answered with something unexpected. Try again."))
        }
        return .success(PkGetAnswer(wrap: wrap, data: data))
    }
}
