// The backup and restore, with the web client's rules
// (`web/src/lib/backup.ts`):
//
//   - The file is one JSON object, sealed with XChaCha20-Poly1305 under a key
//     made by scrypt (N=2^17, r=8, p=1) from the passphrase. The header (format,
//     version, KDF parameters, salt) is authenticated as associated data.
//   - The payload carries the seed, the rotating-key chain (epoch + chain
//     key), the name, the certificate, the admin flag, the creation time,
//     the contacts, and the messages the app holds. Media BYTES never go in:
//     a row comes back as "Not on this device", like the web does.
//   - The restore parses strictly: the KDF is refused when it asks for absurd
//     work factors, and only well-formed rows come back (the clean rules of
//     the web's cleanContacts/cleanMessages).
//
// Single account (native scope): no groups, no invite links, no labels.

import Foundation
import AppKit
import Cha7Core

// MARK: - Mistakes with a name

enum BackupFailure: Error, LocalizedError, Equatable {
    case noIdentity
    case noChain
    case cancelled
    case refused(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noIdentity: return "This device has no account yet."
        case .noChain:
            return "This device has no keys yet. Open cha7 on your other device once, then try again."
        case .cancelled: return nil  // the panel went away unanswered: nothing to say
        case .refused(let m): return m
        case .writeFailed(let m): return m
        }
    }
}

// MARK: - The pure part

enum BackupCodec {
    static let format = "cha7-backup"
    static let version = 2
    static let kdfN = 1 << 17     // the web file's KDF
    static let kdfR = 8
    static let kdfP = 1
    static let saltLen = 16
    static let maxN = 1 << 20
    static let maxNr = 1 << 21
    static let maxInvites = 500

    /// One backup as the file holds it. No seed validation — callers do it.
    struct File: Sendable {
        var seed: Data
        var chain: Chain
        var name: String
        var cert: String
        var admin: Bool
        var created: Double
        var contacts: [Contact]
        var messages: [Message]
        var invites: [String: Double]
    }

    struct Chain: Sendable {
        var e: Int
        var ck: Data
    }

    // MARK: The passphrase the web accepts

    static func passphraseProblem(_ passphrase: String, name: String = "") -> String? {
        let s = passphrase.precomposedStringWithCompatibilityMapping
        if Array(s).count < 12 { return "Use at least 12 characters. A few random words work well." }
        // The name check and the "common" list both operate on the lowercase
        // form with whitespace removed.
        let lower = s.lowercased().replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        if commonPassphrases.contains(lower) { return "That passphrase is too common." }
        if Set(lower).count < 6 { return "Too repetitive. Mix more different characters or words." }
        let nameFolded = name.lowercased().replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        if !nameFolded.isEmpty, lower.contains(nameFolded), lower.count < nameFolded.count + 8 {
            return "Don't build the passphrase around your name."
        }
        return nil
    }

    static let commonPassphrases: Set<String> = [
        "password", "password1", "password123", "123456789012", "qwertyuiop", "qwertyuiopas",
        "iloveyou", "letmein", "welcome", "admin", "changeme", "trustno1", "passw0rd",
        "correcthorsebatterystaple", "aaaaaaaaaaaa", "abcdefghijkl", "111111111111",
    ]

    // MARK: The file, out

    static func makeFileText(seed: Data, name: String, cert: String, admin: Bool,
                             created: Double, chain: Chain, contacts: [Contact], messages: [Message],
                             invites: [String: Double], passphrase: String) throws -> Data {
        let salt = cha7RandomBytes(saltLen)
        guard let key = Scrypt.derive(password: Data(passphrase.precomposedStringWithCompatibilityMapping.utf8),
                                      salt: salt, N: kdfN, r: kdfR, p: kdfP, dkLen: 32) else {
            throw BackupFailure.refused("Backup failed.")
        }
        return try makeFileText(seed: seed, name: name, cert: cert, admin: admin, created: created,
                                chain: chain, contacts: contacts, messages: messages, invites: invites,
                                key: key, salt: salt)
    }

