// The link that carries a contact.
//
// It is the fragment of a URL (`https://host/#c=<pub>.<name>`), and it is how
// two people find each other: one shares their own, the other pastes it. The
// format is the web client's (`shared/src/membership.ts`), to the letter —
// the same link pasted in the web client and in this app has to name the same
// inbox.
//
// A contact link is `#c=<pub>.<b64url(name)>`: the key, a dot, and the name
// in base64url so that a name with any character in it survives the trip.
// The name is untrusted (it is cleaned before it is shown), and the key is
// canonicalised: a hand-edited link still names the real inbox, because
// base64url has more than one spelling for the same bytes and only one of
// them is the inbox's.

import Foundation

/// What a link carries.
public enum Fragment: Sendable, Equatable {
    /// Somebody's contact: their key and the name they gave.
    case contact(pub: String, name: String)
    /// An invitation: the token, and the inviter's contact (every invite link
    /// carries it).
    case invite(token: String, inviterPub: String, inviterName: String)
    /// A device link: the id of the link and the key it carries.
    case link(id: String, key: String)
    /// The bootstrap secret of an administrator.
    case bootstrap(secret: String)
}

/// The links, parsed (`parseFragment`, `shared/src/membership.ts`).
public enum ContactLink {
    /// 22 characters of base64url: the invite token.
    static let tokenChars = 22
    /// The bootstrap secret: 22 to 128 characters of base64url.
    static let bootstrapRange = 22...128

    /// The link of a contact, to share: `c=<pub>.<b64url(name)>`.
    public static func contactFragment(pub: String, name: String) -> String {
        "c=\(pub).\(Base64URL.encode(Data(Names.cleanName(name).utf8)))"
    }

    /// The link of an invitation, to share: the token and the inviter's
    /// contact.
    public static func inviteFragment(token: String, pub: String, name: String) -> String {
        "invite=\(token)&\(contactFragment(pub: pub, name: name))"
    }

    /// The link that was pasted, read.
    ///
    /// It accepts what the web client accepts: a whole URL (only its fragment
    /// matters), the fragment alone, or a bare key.
    public static func parse(_ pasted: String) -> Fragment? {
        let s = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare key: what someone typed instead of the link.
        if FieldPattern.isPubkey(s) { return .contact(pub: s, name: "") }
        // The fragment of a URL, or the fragment itself.
        let hash: String
        if let hashAt = s.range(of: "#") {
            hash = String(s[hashAt.upperBound...])
        } else if s.contains("=") {
            hash = s
        } else {
            return nil
        }
        return parseFragment(hash)
    }

    /// The fragment itself (`parseFragment`).
    public static func parseFragment(_ fragment: String) -> Fragment? {
        let h = fragment.hasPrefix("#") ? String(fragment.dropFirst()) : fragment
        guard let eq = h.firstIndex(of: "=") else { return nil }
        let key = String(h[h.startIndex..<eq])
        let value = String(h[h.index(after: eq)...])
        if key == "invite" {
            let amp = value.firstIndex(of: "&")
            let token = amp.map { String(value[value.startIndex..<$0]) } ?? value
            guard isBase64URL(token, length: tokenChars) else { return nil }
            // The inviter's contact is part of every invite link.
            guard let amp, case .contact(let pub, let name)? = parseFragment(String(value[value.index(after: amp)...]))
            else { return nil }
            return .invite(token: token, inviterPub: pub, inviterName: name)
        }
        if key == "admin", isBase64URL(value, range: bootstrapRange) {
            return .bootstrap(secret: value)
        }
        if key == "link" {
            // 22 characters of id, a dot, 43 of key.
            guard let dot = value.firstIndex(of: ".") else { return nil }
            let id = String(value[value.startIndex..<dot])
            let key = String(value[value.index(after: dot)...])
            guard isBase64URL(id, length: 22), isBase64URL(key, length: 43) else { return nil }
            return .link(id: id, key: key)
        }
        if key == "c" {
            guard let dot = value.firstIndex(of: ".") else {
                // No name: the key alone.
                guard let pub = canonicalPub(value) else { return nil }
                return .contact(pub: pub, name: "")
            }
            let raw = String(value[value.startIndex..<dot])
            guard let pub = canonicalPub(raw) else { return nil }
            // The name: base64url of UTF-8, and no longer than the name cap
            // (four bytes per character at worst).
            guard let bytes = Base64URL.decode(String(value[value.index(after: dot)...])) else { return nil }
            guard bytes.count <= 4 * Cha7Protocol.maxNameChars else { return nil }
            guard let text = String(data: bytes, encoding: .utf8) else { return nil }
            return .contact(pub: pub, name: Names.cleanName(text))
        }
        return nil
    }

    /// The key of a contact, out of any text that holds a link.
    ///
    /// A note of a contact of this Mac may hold the link that was pasted
    /// there; this finds the key inside it (and nothing else: the key is 43
    /// characters of base64url).
    public static func key(in text: String) -> String? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "," || $0 == ";" })
        for word in words {
            // The link, whole or with the `c=` in front of it.
            var candidate = String(word)
            if let at = candidate.range(of: "c=") {
                candidate = String(candidate[candidate.index(after: at.lowerBound)...])
            }
            if candidate.hasPrefix("#") { candidate.removeFirst() }
            // The key may be followed by the name (a dot and base64url).
            if let dot = candidate.firstIndex(of: ".") {
                candidate = String(candidate[candidate.startIndex..<dot])
            }
            if let pub = canonicalPub(candidate) { return pub }
        }
        return nil
    }

    /// The canonical spelling of a key: the only one that names an inbox.
    private static func canonicalPub(_ raw: String) -> String? {
        guard raw.count == 43, raw.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return Base64URL.canonical(raw, bytes: 32)
    }

    /// A string of base64url characters of a given length (or of a range).
    private static func isBase64URL(_ s: String, length: Int) -> Bool {
        isBase64URL(s, range: length...length)
    }

    private static func isBase64URL(_ s: String, range: ClosedRange<Int>) -> Bool {
        guard range.contains(s.count) else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}
