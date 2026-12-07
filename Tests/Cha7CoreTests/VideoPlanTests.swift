// The plan of a video: the rules of the web's `lib/videoplan.ts`.
//
// The vectors in VideoPlanVectors.json are the web's own answers: the file
// macos/scripts/videoplan-parity/main.swift runs the web's videoplan.ts
// inside node and compares it with this port, case by case. The JSON is
// what that comparison froze.

import XCTest
@testable import Cha7Core

final class VideoPlanTests: XCTestCase {
    /// One case: what was asked and what the web answered.
    private struct Vector: Decodable {
        let kind: String
        let dur: Double?
        let w: Int?
        let h: Int?
        let hasAudio: Bool?
        let maxBytes: Int?
        let srcBytes: Int?
        let fps: Double?
        let scale: Double?
        let tier: Int?
        let s: Int?
        let type: String?
        let name: String?
        let answer: Answer
    }

    /// The answer of the web, in the shapes it takes.
    private enum Answer: Decodable {
        case flag(Bool)
        case number(Double)
        case text(String)
        case plan(w: Int, h: Int, video: Int, audio: Int, mono: Bool, fps: Double)
        case tooLong(fits: Int)
        case bad
        case size(w: Int, h: Int)

        /// The body of a plan.
        private struct Body: Decodable {
            let w: Int
            let h: Int
            let video: Int
            let audio: Int
            let mono: Bool
            let fps: Double
        }

        /// A plan, or the reason there is none.
        private struct Box: Decodable {
            let ok: Bool
            let plan: Body?
            let why: String?
            let fits: Int?
        }

        /// The size a picture is scaled to.
        private struct Size: Decodable {
            let w: Int
            let h: Int
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.singleValueContainer()
            if let b = try? box.decode(Bool.self) { self = .flag(b); return }
            if let s = try? box.decode(String.self) { self = .text(s); return }
            if let n = try? box.decode(Double.self) { self = .number(n); return }
            if let b = try? box.decode(Box.self) {
                if b.ok, let p = b.plan {
                    self = .plan(w: p.w, h: p.h, video: p.video, audio: p.audio,
                                 mono: p.mono, fps: p.fps)
                    return
                }
                if b.why == "too-long" { self = .tooLong(fits: b.fits ?? 0); return }
                self = .bad
                return
            }
            if let s = try? box.decode(Size.self) { self = .size(w: s.w, h: s.h); return }
            throw DecodingError.dataCorruptedError(in: box, debugDescription: "a shape the test does not know")
        }

        /// The answer, when it is a yes or a no.
        var flag: Bool? {
            if case .flag(let b) = self { return b }
            return nil
        }

        /// The answer, when it is a number.
        var number: Double? {
            if case .number(let n) = self { return n }
            return nil
        }

        /// The answer, when it is a text.
        var text: String? {
            if case .text(let s) = self { return s }
            return nil
        }
    }