    /// The same file, sealed with a key made earlier: the automatic backup
    /// asks the passphrase once and keeps only the key (the web's
    /// `createBackupWithKey`).
    static func makeFileText(seed: Data, name: String, cert: String, admin: Bool,
                             created: Double, chain: Chain, contacts: [Contact], messages: [Message],
                             invites: [String: Double], key: Data, salt: Data) throws -> Data {
        let nonce = cha7RandomBytes(24)
        let kdf: [String: Any] = [
            "name": "scrypt", "N": kdfN, "r": kdfR, "p": kdfP,
            "salt": Base64URL.encode(salt),
        ]
        let now = Date().millisSinceEpoch
        let payload: [String: Any] = [
            "seed": Base64URL.encode(seed),
            "fs": ["e": chain.e, "ck": Base64URL.encode(chain.ck)],
            "name": name,
            "cert": cert,
            "admin": admin,
            "created": Int(created),
            "contacts": contacts.map { contactJSON($0) },
            // A disappearing message whose time has passed does not go into
            // the file (the web's createBackupWithKey).
            "messages": liveMessages(messages, now: now).map { messageJSON($0) },
            "invites": invites,
        ]
        let plain = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        let ad = headerBytes(v: version, kdf: kdf)
        let sealed = try XChaCha20Poly1305.seal(plain, key: key, nonce: nonce, ad: ad)
        let file: [String: Any] = [
            "format": format,
            "v": version,
            "kdf": kdf,
            "nonce": Base64URL.encode(nonce),
            "ct": Base64URL.encode(sealed),
        ]
        let data = try JSONSerialization.data(withJSONObject: file,
                                             options: [.prettyPrinted, .withoutEscapingSlashes])
        return data
    }

    private static func headerBytes(v: Int, kdf: [String: Any]) -> Data {
        let salt = kdf["salt"] as? String ?? ""
        let name = kdf["name"] as? String ?? ""
        let n = kdf["N"] as? Int ?? 0
        let r = kdf["r"] as? Int ?? 0
        let p = kdf["p"] as? Int ?? 0
        return Canonical.bytes(context: "cha7-backup-v2", fields: [format, String(v), name, String(n), String(r), String(p), salt])
    }

    // MARK: The file, in

    static func parseFile(_ text: String, passphrase: String) throws -> File {
        guard let json = try? JSONValue.parse(text), let pairs = json.object else {
            throw BackupFailure.refused("That is not a cha7 backup file.")
        }
        let root = Dictionary(uniqueKeysWithValues: pairs)
        guard root["format"]?.stringValue == format else {
            throw BackupFailure.refused("That is not a cha7 backup file.")
        }
        let v = Int(root["v"]?.intValue ?? -1)
        if v == 1 { throw BackupFailure.refused("This backup was made by an older cha7 and can no longer be restored.") }
        guard v == version else { throw BackupFailure.refused("That is not a cha7 backup file.") }
        guard let kdfPairs = root["kdf"]?.object else {
            throw BackupFailure.refused("That is not a cha7 backup file.")
        }
        let kdf = Dictionary(uniqueKeysWithValues: kdfPairs)
        guard kdf["name"]?.stringValue == "scrypt",
              let n = kdf["N"]?.intValue,
              let r = kdf["r"]?.intValue,
              let p = kdf["p"]?.intValue,
              let saltB64 = kdf["salt"]?.stringValue else {
            throw BackupFailure.refused("That is not a cha7 backup file.")
        }
        guard isKdfSupported(n: Int(n), r: Int(r), p: Int(p)) else {
            throw BackupFailure.refused("Backup file has unsupported settings.")
        }
        guard let salt = Base64URL.decode(saltB64), salt.count >= 16,
              let nonceB64 = root["nonce"]?.stringValue,
              let nonce = Base64URL.decode(nonceB64), nonce.count == 24,
              let ctB64 = root["ct"]?.stringValue,
              let ct = Base64URL.decode(ctB64), !ct.isEmpty else {
            throw BackupFailure.refused("Backup file is damaged.")
        }
        guard let key = Scrypt.derive(password: Data(passphrase.precomposedStringWithCompatibilityMapping.utf8),
                                      salt: salt, N: Int(n), r: Int(r), p: Int(p), dkLen: 32) else {
            throw BackupFailure.refused("Backup file has unsupported settings.")
        }
        let ad = headerBytes(v: v, kdf: ["name": "scrypt", "N": Int(n), "r": Int(r), "p": Int(p), "salt": saltB64])
        guard let plain = XChaCha20Poly1305.open(ct, key: key, nonce: nonce, ad: ad) else {
            throw BackupFailure.refused("Wrong passphrase, or the file was changed.")
        }
        guard let payloadText = String(data: plain, encoding: .utf8),
              let payload = try? JSONValue.parse(payloadText), let payloadPairs = payload.object else {
            throw BackupFailure.refused("Backup file is damaged.")
        }
        return try parsePayload(payloadPairs)
    }

