// The pixelation of a hidden rectangle (the web's `pixelate`).

import Foundation
import CoreGraphics

/// The pixels of a picture, as the editor works on them.
public enum Pixelate {
    /// Pixelates RGBA pixels in place: each `block` x `block` square becomes
    /// one flat colour (its average, coarsely rounded, fully opaque).
    ///
    /// Not a blur: what was inside a block can't be worked back out of one
    /// colour. A black box still hides more (it keeps nothing), which is
    /// why it is the default.
    public static func apply(_ pixels: inout [UInt8], width: Int, height: Int, block: Int) {
        let b = max(1, block)
        guard width > 0, height > 0, pixels.count >= width * height * 4 else { return }
        var by = 0
        while by < height {
            let y2 = min(height, by + b)
            var bx = 0
            while bx < width {
                let x2 = min(width, bx + b)
                var r = 0, g = 0, bl = 0, n = 0
                var y = by
                while y < y2 {
                    var x = bx
                    while x < x2 {
                        let i = (y * width + x) * 4
                        r += Int(pixels[i])
                        g += Int(pixels[i + 1])
                        bl += Int(pixels[i + 2])
                        n += 1
                        x += 1
                    }
                    y += 1
                }
                if n > 0 {
                    let cr = level(r, n)
                    let cg = level(g, n)
                    let cb = level(bl, n)
                    var y = by
                    while y < y2 {
                        var x = bx
                        while x < x2 {
                            let i = (y * width + x) * 4
                            pixels[i] = UInt8(cr)
                            pixels[i + 1] = UInt8(cg)
                            pixels[i + 2] = UInt8(cb)
                            pixels[i + 3] = 255
                            x += 1
                        }
                        y += 1
                    }
                }
                bx += b
            }
            by += b
        }
    }

    /// The average of a block, rounded to a step of the levels.
    private static func level(_ sum: Int, _ n: Int) -> Int {
        let value = Double(sum) / Double(n) / Double(PhotoEdit.pixelLevels)
        return min(255, Int((value * Double(PhotoEdit.pixelLevels)).rounded()))
    }
}