// Passkey backup: the crypto, the pure half.
//
// The web client has this in web/src/lib/passkeycrypto.ts (the crypto),
// shared/src/passkey.ts (the limits and what is signed) and
// web/src/lib/restore.ts (what a restore writes). This is the same maths, so
// that a wrap made here opens in the browser and the other way round:
//
//   PRF     32 bytes the passkey gives for the fixed input PK_PRF_INPUT
//           (user verification required)
//   id      = HKDF(PRF, "id"), 16 bytes: where the wrap is kept at the server
//   kek     = HKDF(PRF, "wrap")
//   wrap    = 0x01 || seal(kek, AD[id], seed)          73 bytes
//   dataKey = HKDF(seed, "data")
//   data    = 0x01 || seal(dataKey, AD[pub], json)
//   meta    = seal(dataKey, AD[pub, id], {label, host, cred, created})
//
// The seal is XChaCha20-Poly1305 with a random nonce, as in the web's
// lockcrypto.ts: the nonce comes first, then the ciphertext and the tag. The
// associated data ties a wrap to its id and the data to its account, so a
// server that hands out another wrap, or another account's data, gets a
// refusal and not a mix-up.
//
// Nothing here leaves the device: the server only ever holds ciphertext.

import Foundation

/// What a passkey's label says (the web's PkMeta).
public struct PkMeta: Sendable, Equatable {
    /// Where it was saved from ("Saved on iPhone", "Security key").
    public var label: String
    /// The address it works on (the passkey's RP ID).
    public var host: String
    /// The passkey's credential id, base64url ("" when it was too long to
    /// keep).
    public var cred: String
    /// When it was made (ms).
    public var created: Double

    public init(label: String, host: String, cred: String, created: Double) {
        self.label = label; self.host = host; self.cred = cred; self.created = created
    }
}

/// The passkey backup's crypto.
public enum PasskeyBackup {
    /// Why a backup did not open (the web's PkFail).
    public enum Fail: Error, Equatable, Sendable {
        /// The passkey did not give a secret.
        case prf
        /// A format this app does not know.
        case version
        /// Not this passkey's, or it was changed.
        case wrap
        /// The seed is not the account's.
        case account
        /// The data did not open.
        case data
        /// Over the server's limit.
        case big
    }

    /// The input every cha7 backup passkey is asked with, and the HKDF salt
    /// of everything made from its answer.
    public static let prfInput = Data("cha7-passkey-backup-v1".utf8)
    /// The format of a wrap and of the data blob: their first byte.
    public static let version: UInt8 = 1
    /// A wrap: the version byte, the nonce, the seed and the tag.
    public static let wrapBytes = 73
    /// The most a passkey's label may weigh.
    public static let maxMetaBytes = 400
    /// The most the account's data may weigh.
    public static let maxDataBytes = 256 * 1024
    /// The least a data blob may weigh: the version byte, the nonce, the tag.
    public static let minDataBytes = 1 + 24 + 16
    /// How many passkeys one account may have saved.
    public static let maxPerAccount = 8
    /// How many data uploads one account may make per day.
    public static let dataPutsPerDay = 20
    /// How many fetches the registry answers per minute.
    public static let getsPerMinute = 60

    // ---------- the shapes the server takes ----------

    /// A wrap's id: 22 base64url characters (16 bytes).
    public static func isId(_ s: String) -> Bool { FieldPattern.matches(s, base64Len: 22) }
    /// A wrap: 98 base64url characters (73 bytes).
    public static func isWrap(_ s: String) -> Bool { FieldPattern.matches(s, base64Len: 98) }
    /// A label: between 54 and 534 base64url characters.
    public static func isMeta(_ s: String) -> Bool {
        let n = s.utf8.count
        return n >= 54 && n <= 534 && FieldPattern.isBase64URL(s)
    }

    // ---------- the keys ----------

    /// HKDF-SHA256 with the passkey's input as the salt.
    private static func derive(_ ikm: Data, _ label: String, _ length: Int) -> Data {
        Kdf.hkdfSha256(ikm: ikm, info: Data(label.utf8), length: length, salt: prfInput)
    }

    /// The secret has to be there and long enough.
    private static func prfOk(_ prf: Data) throws -> Data {
        guard prf.count >= 32 else { throw Fail.prf }
        return prf
    }

    /// The seed is the account's key: 32 bytes, no more.
    private static func seedOk(_ seed: Data) throws -> Data {
        guard seed.count == 32 else { throw Fail.wrap }
        return seed
    }

    /// The account key (base64url) that belongs to a seed.
    public static func pub(seed: Data) throws -> String {
        let seed = try seedOk(seed)
        guard let signer = Ed25519Signer(seed: seed) else { throw Fail.wrap }
        return Base64URL.encode(signer.publicKey)
    }

    /// Where a passkey's wrap is kept at the server: 16 bytes made from its
    /// secret, base64url.
    public static func id(prf: Data) throws -> String {
        Base64URL.encode(derive(try prfOk(prf), "id", 16))
    }

    /// The key that seals the seed for a passkey.
    private static func kek(_ prf: Data) throws -> Data {
        derive(try prfOk(prf), "wrap", 32)
    }

    /// The key that seals the account's data. The seed has to be checked
    /// before (the callers do it).
    private static func dataKey(_ seed: Data) -> Data {
        derive(seed, "data", 32)
    }

    private static func wrapAD(_ id: String) -> Data {
        Canonical.bytes(context: Ctx.pkWrap, fields: [id])
    }
    private static func dataAD(_ pub: String) -> Data {
        Canonical.bytes(context: Ctx.pkData, fields: [pub])
    }
    private static func metaAD(_ pub: String, _ id: String) -> Data {
        Canonical.bytes(context: Ctx.pkMeta, fields: [pub, id])
    }

