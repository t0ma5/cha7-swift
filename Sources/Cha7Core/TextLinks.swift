// How a link is drawn: the short address, the long one cut in the middle,
// and the label of a well-known site.
//
// The port of the shown half of `web/src/lib/text.ts`: `shortLink`,
// `cutLink`, `siteLabel` and `shownLink`. The web client is the
// authority: these four functions decide what the reader sees of a link, and
// a native client that shows it differently shows a different chat.
//
// Nothing here touches the address that is opened: these functions only
// change what is DRAWN. The message keeps the whole address, and the link
// opens the whole address.
//
// The rules are strict, and for a reason: a label HIDES the address, so the
// host must be exactly the site own (never "ends with" or "contains":
// `evil-x.com` and `x.com.example` are not X), and a name taken from the
// path must be plain letters, digits, `.`, `_`, `-` (so an address
// cannot put words of its own into a label). Anything else gets no label and
// is shown as its address.
//
// The URL is parsed here, and not with `WebURL` (in `LinkClean.swift`):
// that one exists to re-write a link, and this one has to know about the
// userinfo and the port to REJECT an address (`https://x.com@evil.example/`
// is not X). `URLComponents` would do half of it, but it decodes the query
// in its own way and does not tell a default port (`:443`) from a real
// one, and both matter here.
//
// Every length and offset is in UTF-16 code units, because that is what
// JavaScript's `.length` and `.slice()` count: `NSString`/`NSRange`
// and ICU count the same thing. Swift's `count` counts grapheme clusters
// and would not: an emoji is one `Character`, one grapheme, and two units
// in this comparison — and a link cut in the middle must not split it.

import Foundation

/// How a link is shown (the web client's `text.ts`).
public enum TextLinks {
    /// A shown link longer than this is cut in the middle (`cutLink`).
    public static let linkMax = 48
    /// How much of a long last part (a path segment, a query) is kept at the end.
    static let linkTail = 16
    /// A first path segment longer than this is not kept at the start.
    static let linkSeg = 24

    // MARK: - The short address

    /// `shortLink`: how a link is shown: without `https://`, `http://`
    /// and `www.`, and without a lone `/` at the end, as browsers'
    /// address bars show it (`https://www.tiktok.com/@x` reads
    /// `tiktok.com/@x`).
    ///
    /// Only what is drawn: the message keeps the full address and the link
    /// opens it (taking these off the address itself could break it: a bare
    /// address opens as https://, `www.` and the bare domain can be
    /// different sites, and a bare address with an uncommon ending is not a
    /// link at all). `www.` stays when nothing with a dot would be left
    /// after it.
    public static func shortLink(_ text: String) -> String {
        var s = text.trimmed
        // The scheme goes.
        let lower = s.lowercased()
        if lower.hasPrefix("https://") { s = String(s.dropFirst(8)) }
        else if lower.hasPrefix("http://") { s = String(s.dropFirst(7)) }
        // The "www." goes only when something with a dot is left after it.
        if s.lowercased().hasPrefix("www.") {
            let rest = s.dropFirst(4)
            if let dot = rest.firstIndex(of: ".") {
                let head = rest[rest.startIndex..<dot]
                if !head.contains("/") && !head.contains("?") && !head.contains("#") {
                    s = String(s.dropFirst(4))
                }
            }
        }
        // A lone end slash goes; a path keeps its own.
        if s.hasSuffix("/") {
            let head = s.dropLast()
            if !head.isEmpty && !head.contains("/") && !head.contains("?") && !head.contains("#") {
                s = String(head)
            }
        }
        // Nothing left: the text as it was.
        return s.isEmpty ? text : s
    }

    // MARK: - The long address, cut in the middle

