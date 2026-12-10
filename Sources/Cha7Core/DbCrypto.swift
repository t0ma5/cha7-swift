// App lock, the crypto: the port of the web client's `web/src/lib/lockcrypto.ts`.
//
// A random 32-byte database key (DK) encrypts what this device stores. The DK
// itself is kept wrapped, under either of two independent keys:
//
//   PIN        P        = scrypt(PIN, salt)                (slow, on the device)
//              proof    = HKDF(P, "cha7-lock-proof")       (sent to my inbox)
//              pinKey   = HKDF(P, "cha7-lock-key")         (never leaves)
//              wrapKey  = HKDF(pinKey || S, "cha7-lock-wrap")
//              where S is 32 random bytes that only my inbox holds: it hands
//              them out for the right proof and counts wrong ones.
//   biometric  wrapKey  = HKDF(PRF output of a passkey, "cha7-lock-bio")
//
// Rows are sealed one by one with XChaCha20-Poly1305 and a random nonce; the
// associated data names the store and the row's key, so a sealed row cannot be
// moved to another place.
//
// The bytes are the web client's bytes: the same HKDF labels, the same scrypt
// parameters, the same associated data and the same "nonce || ciphertext || tag"
// layout. Only the JSON around them is this port's own, because the native
// store keeps a row's fields in columns and not in one object.
//
// Nothing here touches the disk: these are pure functions, and the store is
// what decides what to seal.

import Foundation

/// The crypto of the app lock.
public enum DbCrypto {
    // MARK: - The PIN

    /// scrypt for a PIN: about 32 MiB and a fraction of a second on a phone
    /// (`PIN_KDF` in the web client). The server's counter is what stops
    /// guessing.
    public static let pinKdfN = 1 << 15
    public static let pinKdfR = 8
    public static let pinKdfP = 1
    public static let pinKdfKeyLength = 32

    /// XChaCha20's nonce: 24 bytes.
    public static let nonceLength = 24

    /// The slow hash of a PIN. Everything the PIN gives comes from this.
    ///
    /// The PIN is normalized (NFKC) first, as the web client does, so the same
    /// PIN typed on two systems is the same PIN. nil when the parameters are
    /// impossible (they are not, but the call does not know that).
    public static func pinStretch(pin: String, salt: Data) -> Data? {
        let normalized = pin.precomposedStringWithCompatibilityMapping
        return Scrypt.derive(password: Data(normalized.utf8), salt: salt,
                             N: pinKdfN, r: pinKdfR, p: pinKdfP, dkLen: pinKdfKeyLength)
    }

    /// What the inbox is shown instead of the PIN (base64url, 32 bytes).
    public static func pinProof(_ stretched: Data) -> String {
        Base64URL.encode(derive(stretched, label: "cha7-lock-proof"))
    }

    /// The key the DK is wrapped under for the PIN: the PIN's half and the
    /// inbox's half `s` together. nil when `s` is not 32 bytes.
    public static func pinWrapKey(_ stretched: Data, serverSecret s: Data) -> Data? {
        guard s.count == 32 else { return nil }
        let pinKey = derive(stretched, label: "cha7-lock-key")
        return derive(pinKey + s, label: "cha7-lock-wrap")
    }

    /// The key the DK is wrapped under for a passkey, from its PRF output.
    public static func bioWrapKey(prf: Data) -> Data? {
        guard prf.count >= 32 else { return nil }
        return derive(prf, label: "cha7-lock-bio")
    }

    /// What the device keeps to recognise the panic PIN without the network.
    public static func panicLocalHash(_ stretched: Data) -> Data {
        derive(stretched, label: "cha7-lock-panic-local")
    }

    /// HKDF-SHA256 with no salt, the label as the info, 32 bytes out.
    ///
    /// The web client's `derive`: `hkdf(sha256, ikm, undefined, info(label), 32)`.
    /// An empty salt and the RFC's salt of zeros are the same key here (HMAC
    /// pads both with zeros), so the two spellings agree.
    private static func derive(_ ikm: Data, label: String) -> Data {
        Kdf.hkdfSha256(ikm: ikm, info: Data(label.utf8), length: 32, salt: Data())
    }

    // MARK: - The database key

    /// A fresh database key: 32 random bytes.
    public static func newDbKey() -> Data { cha7RandomBytes(32) }

    /// Which of the two keys the DK is wrapped under.
    public enum WrapHow: String, Sendable, Equatable {
        case pin
        case bio
    }

    /// The associated data of a wrapped DK: what it is wrapped under, and for
    /// which lock.
    private static func wrapAD(_ how: WrapHow, _ lockId: String) -> Data {
        Data("cha7-lock-dk|\(how.rawValue)|\(lockId)".utf8)
    }

