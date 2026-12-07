// The waveform of a voice note: the 48 bars, the encode and the decode.
//
// The port of the web client's `shared/src/payload.ts`'s `encodeWave` and
// `decodeWave`, and of `lib/recorder.ts`'s `readWave` (the bars out of a
// recording).

import XCTest
@testable import Cha7Core

final class Cha7WaveTests: XCTestCase {
    /// The levels are written with base32, in order.
    func testDigits() {
        XCTAssertEqual(Cha7Wave.bars, 48)
        XCTAssertEqual(Cha7Wave.levels, 32)
        XCTAssertEqual(Cha7Wave.digits.count, 32)
        XCTAssertEqual(String(Cha7Wave.digits), "0123456789abcdefghijklmnopqrstuv")
    }

    /// A level is a character, and a character is a level.
    func testEncodeDecode() {
        let levels = Array(0..<32)
        let encoded = Cha7Wave.encode(levels)
        XCTAssertEqual(encoded.count, 32)
        XCTAssertEqual(Cha7Wave.decode(encoded), levels)
    }

    /// The first levels are the first characters.
    func testEncodeKnown() {
        XCTAssertEqual(Cha7Wave.encode([0, 1, 30, 31]), "01uv")
        XCTAssertEqual(Cha7Wave.decode("01uv"), [0, 1, 30, 31])
    }

    /// A level out of range is clamped, the way the web clamps it.
    func testClamp() {
        XCTAssertEqual(Cha7Wave.encode([-5, 100]), "0v")
    }

    /// The heights are the levels over 31.
    func testHeights() {
        let heights = Cha7Wave.heights("0v")
        XCTAssertEqual(heights.count, 2)
        XCTAssertEqual(heights[0], 0, accuracy: 0.0001)
        XCTAssertEqual(heights[1], 1, accuracy: 0.0001)
    }

    /// A well formed waveform is 48 characters of the level alphabet.
    func testWellFormed() {
        XCTAssertTrue(Cha7Wave.isWellFormed(String(repeating: "u", count: 48)))
        XCTAssertFalse(Cha7Wave.isWellFormed(String(repeating: "u", count: 47)))
        XCTAssertFalse(Cha7Wave.isWellFormed(String(repeating: "u", count: 49)))
        // 'w' is not a level character.
        XCTAssertFalse(Cha7Wave.isWellFormed(String(repeating: "u", count: 47) + "w"))
    }

    /// A recording is cut into 48 parts, and the loudest is full height.
    func testLevelsFromSamples() {
        var samples = [Float](repeating: 0, count: 48 * 10)
        // The second half is loud, the first half is quiet.
        for i in 0..<(samples.count / 2) { samples[i] = 0.1 }
        for i in (samples.count / 2)..<samples.count { samples[i] = 1.0 }
        let levels = Cha7Wave.levels(samples: samples)
        XCTAssertEqual(levels.count, 48)
        XCTAssertEqual(levels[47], 31, "the loudest part is full height")
        // The quiet part shows something, but less than the loud one: the
        // curve is gentle, not flat (the web's own numbers).
        XCTAssertGreaterThan(levels[0], 0)
        XCTAssertLessThan(levels[0], levels[47])
        XCTAssertGreaterThan(levels[0], 0)
    }

    /// Silence throughout is flat, not noise blown up to full height.
    func testSilenceIsFlat() {
        let samples = [Float](repeating: 0, count: 48 * 4)
        let levels = Cha7Wave.levels(samples: samples)
        XCTAssertEqual(levels.count, 48)
        XCTAssertTrue(levels.allSatisfy { $0 == 0 })
    }

    /// A recording too short to cut into bars has no waveform.
    func testTooShort() {
        let samples = [Float](repeating: 0.5, count: 47)
        XCTAssertTrue(Cha7Wave.levels(samples: samples).isEmpty)
        XCTAssertNil(Cha7Wave.waveform(samples: samples))
    }

    /// The waveform of a recording is 48 characters of the alphabet.
    func testWaveform() {
        let samples = [Float](repeating: 0.5, count: 48 * 8)
        guard let wave = Cha7Wave.waveform(samples: samples) else {
            XCTFail("a long enough recording has a waveform")
            return
        }
        XCTAssertEqual(wave.count, 48)
        XCTAssertTrue(Cha7Wave.isWellFormed(wave))
    }
}