    static func isKdfSupported(n: Int, r: Int, p: Int) -> Bool {
        let isPowerOfTwo = n > 0 && (n & (n - 1)) == 0
        return isPowerOfTwo && n >= (1 << 14) && n <= maxN && r >= 1 && r <= 16 && p >= 1 && p <= 4 && n * r <= maxNr
    }

    static func parsePayload(_ pairs: [(key: String, value: JSONValue)]) throws -> File {
        let object = Dictionary(uniqueKeysWithValues: pairs)
        guard let seedB64 = object["seed"]?.stringValue,
              let seed = Base64URL.decode(seedB64), seed.count == 32 else {
            throw BackupFailure.refused("Backup file is damaged.")
        }
        guard let fsPairs = object["fs"]?.object else {
            throw BackupFailure.refused("Backup file is damaged.")
        }
        let fs = Dictionary(uniqueKeysWithValues: fsPairs)
        guard let epoch = fs["e"]?.intValue, epoch > 0,
              let ckB64 = fs["ck"]?.stringValue,
              let ck = Base64URL.decode(ckB64), ck.count == 32 else {
            throw BackupFailure.refused("Backup file is damaged.")
        }
        guard let cert = object["cert"]?.stringValue else {
            throw BackupFailure.refused("Backup file is damaged.")
        }
        let name = object["name"]?.stringValue ?? ""
        let admin = object["admin"]?.boolValue == true
        let created = object["created"]?.numberValue ?? Date().millisSinceEpoch

        let contacts: [Contact] = (object["contacts"]?.arrayValue ?? [])
            .compactMap { contactFromJSON($0) }
        let messages: [Message] = (object["messages"]?.arrayValue ?? [])
            .compactMap { messageFromJSON($0) }
        var invites: [String: Double] = [:]
        if let invitesPairs = object["invites"]?.object {
            let now = Date().millisSinceEpoch
            var count = 0
            for (key, value) in invitesPairs.prefix(maxInvites) {
                guard count < maxInvites, isPubkey(key),
                      let expiry = value.numberValue, expiry > now else { continue }
                invites[key] = expiry
                count += 1
            }
        }
        return File(seed: seed,
                    chain: Chain(e: Int(epoch), ck: ck),
                    name: name, cert: cert, admin: admin, created: created,
                    contacts: contacts, messages: messages, invites: invites)
    }

    // MARK: The payload, out

    /// The messages that go into a file: a disappearing message whose time
    /// has passed does not (the web's createBackupWithKey).
    static func liveMessages(_ messages: [Message], now: Double = Date().millisSinceEpoch) -> [Message] {
        messages.filter { ($0.exp ?? Double.greatestFiniteMagnitude) > now }
    }

    static func contactJSON(_ c: Contact) -> [String: Any] {
        var d: [String: Any] = [
            "pub": c.pub, "name": c.name, "alias": c.alias, "status": c.status.rawValue,
            "added": Int(c.added), "lastTs": Int(c.lastTs), "lastText": c.lastText,
            "lastOut": c.lastOut, "unread": c.unread,
        ]
        if c.pinned { d["pinned"] = true }
        if c.muted { d["muted"] = true }
        // The safety number's mark: a fact about the person, and the web keeps
        // it in the backup too (backup.ts:249).
        if c.verified { d["verified"] = true }
        return d
    }

    /// Trimmed to the 120 characters the chat list shows.
    static func messageJSON(_ m: Message) -> [String: Any] {
        var d: [String: Any] = [
            "peer": m.peer, "id": m.id, "out": m.out, "ts": Int(m.ts),
            "status": m.status.rawValue, "text": m.text,
        ]
        if let sts = m.sts { d["sts"] = Int(sts) }
        if let type = m.type { d["type"] = type }
        if let kind = m.kind { d["kind"] = kind.rawValue }
        if let media = m.media { d["media"] = mediaJSON(media) }
        if let reply = m.reply { d["reply"] = quoteJSON(reply) }
        if let once = m.once { d["once"] = onceJSON(once) }
        if let edited = m.edited { d["edited"] = Int(edited) }
        if m.deleted { d["deleted"] = true }
        if m.starred { d["starred"] = true }
        if m.fwd { d["fwd"] = true }
        if let r = m.reactMe { d["reactMe"] = r }
        if let r = m.reactThem { d["reactThem"] = r }
        // A disappearing message keeps its timer and the time it is due: a
        // restore deletes it when it is due (the web's "exp" and "ttl").
        if let exp = m.exp { d["exp"] = exp }
        if let ttl = m.ttl { d["ttl"] = ttl }
        return d
    }