    /// The DK, wrapped. nil when the wrapping failed.
    public static func wrapDbKey(wrapKey: Data, how: WrapHow, lockId: String, dk: Data) -> Data? {
        seal(key: wrapKey, ad: wrapAD(how, lockId), plaintext: dk)
    }

    /// The DK, unwrapped: nil when it is not the right key (or not a DK at all).
    public static func unwrapDbKey(wrapKey: Data, how: WrapHow, lockId: String, wrapped: Data) -> Data? {
        guard let dk = open(key: wrapKey, ad: wrapAD(how, lockId), sealed: wrapped) else { return nil }
        return dk.count == 32 ? dk : nil
    }

    // MARK: - The rows

    /// Which store a row is in: the same four the web client seals.
    public enum RowStore: String, Sendable, Equatable {
        case kv
        case contacts
        case messages
        case media
    }

    /// The associated data of a sealed row: its store and its key there.
    ///
    /// The key's length is in UTF-16 units, as in JavaScript, so a row sealed
    /// here is sealed under the same bytes there.
    public static func rowAD(store: RowStore, key: String) -> Data {
        Data("cha7-db|\(store.rawValue)|\(key.utf16.count)|\(key)".utf8)
    }

    // MARK: - Sealing

    /// `nonce || ciphertext || tag`. nil when the key is not a key.
    public static func seal(key: Data, ad: Data, plaintext: Data) -> Data? {
        guard key.count == 32 else { return nil }
        let nonce = cha7RandomBytes(nonceLength)
        guard let body = try? XChaCha20Poly1305.seal(plaintext, key: key, nonce: nonce, ad: ad) else { return nil }
        return nonce + body
    }

    /// The plaintext: nil when the key is wrong or the bytes (or their place)
    /// were changed.
    public static func open(key: Data, ad: Data, sealed: Data) -> Data? {
        guard key.count == 32, sealed.count >= nonceLength + 16 else { return nil }
        let nonce = Data(sealed.prefix(nonceLength))
        let body = Data(sealed.dropFirst(nonceLength))
        return XChaCha20Poly1305.open(body, key: key, nonce: nonce, ad: ad)
    }

    // MARK: - JSON

    /// How a byte array travels through JSON: `{"$u8": base64url}`, the web
    /// client's own spelling (`BYTES` in `lockcrypto.ts`).
    public static let bytesKey = "$u8"

    /// The marker of a byte array.
    public static func bytesMarker(_ bytes: Data) -> JSONValue {
        .object([(key: bytesKey, value: .string(Base64URL.encode(bytes)))])
    }

    /// The bytes of a marker. nil when the value is not one.
    public static func bytes(from value: JSONValue) -> Data? {
        guard case .object(let pairs) = value, pairs.count == 1, pairs[0].key == bytesKey,
              let text = pairs[0].value.stringValue
        else { return nil }
        return Base64URL.decode(text)
    }

    /// JSON that keeps byte arrays: they are the `{"$u8": ...}` marker, so the
    /// bytes that go into a sealed row are the web client's bytes.
    public static func packJson(_ value: JSONValue) -> Data {
        Data(JSONValue.stringify(value).utf8)
    }

    /// The JSON back. nil when it is not JSON.
    public static func unpackJson(_ bytes: Data) -> JSONValue? {
        JSONValue.tryParse(bytes: [UInt8](bytes))
    }

    // MARK: - A sealed row

    /// A kv value, sealed: `{"$x": <the sealed bytes>}`.
    public static func sealValue(dk: Data, key: String, value: JSONValue) -> JSONValue? {
        guard let sealed = seal(key: dk, ad: rowAD(store: .kv, key: key), plaintext: packJson(value)) else { return nil }
        return .object([(key: "$x", value: bytesMarker(sealed))])
    }

    /// The value back. nil when the key is wrong.
    public static func openValue(dk: Data, key: String, sealed: JSONValue) -> JSONValue? {
        guard let bytes = bytes(from: sealed["$x"] ?? .null),
              let plain = open(key: dk, ad: rowAD(store: .kv, key: key), sealed: bytes)
        else { return nil }
        return unpackJson(plain)
    }

    /// A message, sealed.
    ///
    /// Plain: what the database orders and pages by (`peer`, `id`, `ts`),
    /// two flags its scans filter on (`out`, `status`) so that marking a long
    /// chat read does not open every row, and, on a disappearing message, when
    /// it goes (`exp`) and when its file was stored (`mts`). Everything else
    /// is in `x`.
    public static func sealMessage(dk: Data, message: JSONValue) -> JSONValue? {
        guard case .object(let pairs) = message,
              let peer = message["peer"]?.stringValue, let id = message["id"]?.stringValue
        else { return nil }
        let plain = ["peer", "id", "ts", "out", "status", "exp", "mts"]
        let rest = pairs.filter { !plain.contains($0.key) }
        guard let sealed = seal(key: dk, ad: rowAD(store: .messages, key: "\(peer)|\(id)"),
                                plaintext: packJson(.object(rest)))
        else { return nil }
        var head: [(key: String, value: JSONValue)] = []
        for name in ["peer", "id", "ts", "out", "status", "exp", "mts"] {
            if let value = message[name] { head.append((key: name, value: value)) }
        }
        head.append((key: "x", value: bytesMarker(sealed)))
        return .object(head)
    }

