// The profile photo: the picture that says who somebody is.
//
// It is a square, 256 px on a side, under 10 KB, and it travels inside one
// sealed envelope (the `avatar` payload) to the accepted contacts and to
// the other devices of this account. The server never sees it.
//
// The rules are the web's (`shared/src/avatar.ts`) and they are already in
// the core (`Avatar`); what is here is the part that needs a picture: the
// crop, the encoding, and the check that what came out is what may be
// kept.

import AppKit
import ImageIO
import UniformTypeIdentifiers
import Cha7Core

/// A photo ready to be sent: its bytes, and what they are.
public struct EncodedAvatar: Sendable {
    /// The picture, as it travels (base64url).
    public var img: String
    /// What it is: a still WebP or a JPEG, and its size.
    public var info: AvatarInfo
}

/// The encoder of a profile photo (the app's half of the web's avatar).
public enum AvatarEncoder {
    /// Encodes a picture as a profile photo: a square of `Avatar.side` px,
    /// under `Avatar.maxBytes`.
    ///
    /// The picture is cut from the middle and scaled down, so a portrait
    /// and a landscape both become the square the app shows.
    public static func encode(_ image: CGImage) -> EncodedAvatar? {
        let square = cropSquare(image)
        guard let square else { return nil }
        // WebP first (it is the smaller of the two for a photo), and JPEG
        // when WebP is not available or does not fit.
        for mime in ["image/webp", "image/jpeg"] {
            guard let bytes = encode(square, mime: mime) else { continue }
            guard let info = Avatar.info([UInt8](bytes)) else { continue }
            return EncodedAvatar(img: Base64URL.encode(bytes), info: info)
        }
        return nil
    }

    /// The picture in a file, as a CGImage.
    public static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The square in the middle of a picture, at the side the app shows.
    public static func cropSquare(_ image: CGImage) -> CGImage? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        let side = min(w, h)
        guard let cut = image.cropping(to: CGRect(x: (w - side) / 2, y: (h - side) / 2,
                                                 width: side, height: side)) else { return nil }
        let scale = Double(Avatar.side) / Double(side)
        let target = CGSize(width: Avatar.side, height: Avatar.side)
        guard let scaled = resize(cut, to: target, scale: scale) else { return cut }
        return scaled
    }

    /// The square of a picture, chosen by the person, at the side the app
    /// shows.
    ///
    /// The editor's crop is the square that is kept: it is cut out of the
    /// picture and scaled down, so a portrait and a landscape both become
    /// the square the app shows.
    public static func cropSquare(_ image: CGImage, rect: EditRect) -> CGImage? {
        let cut = PhotoEdit.clipRect(rect, width: image.width, height: image.height)
        guard cut.w > 0, cut.h > 0,
              let piece = image.cropping(to: CGRect(x: cut.x, y: cut.y,
                                            width: cut.w, height: cut.h)) else { return nil }
        let side = min(piece.width, piece.height)
        let square = side == piece.width
            ? piece
            : (piece.cropping(to: CGRect(x: 0, y: 0, width: side, height: side)) ?? piece)
        let scale = Double(Avatar.side) / Double(side)
        let target = CGSize(width: Avatar.side, height: Avatar.side)
        return resize(square, to: target, scale: scale) ?? square
    }

    /// The picture at another size, drawn with its own context.
    private static func resize(_ image: CGImage, to size: CGSize, scale: Double) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// The bytes of a picture, in one of the two kinds the app accepts.
    private static func encode(_ image: CGImage, mime: String) -> Data? {
        let type: UTType = mime == "image/webp" ? .webP : .jpeg
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        let quality: CGFloat = mime == "image/webp" ? 0.8 : 0.7
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}