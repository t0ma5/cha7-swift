// Link cleaning: the trackers and the AMP wrappers that come off a link
// before it is sent.
//
// The port of `web/src/lib/text.ts`'s cleaning half (`cleanUrl` and
// `cleanLinks`). It matters for the wire: the web client cleans the text of a
// message BEFORE it seals it (`chats.svelte.ts`'s `send`), so the text that
// travels has no `?utm_source=…` on it. A native client that sends the text
// as typed sends something different — the same chat, with two different
// links in it.
//
// The rules, as the web client has them:
//
//   * Only parameters that ALWAYS track go: `fbclid`, `gclid`, `igshid`,
//     `utm_*`, `amp`, … The rest of a query is often the page itself
//     (`?v=` on YouTube, `?q=` in a search), so it stays.
//   * A few sites track with their own names: YouTube's `si`, Spotify's
//     `context`, X's `s` and `t`, Amazon's `ref` and `tag`. Those names go
//     on those sites only.
//   * Instagram and TikTok never need a query: the post is in the path and
//     every parameter is share tracking, so the whole query goes — which also
//     catches trackers nobody has heard of.
//   * A post of X or Threads is the same: the query goes. But a SEARCH on X
//     is the query, so only the post links lose it.
//   * An AMP wrapper (Google's `/amp/s/…`, the ampproject cache) is unwrapped
//     to the page behind it, and a path that ends in `/amp` loses it.
//
// Everything else in the message is left exactly as typed.
//
// The URL is parsed here, not with `URLComponents`, because JavaScript's `URL`
// is a different animal: it lowercases the host, resolves the dot segments of
// the path, and re-serializes the query with the form encoding (a space is a
// `+`, and almost everything else is a `%XX`). `URLComponents` percent-
// encodes the query its own way, and the two would disagree about the very
// links this is for.

import Foundation

/// The link cleaning of the web client (`text.ts`).
public enum LinkClean {
    // MARK: - The rules

    /// Parameters that only ever track (any site).
    static let trackers: Set<String> = [
        "fbclid", "gclid", "gclsrc", "gbraid", "wbraid", "dclid", "msclkid", "twclid", "ttclid",
        "li_fat_id", "yclid", "igshid", "igsh", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok",
        "oly_anon_id", "oly_enc_id", "vero_id", "ref_src", "ref_url", "amp", "amp_js_v", "amp_gsa",
        "usqp", "outputtype",
    ]

    /// Parameters that track on these sites only (elsewhere they may mean something).
    /// The host rule and the names it takes, one entry per site.
    static let siteTrackers: [(host: @Sendable (String) -> Bool, names: [String])] = [
        ({ endsWithHost($0, ["youtube.com", "youtu.be"]) }, ["si", "feature", "pp"]),
        ({ endsWithHost($0, ["spotify.com"]) }, ["si", "context"]),
        ({ endsWithHost($0, ["twitter.com", "x.com"]) }, ["s", "t"]),
        ({ isAmazonHost($0) }, ["tag", "ref", "ref_", "pf_rd_p", "pf_rd_r", "pd_rd_r", "pd_rd_w",
                               "pd_rd_wg", "psc", "linkcode", "th"]),
    ]

    /// Sites whose shared links never need a query.
    static func isQueryFree(_ host: String) -> Bool {
        endsWithHost(host, ["instagram.com", "tiktok.com"])
    }

    /// A post of X or Threads: the query goes, but a search's does not.
    static func isQueryFreePost(_ host: String, _ path: String) -> Bool {
        if endsWithHost(host, ["twitter.com", "x.com"]) {
            // /^\/[^/]+\/status\/\d+/
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 4, parts[0] == "", !parts[1].isEmpty else { return false }
            return parts[2] == "status" && !parts[3].isEmpty && parts[3].allSatisfy { $0.isNumber }
        }
        if endsWithHost(host, ["threads.com", "threads.net"]) {
            // /^\/@[^/]+\/post\//
            guard path.hasPrefix("/@") else { return false }
            let rest = path.dropFirst(2)
            guard let slash = rest.firstIndex(of: "/") else { return false }
            let user = rest[rest.startIndex..<slash]
            guard !user.isEmpty, !user.contains("/") else { return false }
            return rest[rest.index(after: slash)...].hasPrefix("post/")
        }
        return false
    }

