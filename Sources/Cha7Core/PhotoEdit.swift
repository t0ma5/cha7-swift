// The photo editor's steps (crop, rotate, hide a rectangle) and the
// geometry of each one. The port of the web client's `lib/photoedit.ts`.
//
// The geometry and the pixelation are pure and are what the tests pin
// down; the drawing itself is ImageIO's, in the app layer.

import Foundation

/// A rectangle of a picture, in whole pixels.
public struct EditRect: Sendable, Equatable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }
}

/// How a hidden rectangle is hidden: in black, or pixelated.
public enum HideMode: String, Sendable, Equatable {
    case black
    case pixel
}

/// One step of the editor.
public enum EditStep: Sendable, Equatable {
    /// Keep only this rectangle.
    case crop(EditRect)
    /// Turn the picture a quarter turn clockwise.
    case rotate
    /// Hide this rectangle.
    case hide(EditRect, HideMode)
}

/// The rules of the editor (the web's `lib/photoedit.ts`).
public enum PhotoEdit {
    /// A crop keeps at least this many pixels on each side.
    public static let minCrop = 16
    /// A hidden rectangle smaller than this (a slip of the finger) is not added.
    public static let minHide = 4

    private static func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
        return min(hi, max(lo, v))
    }

    /// The rectangle between two points of a drag, in whole pixels inside
    /// a W x H picture.
    ///
    /// `square`: the same width and height, growing from the first point
    /// towards the second, as large as the picture allows.
    public static func dragRect(x0: Int, y0: Int, x1: Int, y1: Int,
                                   width: Int, height: Int, square: Bool = false) -> EditRect {
        let ax = clamp(Int((Double(x0)).rounded()), 0, width)
        let ay = clamp(Int((Double(y0)).rounded()), 0, height)
        var bx = clamp(Int((Double(x1)).rounded()), 0, width)
        var by = clamp(Int((Double(y1)).rounded()), 0, height)
        if square {
            let side = min(abs(bx - ax), abs(by - ay))
            bx = ax + (bx < ax ? -side : side)
            by = ay + (by < ay ? -side : side)
        }
        return EditRect(x: min(ax, bx), y: min(ay, by), w: abs(bx - ax), h: abs(by - ay))
    }

    /// A rectangle cut down to what lies inside a W x H picture.
    public static func clipRect(_ r: EditRect, width: Int, height: Int) -> EditRect {
        let x = clamp(r.x, 0, width)
        let y = clamp(r.y, 0, height)
        let x2 = clamp(r.x + r.w, 0, width)
        let y2 = clamp(r.y + r.h, 0, height)
        return EditRect(x: x, y: y, w: max(0, x2 - x), h: max(0, y2 - y))
    }

    /// The rectangle moved by (dx, dy), kept whole inside the picture.
    public static func moveRect(_ r: EditRect, dx: Int, dy: Int,
                                   width: Int, height: Int) -> EditRect {
        return EditRect(x: clamp(r.x + dx, 0, max(0, width - r.w)),
                       y: clamp(r.y + dy, 0, max(0, height - r.h)),
                       w: r.w, h: r.h)
    }

    /// Whether a point is inside a rectangle.
    public static func inRect(_ r: EditRect, x: Int, y: Int) -> Bool {
        return x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h
    }

    /// Where a crop starts: the whole picture, or (square) the largest
    /// square in its middle.
    public static func startCrop(width: Int, height: Int, square: Bool) -> EditRect {
        if !square { return EditRect(x: 0, y: 0, w: width, h: height) }
        let side = min(width, height)
        return EditRect(x: (width - side) / 2, y: (height - side) / 2, w: side, h: side)
    }

    /// Can this selection be cropped to? (Big enough, and not simply the
    /// whole picture.)
    public static func canCrop(_ r: EditRect?, width: Int, height: Int) -> Bool {
        guard let r else { return false }
        return r.w >= minCrop && r.h >= minCrop
            && !(r.x == 0 && r.y == 0 && r.w == width && r.h == height)
    }

    /// The picture's size after these steps.
    public static func sizeAfter(width: Int, height: Int, steps: [EditStep]) -> (w: Int, h: Int) {
        var w = width
        var h = height
        for step in steps {
            switch step {
            case .crop(let r): w = r.w; h = r.h
            case .rotate: let t = w; w = h; h = t
            case .hide: break
            }
        }
        return (w, h)
    }

    /// The side of the blocks a pixelated rectangle is made of: big, so
    /// that at most about 6 blocks fit along its longer side whatever its
    /// size, and never under 24 px.
    public static func pixelBlock(_ r: EditRect) -> Int {
        return max(24, Int(ceil(Double(max(r.w, r.h)) / 6.0)))
    }

    /// Colours of a pixelated block are rounded to steps of this (out of
    /// 255): fine detail of the average goes too.
    public static let pixelLevels = 32
}