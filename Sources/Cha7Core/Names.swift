// The two strings a user types that the protocol has to sanitise, and the pair
// of codes a second device scans. Both look trivial and neither is: the client
// that shows a name is not the one that cleaned it, so the rules have to be the
// same here as in shared/src/membership.ts and shared/src/filename.ts,
// character class for character class.
//
// Everything below counts characters the way JavaScript does: by code point, not
// by grapheme cluster. Swift's `count` counts "👨‍👩‍👧" as one character and
// JavaScript counts it as five, so the length caps would not agree; the code
// here works on `[Unicode.Scalar]` and says so at each cap.

import Foundation

public enum Names {
    /// Same caps as the web client (MAX_NAME_CHARS, MAX_FILE_NAME_CHARS).
    public static let maxNameChars = 32
    public static let maxFileNameChars = 120

    /// A display name, cleaned: no control or invisible characters, no runs of
    /// whitespace, at most 32 characters. Names come from a stranger's keyboard,
    /// so this is a filter and not a courtesy: a `\n` or a U+202E in a name has
    /// to be gone before it reaches the UI.
    ///
    /// `max` is the cap: 32 for a name that travels inside a payload, and 64
    /// for the local name of a contact (the web's alias, whose field is 64
    /// characters long).
    public static func cleanName(_ raw: String, max: Int = maxNameChars) -> String {
        // NFC first: two spellings of one name should clean to one string.
        let normalized = Array(raw.precomposedStringWithCanonicalMapping.unicodeScalars)

        // \p{Cc} \p{Cf} \p{Zl} \p{Zp}: control, format, line and paragraph
        // separators. Note this removes tab, newline, U+200B and U+FEFF too —
        // they are stripped here, not folded into a space.
        var kept: [Unicode.Scalar] = []
        kept.reserveCapacity(normalized.count)
        for s in normalized where !isInvisible(s) { kept.append(s) }

        // \s+ → one space, then trim.
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(kept.count)
        var afterSpace = false
        for s in kept {
            if isJSWhitespace(s) {
                if !afterSpace { out.append(" "); afterSpace = true }
            } else {
                out.append(s)
                afterSpace = false
            }
        }
        var head = 0
        while head < out.count && isJSWhitespace(out[head]) { head += 1 }
        var tail = out.count
        while tail > head && isJSWhitespace(out[tail - 1]) { tail -= 1 }
        return String(String.UnicodeScalarView(out[head..<tail].prefix(max)))
    }

    /// A file name safe to show and to save under: no folders, no invisible
    /// characters, nothing Windows refuses, at most 120 characters with the
    /// extension kept whole.
    public static func cleanFileName(_ raw: String) -> String {
        // name.split(/[\\/]/).pop(): the last segment, whichever way the path was
        // spelled. Empty segments are kept on purpose, so "a/" cleans to "file".
        // One split on both separators: chaining two `split`s, as this did, drops
        // the empty segments the first one made ("a//b" -> ["b"], JS wants ["b"]
        // too, but "a\\" must keep its empty last segment, not vanish).
        let segments: [String] = raw
            .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" })
            .map { String($0) }
        var scalars: [Unicode.Scalar] = []
        for s in (segments.last ?? "").unicodeScalars {
            if isInvisible(s) { continue }
            scalars.append(badOnWindows.contains(s) ? "_" : s)
        }
        var head = 0
        while head < scalars.count && isJSWhitespace(scalars[head]) { head += 1 }
        var tail = scalars.count
        while tail > head && isJSWhitespace(scalars[tail - 1]) { tail -= 1 }
        var body = Array(scalars[head..<tail])
        while body.first == "." { body.removeFirst() }
        if body.isEmpty { return "file" }

        let count = body.count
        if count <= maxFileNameChars { return String(String.UnicodeScalarView(body)) }

        // Too long: keep the tail of the name only if it is an extension of a
        // sensible length, and cut the rest.
        let dot = body.lastIndex(of: ".") ?? -1
        let ext = dot > 0 ? Array(body[dot...]) : []
        if ext.count < 2 || ext.count > 12 {
            return String(String.UnicodeScalarView(body.prefix(maxFileNameChars)))
        }
        return String(String.UnicodeScalarView(body.prefix(maxFileNameChars - ext.count)))
            + String(String.UnicodeScalarView(ext))
    }

    /// The link code a second device types after scanning: uppercase, the
    /// look-alikes folded to digits, dashes and spaces dropped, and U turned into
    /// V so a code read aloud cannot be mistyped (shared/src/devices.ts).
    public static func normalizeLinkCode(_ raw: String) -> String {
        var out: [Unicode.Scalar] = []
        for s in raw.uppercased().unicodeScalars {
            switch s.value {
            case 0x4f: out.append("0")                  // O → 0
            case 0x49, 0x4c: out.append("1")            // I, L → 1
            case 0x30...0x39, 0x41...0x5a: out.append(s) // [0-9A-Z] survives, the rest is dropped
            default: break
            }
        }
        // The substitution runs last, on what is left: `replace(/U/g, 'V')`.
        return String(String.UnicodeScalarView(out.map { $0.value == 0x55 ? "V" : $0 }))
    }

    /// The characters JavaScript's `\s` matches. Only the separators and spaces
    /// survive the invisible-character filter, but the set is written out in
    /// full so the collapse and the trim mean what they mean in the web client.
    private static func isJSWhitespace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680, 0x202f, 0x205f, 0x3000, 0xfeff: return true
        case 0x2000...0x200a, 0x2028, 0x2029: return true
        default: return false
        }
    }

    /// \p{Cc} (control), \p{Cf} (format), \p{Zl} (line separator), \p{Zp}
    /// (paragraph separator) — the four Swift spells `control`, `format`,
    /// `lineSeparator` and `paragraphSeparator`.
    private static func isInvisible(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    private static let badOnWindows: Set<Unicode.Scalar> = ["<", ">", ":", "\"", "|", "?", "*"]
}
