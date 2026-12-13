// How a video is re-encoded so that it fits the file-size limit: the size on
// screen, the bitrates, and whether it can fit at all.
//
// The port of the web's `lib/videoplan.ts`, which is pure (no DOM): the
// unit test runs it in Node there, and the harness in `scripts/` runs the
// same file here and compares.
//
// The bitrate follows from the clip's length: (limit - a margin) / seconds,
// minus the sound. The longer the clip, the smaller the picture: 720p while
// there is room for it, then 480p, then 360p. Under 360p's lowest bitrate
// the clip is refused, with how many seconds would fit.

import Foundation

/// The plan of a video that is going to be re-encoded.
public enum VideoPlan {
    /// One size of picture, with the bitrates that go with it.
    public struct Tier: Sendable, Equatable {
        /// Longest and shortest side of the picture, at most.
        public let long: Int
        public let short: Int
        /// Video bitrate that looks good at this size, and the least it is
        /// encoded with (bits per second).
        public let target: Int
        public let min: Int

        public init(long: Int, short: Int, target: Int, min: Int) {
            self.long = long
            self.short = short
            self.target = target
            self.min = min
        }
    }

    /// The sizes, best first.
    public static let tiers: [Tier] = [
        Tier(long: 1280, short: 720, target: 1_800_000, min: 900_000),
        Tier(long: 854, short: 480, target: 1_000_000, min: 500_000),
        Tier(long: 640, short: 360, target: 600_000, min: 250_000),
    ]

    /// The most frames a second a clip goes out with.
    public static let maxFps = 30
    /// Sound: stereo normally; mono at the low rate when the picture needs
    /// the room.
    public static let audioBitrate = 64_000
    public static let audioLow = 32_000
    /// A clip that came with less than this is still encoded with it (bits
    /// per second).
    public static let minRate = 150_000
    /// Part of the limit that is not planned for: the container's own bytes,
    /// and encoders that run a little over.
    public static let safety = 0.92
    /// Longest clip that is looked at, whatever the limit (decoding takes
    /// real time on a phone).
    public static let maxSeconds = 600

    /// The encoded picture and the rates it goes out with.
    public struct Plan: Sendable, Equatable {
        /// The size of the picture, in px.
        public var w: Int
        public var h: Int
        /// Bits per second of the picture.
        public var video: Int
        /// Bits per second of the sound (0: the clip has no sound).
        public var audio: Int
        /// Mono sound (the low rate).
        public var mono: Bool
        /// Frames a second.
        public var fps: Double

        public init(w: Int, h: Int, video: Int, audio: Int, mono: Bool, fps: Double) {
            self.w = w
            self.h = h
            self.video = video
            self.audio = audio
            self.mono = mono
            self.fps = fps
        }
    }

    /// What the plan says.
    public enum Result: Sendable, Equatable {
        /// It fits: this is how it is encoded.
        case ok(Plan)
        /// It does not fit: this is how many seconds would.
        case tooLong(fits: Int)
        /// The numbers do not make sense.
        case bad
    }

    /// The source's size scaled down (never up) to fit a tier, sides even.
    public static func fitSize(w: Int, h: Int, tier: Tier) -> (w: Int, h: Int) {
        let scale = min(1, Double(tier.long) / Double(max(w, h)), Double(tier.short) / Double(min(w, h)))
        return (even(Double(w) * scale), even(Double(h) * scale))
    }

    /// An even number, and never less than two.
    static func even(_ n: Double) -> Int {
        max(2, Int((n / 2).rounded()) * 2)
    }

    /// Seconds of video that fit `maxBytes` at the lowest quality the app
    /// sends.
    public static func videoSecondsThatFit(maxBytes: Int, hasAudio: Bool) -> Int {
        let floor = Double(tiers[tiers.count - 1].min) + (hasAudio ? Double(audioLow) : 0)
        return Int(((Double(maxBytes) * 8 * safety) / floor).rounded(.down))
    }

    /// Plans the encode of a clip of `dur` seconds and `w` x `h` (as shown,
    /// after rotation) into at most `maxBytes`.
    ///
    /// `srcBytes`: the picked file's size; a clip is never encoded at a
    /// higher rate than it came with. `scale` (0..1]: a second try after a
    /// result that came out too big asks for less.
    public static func plan(dur: Double, w: Int, h: Int, hasAudio: Bool, maxBytes: Int,
                            srcBytes: Int? = nil, fps: Double? = nil, scale: Double = 1) -> Result {
        guard dur > 0, w >= 2, h >= 2, maxBytes > 0,
              (dur + Double(w) + Double(h) + Double(maxBytes)).isFinite else {
            return .bad
        }
        let fits = videoSecondsThatFit(maxBytes: maxBytes, hasAudio: hasAudio)
        if dur > Double(maxSeconds) { return .tooLong(fits: min(fits, maxSeconds)) }
        // Bits per second for everything, sound included.
        let total = ((Double(maxBytes) * 8 * safety) / dur) * min(1, max(0.1, scale))
        // What the source itself had: more than that only makes the file
        // bigger, not better.
        let srcRate: Double
        if let srcBytes, srcBytes > 0 {
            srcRate = (Double(srcBytes) * 8) / dur
        } else {
            srcRate = .infinity
        }
        let outFps = min(Double(maxFps), (fps ?? 0) > 1 ? (fps ?? 0) : Double(maxFps))
        let last = tiers.count - 1
        for i in 0...last {
            let t = tiers[i]
            // The sound steps down to mono only on the smallest picture, and
            // only when that is what makes it fit.
            let audios: [Int] = hasAudio ? (i == last ? [audioBitrate, audioLow] : [audioBitrate]) : [0]
            for audio in audios {
                let room = total - Double(audio)
                if room < Double(t.min) { continue }
                let video = Int(min(Double(t.target), min(room, max(Double(minRate), srcRate - Double(audio)))).rounded())
                let size = fitSize(w: w, h: h, tier: t)
                return .ok(Plan(w: size.w, h: size.h, video: video, audio: audio,
                                mono: audio == audioLow, fps: outFps))
            }
        }
        return .tooLong(fits: fits)
    }

    /// "about 4 minutes" / "about 45 seconds", for "too long: about N fit".
    public static func secondsText(_ s: Int) -> String {
        if s >= 120 { return "about \(s / 60) minutes" }
        if s >= 60 { return "about a minute" }
        let five = (s / 5) * 5
        return "about \(max(1, five != 0 ? five : s)) seconds"
    }

    /// Is this picked file a video, by its type or (when there is none) its
    /// name?
    public static func looksLikeVideo(type: String, name: String) -> Bool {
        if type.hasPrefix("video/") { return true }
        guard type.isEmpty else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "m4v", "mov", "webm", "mkv", "3gp"].contains(ext)
    }

    /// Size of the first-frame preview that travels with a video: tried
    /// from the largest down until it fits the payload.
    public static let thumbSides = [160, 128, 96, 64]
    /// Bytes a preview may have (its base64url text must fit the payload).
    public static let thumbBytes = 5_900
}