    /// `cutLink`: a long shown link (after `shortLink`) as start … end:
    /// the host and the first path segment, `…`, and the last path segment
    /// (or the end of the query), so
    /// `example.com/very/long/path/to/article-name` reads
    /// `example.com/very/…/article-name`. The host is never cut: it says
    /// where the link goes. A link that is short enough, or has nothing to
    /// leave out, is returned as it is.
    ///
    /// Only what is drawn: the link opens the whole address.
    public static func cutLink(_ shown: String, max: Int = linkMax) -> String {
        let text = shown.trimmed
        let units = Array(text.utf16)
        let length = units.count
        if length <= max { return text }

        // The first "/", "?" or "#" at or after `from` (the length if none).
        func firstOf(_ from: Int, _ codes: [UInt16]) -> Int {
            var i = Swift.max(0, from)
            while i < length {
                if codes.contains(units[i]) { return i }
                i += 1
            }
            return length
        }
        let slash: UInt16 = 47, question: UInt16 = 63, hash: UInt16 = 35
        let hostEnd = firstOf(0, [slash, question, hash])
        // The start: the host, and the first path segment when it is short.
        var head = hostEnd
        if hostEnd < length && units[hostEnd] == slash {
            let segEnd = firstOf(hostEnd + 1, [slash, question, hash])
            if segEnd > hostEnd + 1 && segEnd - hostEnd - 1 <= linkSeg { head = segEnd }
        }
        // The end: the last path segment, or the last characters of a query,
        // a hash or a very long segment.
        let q = firstOf(hostEnd, [question, hash])
        var tail: Int
        if q < length {
            tail = length - linkTail
        } else {
            // The last "/" of the path (the one before the last segment).
            var found = -1
            var i = length - 2
            if i < 0 { i = 0 }
            while i >= 0 {
                if units[i] == slash { found = i; break }
                i -= 1
            }
            tail = found
            if tail < hostEnd || length - tail > linkSeg + 1 { tail = length - linkTail }
        }
        // Not between the two halves of one character (an emoji in a path).
        if tail >= 0 && tail < length {
            let c = units[tail]
            if c >= 0xDC00 && c <= 0xDFFF { tail += 1 }
        }
        // The "/", "?" or "#" after the start stays, so it reads
        // `host/first/…/last`.
        if head < length && (units[head] == slash || units[head] == question || units[head] == hash) {
            head += 1
        }
        // Nothing to leave out: the link as it is.
        if tail <= head { return text }
        let out = String(decoding: units[0..<head], as: UTF16.self)
            + "…"
            + String(decoding: units[tail...], as: UTF16.self)
        return out.utf16.count < length ? out : text
    }

    // MARK: - The label of a well-known site

    /// `siteLabel`: a short label for a link to a well-known site
    /// (`YouTube · video`, `X · @user`, `GitHub · owner/repo #12`), or
    /// nil when the address is not one this knows for sure.
    ///
    /// Made from the address alone: nothing is fetched. Only what is drawn:
    /// the link opens the address.
    public static func siteLabel(_ href: String) -> String? {
        guard let u = SiteURL(href) else { return nil }
        let seg = u.segments
        let n = seg.count
        let a: String? = n > 0 ? seg[0] : nil
        let b: String? = n > 1 ? seg[1] : nil
        let c: String? = n > 2 ? seg[2] : nil
        let d: String? = n > 3 ? seg[3] : nil

        switch u.host {
        case "youtu.be":
            return n == 1 && name(a) != nil ? "YouTube · video" : nil
        case "youtube.com", "m.youtube.com":
            if a == "watch" && n == 1 && !u.value("v").isEmpty { return "YouTube · video" }
            if a == "shorts" && n == 2 && name(b) != nil { return "YouTube · short" }
            if a == "live" && n == 2 && name(b) != nil { return "YouTube · live" }
            if a == "playlist" && n == 1 && !u.value("list").isEmpty { return "YouTube · playlist" }
            // The channel, and its tab (`/@name/videos` is the same channel).
            guard let who = atName(a) else { return nil }
            return n <= 2 ? "YouTube · @\(who)" : nil
        case "x.com", "twitter.com", "mobile.x.com", "mobile.twitter.com":
            guard let an = a, xName(an) != nil, !xPages.contains(an.lowercased()) else { return nil }
            return n == 1 || (b == "status" && isNum(c)) ? "X · @\(an)" : nil
        case "tiktok.com", "m.tiktok.com":
            if a == "t" && n == 2 && name(b) != nil { return "TikTok" }
            guard let who = atName(a) else { return nil }
            let isPost = n == 3 && (b == "video" || b == "photo") && isNum(c)
            return n == 1 || isPost ? "TikTok · @\(who)" : nil
        case "vm.tiktok.com", "vt.tiktok.com":
            return n == 1 && name(a) != nil ? "TikTok" : nil
        case "instagram.com":
            if let kind = instagramKind(a) {
                return n == 2 && name(b) != nil ? "Instagram · \(kind)" : nil
            }
            guard let an = a, name(an) != nil, !igPages.contains(an.lowercased()) else { return nil }
            if n == 1 { return "Instagram · @\(an)" }
            guard let kind = instagramKind(b), name(c) != nil else { return nil }
            return n == 3 ? "Instagram · \(kind)" : nil
        case "threads.com", "threads.net":
            guard let who = atName(a) else { return nil }
            let isPost = n == 3 && b == "post" && name(c) != nil
            return n == 1 || isPost ? "Threads · @\(who)" : nil
        case "open.spotify.com":
            // open.spotify.com/intl-es/track/…: the language is not part of
            // the page.
            var s = seg
            if let first = a, first.range(of: "^intl-[a-z]{2}$", options: .regularExpression) != nil {
                s = Array(seg.dropFirst())
            }
            guard s.count == 2, spotifyKinds.contains(s[0]), name(s[1]) != nil else { return nil }
            return "Spotify · \(s[0])"
        case "github.com":
            guard let an = a, githubUser(an) != nil, !ghPages.contains(an.lowercased()) else { return nil }
            guard let bn = b, githubRepo(bn) != nil else { return nil }
            if n == 2 { return "GitHub · \(an)/\(bn)" }
            // A file, a branch, a commit: no label, the address says which.
            guard n == 4, let cn = c, cn == "issues" || cn == "pull" || cn == "discussions",
                  let dn = d, isDigits(dn, 1...9) else { return nil }
            return "GitHub · \(an)/\(bn) #\(dn)"
        case "google.com":
            return a == "maps" ? "Maps" : nil
        case "goo.gl":
            return a == "maps" && n == 2 && name(b) != nil ? "Maps" : nil
        case "maps.google.com", "maps.apple.com", "maps.app.goo.gl":
            return "Maps"
        case "reddit.com", "old.reddit.com", "new.reddit.com":
            if a == "r", let bn = b, redditSub(bn) != nil { return "Reddit · r/\(bn)" }
            if (a == "user" || a == "u"), let bn = b, redditUser(bn) != nil { return "Reddit · u/\(bn)" }
            return nil
        default:
            return nil
        }
    }

