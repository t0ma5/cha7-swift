// Profile photos: a small square picture a member sets for themselves. It
// travels inside one sealed envelope (an `avatar` payload), to accepted
// contacts and to the member's own devices; the server never sees it. This
// file is the check both sides use: only a small still WebP or JPEG of a sane
// size is ever kept or shown. Mirrors shared/src/avatar.ts.

import Foundation

/// What a profile photo's bytes are: which picture it is, and how big.
public struct AvatarInfo: Sendable, Equatable {
    /// `image/webp` or `image/jpeg`.
    public var mime: String
    public var w: Int
    public var h: Int
    public init(mime: String, w: Int, h: Int) {
        self.mime = mime; self.w = w; self.h = h
    }
}

/// The check on a profile photo: its bytes and what they are, or nothing.
public enum Avatar {
    /// The side the app encodes a profile photo at, in px (a square).
    public static let side = 256
    /// No side of a profile photo may be larger than this: a tiny file must
    /// not unpack into a huge picture.
    public static let maxSide = 512
    /// The largest profile photo, in bytes.
    public static let maxBytes = 10 * 1024
    /// The largest profile photo as base64url characters (4 for every 3 bytes).
    public static let maxChars = (maxBytes * 4 + 2) / 3

    /// The bytes of a profile photo, and what they are. nil: anything else.
    public static func info(_ bytes: [UInt8]) -> AvatarInfo? {
        if bytes.isEmpty || bytes.count > maxBytes { return nil }
        guard let info = webpInfo(bytes) ?? jpegInfo(bytes) else { return nil }
        guard info.w >= 1, info.h >= 1, info.w <= maxSide, info.h <= maxSide else { return nil }
        return info
    }

    /// A profile photo as it travels and is stored (base64url), checked.
    public static func read(_ img: String) -> AvatarInfo? {
        if img.isEmpty || img.utf16.count > maxChars { return nil }
        guard let bytes = Base64URL.decode(img) else { return nil }
        return info([UInt8](bytes))
    }

    /// Is this a profile photo the app would keep?
    public static func isAvatar(_ img: String) -> Bool { read(img) != nil }

    /// A WebP's size from its first chunk. nil: not a still WebP this reads.
    private static func webpInfo(_ b: [UInt8]) -> AvatarInfo? {
        if b.count < 30 || !ascii(b, 0, "RIFF") || !ascii(b, 8, "WEBP") { return nil }
        var w = 0
        var h = 0
        if ascii(b, 12, "VP8 ") {
            // Lossy: a key frame starts with 9d 01 2a, then the width and the
            // height (14 bits each).
            if b[23] != 0x9d || b[24] != 0x01 || b[25] != 0x2a { return nil }
            w = (Int(b[26]) | (Int(b[27]) << 8)) & 0x3fff
            h = (Int(b[28]) | (Int(b[29]) << 8)) & 0x3fff
        } else if ascii(b, 12, "VP8L") {
            // Lossless: 2f, then width - 1 and height - 1 (14 bits each).
            if b[20] != 0x2f { return nil }
            let bits = UInt32(b[21]) | (UInt32(b[22]) << 8) | (UInt32(b[23]) << 16) | (UInt32(b[24]) << 24)
            w = Int(bits & 0x3fff) + 1
            h = Int((bits >> 14) & 0x3fff) + 1
        } else if ascii(b, 12, "VP8X") {
            // Extended: flags (bit 1: animated, never a profile photo), then
            // the canvas, each side - 1 in 24 bits.
            if (b[20] & 0x02) != 0 { return nil }
            w = (Int(b[24]) | (Int(b[25]) << 8) | (Int(b[26]) << 16)) + 1
            h = (Int(b[27]) | (Int(b[28]) << 8) | (Int(b[29]) << 16)) + 1
        } else { return nil }
        return AvatarInfo(mime: "image/webp", w: w, h: h)
    }

    /// A JPEG's size from its frame header (the first SOF marker). nil: not a
    /// JPEG, or no frame header in it.
    private static func jpegInfo(_ b: [UInt8]) -> AvatarInfo? {
        if b.count < 4 || b[0] != 0xff || b[1] != 0xd8 || b[2] != 0xff { return nil }
        var i = 2
        while i + 9 < b.count {
            if b[i] != 0xff { return nil }
            let m = b[i + 1]
            if m == 0xff { i += 1; continue }              // a fill byte
            // Markers without a length: restart markers, start of image.
            if (m >= 0xd0 && m <= 0xd8) || m == 0x01 { i += 2; continue }
            let len = (Int(b[i + 2]) << 8) | Int(b[i + 3])
            if len < 2 { return nil }
            // SOF0 to SOF15, but not DHT (c4), JPG (c8) or DAC (cc).
            if m >= 0xc0 && m <= 0xcf && m != 0xc4 && m != 0xc8 && m != 0xcc {
                return AvatarInfo(mime: "image/jpeg",
                                  w: (Int(b[i + 7]) << 8) | Int(b[i + 8]),
                                  h: (Int(b[i + 5]) << 8) | Int(b[i + 6]))
            }
            if m == 0xda || m == 0xd9 { return nil }        // picture data before any frame header
            i += 2 + len
        }
        return nil
    }

    /// Are the bytes at `at` the ASCII of `s`?
    private static func ascii(_ b: [UInt8], _ at: Int, _ s: String) -> Bool {
        if at + s.utf8.count > b.count { return false }
        for (i, c) in s.utf8.enumerated() where b[at + i] != c { return false }
        return true
    }
}
