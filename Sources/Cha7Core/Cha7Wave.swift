// A voice note's waveform: the loudness of the recording in 48 bars.
//
// The port of the web client's half (`shared/src/payload.ts`'s `WAVE_BARS`,
// `WAVE_LEVELS`, `encodeWave` and `decodeWave`, and `lib/recorder.ts`'s
// `readWave`). The waveform travels inside the sealed message, so the other
// side can draw the note as it was recorded without playing it first.
//
// The bar is one character of base32 (`0123456789abcdefghijklmnopqrstuv`):
// 48 characters, 32 levels, and a note whose string is 48 characters long
// is well formed. Nothing else is.

import Foundation

/// The waveform of a voice note.
public enum Cha7Wave {
    /// Bars in a waveform.
    public static let bars = 48
    /// Levels a bar can have (0 to 31).
    public static let levels = 32
    /// The characters the levels are written with: base32, in order.
    public static let digits = "0123456789abcdefghijklmnopqrstuv"

    /// The levels (0 to 31) as the waveform string.
    ///
    /// A level out of range is clamped and rounded, the way the web's
    /// `encodeWave` does (`Math.max(0, Math.min(LEVELS - 1, Math.round(l)))`).
    public static func encode(_ barLevels: [Int]) -> String {
        var out = ""
        for level in barLevels {
            let clamped = max(0, min(levels - 1, level))
            out.append(digits[digits.index(digits.startIndex, offsetBy: clamped)])
        }
        return out
    }

    /// The waveform string as levels (0 to 31).
    ///
    /// A character that is not a level character is read as 0: the string
    /// is not well formed, and a malformed waveform is drawn flat rather
    /// than refused.
    public static func decode(_ wave: String) -> [Int] {
        return wave.map { ch in
            guard let at = digits.firstIndex(of: ch) else { return 0 }
            return digits.distance(from: digits.startIndex, to: at)
        }
    }

    /// The waveform string as heights from 0 to 1 (the web's `decodeWave`).
    public static func heights(_ wave: String) -> [Double] {
        return decode(wave).map { Double($0) / Double(levels - 1) }
    }

    /// Is this a well formed waveform?
    ///
    /// Exactly 48 characters, each one a level character (`shared/src/
    /// payload.ts`'s `WAVE_RE`: `^[0-9a-v]{48}$`).
    public static func isWellFormed(_ wave: String) -> Bool {
        guard wave.count == bars else { return false }
        return wave.allSatisfy { digits.contains($0) }
    }

    /// The bars of a recording, from its samples.
    ///
    /// The recording is cut into `bars` parts and each part's loudness (RMS)
    /// becomes one level. The loudest part is full height and the rest are
    /// relative to it, with a gentle curve (0.7) so quiet speech still shows.
    /// A recording that is silent throughout is flat, not noise blown up.
    ///
    /// This is the web's `readWave`, with the decoding left to the caller:
    /// here the samples come from AVFoundation, there from the browser's
    /// `OfflineAudioContext`.
    public static func levels(samples: [Float]) -> [Int] {
        guard samples.count >= bars else { return [] }
        var rms: [Double] = []
        rms.reserveCapacity(bars)
        for b in 0..<bars {
            let from = (b * samples.count) / bars
            let to = ((b + 1) * samples.count) / bars
            var sum = 0.0
            for i in from..<to {
                let v = Double(samples[i])
                sum += v * v
            }
            let count = max(1, to - from)
            rms.append((sum / Double(count)).squareRoot())
        }
        guard let top = rms.max(), top >= 1e-4 else {
            // Silence throughout: flat, not noise blown up to full height.
            return Array(repeating: 0, count: bars)
        }
        return rms.map { r in
            let scaled = pow(r / top, 0.7) * Double(levels - 1)
            return Int(scaled.rounded())
        }
    }

    /// The waveform of a recording, as the string that travels with it.
    ///
    /// nil when the recording is too short to cut into bars: a note without
    /// a waveform is a note without a waveform, not a broken one.
    public static func waveform(samples: [Float]) -> String? {
        let lv = levels(samples: samples)
        guard lv.count == bars else { return nil }
        return encode(lv)
    }
}