    static func quoteJSON(_ q: Quote) -> [String: Any] {
        var d: [String: Any] = [
            "id": q.id, "author": q.author, "kind": q.kind.rawValue, "snippet": q.snippet,
        ]
        if q.once == true { d["once"] = true }
        if q.exp == true { d["exp"] = true }
        return d
    }

    static func mediaJSON(_ media: MediaMeta) -> [String: Any] {
        var d: [String: Any] = [
            "id": media.id, "key": media.key, "nb": media.nb, "n": media.n,
            "size": media.size, "kind": media.kind.rawValue, "mime": media.mime,
            "have": media.have,
        ]
        if let at = media.at { d["at"] = at }
        if let src = media.src { d["src"] = src }
        if let w = media.w { d["w"] = Int(w) }
        if let h = media.h { d["h"] = Int(h) }
        if let dur = media.dur { d["dur"] = Int(dur) }
        if let thumb = media.thumb { d["thumb"] = thumb }
        if let fname = media.fname { d["fname"] = fname }
        if let uploaded = media.uploaded { d["uploaded"] = uploaded }
        if let error = media.error { d["error"] = error }
        if let asked = media.asked { d["asked"] = Int(asked) }
        return d
    }

    static func onceJSON(_ once: OnceInfo) -> [String: Any] {
        var d: [String: Any] = ["st": once.st.rawValue, "k": once.k.rawValue]
        if let at = once.at { d["at"] = Int(at) }
        return d
    }

    // MARK: The payload, in

    static func contactFromJSON(_ v: JSONValue) -> Contact? {
        guard let pairs = v.object else { return nil }
        let object = Dictionary(uniqueKeysWithValues: pairs)
        guard let pub = object["pub"]?.stringValue, isPubkey(pub),
              let name = object["name"]?.stringValue,
              let alias = object["alias"]?.stringValue,
              let statusRaw = object["status"]?.stringValue,
              let status = ContactStatus(rawValue: statusRaw) else { return nil }
        let pinned = object["pinned"]?.boolValue == true
        let muted = object["muted"]?.boolValue == true
        let added = object["added"]?.numberValue ?? 0
        let lastTs = object["lastTs"]?.numberValue ?? 0
        let lastText = String(Names.cleanName(object["lastText"]?.stringValue ?? "").prefix(200))
        let lastOut = object["lastOut"]?.boolValue == true
        let unread = max(0, Int(object["unread"]?.numberValue ?? 0))
        let verified = object["verified"]?.boolValue == true
        return Contact(pub: Base64URL.canonical(pub, bytes: 32) ?? pub,
                       name: Names.cleanName(name), alias: Names.cleanName(alias),
                       status: status, added: added, lastTs: lastTs, lastText: lastText,
                       lastOut: lastOut, unread: unread, pinned: pinned, muted: muted,
                       verified: verified)
    }

    static func messageFromJSON(_ v: JSONValue) -> Message? {
        guard let pairs = v.object else { return nil }
        let object = Dictionary(uniqueKeysWithValues: pairs)
        guard let peer = object["peer"]?.stringValue, isPubkey(peer),
              let id = object["id"]?.stringValue, isMsgId(id),
              let text = object["text"]?.stringValue,
              let ts = object["ts"]?.numberValue,
              let out = object["out"]?.boolValue,
              let statusRaw = object["status"]?.stringValue,
              let status = MessageStatus(rawValue: statusRaw) else { return nil }
        let sts = object["sts"]?.numberValue
        let type = object["type"]?.stringValue
        // A disappearing message whose time has passed does not come back
        // (the web's cleanMessages drops the row).
        let exp = object["exp"]?.numberValue
        let ttl = object["ttl"]?.intValue.map { Int($0) }
        if let exp, exp <= Date().millisSinceEpoch { return nil }
        let kind = object["kind"]?.stringValue.flatMap(MessageKind.init(rawValue:))
        let deleted = object["deleted"]?.boolValue == true
        let starred = object["starred"]?.boolValue == true
        let fwd = object["fwd"]?.boolValue == true
        let edited = object["edited"]?.numberValue
        let reactMe = object["reactMe"]?.stringValue.flatMap { reactions.contains($0) ? $0 : nil }
        let reactThem = object["reactThem"]?.stringValue.flatMap { reactions.contains($0) ? $0 : nil }
        let media = object["media"].flatMap { mediaFromJSON($0) }
        let reply = object["reply"].flatMap { quoteFromJSON($0) }
        let once = deleted ? nil : object["once"].flatMap { onceFromJSON($0, out: out) }
        // A view-once row whose `once` is malformed is dropped (the web's rule).
        if object["once"] != nil && once == nil { return nil }
        return Message(peer: Base64URL.canonical(peer, bytes: 32) ?? peer,
                       id: id, out: out, ts: ts, sts: sts, status: status,
                       type: type, kind: kind, text: text, media: media,
                       reply: reply, once: once, edited: edited, deleted: deleted,
                       starred: starred, fwd: fwd, reactMe: reactMe, reactThem: reactThem,
                       ttl: ttl, exp: exp)
    }

