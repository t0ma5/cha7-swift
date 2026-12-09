//
//  FAIcon.swift
//  cha7
//
//  The icons of the web, drawn.
//
//  The web draws its icons with the paths of Font Awesome (web/src/lib/fa.ts,
//  carried here in FA.swift) inside an svg with fill="currentColor". This
//  draws the same paths, with the same rule of the fill (the one of SVG: not
//  the even-odd one), with the color of the environment (the currentColor of
//  the web) and with the same rule of the size: the height is the size of
//  the text and the width follows the box of the icon.
//
//  So the app draws what the web draws, and not what macOS draws.
//

import SwiftUI

/// One of the web's icons, ready to be drawn.
final class FAIcon: Sendable {
    /// The box the icon is drawn in.
    let viewBox: SVGViewBox
    /// The path, already read.
    let path: SVGPath

    init(viewBox: SVGViewBox, d: String) {
        self.viewBox = viewBox
        self.path = SVGPath(d)
    }

    /// The width the icon takes at a given height: the proportion of its box.
    /// Some glyphs reach past their own box (the paperclip does), exactly as
    /// in the web, where the svg is drawn with overflow: visible.
    func width(for height: CGFloat) -> CGFloat {
        guard viewBox.height > 0 else { return height }
        return height * CGFloat(viewBox.width / viewBox.height)
    }
}

/// Where the icons that were already read are kept.
private final class FAIconCache: @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: FAIcon] = [:]

    func icon(_ name: String) -> FAIcon? {
        if let found = lock.withLock({ store[name] }) { return found }
        guard let raw = FA.raw[name] else { return nil }
        let made = FAIcon(viewBox: raw.viewBox, d: raw.d)
        lock.withLock { store[name] = made }
        return made
    }
}

/// The icons of the web.
enum FAStore {
    private static let cache = FAIconCache()

    /// The icon of that name, if the web has one.
    static func icon(_ name: String) -> FAIcon? {
        cache.icon(name)
    }
}

/// The sizes of the icons: the size of the text they sit next to (the
/// web draws them at 1em, so at the size of the words around them).
enum FaSize {
    static let tiny: CGFloat = 11
    static let tag: CGFloat = 12
    static let note: CGFloat = 12.8
    static let small: CGFloat = 13.6
    static let button: CGFloat = 14.7
    static let body: CGFloat = 16
    static let title: CGFloat = 28
}

/// One of the web's icons, at the size of the text around it.
struct FaIcon: View {
    /// The name of the icon, as the web names it.
    let name: String
    /// The height of the icon, in points: the size of the text.
    let size: CGFloat
    /// Always the web's own drawing, never the system's icon.
    ///
    /// The check of the icons (`scripts/fa-parity`) compares the app's
    /// drawing of the web's paths with the browser's, so it needs the path
    /// and not the symbol: with this on, the icon is drawn as the web draws
    /// it, whatever the system has for that job.
    var webOnly: Bool = false

    init(_ name: String, size: CGFloat, webOnly: Bool = false) {
        self.name = name
        self.size = size
        self.webOnly = webOnly
    }

    /// The height it is drawn at: the size of the text, which the app can
    /// make bigger, exactly as the web's rem does.
    private var height: CGFloat {
        #if FA_PARITY
        // The check of the icons draws them alone, without the app's text
        // size (it does not compile the whole app).
        return size
        #else
        return size * cha7TextScale.current
        #endif
    }

    var body: some View {
        // The icons of the interface are the system's (macos/UI-UX.md, step 7:
        // the glass refactor). The marks of the brand — the logo, Nearby, P2P —
        // are the web's own drawing, and so is every icon the system has no
        // name for.
        if !webOnly, let symbol = SFSymbols.symbol(for: name) {
            SfIcon(symbol, height: height)
        } else if let icon = FAStore.icon(name) {
            FaShape(icon: icon)
                .fill(style: FillStyle(eoFill: false))
                .frame(width: icon.width(for: height), height: height)
        } else {
            // An icon the web does not have keeps the drawing of the system.
            Image(systemName: name)
                .font(.system(size: height))
        }
    }
}

/// The radio of the web: a circle, with a dot in it when it is chosen (the
/// web draws it with the native control and its accent colour).
struct FaRadio: View {
    /// Whether it is the chosen one.
    let on: Bool
    /// The size of the circle.
    var size: CGFloat = FaSize.body

    var body: some View {
        ZStack {
            Circle().strokeBorder(lineWidth: 1.5)
            if on {
                Circle()
                    .fill(style: FillStyle())
                    .frame(width: size * 0.45, height: size * 0.45)
            }
        }
        .frame(width: size, height: size)
    }
}

/// The checkbox of the web: a square, with a tick in it when it is ticked.
struct FaCheck: View {
    /// Whether it is ticked.
    let on: Bool
    /// The size of the square.
    var size: CGFloat = FaSize.small

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).strokeBorder(lineWidth: 1.5)
            if on {
                FaIcon("check", size: size * 0.8)
            }
        }
        .frame(width: size, height: size)
    }
}

/// The shape of an icon: the path of the web, in the box it is drawn in.
private struct FaShape: Shape {
    let icon: FAIcon

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let box = icon.viewBox
        guard box.width > 0, box.height > 0 else { return path }
        let scaleX = rect.width / CGFloat(box.width)
        let scaleY = rect.height / CGFloat(box.height)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + CGFloat(x - box.x) * scaleX,
                    y: rect.minY + CGFloat(y - box.y) * scaleY)
        }
        for element in icon.path.elements {
            switch element {
            case .move(let p):
                path.move(to: point(p.x, p.y))
            case .line(let p):
                path.addLine(to: point(p.x, p.y))
            case .cubic(let c1, let c2, let p):
                path.addCurve(to: point(p.x, p.y),
                              control1: point(c1.x, c1.y),
                              control2: point(c2.x, c2.y))
            case .close:
                path.closeSubpath()
            }
        }
        return path
    }
}