    // MARK: - Both

    /// `shownLink`: how a link whose text is its own address is drawn: the
    /// site label when the site is a known one, else the address short
    /// (`shortLink`) and, when it is long, cut in the middle (`cutLink`).
    public static func shownLink(_ text: String, href: String) -> String {
        siteLabel(href) ?? cutLink(shortLink(text))
    }

    /// `shortLinks`: one plain line (a reply quote, the chat list) with its
    /// links drawn as in a bubble (`shownLink`).
    ///
    /// `cut`: the line may have been cut short; a link that runs to its end
    /// may then be half an address, so it gets no site label, only the short
    /// form. Only what is drawn: the stored line stays whole.
    public static func shortLinks(_ line: String, cut: Bool = false) -> String {
        guard line.contains(".") else { return line }
        let parts = MessageText.parts(of: line)
        var out = ""
        for (i, part) in parts.enumerated() {
            guard let href = part.href else {
                out += part.text
                continue
            }
            // A link in the middle of the line is drawn as in a bubble.
            if i < parts.count - 1 || (!cut && !part.text.hasSuffix("…")) {
                out += shownLink(part.text, href: href)
            } else {
                // A link that runs to the end of a line that may have been
                // cut: no label, only the short form, and the ellipsis.
                let dots = part.text.hasSuffix("…") ? "…" : ""
                let body = dots.isEmpty ? part.text : String(part.text.dropLast())
                out += cutLink(shortLink(body)) + dots
            }
        }
        return out
    }

    // MARK: - The names a path may bring into a label

    /// `/^[A-Za-z0-9._-]{1,30}$/`: the name a label may show.
    static func name(_ s: String?) -> String? {
        guard let s, !s.isEmpty, s.utf16.count <= 30 else { return nil }
        for unit in s.utf16 {
            let ok = (unit >= 48 && unit <= 57)      // 0-9
                || (unit >= 65 && unit <= 90)          // A-Z
                || (unit >= 97 && unit <= 122)         // a-z
                || unit == 46 || unit == 95 || unit == 45   // . _ -
            if !ok { return nil }
        }
        return s
    }

    /// `@name` in a path, as the name.
    static func atName(_ s: String?) -> String? {
        guard let s, s.hasPrefix("@") else { return nil }
        return name(String(s.dropFirst()))
    }

    /// `/^[0-9]{1,25}$/`: a number of a post.
    static func isNum(_ s: String?) -> Bool {
        guard let s else { return false }
        return isDigits(s, 1...25)
    }