    static func mediaFromJSON(_ v: JSONValue) -> MediaMeta? {
        guard let pairs = v.object else { return nil }
        let object = Dictionary(uniqueKeysWithValues: pairs)
        guard let id = object["id"]?.stringValue,
              let key = object["key"]?.stringValue,
              let nb = object["nb"]?.stringValue,
              let n = object["n"]?.intValue, n > 0,
              let size = object["size"]?.intValue,
              let kindRaw = object["kind"]?.stringValue,
              let kind = MediaKind(rawValue: kindRaw),
              let mime = object["mime"]?.stringValue else { return nil }
        let wasHave = object["have"]?.boolValue == true
        var media = MediaMeta(id: id, key: key, nb: nb, n: Int(n), size: Int(size),
                               at: object["at"]?.stringValue, src: object["src"]?.stringValue,
                               kind: kind, mime: mime,
                               w: object["w"]?.numberValue, h: object["h"]?.numberValue,
                               dur: object["dur"]?.numberValue, thumb: object["thumb"]?.stringValue,
                               fname: object["fname"]?.stringValue,
                               have: false,
                               uploaded: object["uploaded"]?.boolValue,
                               error: nil, asked: object["asked"]?.numberValue)
        // A shared file comes back as a file to save, nothing to show.
        if media.kind == .file {
            media.mime = "application/octet-stream"
            media.fname = Names.cleanFileName(media.fname ?? "")
            media.w = nil
            media.h = nil
            media.dur = nil
            media.thumb = nil
        }
        // The file never comes along: the row says it is not here, whatever
        // the backup said.
        media.have = false
        if wasHave { media.error = "Not on this device" }
        return media
    }

    static func quoteFromJSON(_ v: JSONValue) -> Quote? {
        guard let pairs = v.object else { return nil }
        let object = Dictionary(uniqueKeysWithValues: pairs)
        guard let id = object["id"]?.stringValue, isMsgId(id),
              let author = object["author"]?.stringValue, isPubkey(author),
              let kindRaw = object["kind"]?.stringValue,
              let kind = Quote.MediaKindLike(rawValue: kindRaw),
              let snippet = object["snippet"]?.stringValue else { return nil }
        return Quote(id: id, author: author, kind: kind,
                     snippet: String(snippet.prefix(120)),
                     once: object["once"]?.boolValue == true ? true : nil,
                     exp: object["exp"]?.boolValue == true ? true : nil)
    }

    static func onceFromJSON(_ v: JSONValue, out: Bool) -> OnceInfo? {
        guard let pairs = v.object else { return nil }
        let object = Dictionary(uniqueKeysWithValues: pairs)
        guard let stRaw = object["st"]?.stringValue,
              let kRaw = object["k"]?.stringValue,
              let k = OnceKind(rawValue: kRaw) else { return nil }
        guard let st = OnceStatus(rawValue: stRaw) else { return nil }
        // Mine is always out, a received one never.
        if (st == .out) != out { return nil }
        if let at = object["at"]?.numberValue, at > 0 {
            return OnceInfo(st: st, k: k, at: at)
        }
        return OnceInfo(st: st, k: k)
    }

    static let reactions: Set<String> = ["👍", "❤️", "😅", "🙏", "👀", "🥲"]

    // MARK: helpers

    /// base64url of 32 bytes, 43 characters.
    static func isPubkey(_ s: String) -> Bool {
        s.utf8.count == 43 && s.utf8.allSatisfy { isB64($0) }
    }

