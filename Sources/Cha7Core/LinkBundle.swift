// The device link: another device of the same account.
//
// The other device makes a link (a URL with an id and a secret) and shows a
// code next to it. This device pastes the link, types the code, and the
// account — its seed, its name, its rotating keys — comes over, encrypted.
//
// The bundle's key is scrypt of the link's secret and the code, so a link
// that leaks (a screenshot, a search engine) opens nothing on its own: both
// halves are needed. The bundle itself is XChaCha20-Poly1305 with the link's
// id as the associated data, and it is gzipped JSON.
//
// This is the port of the web client's `link.ts` (fetchLink) and of the
// bundle's shape.

import Foundation

/// What a device link carries: the other device's account.
public struct LinkBundle: Sendable, Equatable {
    /// The seed: thirty-two bytes, and the whole account.
    public var seed: Data
    /// The name other people see.
    public var name: String
    /// The membership certificate (the registry issued it at the join).
    public var cert: String
    /// Whether this account is the admin's.
    public var admin: Bool
    /// When the account was made, in ms.
    public var created: Double?
    /// The chain of rotating keys: the oldest kept epoch and its key. A
    /// device without it cannot read or rotate anything.
    public var chain: Chain
    /// The contacts, as the rows they are (the web client's own JSON).
    public var contacts: [JSONValue]
    /// The messages, as the rows they are.
    public var messages: [JSONValue]
}

public enum DeviceLink {
    /// The version of the bundle this port understands. The web client's
    /// v2 carries the chain of rotating keys; v1 is refused there too.
    public static let bundleVersion = 2

    /// The code as it is typed: eight characters of Crockford base32 (no I,
    /// L, O or U), which the reader normalizes (the shared's
    /// `normalizeLinkCode`).
    public static func normalizeCode(_ raw: String) -> String {
        var s = raw.uppercased()
        s = s.replacingOccurrences(of: "O", with: "0")
        s = s.replacingOccurrences(of: "I", with: "1")
        s = s.replacingOccurrences(of: "L", with: "1")
        s = s.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        s = s.replacingOccurrences(of: "U", with: "V")
        return s
    }

    /// The bundle's key: scrypt of the secret and the code.
    ///
    /// The parameters are the link's own: N = 2^17, r = 8, p = 1 — the same
    /// work the web client does (its commit a56a896 raised it from 2^15 to
    /// 2^17): about 128 MiB and a second or so, once per link on each of the
    /// two devices.
    public static func key(id: String, secret: String, code: String) -> Data? {
        let clean = normalizeCode(code)
        guard clean.count == 8 else { return nil }
        // The secret is the link's own: 43 characters of base64url (32
        // bytes). It is used as TEXT in the password, not as bytes.
        guard secret.count == 43 else { return nil }
        let password = Data("\(secret):\(clean)".utf8)
        let salt = Data("cha7-link:\(id)".utf8)
        return Scrypt.derive(password: password, salt: salt, N: 1 << 17, r: 8, p: 1, dkLen: 32)
    }

    /// The bundle, opened: the download (the parts, together) and the code.
    ///
    /// nil when the code is wrong (the bundle does not open), when the bundle
    /// is damaged, or when it is a version this port does not know.
    public static func open(id: String, secret: String, code: String, download: Data) -> LinkBundle? {
        guard let key = key(id: id, secret: secret, code: code) else { return nil }
        // The first 24 bytes are the nonce; the rest is the ciphertext.
        guard download.count > 24 + 16 else { return nil }
        let nonce = download.prefix(24)
        let ciphertext = download.dropFirst(24)
        let ad = Canonical.bytes(context: Ctx.linkAead, fields: [id])
        guard let plain = XChaCha20Poly1305.open(Data(ciphertext), key: key,
                                                 nonce: Data(nonce), ad: ad) else { return nil }
        // Gzipped (the browser's CompressionStream) or plain JSON (a browser
        // without it).
        let json: Data
        if plain.count >= 2, plain[plain.startIndex] == 0x1f, plain[plain.startIndex + 1] == 0x8b {
            guard let unzipped = Gzip.inflate(plain) else { return nil }
            json = unzipped
        } else {
            json = plain
        }
        return parse(json)
    }

    /// The bundle's JSON, read.
    public static func parse(_ json: Data) -> LinkBundle? {
        guard let value = JSONValue.tryParse(String(decoding: json, as: UTF8.self)) else { return nil }
        guard let v = value["v"]?.intValue, v == bundleVersion else { return nil }
        guard let identity = value["identity"], let seedText = identity["seed"]?.stringValue,
              let seed = Base64URL.decode(seedText), seed.count == 32 else { return nil }
        guard let name = identity["name"]?.stringValue else { return nil }
        guard let fs = value["fs"], let epoch = fs["e"]?.intValue, let epochInt = Int(exactly: epoch),
              let ckText = fs["ck"]?.stringValue, let chainKey = Base64URL.decode(ckText),
              chainKey.count == 32 else { return nil }
        let chain = Chain(epoch: epochInt, chainKey: chainKey)
        return LinkBundle(seed: seed,
                          name: name,
                          cert: identity["cert"]?.stringValue ?? "",
                          admin: identity["admin"]?.boolValue ?? false,
                          created: identity["created"]?.numberValue,
                          chain: chain,
                          contacts: value["contacts"]?.arrayValue ?? [],
                          messages: value["messages"]?.arrayValue ?? [])
    }
}