    /// A number of a certain length.
    static func isDigits(_ s: String, _ range: ClosedRange<Int>) -> Bool {
        let units = Array(s.utf16)
        guard range.contains(units.count) else { return false }
        for unit in units where !(unit >= 48 && unit <= 57) { return false }
        return true
    }

    /// `/^[A-Za-z0-9_]{1,15}$/`: a name of X.
    static func xName(_ s: String) -> String? {
        let units = Array(s.utf16)
        guard (1...15).contains(units.count) else { return nil }
        for unit in units {
            let ok = (unit >= 48 && unit <= 57)
                || (unit >= 65 && unit <= 90)
                || (unit >= 97 && unit <= 122)
                || unit == 95
            if !ok { return nil }
        }
        return s
    }

    /// `/^[A-Za-z0-9-]{1,39}$/`: the owner of a repository.
    static func githubUser(_ s: String) -> String? {
        let units = Array(s.utf16)
        guard (1...39).contains(units.count) else { return nil }
        for unit in units {
            let ok = (unit >= 48 && unit <= 57)
                || (unit >= 65 && unit <= 90)
                || (unit >= 97 && unit <= 122)
                || unit == 45
            if !ok { return nil }
        }
        return s
    }

    /// `/^[A-Za-z0-9._-]{1,40}$/` and not only dots: the name of a
    /// repository.
    static func githubRepo(_ s: String) -> String? {
        guard let s = name(s), s.utf16.count <= 40 else { return nil }
        // `/^\.+$/`: dots and nothing else.
        if s.allSatisfy({ $0 == "." }) { return nil }
        return s
    }

    /// `/^[A-Za-z0-9_]{2,21}$/`: the name of a subreddit.
    static func redditSub(_ s: String) -> String? {
        let units = Array(s.utf16)
        guard (2...21).contains(units.count) else { return nil }
        for unit in units {
            let ok = (unit >= 48 && unit <= 57)
                || (unit >= 65 && unit <= 90)
                || (unit >= 97 && unit <= 122)
                || unit == 95
            if !ok { return nil }
        }
        return s
    }

    /// `/^[A-Za-z0-9_-]{3,20}$/`: the name of a Reddit user.
    static func redditUser(_ s: String) -> String? {
        let units = Array(s.utf16)
        guard (3...20).contains(units.count) else { return nil }
        for unit in units {
            let ok = (unit >= 48 && unit <= 57)
                || (unit >= 65 && unit <= 90)
                || (unit >= 97 && unit <= 122)
                || unit == 95 || unit == 45
            if !ok { return nil }
        }
        return s
    }

    /// The kind of an Instagram post: a reel or a post.
    static func instagramKind(_ s: String?) -> String? {
        switch s {
        case "reel", "reels": return "reel"
        case "p": return "post"
        default: return nil
        }
    }

    /// First path segments that are pages of the site, not people.
    static let xPages: Set<String> = [
        "home", "explore", "search", "notifications", "messages", "settings", "i", "login", "logout",
        "signup", "compose", "hashtag", "intent", "share", "tos", "privacy", "about", "jobs",
        "download", "account", "help", "bookmarks", "lists", "communities", "premium", "verified",
    ]

    /// The same, for Instagram.
    static let igPages: Set<String> = [
        "explore", "accounts", "direct", "reels", "reel", "p", "tv", "stories", "about", "developer",
        "legal", "privacy", "terms", "api", "web", "graphql", "challenge", "emails", "press",
        "download", "directory", "login", "session", "oauth",
    ]

    /// The same, for GitHub.
    static let ghPages: Set<String> = [
        "settings", "orgs", "organizations", "features", "pricing", "login", "logout", "join", "signup",
        "explore", "topics", "marketplace", "notifications", "sponsors", "about", "search",
        "collections", "trending", "issues", "pulls", "new", "apps", "enterprise", "security", "site",
        "contact", "readme", "codespaces", "account", "sessions", "users", "discussions", "dashboard",
        "events", "stars", "watching", "team", "solutions", "resources", "copilot", "mobile",
        "customer-stories",
    ]

    /// The kinds of page Spotify has.
    static let spotifyKinds: Set<String> = ["track", "album", "playlist", "episode", "artist", "show"]
}

// MARK: - The URL, as far as a label needs it