    /// base64url of 16 bytes, 22 characters.
    static func isMsgId(_ s: String) -> Bool {
        s.utf8.count == 22 && s.utf8.allSatisfy { isB64($0) }
    }

    static func isB64(_ b: UInt8) -> Bool {
        (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || b == 0x2D || b == 0x5F
    }
}

// MARK: - String slicing

extension String {
    func slice(_ n: Int) -> String { String(prefix(n)) }
}

// MARK: - The model

@MainActor
extension AppModel {
    /// The web's `backupFileName`: `cha7-backup-<safe name>-<YYYY-MM-DD>.json`.
    static func backupFileName(name: String) -> String {
        let safe = name.replacingOccurrences(of: "[^\\p{L}\\p{N}_-]+", with: "-", options: .regularExpression)
        let fallback = String(safe.prefix(24))
        let safeName = fallback.isEmpty ? "me" : fallback
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = cal.dateComponents([.year, .month, .day], from: Date())
        let d = String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
        return "cha7-backup-\(safeName)-\(d).json"
    }

    // MARK: Create

    /// Seals the account and lets the user pick the file. nil when the panel
    /// was cancelled; the outcome line otherwise. On the way through, the
    /// account's `backedUpAt` moves to now.
    func createBackup(passphrase: String) async throws -> String? {
        guard let store else { throw BackupFailure.noIdentity }
        let identityRow = await store.get("identity") ?? .object([])
        // The seed is in the Keychain (or in the row, in an install from
        // before it): the file carries it, sealed with the passphrase.
        guard let seed = await Account.seed(store: store, seeds: AppModel.seeds),
              seed.count == 32,
              (try? Identity(seed: seed)) != nil else {
            throw BackupFailure.noIdentity
        }
        let name = identityRow["name"]?.stringValue ?? ""
        let cert = identityRow["cert"]?.stringValue ?? ""
        let admin = identityRow["admin"]?.boolValue == true
        let created = identityRow["created"]?.numberValue ?? Date().millisSinceEpoch

        let fsRow = await store.get("fs")
        guard let e = fsRow?["e"]?.intValue, e > 0,
              let ckText = fsRow?["ck"]?.stringValue,
              let ck = Base64URL.decode(ckText), ck.count == 32,
              fsRow?["ok"]?.boolValue == true else {
            throw BackupFailure.noChain
        }

        let chats = (try? store.chatList()) ?? []
        let requests = (try? store.requestList()) ?? []
        let contacts = chats + requests
        let messages = backupMessages(for: contacts)
        let invites = await backupInvites()
        let messagesForFile = messages.map { Self.scrubForBackup($0) }
        let file = try await Task.detached(priority: .userInitiated) {
            try BackupCodec.makeFileText(seed: seed, name: name, cert: cert,
                                          admin: admin, created: created,
                                          chain: .init(e: Int(e), ck: ck),
                                          contacts: contacts,
                                          messages: messagesForFile,
                                          invites: invites, passphrase: passphrase)
        }.value

        guard let url = backupSavePanel(defaultName: Self.backupFileName(name: name)) else {
            return nil
        }
        do {
            try file.write(to: url, options: .atomic)
        } catch {
            throw BackupFailure.writeFailed("The backup could not be written there.")
        }

        var newRow = identityRow
        if var pairs = newRow.object {
            pairs.removeAll { $0.key == "backedUpAt" }
            pairs.append(("backedUpAt", .number(Date().millisSinceEpoch)))
            newRow = .object(pairs)
        }
        await store.set("identity", newRow)
        await loadAccountFacts()
        // The backup is in: the reminder has nothing to say.
        await refreshBackupReminder()
        return "Backup saved to \(url.path) — \(contacts.count) contacts, \(messages.count) messages, no files."
    }

    /// A view-once message carries no content into a backup — never the text
    /// or the file, whatever the state it is in. A closed one comes back as
    /// "none" (it can still be opened on the device that has it); mine keeps
    /// its own state. Pure, so it can run off the window.
    static func scrubForBackup(_ m: Message) -> Message {
        guard let once = m.once else { return m }
        var out = m
        out.media = nil
        out.edited = nil
        out.text = ""
        out.once = OnceInfo(st: once.st == .closed ? .noOnce : once.st,
                            k: once.k, at: once.at)
        return out
    }

    // MARK: Restore

