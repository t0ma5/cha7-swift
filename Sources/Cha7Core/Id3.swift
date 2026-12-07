// The tags of an audio file: the ID3 of an mp3 (the artist, the album, the
// cover art, the comments — a lot about the sender).
//
// The port of the web's `stripId3` (`lib/media.ts`): the ID3v2 block at the
// start and the 128-byte ID3v1 block at the end go; other formats come back
// unchanged. It is used when the file can not be re-encoded, and it is pure,
// so the unit test runs it against the web's own answers.

import Foundation

/// The ID3 tags of an mp3.
public enum Id3 {
    /// Removes the tags from the bytes of an mp3. Other formats come back
    /// unchanged (the web's `stripId3`).
    ///
    /// `mime` is the type of the file: only an mp3 (`audio/mpeg`, or the
    /// `audio/mp3` a file picker gives) has tags to remove.
    public static func strip(_ bytes: Data, mime: String) -> Data {
        guard normalizeAudioMime(mime) == "audio/mpeg" else { return bytes }
        let b = [UInt8](bytes)
        var start = 0
        // ID3v2 (possibly repeated): "ID3", version(2), flags(1), size(4,
        // syncsafe) [+ 10 footer]
        while b.count - start > 10 && b[start] == 0x49 && b[start + 1] == 0x44 && b[start + 2] == 0x33 {
            // The size is syncsafe: seven bits per byte, in Int (a shift of
            // a byte would wrap).
            let size = (Int(b[start + 6] & 0x7f) << 21) | (Int(b[start + 7] & 0x7f) << 14)
                       | (Int(b[start + 8] & 0x7f) << 7) | Int(b[start + 9] & 0x7f)
            let footer = (b[start + 5] & 0x10) != 0 ? 10 : 0
            start += 10 + size + footer
        }
        var end = b.count
        // ID3v1: the last 128 bytes, with "TAG" at their start.
        if end - start > 128 && b[end - 128] == 0x54 && b[end - 127] == 0x41 && b[end - 126] == 0x47 {
            end -= 128
        }
        if start == 0 && end == b.count { return bytes }
        return Data(b[min(start, end)..<end])
    }

    /// Normalizes a recorder/file type ("audio/webm;codecs=opus" ->
    /// "audio/webm", "audio/m4a" -> "audio/x-m4a"), and says nil when the type
    /// is not one of the app's (the web's `normalizeAudioMime`).
    ///
    /// The list is the protocol's own (`Cha7Protocol.audioMimes`), copied
    /// here so that this file stands alone: a test says the two are the same.
    public static func normalizeAudioMime(_ type: String) -> String? {
        let base = type.split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let m = base == "audio/m4a" ? "audio/x-m4a" : (base == "audio/mp3" ? "audio/mpeg" : base)
        return audioMimes.contains(m) ? m : nil
    }

    /// The types of audio the app plays (the protocol's own list).
    public static let audioMimes: [String] = [
        "audio/webm", "audio/ogg", "audio/mp4", "audio/mpeg", "audio/aac", "audio/wav",
        "audio/x-m4a", "audio/flac",
    ]
}
