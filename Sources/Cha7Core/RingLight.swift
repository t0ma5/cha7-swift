// The light of a call: a frame of plain colour around the call screen that
// lights the face.
//
// The web has this in web/src/lib/ringlight.ts: the width of the frame (the
// brightness), the colour temperature (the warmth), and the maths that turns
// kelvin into a colour. Nothing here leaves the device, so it is all pure
// and can be checked without a camera.
//
// The preferences are this device's own, like the web keeps them in
// localStorage: they hold nothing private.

import Foundation

/// How wide the frame is, in points: the brightness of the light (the web's
/// LIGHT_MIN_PX).
public let lightMinPx = 8.0
/// The widest the frame may be (the web's LIGHT_MAX_PX).
public let lightMaxPx = 40.0
/// The width it starts at (the web's LIGHT_DEFAULT_PX).
public let lightDefaultPx = 22.0

/// The coldest colour, in kelvin (the web's LIGHT_MIN_K): a light bulb.
public let lightMinK = 2700.0
/// The warmest, in kelvin (the web's LIGHT_MAX_K): pure white.
public let lightMaxK = 6500.0
/// The colour it starts at (the web's LIGHT_DEFAULT_K).
public let lightDefaultK = 4000.0

/// The width of the frame, within its limits.
public func clampLightPx(_ value: Double) -> Double {
    guard value.isFinite else { return lightDefaultPx }
    return min(lightMaxPx, max(lightMinPx, value.rounded()))
}

/// The colour temperature, within its limits.
public func clampLightK(_ value: Double) -> Double {
    guard value.isFinite else { return lightDefaultK }
    return min(lightMaxK, max(lightMinK, value.rounded()))
}

/// The warmest colour (2700 K, a light bulb): amber-white. The coolest
/// (6500 K) is pure white.
private let lightWarm: [Double] = [255, 167, 87]

/// The colour of the light.
///
/// Between 2700 K (amber-white) and 6500 K (pure white), in even steps of
/// 1/K (mired): that is how warmth looks even to the eye.
public func kelvinToRgb(_ kelvin: Double) -> (r: Double, g: Double, b: Double) {
    let k = clampLightK(kelvin)
    // 1 warm, 0 white.
    let t = (1 / k - 1 / lightMaxK) / (1 / lightMinK - 1 / lightMaxK)
    func channel(_ index: Int) -> Double {
        (255 + (lightWarm[index] - 255) * t).rounded()
    }
    return (channel(0), channel(1), channel(2))
}

// ---------- the "Too dark?" hint ----------

/// The camera's picture is drawn this small to be measured.
public let darkW = 32
/// ... and this high.
public let darkH = 18
/// One look every so often.
public let darkEveryMs = 2000
/// Mean luma (0...1) under this is a dark picture.
public let darkBelow = 0.18
/// This many dark looks in a row before the hint shows.
public let darkLooks = 2

/// Mean luma of RGBA pixels, 0 (black) to 1 (white), Rec. 709 weights. No
/// pixels: 1 (nothing to call dark).
public func meanLuma(_ rgba: [Double]) -> Double {
    let count = rgba.count / 4
    guard count > 0 else { return 1 }
    var sum = 0.0
    for index in 0..<count {
        let at = index * 4
        sum += 0.2126 * rgba[at] + 0.7152 * rgba[at + 1] + 0.0722 * rgba[at + 2]
    }
    return sum / (Double(count) * 255)
}

/// Dark looks in a row, after one more look: a bright one starts the count
/// again.
public func darkStreak(_ streak: Int, luma: Double) -> Int {
    luma < darkBelow ? streak + 1 : 0
}

/// Whether the hint should show.
public func tooDark(_ streak: Int) -> Bool {
    streak >= darkLooks
}

// ---------- the preferences ----------

/// What this device remembers about the light: how wide the frame is and how
/// warm it is.
public struct LightPrefs: Sendable, Equatable {
    /// The width of the frame, in points.
    public var px: Double
    /// The colour temperature, in kelvin.
    public var k: Double

    public init(px: Double = lightDefaultPx, k: Double = lightDefaultK) {
        self.px = clampLightPx(px)
        self.k = clampLightK(k)
    }

    /// What was saved, or the defaults for anything missing or broken.
    public static func parse(_ raw: String?) -> LightPrefs {
        guard let raw, let value = JSONValue.tryParse(raw) else { return LightPrefs() }
        return LightPrefs(px: value["px"]?.numberValue ?? lightDefaultPx,
                          k: value["k"]?.numberValue ?? lightDefaultK)
    }

    /// The saved form, the same shape the web keeps.
    public func serialized() -> String {
        JSONValue.stringify(.object([("px", .number(px)), ("k", .number(k))]))
    }
}