    /// Opens the backup the user picked, verifies and parses it, replaces this
    /// device's account state with what it carries, and restarts as that
    /// account. Returns the outcome line.
    func restoreFromFile(passphrase: String) async throws -> String {
        guard let store else { throw BackupFailure.noIdentity }
        guard let url = restoreOpenPanel() else { throw BackupFailure.cancelled }
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if fileSize > 64 * 1024 * 1024 {
            throw BackupFailure.refused("That file is too big to be a cha7 backup.")
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw BackupFailure.refused("That file cannot be read.")
        }
        let restored = try await Task.detached(priority: .userInitiated) {
            try BackupCodec.parseFile(text, passphrase: passphrase)
        }.value

        // The account goes away first: the file is the new account.
        let chats = (try? store.chatList()) ?? []
        let requests = (try? store.requestList()) ?? []
        for c in chats + requests {
            _ = try? store.deleteChat(peer: c.pub)
        }
        await store.del("identity")
        await store.del("pendingSeed")
        await store.del("fs")
        await store.del("fsAsk")
        await store.del("myInvites")
        await store.del("memberLabels")
        try store.db.run("DELETE FROM seen")

        // The chain: it never comes without its rotating keys, and the account
        // never comes without the chain.
        let fsRow: JSONValue = .object([
            ("e", .number(Double(restored.chain.e))),
            ("ck", .string(Base64URL.encode(restored.chain.ck))),
            ("ok", .bool(true)),
        ])
        await store.set("fs", fsRow)

        let backedUpAt = Date().millisSinceEpoch
        // The seed goes to the Keychain, where the app looks for it.
        await Account.adopt(store: store, seeds: AppModel.seeds, seed: restored.seed,
                            name: restored.name, cert: restored.cert, admin: restored.admin,
                            created: restored.created)
        await store.set("identity", Account.identityRow(name: restored.name, cert: restored.cert,
                                                         admin: restored.admin, created: restored.created,
                                                         backedUpAt: backedUpAt, seed: nil))

        for c in restored.contacts { _ = try? store.save(c) }

        for m in restored.messages {
            var row = m
            // An outgoing message whose final state never got reported comes
            // back as failed (the web's unsentFailed).
            if row.out && row.status == .sending { row.status = .failed }
            _ = try? store.save(row)
            if !row.out {
                _ = try? store.db.run(
                    "INSERT OR IGNORE INTO seen (peer, id, at) VALUES (?, ?, ?)",
                    [.text(row.peer), .text(row.id), .real(Date().millisSinceEpoch)])
            }
        }

        if !restored.invites.isEmpty {
            let pairs = restored.invites.map { (key: $0.key, value: JSONValue.number($0.value)) }
            await store.set("myInvites", .object(pairs.map { ($0.key, $0.value) }))
        }

        AppModel.settingsState.forgotten = false
        AppModel.settingsState.backedUpAtMs = backedUpAt
        await restart()
        await loadAccountFacts()
        // The account is back and the file was a backup: the reminder reads
        // that row too.
        await refreshBackupReminder()
        return "Restored \(restored.contacts.count) contacts, \(restored.messages.count) messages. Files are not in the backup — chats show them as \"not on this device\"."
    }

    // MARK: shared helpers (window thread, synchronous modal panels)

    /// The messages that go into a backup file: every chat, the requests
    /// included.
    func backupMessages(for contacts: [Contact]) -> [Message] {
        var out: [Message] = []
        for c in contacts {
            out.append(contentsOf: (try? allMessages(peer: c.pub)) ?? [])
        }
        return out
    }

    /// The invitations that go into a backup file.
    func backupInvites() async -> [String: Double] {
        var invites: [String: Double] = [:]
        guard let store else { return invites }
        if let kv = await store.get("myInvites"), let pairs = kv.object {
            for (k, v) in pairs {
                if BackupCodec.isPubkey(k), let d = v.numberValue {
                    invites[k] = d
                }
            }
        }
        return invites
    }

    private func allMessages(peer: String) throws -> [Message] {
        guard let store else { return [] }
        var out: [Message] = []
        var cursor: ChatCursor? = nil
        while true {
            let page: [Message]
            if let cursor = cursor {
                page = try store.listMessagesBefore(peer: peer, cursor: cursor, limit: 200)
            } else {
                page = try store.listMessages(peer: peer, limit: 200)
            }
            if page.isEmpty { break }
            out.append(contentsOf: page)
            guard page.count >= 200, let oldest = page.first else { break }
            cursor = ChatCursor(ts: oldest.ts, id: oldest.id)
        }
        return out
    }

