// The safety number: the same 60 digits on both sides if and only if both
// hold each other's real keys.
//
// The port of the web client's `web/src/lib/safety.ts` (and of the little
// QR text of `safetyqr.ts`). Two people read the digits out loud, or scan
// the code, and compare: if the numbers match, nobody swapped a contact link
// in between.
//
// The number is SHA-512 over the two account keys and cut into twelve groups
// of five digits. Both sides must compute the same thing, so the two keys
// are put in a fixed order first: the web sorts the two base64url STRINGS
// (`[a, b].sort()`), not the bytes behind them. That is not the same as
// sorting the keys, because base64url's alphabet is not in ASCII order, so
// this port sorts the text the same way the web does.

import Foundation

/// The safety number, and the text of the code that carries it.
public enum Safety {
    /// The 60 digits of a safety number: twelve groups of five, separated by
    /// spaces. Empty when a key is not base64url (the web says the same).
    public static func number(_ a: String, _ b: String) -> String {
        let (x, y) = utf8Less(a, b) ? (a, b) : (b, a)
        guard let bx = Base64URL.decode(x), let by = Base64URL.decode(y) else { return "" }
        // The web's bytes: the tag, then the first key, then the second.
        var data = Data("cha7-safety-1".utf8)
        data.append(bx)
        data.append(by)
        let hash = Kdf.sha512(data)
        var groups: [String] = []
        groups.reserveCapacity(12)
        for i in 0..<12 {
            // The web reads four bytes as one big-endian number: `(h[i*4] << 24)
            // | (h[i*4+1] << 16) | (h[i*4+2] << 8) | h[i*4+3]`, unsigned.
            let v = (UInt32(hash[i * 4]) << 24)
                | (UInt32(hash[i * 4 + 1]) << 16)
                | (UInt32(hash[i * 4 + 2]) << 8)
                | UInt32(hash[i * 4 + 3])
            groups.append(fiveDigits(v % 100000))
        }
        return groups.joined(separator: " ")
    }

    /// What the code on the screen carries: the tag, then the sixty digits
    /// with no spaces between them (`safetyQrText`).
    ///
    /// Empty when there is no number to carry: a scanner that reads this
    /// prefix must never read anything else.
    public static let qrPrefix = "cha7-safety-v1:"

    /// The text of the code, or "" when the number is not one.
    public static func qrText(_ number: String) -> String {
        guard let digits = digits(of: number) else { return "" }
        return qrPrefix + digits
    }

    /// What a scanned code says about my own number for this chat
    /// (§judgeSafetyScan§, safetyqr.ts):
    ///
    /// - §match§: the other screen shows the same number.
    /// - §mismatch§: it is a cha7 safety code of ANOTHER number (a swapped
    ///   key, or the code of another chat).
    /// - §other§: not a cha7 safety code at all.
    ///
    /// A code behind the prefix that is not sixty digits never matches: it did
    /// not come from this screen.
    public static func judge(_ scanned: String, number: String) -> Verdict {
        guard scanned.hasPrefix(qrPrefix) else { return .other }
        let theirs = String(scanned.dropFirst(qrPrefix.count))
        guard let mine = digits(of: number), theirs.count == 60,
              theirs.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .mismatch }
        return mine == theirs ? .match : .mismatch
    }

    /// What a scanned code says about my own safety number.
    public enum Verdict: String, Sendable, Equatable {
        case match, mismatch, other
    }

    /// The sixty digits of a number, with the spaces gone, or nil when it is
    /// not a number (the web's §digitsOf§).
    private static func digits(of number: String) -> String? {
        let digits = number.replacingOccurrences(of: " ", with: "")
        guard digits.count == 60, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return digits
    }

    /// Five digits, with the zeroes in front: the web's `padStart(5, '0')`.
    private static func fiveDigits(_ n: UInt32) -> String {
        let s = String(n)
        return s.count >= 5 ? s : String(repeating: "0", count: 5 - s.count) + s
    }

    /// Whether the first string comes before the second, comparing their
    /// bytes: the web's `sort()` compares UTF-16 code units, and base64url
    /// is ASCII, so the two agree.
    private static func utf8Less(_ a: String, _ b: String) -> Bool {
        var x = a.utf8.makeIterator()
        var y = b.utf8.makeIterator()
        while true {
            switch (x.next(), y.next()) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case let (p?, q?):
                if p != q { return p < q }
            }
        }
    }
}