    /// `/(^|\.)host$/`: the host ends with that name, at a dot or at the start.
    static func endsWithHost(_ host: String, _ names: [String]) -> Bool {
        for name in names {
            if host == name { return true }
            if host.hasSuffix("." + name) { return true }
        }
        return false
    }

    /// `/(^|\.)amazon\.(?:[a-z]{2,3}|(?:co|com)\.[a-z]{2})$/`: the host is
    /// Amazon's own (or one of its country's), at the start or after a dot.
    /// The rule is the web's regex, read as it is written — the hand-written
    /// version only understood `www.amazon.es` and not `amazon.es`.
    static func isAmazonHost(_ host: String) -> Bool {
        isCountrySiteHost(host, "amazon")
    }

    /// Sites with a domain per country (google.de, amazon.co.uk, google.com.br):
    /// the name, then one ending of the kinds countries use (`de`, `com`,
    /// `co.uk`, `com.br`) and nothing after it. So `google.scam.com` and
    /// `amazon.com.scam.net` are not Google or Amazon: only the real domain
    /// counts, never a look-alike that has the name in front of someone else's.
    ///
    /// `/(^|\.)site\.(?:[a-z]{2,3}|(?:co|com)\.[a-z]{2})$/`.
    static func isCountrySiteHost(_ host: String, _ site: String) -> Bool {
        let pattern = "(^|\\.)" + site + "\\.(?:[a-z]{2,3}|(?:co|com)\\.[a-z]{2})$"
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = host as NSString
        return re.firstMatch(in: host, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    // MARK: - The public rules

    /// `cleanUrl`: one link without trackers and AMP, or nil if nothing
    /// changes (the web client returns null and keeps the text as typed).
    public static func cleanUrl(_ href: String) -> String? {
        guard var url = WebURL(href) else { return nil }
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        var changed = false
        if let inner = unwrapAmp(url) {
            url = inner
            changed = true
        }
        let host = url.host
        let site = siteTrackers.filter { $0.host(host) }.flatMap { $0.names }
        let all = isQueryFree(host) || isQueryFreePost(host, url.path)
        for key in url.queryKeys() {
            let k = key.lowercased()
            if all || k.hasPrefix("utm_") || trackers.contains(k) || site.contains(k) {
                url.deleteQueryKey(key)
                changed = true
            }
        }
        // An AMP copy of a page at …/amp or …/amp/: the page itself.
        if url.path.count > 4, isAmpSuffix(url.path) {
            url.path = replaceAmpSuffix(url.path)
            changed = true
        }
        if !changed { return nil }
        var out = url.string()
        // No "?" left over, and no "/" added where the typed link had none.
        if url.query.isEmpty { out = out.replacingOccurrences(of: "?", with: "") }
        if url.path == "/", !hadPathAfterHost(href), url.query.isEmpty, url.fragment.isEmpty, out.hasSuffix("/") {
            out = String(out.dropLast())
        }
        return out
    }

    /// `cleanLinks`: the text with every link cleaned of trackers. The text
    /// around the links is untouched.
    public static func cleanLinks(_ text: String) -> String {
        var out = ""
        var changed = false
        for part in MessageText.parts(of: text) {
            guard let href = part.href else {
                out += part.text
                continue
            }
            guard let clean = cleanUrl(href) else {
                out += part.text
                continue
            }
            changed = true
            // A link typed without https:// stays without it.
            out += isAbsolute(part.text) ? clean : stripHTTPS(clean)
        }
        return changed ? out : text
    }

    /// `/^https?:\/\//i`.
    static func isAbsolute(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    /// The `https://` a bare address is opened with, taken off again.
    static func stripHTTPS(_ s: String) -> String {
        if s.lowercased().hasPrefix("https://") { return String(s.dropFirst(8)) }
        return s
    }

    /// `/^[a-z]+:\/\/[^/?#]+\//i`: did the typed link have a path after the host?
    static func hadPathAfterHost(_ href: String) -> Bool {
        guard let range = href.range(of: "://") else { return false }
        let rest = href[range.upperBound...]
        guard let slash = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) else { return false }
        return rest[slash] == "/"
    }

    /// `/\/amp\/?$/i`.
    static func isAmpSuffix(_ path: String) -> Bool {
        if path.lowercased().hasSuffix("/amp") { return true }
        if path.lowercased().hasSuffix("/amp/") { return true }
        return false
    }

    /// `pathname.replace(/\/amp\/?$/i, '/')`: the "/amp" (with its
    /// optional slash) goes, and a "/" takes its place.
    static func replaceAmpSuffix(_ path: String) -> String {
        var out = path
        if out.lowercased().hasSuffix("/amp/") { out = String(out.dropLast(5)) }
        else if out.lowercased().hasSuffix("/amp") { out = String(out.dropLast(4)) }
        return out + "/"
    }

    /// The page behind an AMP wrapper, or nil.
    static func unwrapAmp(_ u: WebURL) -> WebURL? {
        var rest: String?
        if isGoogleHost(u.host) {
            if u.path.hasPrefix("/amp/s/") {
                rest = String(u.path.dropFirst("/amp/s/".count))
            }
        } else if u.host.hasSuffix(".cdn.ampproject.org") {
            // /^\/[a-z]\/s\/(.+)$/
            let parts = u.path.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count >= 4, parts[0] == "", parts[1].count == 1,
               let first = parts[1].first, first.isLetter && first.isASCII && first.isLowercase,
               parts[2] == "s", !parts[3].isEmpty {
                rest = parts[3...].joined(separator: "/")
            }
        }
        guard let rest, !rest.isEmpty else { return nil }
        let search = u.query.isEmpty ? "" : "?\(u.query)"
        return WebURL("https://\(rest)\(search)\(u.fragment.isEmpty ? "" : "#\(u.fragment)")")
    }

    /// `/(^|\.)google\.(?:[a-z]{2,3}|(?:co|com)\.[a-z]{2})$/`.
    static func isGoogleHost(_ host: String) -> Bool {
        isCountrySiteHost(host, "google")
    }
}

// MARK: - The URL, as JavaScript's URL sees it

/// The parts of an http(s) URL, parsed the way JavaScript's `URL` parses it:
/// the host lowercased, the dot segments of the path resolved, the query
/// kept in the order it was written.
struct WebURL {
    var scheme: String
    var host: String
    var port: String?
    var path: String
    /// The query WITHOUT the `?` (the search parameters, decoded).
    var query: String
    /// The fragment WITHOUT the `#`.
    var fragment: String
    /// The query as pairs, in the order they were written.
    private var pairs: [(key: String, value: String)]

    /// nil: not an absolute URL (JavaScript's `new URL` throws).
    init?(_ raw: String) {
        // The scheme: a letter, then letters, digits, `+`, `-` or `.`.
        let chars = Array(raw)
        guard let first = chars.first, first.isLetter, first.isASCII else { return nil }
        var at = 1
        while at < chars.count {
            let c = chars[at]
            let ok = (c.isLetter && c.isASCII) || c.isNumber || c == "+" || c == "-" || c == "."
            if !ok { break }
            at += 1
        }
        guard at < chars.count, chars[at] == ":" else { return nil }
        self.scheme = String(chars[0..<at]).lowercased()
        at += 1
        var rest = String(chars[at...])
        // The "//" of an authority URL.
        if rest.hasPrefix("//") { rest = String(rest.dropFirst(2)) }
        // The authority: up to the first `/`, `?` or `#`.
        var authority = rest
        var tail = ""
        if let cut = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            authority = String(rest[rest.startIndex..<cut])
            tail = String(rest[cut...])
        }
        rest = tail
        // The userinfo is not the host.
        var hostPart = authority
        if let at = hostPart.lastIndex(of: "@") { hostPart = String(hostPart[hostPart.index(after: at)...]) }
        var port: String?
        if let colon = hostPart.firstIndex(of: ":") {
            port = String(hostPart[hostPart.index(after: colon)...])
            hostPart = String(hostPart[hostPart.startIndex..<colon])
        }
        self.host = hostPart.lowercased()
        self.port = port
        // The path, the query and the fragment.
        var path = ""
        var query = ""
        var fragment = ""
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = String(rest[rest.startIndex..<hash])
        }
        if let mark = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: mark)...])
            rest = String(rest[rest.startIndex..<mark])
        }
        path = rest.isEmpty ? "/" : rest
        self.path = WebURL.resolveDotSegments(path)
        self.fragment = fragment
        // The query's pairs: `a=1&b=2`, each key and value decoded.
        self.pairs = query.isEmpty ? [] : WebURL.decodeQuery(query)
        self.query = query
    }

    /// The path's dot segments resolved (`/a/../b` is `/b`), the way the URL
    /// parser does it.
    static func resolveDotSegments(_ path: String) -> String {
        guard path.contains(".") else { return path }
        let absolute = path.hasPrefix("/")
        var out: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            switch part {
            case ".":
                continue
            case "..":
                if !out.isEmpty && out.last != ".." { out.removeLast() } else if !absolute { out.append("..") }
            default:
                out.append(String(part))
            }
        }
        var joined = out.joined(separator: "/")
        if absolute && !joined.hasPrefix("/") { joined = "/" + joined }
        if path.hasSuffix("/") && !joined.hasSuffix("/") { joined += "/" }
        return joined
    }

    /// The query's pairs, decoded (`%20` and `+` are a space).
    static func decodeQuery(_ query: String) -> [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        for piece in query.split(separator: "&", omittingEmptySubsequences: true) {
            let s = String(piece)
            if let eq = s.firstIndex(of: "=") {
                out.append((decode(s[s.startIndex..<eq]), decode(s[s.index(after: eq)...])))
            } else {
                out.append((decode(s), ""))
            }
        }
        return out
    }

    /// One query piece, decoded: `%XX` and `+`.
    static func decode(_ s: Substring) -> String {
        decode(String(s))
    }

    static func decode(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var it = s.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar?
        while let c = pending ?? it.next() {
            pending = nil
            if c == "%" {
                var hex = ""
                for _ in 0..<2 {
                    if let h = it.next() { hex.unicodeScalars.append(h) } else { break }
                }
                if hex.count == 2, let v = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(v) {
                    out.append(scalar)
                } else {
                    out.append("%")
                    out.append(contentsOf: hex.unicodeScalars)
                }
            } else if c == "+" {
                out.append(" ")
            } else {
                out.append(c)
            }
        }
        return String(out)
    }

    /// The form encoding of a query (`URLSearchParams`): a space is a `+`,
    /// and everything but the alphanumerics and `*-._` is a `%XX`.
    static func formEncode(_ s: String) -> String {
        var out = ""
        for byte in Array(s.utf8) {
            switch byte {
            case 0x20: out += "+"
            case 0x2A, 0x2D, 0x2E, 0x5F: out.append(Character(Unicode.Scalar(byte)))
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: out.append(Character(Unicode.Scalar(byte)))
            default: out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// The keys of the query, in the order they were written.
    func queryKeys() -> [String] { pairs.map { $0.key } }

    /// A key goes: every pair with it goes.
    mutating func deleteQueryKey(_ key: String) {
        pairs.removeAll { $0.key == key }
        query = pairs.map { "\(WebURL.formEncode($0.key))=\(WebURL.formEncode($0.value))" }.joined(separator: "&")
    }

    /// The URL as it is written back.
    func string() -> String {
        var out = "\(scheme)://"
        out += host
        if let port, !port.isEmpty { out += ":\(port)" }
        out += path
        if !query.isEmpty { out += "?\(query)" }
        if !fragment.isEmpty { out += "#\(fragment)" }
        return out
    }
}