/// The parts of an http(s) URL a label is made of: the host (without the
/// `www.`), the path segments, and the query pairs.
///
/// nil when the address is not an http(s) URL, or when it has a userinfo or
/// a port: `https://x.com@evil.example/` is not X.
struct SiteURL {
    /// The host, lowercased, without the leading `www.`.
    let host: String
    /// The path segments, the empty ones left out (`/a/b/` is `a` and
    /// `b`).
    let segments: [String]
    /// The query pairs, in the order they were written, decoded.
    let pairs: [(key: String, value: String)]

    init?(_ raw: String) {
        let text = raw.trimmed
        // The scheme: a letter, then letters, digits, `+`, `-` or `.`.
        guard let schemeRange = text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) else {
            return nil
        }
        let scheme = String(text[schemeRange].dropLast()).lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        var rest = String(text[schemeRange.upperBound...])
        // The "//" of an authority URL.
        guard rest.hasPrefix("//") else { return nil }
        rest = String(rest.dropFirst(2))
        // The authority: up to the first "/", "?" or "#".
        var authority = rest
        var tail = ""
        if let cut = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            authority = String(rest[rest.startIndex..<cut])
            tail = String(rest[cut...])
        }
        // The userinfo is not the host: "https://x.com@evil.example/" is
        // evil.example, and it is not a site this knows.
        if let at = authority.lastIndex(of: "@") {
            let userinfo = String(authority[authority.startIndex..<at])
            guard userinfo.isEmpty else { return nil }
            authority = String(authority[authority.index(after: at)...])
        }
        // The port is not the site own: the URL parser drops the default one
        // (443 for https, 80 for http) and keeps the rest.
        var hostPart = authority
        if let colon = hostPart.firstIndex(of: ":") {
            let port = String(hostPart[hostPart.index(after: colon)...])
            hostPart = String(hostPart[hostPart.startIndex..<colon])
            if !port.isEmpty {
                let isNumber = port.allSatisfy { $0.isASCII && $0.isNumber }
                guard isNumber else { return nil }
                let isDefault = (scheme == "https" && port == "443") || (scheme == "http" && port == "80")
                guard isDefault else { return nil }
            }
        }
        // The "www." is not part of the site name (the web client takes it
        // off before comparing).
        var name = hostPart.lowercased()
        if name.hasPrefix("www.") { name = String(name.dropFirst(4)) }
        self.host = name

        // The path, the query and the fragment.
        if let hash = tail.firstIndex(of: "#") {
            tail = String(tail[tail.startIndex..<hash])
        }
        var query = ""
        if let mark = tail.firstIndex(of: "?") {
            query = String(tail[tail.index(after: mark)...])
            tail = String(tail[tail.startIndex..<mark])
        }
        let path = tail.isEmpty ? "/" : tail
        // The dot segments of the path are resolved (`/a/../b` is `/b`).
        self.segments = SiteURL.segments(of: SiteURL.resolveDotSegments(path))
        self.pairs = SiteURL.pairs(of: query)
    }

    /// The first value of a parameter of the query ("" when there is none).
    func value(_ key: String) -> String {
        for pair in pairs where pair.key == key { return pair.value }
        return ""
    }

    /// The path segments, the empty ones left out.
    static func segments(of path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
    }

    /// The path dot segments resolved (`/a/../b` is `/b`), the way the
    /// URL parser does it.
    static func resolveDotSegments(_ path: String) -> String {
        guard path.contains(".") else { return path }
        let absolute = path.hasPrefix("/")
        var out: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            switch part {
            case ".":
                continue
            case "..":
                if !out.isEmpty && out.last != ".." { out.removeLast() }
                else if !absolute { out.append("..") }
            default:
                out.append(String(part))
            }
        }
        var joined = out.joined(separator: "/")
        if absolute && !joined.hasPrefix("/") { joined = "/" + joined }
        if path.hasSuffix("/") && !joined.hasSuffix("/") { joined += "/" }
        return joined
    }

    /// The query pairs, decoded (`%XX` and `+`).
    static func pairs(of query: String) -> [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        for piece in query.split(separator: "&", omittingEmptySubsequences: true) {
            let s = String(piece)
            if let eq = s.firstIndex(of: "=") {
                out.append((decode(String(s[s.startIndex..<eq])), decode(String(s[s.index(after: eq)...]))))
            } else {
                out.append((decode(s), ""))
            }
        }
        return out
    }

    /// One piece of the query, decoded (`%XX` and `+`).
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
}

private extension String {
    /// The text without the spaces and the line breaks around it: what is
    /// drawn is measured without them.
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