    // ---------- the seal ----------

    /// The nonce and the sealed bytes, as the web's seal lays them out.
    private static func seal(_ key: Data, _ ad: Data, _ plain: Data) throws -> Data {
        let nonce = cha7RandomBytes(24)
        let sealed = try XChaCha20Poly1305.seal(plain, key: key, nonce: nonce, ad: ad)
        return nonce + sealed
    }

    /// nil when the key is wrong or the bytes (or their place) were changed.
    private static func unseal(_ key: Data, _ ad: Data, _ sealed: Data) -> Data? {
        guard sealed.count >= 24 + 16 else { return nil }
        let nonce = Data(sealed.prefix(24))
        let rest = Data(sealed.dropFirst(24))
        return XChaCha20Poly1305.open(rest, key: key, nonce: nonce, ad: ad)
    }

    /// The version byte in front of the sealed bytes.
    private static func versioned(_ sealed: Data) -> Data {
        var out = Data([version])
        out.append(sealed)
        return out
    }

    // ---------- the wrap ----------

    /// Seals the account seed for a passkey: the wrap (base64url) and the id
    /// it is kept under.
    public static func makeWrap(prf: Data, seed: Data) throws -> (id: String, wrap: String) {
        let id = try self.id(prf: prf)
        let sealed = try seal(try kek(prf), wrapAD(id), try seedOk(seed))
        return (id, Base64URL.encode(versioned(sealed)))
    }

    /// Opens a wrap with the passkey's secret.
    ///
    /// Fails with version (a format this app does not know) or wrap (not this
    /// passkey's, or it was changed).
    public static func openWrap(prf: Data, wrap: String) throws -> (id: String, seed: Data, pub: String) {
        let id = try self.id(prf: prf)
        guard let bytes = Base64URL.decode(wrap), !bytes.isEmpty else { throw Fail.wrap }
        guard bytes.first == version else { throw Fail.version }
        guard bytes.count == wrapBytes else { throw Fail.wrap }
        guard let seed = unseal(try kek(prf), wrapAD(id), Data(bytes.dropFirst())) else { throw Fail.wrap }
        guard seed.count == 32 else { throw Fail.wrap }
        return (id, seed, try pub(seed: seed))
    }

    // ---------- the account's data ----------

    /// Seals the account's data (JSON text) under its seed.
    ///
    /// Fails with big when it is over the server's limit.
    public static func sealData(seed: Data, json: String) throws -> Data {
        let seed = try seedOk(seed)
        let pub = try pub(seed: seed)
        let out = versioned(try seal(dataKey(seed), dataAD(pub), Data(json.utf8)))
        guard out.count <= maxDataBytes else { throw Fail.big }
        return out
    }

    /// Opens a data blob with the seed a wrap gave.
    ///
    /// The pub is the account the wrap was for: a seed that does not make
    /// that key is refused before anything is opened.
    public static func openData(seed: Data, pub: String, data: Data) throws -> String {
        let seed = try seedOk(seed)
        guard try self.pub(seed: seed) == pub else { throw Fail.account }
        guard !data.isEmpty else { throw Fail.data }
        guard data.first == version else { throw Fail.version }
        guard let plain = unseal(dataKey(seed), dataAD(pub), Data(data.dropFirst())) else { throw Fail.data }
        guard let text = String(data: plain, encoding: .utf8) else { throw Fail.data }
        return text
    }

    // ---------- a passkey's label ----------

    /// Seals a passkey's label. The credential id is left out if the label
    /// would not fit otherwise.
    public static func sealMeta(seed: Data, id: String, meta: PkMeta) throws -> String {
        let seed = try seedOk(seed)
        let pub = try pub(seed: seed)
        func pack(_ m: PkMeta) throws -> Data {
            let trimmed = PkMeta(label: String(m.label.prefix(40)),
                                 host: String(m.host.prefix(100)),
                                 cred: m.cred,
                                 created: m.created)
            let json = try JSONValue.stringify(.object([
                ("label", .string(trimmed.label)),
                ("host", .string(trimmed.host)),
                ("cred", .string(trimmed.cred)),
                ("created", .number(trimmed.created)),
            ]))
            return try seal(dataKey(seed), metaAD(pub, id), Data(json.utf8))
        }
        var out = try pack(meta)
        if out.count > maxMetaBytes {
            out = try pack(PkMeta(label: meta.label, host: meta.host, cred: "", created: meta.created))
        }
        guard out.count <= maxMetaBytes else { throw Fail.big }
        return Base64URL.encode(out)
    }

    /// Opens a passkey's label. nil: not sealed by this account for this id
    /// (or not a label).
    public static func openMeta(seed: Data, id: String, meta: String) -> PkMeta? {
        guard let seed = try? seedOk(seed), let bytes = Base64URL.decode(meta),
              bytes.count <= maxMetaBytes, let pub = try? pub(seed: seed),
              let plain = unseal(dataKey(seed), metaAD(pub, id), bytes),
              let text = String(data: plain, encoding: .utf8),
              let value = JSONValue.tryParse(text), value.object != nil else { return nil }
        let label = value["label"]?.stringValue.map { String($0.prefix(40)) } ?? ""
        let host = value["host"]?.stringValue.map { String($0.prefix(100)) } ?? ""
        let cred = value["cred"]?.stringValue ?? ""
        let created = value["created"]?.numberValue ?? 0
        return PkMeta(label: label, host: host,
                     cred: Base64URL.decode(cred) != nil ? cred : "",
                     created: created > 0 ? created : 0)
    }

    /// SHA-256 of the data's JSON, base64url: has anything changed since the
    /// last upload?
    public static func dataHash(json: String) -> String {
        Base64URL.encode(Kdf.sha256(Data(json.utf8)))
    }
}
