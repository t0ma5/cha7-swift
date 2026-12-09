// Animated GIFs: what the bytes of a GIF say, and whether the app sends
// it as it is.
//
// The port of the web client's `web/src/lib/media.ts` (`isGifHead`,
// `readGif`, `prepareGif`): a photo is re-encoded, which keeps one frame
// of a GIF; an animated GIF goes as the file it is, so that it still moves
// on the other side.
//
// This file is pure — it reads a GIF's header, its size and how many
// pictures it holds, and decides. The bytes that go on the wire are the
// file's own, so nothing here rewrites them.

import Foundation

/// What a GIF's bytes say: how big it is, and how many pictures it holds.
public struct GifInfo: Sendable, Equatable {
    /// Its size in px.
    public var w: Int
    public var h: Int
    /// How many pictures the file holds: more than one means it moves.
    public var frames: Int

    public init(w: Int, h: Int, frames: Int) {
        self.w = w; self.h = h; self.frames = frames
    }
}

/// The GIFs: what their bytes say, and what the app does with them.
public enum Gif {
    /// An animated GIF wider or taller than this is sent as a still photo
    /// instead (shrunk like any photo) — the web's `MAX_GIF_SIDE`.
    public static let maxGifSide = 4096

    /// Does it start like a GIF ("GIF87a" / "GIF89a")? The first six bytes
    /// are enough.
    public static func isGifHead(_ bytes: Data) -> Bool {
        let b = [UInt8](bytes)
        guard b.count >= 6 else { return false }
        return b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38
            && (b[4] == 0x37 || b[4] == 0x39) && b[5] == 0x61
    }

    /// Is this file a GIF by its first bytes (whatever its name or type
    /// says)? nil for anything shorter than a GIF's own header.
    public static func isGifFile(_ bytes: Data) -> Bool {
        bytes.count >= 14 && isGifHead(bytes)
    }

    /// Walks a GIF's blocks: its size and how many pictures it holds.
    ///
    /// nil: not a GIF, or not one this reader follows to its end marker
    /// (cut off, or with a block it doesn't know); such a file is never
    /// sent as it is.
    public static func readGif(_ bytes: Data) -> GifInfo? {
        let b = [UInt8](bytes)
        guard b.count >= 14, isGifHead(bytes) else { return nil }
        let w = Int(b[6]) | (Int(b[7]) << 8)
        let h = Int(b[8]) | (Int(b[9]) << 8)
        var p = 13
        if (b[10] & 0x80) != 0 {
            p += 3 * (1 << ((Int(b[10]) & 7) + 1))    // the global colour table
        }
        /// The index after a run of data sub-blocks (each: a length byte and
        /// that many bytes; 0 ends the run). -1: cut off.
        func afterBlocks(_ at: Int) -> Int {
            var at = at
            while true {
                if at >= b.count { return -1 }
                let n = Int(b[at])
                at += 1 + n
                if n == 0 { return at }
            }
        }
        var frames = 0
        while true {
            if p >= b.count { return nil }            // no end marker
            let kind = b[p]
            if kind == 0x3b { break }                  // the end marker
            if kind == 0x2c {
                // A picture: its descriptor (10 bytes), its own colour table
                // if any, the code size, and the data.
                if p + 10 > b.count { return nil }
                let flags = b[p + 9]
                p += 10
                if (flags & 0x80) != 0 {
                    p += 3 * (1 << ((Int(flags) & 7) + 1))
                }
                p = afterBlocks(p + 1)
                if p < 0 { return nil }
                frames += 1
                continue
            }
            // An extension (the timing of a picture, a comment, an
            // application block): its label, then its data in sub-blocks.
            guard kind == 0x21, p + 2 <= b.count else { return nil }
            p = afterBlocks(p + 2)
            if p < 0 { return nil }
        }
        return GifInfo(w: w, h: h, frames: frames)
    }

    /// The decision: does this file go on the wire as the animated GIF it
    /// is?
    ///
    /// nil: not an animated GIF this app sends as it is (a single picture, a
    /// damaged file, one that is too large on screen, one that is over the
    /// file-size limit); the caller then treats it as any photo.
    public static func gifDecision(bytes: Data, maxBytes: Int) -> GifInfo? {
        guard bytes.count <= maxBytes else { return nil }
        guard let info = readGif(bytes) else { return nil }
        guard info.frames >= 2, info.w > 0, info.h > 0 else { return nil }
        guard info.w <= maxGifSide, info.h <= maxGifSide else { return nil }
        return info
    }
}