    /// The message back: what was sealed, and then the plain fields, which are
    /// the ones in use (they are what the indexes saw).
    public static func openMessage(dk: Data, sealed: JSONValue) -> JSONValue? {
        guard let peer = sealed["peer"]?.stringValue, let id = sealed["id"]?.stringValue,
              let bytes = bytes(from: sealed["x"] ?? .null),
              let plain = open(key: dk, ad: rowAD(store: .messages, key: "\(peer)|\(id)"), sealed: bytes),
              let rest = unpackJson(plain), case .object(let pairs) = rest
        else { return nil }
        var out = pairs
        for name in ["peer", "id", "ts", "out", "status", "exp", "mts"] {
            if let value = sealed[name] { out.append((key: name, value: value)) }
        }
        return .object(out)
    }

    /// A contact or group row, sealed: its key (an account key or a group id)
    /// stays in the clear, the rest goes into `x`.
    public static func sealContact(dk: Data, contact: JSONValue) -> JSONValue? {
        guard case .object(let pairs) = contact, let pub = contact["pub"]?.stringValue else { return nil }
        let rest = pairs.filter { $0.key != "pub" }
        guard let sealed = seal(key: dk, ad: rowAD(store: .contacts, key: pub),
                                plaintext: packJson(.object(rest)))
        else { return nil }
        return .object([(key: "pub", value: .string(pub)), (key: "x", value: bytesMarker(sealed))])
    }

    /// The contact back.
    public static func openContact(dk: Data, sealed: JSONValue) -> JSONValue? {
        guard let pub = sealed["pub"]?.stringValue,
              let bytes = bytes(from: sealed["x"] ?? .null),
              let plain = open(key: dk, ad: rowAD(store: .contacts, key: pub), sealed: bytes),
              let rest = unpackJson(plain), case .object(let pairs) = rest
        else { return nil }
        var out = pairs
        out.append((key: "pub", value: .string(pub)))
        return .object(out)
    }

    /// A stored file: its type (one short line) and its bytes, sealed together.
    public static func sealMedia(dk: Data, id: String, type: String, bytes: Data) -> Data? {
        var t = Array(type.utf8)
        if t.count > 255 { t = [] }        // never a real type: one length byte is enough
        var plain = Data([UInt8(t.count)])
        plain.append(contentsOf: t)
        plain.append(bytes)
        return seal(key: dk, ad: rowAD(store: .media, key: id), plaintext: plain)
    }

    /// The mark a sealed file on disk carries.
    ///
    /// The web keeps the files inside the database, where the row says what
    /// they are; here they are a file with a name, so the file itself has to
    /// say whether its bytes are sealed (and so that a file from before the
    /// sealing is still readable while the lock is off).
    public static let mediaFileMark = Data("cha7m1".utf8)

    /// A file, sealed: the mark, and the bytes under the database key.
    public static func sealMediaFile(dk: Data, id: String, bytes: Data) -> Data? {
        guard let sealed = sealMedia(dk: dk, id: id, type: "", bytes: bytes) else { return nil }
        return mediaFileMark + sealed
    }

    /// The bytes of a sealed file, or nil when the file is not sealed (or the
    /// key is not the one that sealed it).
    public static func openMediaFile(dk: Data, id: String, file: Data) -> Data? {
        guard file.count > mediaFileMark.count,
              file.prefix(mediaFileMark.count) == mediaFileMark else { return nil }
        let body = file.dropFirst(mediaFileMark.count)
        guard let out = openMedia(dk: dk, id: id, sealed: Data(body)) else { return nil }
        return out.bytes
    }

    /// Whether the bytes of a file are sealed.
    public static func mediaFileIsSealed(_ file: Data) -> Bool {
        file.count > mediaFileMark.count && file.prefix(mediaFileMark.count) == mediaFileMark
    }

    /// The file back: its type and its bytes.
    public static func openMedia(dk: Data, id: String, sealed: Data) -> (type: String, bytes: Data)? {
        guard let plain = open(key: dk, ad: rowAD(store: .media, key: id), sealed: sealed), !plain.isEmpty else { return nil }
        let start = plain.startIndex
        let n = Int(plain[start])
        guard plain.count >= 1 + n else { return nil }
        let typeEnd = plain.index(start, offsetBy: 1 + n)
        let type = String(decoding: plain[plain.index(start, offsetBy: 1)..<typeEnd], as: UTF8.self)
        return (type: type, bytes: Data(plain[typeEnd...]))
    }
}