    /// The frozen vectors, next to this file.
    private static let vectors: [Vector] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("VideoPlanVectors.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let out = try? JSONDecoder().decode([Vector].self, from: data) else {
            fatalError("VideoPlanVectors.json can not be read")
        }
        return out
    }()

    /// Every vector gives the same answer the web gives.
    func testTheVectorsAreTheWebsOwn() {
        XCTAssertFalse(Self.vectors.isEmpty, "the vectors were not read")
        var checked = 0
        for v in Self.vectors {
            switch v.kind {
            case "plan":
                let ours = VideoPlan.plan(dur: v.dur ?? 0, w: v.w ?? 0, h: v.h ?? 0,
                                          hasAudio: v.hasAudio ?? false, maxBytes: v.maxBytes ?? 0,
                                          srcBytes: v.srcBytes, fps: v.fps, scale: v.scale ?? 1)
                switch (ours, v.answer) {
                case (.ok(let p), .plan(let w, let h, let video, let audio, let mono, let fps)):
                    XCTAssertEqual(p.w, w)
                    XCTAssertEqual(p.h, h)
                    XCTAssertEqual(p.video, video)
                    XCTAssertEqual(p.audio, audio)
                    XCTAssertEqual(p.mono, mono)
                    XCTAssertEqual(p.fps, fps, accuracy: 1e-9)
                case (.tooLong(let a), .tooLong(let b)):
                    XCTAssertEqual(a, b)
                case (.bad, .bad):
                    break
                default:
                    XCTFail("the web answered \(v.answer) and the port \(ours)")
                }
            case "fit":
                let size = VideoPlan.fitSize(w: v.w ?? 0, h: v.h ?? 0,
                                              tier: VideoPlan.tiers[v.tier ?? 0])
                guard case .size(let w, let h) = v.answer else {
                    XCTFail("the answer of a fit is not a size")
                    continue
                }
                XCTAssertEqual(size.w, w)
                XCTAssertEqual(size.h, h)
            case "fits":
                XCTAssertEqual(Double(VideoPlan.videoSecondsThatFit(maxBytes: v.maxBytes ?? 0,
                                                                         hasAudio: v.hasAudio ?? false)),
                               v.answer.number ?? -1, "\(v.maxBytes ?? 0)")
            case "text":
                XCTAssertEqual(VideoPlan.secondsText(v.s ?? 0), v.answer.text ?? "", "\(v.s ?? 0)")
            case "video":
                XCTAssertEqual(VideoPlan.looksLikeVideo(type: v.type ?? "", name: v.name ?? ""),
                               v.answer.flag ?? false, "\(v.name ?? "")")
            default:
                XCTFail("a kind of case the test does not know: \(v.kind)")
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1000, "the corpus is too small to be the web's")
    }

    /// A clip that fits is planned: the picture is scaled down and the
    /// bitrate follows from the length.
    func testThePlanOfAClipThatFits() {
        // Thirty seconds of 720p with sound, in five megabytes: the picture
        // stays at its size and the rate is what is left of the limit.
        let result = VideoPlan.plan(dur: 30, w: 1280, h: 720, hasAudio: true,
                                    maxBytes: 5_000_000, srcBytes: 2_000_000, fps: 30)
        guard case .ok(let plan) = result else { return XCTFail("a clip that fits is planned") }
        XCTAssertEqual(plan.w, 1280)
        XCTAssertEqual(plan.h, 720)
        XCTAssertEqual(plan.audio, VideoPlan.audioBitrate)
        XCTAssertFalse(plan.mono)
        XCTAssertEqual(plan.fps, 30)
        // A clip that came with less is not encoded with more.
        XCTAssertEqual(plan.video, 469_333)
    }

    /// A long clip does not fit, and the app says how many seconds would.
    func testThePlanOfAClipThatIsTooLong() {
        let result = VideoPlan.plan(dur: 900, w: 1920, h: 1080, hasAudio: true,
                                    maxBytes: 25 * 1024 * 1024, srcBytes: 20_000_000)
        guard case .tooLong(let fits) = result else { return XCTFail("a long clip does not fit") }
        XCTAssertEqual(fits, 600)
    }

    /// The numbers that make no sense are refused.
    func testThePlanOfNonsense() {
        guard case .bad = VideoPlan.plan(dur: 0, w: 1280, h: 720, hasAudio: true, maxBytes: 1000) else {
            return XCTFail("no length, no plan")
        }
        guard case .bad = VideoPlan.plan(dur: 30, w: 1, h: 720, hasAudio: true, maxBytes: 1000) else {
            return XCTFail("a picture of one pixel, no plan")
        }
        guard case .bad = VideoPlan.plan(dur: 30, w: 1280, h: 720, hasAudio: true, maxBytes: 0) else {
            return XCTFail("no room, no plan")
        }
    }

    /// A file is a video by its type, or by its name when it has no type.
    func testWhatLooksLikeAVideo() {
        XCTAssertTrue(VideoPlan.looksLikeVideo(type: "video/mp4", name: ""))
        XCTAssertTrue(VideoPlan.looksLikeVideo(type: "video/webm", name: "clip.webm"))
        XCTAssertFalse(VideoPlan.looksLikeVideo(type: "audio/mpeg", name: "song.mp3"))
        XCTAssertTrue(VideoPlan.looksLikeVideo(type: "", name: "clip.MP4"))
        XCTAssertTrue(VideoPlan.looksLikeVideo(type: "", name: "clip.mov"))
        XCTAssertFalse(VideoPlan.looksLikeVideo(type: "", name: "photo.jpg"))
    }

    /// The words of the "too long" line.
    func testTheWords() {
        XCTAssertEqual(VideoPlan.secondsText(0), "about 1 seconds")
        XCTAssertEqual(VideoPlan.secondsText(4), "about 4 seconds")
        XCTAssertEqual(VideoPlan.secondsText(7), "about 5 seconds")
        XCTAssertEqual(VideoPlan.secondsText(60), "about a minute")
        XCTAssertEqual(VideoPlan.secondsText(120), "about 2 minutes")
    }
}