    private func backupSavePanel(defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Create backup"
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func restoreOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Restore cha7 backup"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - The "No backup yet" reminder

/// The reminder the web puts above the chat list (Home.svelte:821-835) and
/// the rules that decide whether it is due (the web's `backupDue`,
/// Home.svelte:242).
///
/// One device, no passkey backup that works and no backup file for thirty
/// days: then the account is only in this Mac, and the app says so. Put
/// away, it stays away for thirty days (the web's `backupNoteHidden`).
@MainActor
final class BackupReminderState: ObservableObject {
    static let shared = BackupReminderState()

    /// Whether the reminder is due right now.
    @Published var due = false
    /// How many days ago the last backup was (nil: there was none).
    @Published var days: Int? = nil
    /// Whether a passkey backup can be saved from here (the web's `pkCan`:
    /// the browser can keep a passkey; here the Keychain can carry one to
    /// the other Macs).
    @Published var passkeyCanSave = false
    /// Until when the reminder stays away (0: it was never put away).
    @Published var hiddenUntilMs: Double = 0
    /// What the last try said, when it failed.
    @Published var errorText: String? = nil
    /// The settings window is asked to show the backup card (the web's
    /// `mePanel = 'backup'`).
    @Published var showBackup = false

    /// Where "put away until" is kept (the web's `backupNoteHidden`).
    static let key = "cha7-backup-note-hidden"
    /// How long the reminder stays away (the web's `BACKUP_EVERY_MS`).
    static let everyMs = 30 * 24 * 3600_000.0

    private init() {
        // 0 when it was never put away: the same as the web's own default.
        hiddenUntilMs = UserDefaults.standard.double(forKey: Self.key)
    }

    /// The reminder is put away for thirty days (the web's `hideBackupNote`).
    func putAway() {
        hiddenUntilMs = Date().millisSinceEpoch + Self.everyMs
        UserDefaults.standard.set(hiddenUntilMs, forKey: Self.key)
    }
}

// MARK: - The reminder's rules

@MainActor
extension AppModel {
    /// The reminder's state (the web's `backupDue` and its two texts).
    static var backupReminderState: BackupReminderState { BackupReminderState.shared }

    /// The account's device list, if the app does not have it yet.
    ///
    /// The list comes with the hello frame — the first frame of every
    /// connection — so it is here only after a connection. The app asks for
    /// it once the socket is there: the driver is replaced when there was no
    /// list yet, which is what the devices screen does (the web reads the
    /// same list off its own hello).
    func ensureDeviceList() async {
        for _ in 0..<100 {
            if driver != nil { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await watchDevices()
        guard cha7Devices.snapshot().devices.isEmpty else { return }
        await driver?.replace(now: true)
    }

    /// Whether this account has only this device (the web's `oneDevice`).
    private var oneDeviceOnly: Bool {
        let state = AppModel.devicesState
        guard state.loaded, !state.devices.isEmpty else { return false }
        return !state.devices.contains { $0.id != state.thisDeviceId }
    }

    /// The reminder's rules (the web's `backupDue`, Home.svelte:242).
    ///
    /// The last backup comes from the identity row (the web's
    /// `me.backedUpAt`), not from the settings' copy of it: the automatic
    /// backup writes that row without telling the settings, and a backup
    /// that is not counted is a reminder that is wrong.
    func refreshBackupReminder() async {
        let state = AppModel.backupReminderState
        let now = Date().millisSinceEpoch
        let row = await store?.get("identity")
        let backedUpAt = row?["backedUpAt"]?.numberValue
        state.days = backedUpAt.map { Int((now - $0) / 86_400_000) }
        // A passkey backup that works is the way back: no reminder (the
        // web's `passkeyOk`). A passkey that stays on this Mac is no backup,
        // so the Keychain has to be able to carry it (the web's `pkCan`).
        let ok = PasskeyState.ok(await passkeyState())
        state.passkeyCanSave = PasskeyStore.backupLine(for: AppModel.passkeyVault()).isEmpty
        // No backup at all is a backup that is due; one that is old enough is
        // due too (the web's `everyMs`).
        let stale = backedUpAt.map { now - $0 > BackupReminderState.everyMs } ?? true
        state.due = oneDeviceOnly
            && !ok
            && now >= state.hiddenUntilMs
            && stale
    }
}
