// The photo editor, drawn: the picture with its steps on it.
//
// The geometry of the steps is in the core (`PhotoEdit`, already ported and
// tested); what is here is the drawing: ImageIO instead of a canvas.
//
// The steps are applied to the pixels, in order, and the result is what is
// sent: a crop, a turn, and the hidden rectangles (in black or pixelated).

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Cha7Core

/// The drawing of a picture with its steps on it.
///
/// A Mac has no canvas, but it has CoreGraphics: the pixels go into a
/// context, the steps are applied on it, and the result is a new picture.
enum PhotoDraw {
    /// The picture of a file, as a CGImage.
    static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The picture of some bytes, as a CGImage.
    static func image(bytes: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A picture with the steps on it.
    ///
    /// The same order as the web's `renderSteps`: the base picture first,
    /// and then every step in turn. A step that does not fit the picture is
    /// skipped, and the picture keeps going.
    static func render(_ base: CGImage, steps: [EditStep]) -> CGImage {
        var current = base
        for step in steps {
            switch step {
            case .crop(let r):
                let rect = PhotoEdit.clipRect(r, width: current.width, height: current.height)
                guard rect.w > 0, rect.h > 0,
                      let cut = current.cropping(to: CGRect(x: rect.x, y: rect.y,
                                                     width: rect.w, height: rect.h)) else { break }
                current = cut
            case .rotate:
                current = rotate(current) ?? current
            case .hide(let r, let mode):
                current = hide(current, rect: r, mode: mode)
            }
        }
        return current
    }

    /// The picture a quarter turn clockwise.
    static func rotate(_ image: CGImage) -> CGImage? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        guard let context = context(width: h, height: w) else { return nil }
        // A quarter turn clockwise: the picture's left edge becomes the top.
        context.translateBy(x: 0, y: CGFloat(h))
        context.rotate(by: .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    /// The picture with a rectangle hidden in it.
    static func hide(_ image: CGImage, rect: EditRect, mode: HideMode) -> CGImage {
        let r = PhotoEdit.clipRect(rect, width: image.width, height: image.height)
        guard r.w > 0, r.h > 0 else { return image }
        guard let context = context(width: image.width, height: image.height) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        switch mode {
        case .black:
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: r.x, y: r.y, width: r.w, height: r.h))
        case .pixel:
            // The pixels of the rectangle, pixelated in place: what was
            // inside a block cannot be worked back out of one colour.
            guard let cut = image.cropping(to: CGRect(x: r.x, y: r.y, width: r.w, height: r.h)),
                  let pixels = rgba(cut) else { break }
            var data = pixels
            Pixelate.apply(&data, width: r.w, height: r.h, block: PhotoEdit.pixelBlock(r))
            guard let flat = picture(fromRGBA: data, width: r.w, height: r.h) else { break }
            context.draw(flat, in: CGRect(x: r.x, y: r.y, width: r.w, height: r.h))
        }
        return context.makeImage() ?? image
    }

    /// The bytes of a picture, encoded the way every photo is encoded.
    ///
    /// The web client re-encodes the edited picture (`encodeCanvas`), and
    /// the bytes that go out are the re-encoded ones: the metadata of the
    /// original (the GPS of a phone photo) does not travel.
    static func encode(_ image: CGImage, mime: String) -> Data? {
        let type: UTType = mime == "image/webp" ? .webP : .jpeg
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        let quality: CGFloat = mime == "image/webp" ? 0.8 : 0.85
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// The picture of some bytes, decoded at its own size.
    static func decode(_ data: Data) -> CGImage? { image(bytes: data) }

    // ---------- the pixels ----------

    /// A context of a picture's own size.
    private static func context(width: Int, height: Int) -> CGContext? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                          bytesPerRow: 0, space: colorSpace,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The pixels of a picture, as RGBA bytes.
    private static func rgba(_ image: CGImage) -> [UInt8]? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return data
    }

    /// A picture out of RGBA bytes.
    private static func picture(fromRGBA data: [UInt8], width: Int, height: Int) -> CGImage? {
        guard data.count >= width * height * 4 else { return nil }
        var bytes = data
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        guard let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        return ctx.makeImage()
    }
}
