// The light of a call (Cha7Core/RingLight.swift), checked against the web
// client's own maths (web/src/lib/ringlight.ts): the same inputs, the same
// answers.

import XCTest
@testable import Cha7Core

final class RingLightTests: XCTestCase {

    /// The colour of the light, for the temperatures the web's own script
    /// checks: the amber-white of a bulb, the pure white at the top.
    func testTheColourOfTheLight() {
        let vectors: [(kelvin: Double, rgb: (r: Double, g: Double, b: Double))] = [
            (2700, (255, 167, 87)),
            (3000, (255, 182, 116)),
            (3500, (255, 201, 153)),
            (4000, (255, 216, 180)),
            (5000, (255, 236, 219)),
            (6000, (255, 250, 245)),
            (6500, (255, 255, 255)),
        ]
        for v in vectors {
            let got = kelvinToRgb(v.kelvin)
            XCTAssertEqual(got.r, v.rgb.r, "the red of \(v.kelvin) K")
            XCTAssertEqual(got.g, v.rgb.g, "the green of \(v.kelvin) K")
            XCTAssertEqual(got.b, v.rgb.b, "the blue of \(v.kelvin) K")
        }
    }

    /// A temperature out of the way is brought back into it, the way the
    /// web does it.
    func testTheTemperatureIsBounded() {
        XCTAssertEqual(kelvinToRgb(1000).g, kelvinToRgb(2700).g, "below the bulb it is the bulb")
        XCTAssertEqual(kelvinToRgb(9000).b, kelvinToRgb(6500).b, "above the white it is white")
        XCTAssertEqual(clampLightPx(3), 8)
        XCTAssertEqual(clampLightPx(100), 40)
        XCTAssertEqual(clampLightPx(20.6), 21, "the width is a whole number")
        XCTAssertEqual(clampLightK(1000), 2700)
        XCTAssertEqual(clampLightK(9000), 6500)
    }

    /// The mean brightness of a picture: black is 0, white is 1, and a
    /// picture that is not there is not dark.
    func testTheMeanBrightness() {
        XCTAssertEqual(meanLuma([0, 0, 0, 255]), 0, accuracy: 0.0001)
        XCTAssertEqual(meanLuma([255, 255, 255, 255]), 1, accuracy: 0.0001)
        XCTAssertEqual(meanLuma([]), 1, "no pixels: nothing to call dark")
        XCTAssertEqual(meanLuma([0, 0, 0, 255, 255, 255, 255, 255]), 0.5, accuracy: 0.0001)
    }

    /// The hint shows after two dark looks in a row, and a bright one starts
    /// the count again.
    func testTheDarkStreak() {
        XCTAssertEqual(darkStreak(0, luma: 0.1), 1)
        XCTAssertFalse(tooDark(darkStreak(0, luma: 0.1)), "one look is not enough")
        XCTAssertTrue(tooDark(darkStreak(1, luma: 0.1)), "two looks are")
        XCTAssertEqual(darkStreak(3, luma: 0.9), 0, "a bright one starts the count again")
        XCTAssertEqual(darkStreak(3, luma: 0.5), 0)
    }

    /// What this device remembers: the same shape the web keeps, and the
    /// defaults for anything missing or broken.
    func testThePreferences() {
        let prefs = LightPrefs.parse("{\"px\":30,\"k\":3200}")
        XCTAssertEqual(prefs.px, 30)
        XCTAssertEqual(prefs.k, 3200)

        let broken = LightPrefs.parse("not json")
        XCTAssertEqual(broken.px, lightDefaultPx)
        XCTAssertEqual(broken.k, lightDefaultK)

        let half = LightPrefs.parse("{\"px\":30}")
        XCTAssertEqual(half.px, 30)
        XCTAssertEqual(half.k, lightDefaultK, "the warmth that is missing is the default one")

        XCTAssertEqual(LightPrefs.parse(nil).px, lightDefaultPx)
    }

    /// The saved form goes back as it was saved.
    func testThePreferencesRoundTrip() {
        let prefs = LightPrefs(px: 30, k: 3200)
        let back = LightPrefs.parse(prefs.serialized())
        XCTAssertEqual(back.px, 30)
        XCTAssertEqual(back.k, 3200)
        XCTAssertTrue(prefs.serialized().contains("\"px\":30"), "the shape is the web's: \(prefs.serialized())")
    }
}
