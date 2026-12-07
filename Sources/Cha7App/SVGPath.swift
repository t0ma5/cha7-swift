//
//  SVGPath.swift
//  cha7
//
//  The shape of the web's icons, in the language the web writes them: the "d"
//  of an SVG path. This is the reader of that language, the same one the
//  browser draws with, so the app's drawings are the web's drawings and not
//  an approximation of them.
//
//  The whole grammar: moveto (M m), lineto (L l), horizontal and vertical
//  (H h V v), curveto (C c), the smooth ones (S s), the quadratic ones
//  (Q q), their smooth version (T t), the arcs (A a) and closepath (Z z).
//  The arcs become cubic curves, the way the browser turns them, so the
//  curve that comes out is the curve that was drawn.
//
//  Foundation only, and no UI: this is the geometry, nothing else.
//

import Foundation

/// A point of a path.
struct SVGPoint {
    var x: Double
    var y: Double
}

/// One piece of a path, in absolute coordinates.
enum SVGElement {
    case move(SVGPoint)
    case line(SVGPoint)
    /// A cubic: the two controls and where it ends.
    case cubic(SVGPoint, SVGPoint, SVGPoint)
    case close
}

/// The box a path is drawn in: the viewBox of the icon.
struct SVGViewBox {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

/// A path, read.
struct SVGPath {
    /// The pieces of the path, in order.
    let elements: [SVGElement]

    /// The empty path.
    static let empty = SVGPath("")

    /// Reads the "d" of a path. What is not understood is left out, and the
    /// rest of the path is still drawn.
    init(_ d: String) {
        var reader = SVGPathReader(d)
        self.elements = reader.read()
    }

    /// The box the path draws in, with the curves included.
    var bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        var seen = false
        func mark(_ x: Double, _ y: Double) {
            seen = true
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }
        for element in elements {
            switch element {
            case .move(let p):
                mark(p.x, p.y)
            case .line(let p):
                mark(p.x, p.y)
            case .cubic(let c1, let c2, let p):
                mark(p.x, p.y)
                // The controls are not on the curve, but they bound it, and
                // the box of the curve is inside their box.
                mark(c1.x, c1.y)
                mark(c2.x, c2.y)
            case .close:
                break
            }
        }
        return seen ? (minX, minY, maxX, maxY) : nil
    }
}

// MARK: - The reader

/// The reader of the path language: a cursor over the string, the point
/// where it is, and the point where the last curve left it (the smooth
/// curves need it).
private struct SVGPathReader {
    private let chars: [Character]
    private var at = 0
    private var elements: [SVGElement] = []
    /// Where the pen is.
    private var current = SVGPoint(x: 0, y: 0)
    /// Where the current subpath started.
    private var origin = SVGPoint(x: 0, y: 0)
    /// The control of the last cubic, for the S and s.
    private var lastCubic: SVGPoint?
    /// The control of the last quadratic, for the T and t.
    private var lastQuadratic: SVGPoint?
    /// The command being read.
    private var command: Character?

    init(_ d: String) {
        self.chars = Array(d)
    }

    mutating func read() -> [SVGElement] {
        while true {
            skipSpaces()
            guard at < chars.count else { break }
            let c = chars[at]
            if isCommand(c) {
                command = c
                at += 1
            } else {
                // A number without a command in front of it: the M and m keep
                // reading as a line, and anything else is broken.
                guard var cmd = command else { break }
                if cmd == "M" { cmd = "L" }
                if cmd == "m" { cmd = "l" }
                command = cmd
            }
            guard let cmd = command else { break }
            switch cmd {
            case "M", "m": readMove(relative: cmd == "m")
            case "L", "l": readLine(relative: cmd == "l")
            case "H", "h": readHorizontal(relative: cmd == "h")
            case "V", "v": readVertical(relative: cmd == "v")
            case "C", "c": readCubic(relative: cmd == "c")
            case "S", "s": readSmoothCubic(relative: cmd == "s")
            case "Q", "q": readQuadratic(relative: cmd == "q")
            case "T", "t": readSmoothQuadratic(relative: cmd == "t")
            case "A", "a": readArc(relative: cmd == "a")
            case "Z", "z": readClose()
            default: return elements
            }
        }
        return elements
    }

    // MARK: The commands

    private mutating func readMove(relative: Bool) {
        guard let x = readNumber(), let y = readNumber() else { return }
        let p = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        elements.append(.move(p))
        current = p
        origin = p
        lastCubic = nil
        lastQuadratic = nil
    }

    private mutating func readLine(relative: Bool) {
        guard let x = readNumber(), let y = readNumber() else { return }
        let p = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        elements.append(.line(p))
        current = p
        lastCubic = nil
        lastQuadratic = nil
    }

    private mutating func readHorizontal(relative: Bool) {
        guard let x = readNumber() else { return }
        let p = SVGPoint(x: relative ? current.x + x : x, y: current.y)
        elements.append(.line(p))
        current = p
        lastCubic = nil
        lastQuadratic = nil
    }

    private mutating func readVertical(relative: Bool) {
        guard let y = readNumber() else { return }
        let p = SVGPoint(x: current.x, y: relative ? current.y + y : y)
        elements.append(.line(p))
        current = p
        lastCubic = nil
        lastQuadratic = nil
    }

    private mutating func readCubic(relative: Bool) {
        guard let x1 = readNumber(), let y1 = readNumber(),
              let x2 = readNumber(), let y2 = readNumber(),
              let x = readNumber(), let y = readNumber() else { return }
        let c1 = relative ? SVGPoint(x: current.x + x1, y: current.y + y1) : SVGPoint(x: x1, y: y1)
        let c2 = relative ? SVGPoint(x: current.x + x2, y: current.y + y2) : SVGPoint(x: x2, y: y2)
        let p = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        elements.append(.cubic(c1, c2, p))
        current = p
        lastCubic = c2
        lastQuadratic = nil
    }

    private mutating func readSmoothCubic(relative: Bool) {
        guard let x2 = readNumber(), let y2 = readNumber(),
              let x = readNumber(), let y = readNumber() else { return }
        // The first control is the mirror of the last one.
        let c1 = lastCubic.map { SVGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
        let c2 = relative ? SVGPoint(x: current.x + x2, y: current.y + y2) : SVGPoint(x: x2, y: y2)
        let p = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        elements.append(.cubic(c1, c2, p))
        current = p
        lastCubic = c2
        lastQuadratic = nil
    }

    private mutating func readQuadratic(relative: Bool) {
        guard let x1 = readNumber(), let y1 = readNumber(),
              let x = readNumber(), let y = readNumber() else { return }
        let q = relative ? SVGPoint(x: current.x + x1, y: current.y + y1) : SVGPoint(x: x1, y: y1)
        let p = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        // A quadratic is a cubic whose first control is the middle of the
        // start and the control.
        let c1 = SVGPoint(x: current.x + 2.0 / 3.0 * (q.x - current.x),
                          y: current.y + 2.0 / 3.0 * (q.y - current.y))
        let c2 = SVGPoint(x: p.x + 2.0 / 3.0 * (q.x - p.x),
                          y: p.y + 2.0 / 3.0 * (q.y - p.y))
        elements.append(.cubic(c1, c2, p))
        current = p
        lastQuadratic = q
        lastCubic = nil
    }

    private mutating func readSmoothQuadratic(relative: Bool) {
        guard let x = readNumber(), let y = readNumber() else { return }
        let q = lastQuadratic.map { SVGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
        let p = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        let c1 = SVGPoint(x: current.x + 2.0 / 3.0 * (q.x - current.x),
                          y: current.y + 2.0 / 3.0 * (q.y - current.y))
        let c2 = SVGPoint(x: p.x + 2.0 / 3.0 * (q.x - p.x),
                          y: p.y + 2.0 / 3.0 * (q.y - p.y))
        elements.append(.cubic(c1, c2, p))
        current = p
        lastQuadratic = q
        lastCubic = nil
    }

    private mutating func readArc(relative: Bool) {
        guard let rx = readNumber(), let ry = readNumber(), let rot = readNumber(),
              let large = readFlag(), let sweep = readFlag(),
              let x = readNumber(), let y = readNumber() else { return }
        let end = relative ? SVGPoint(x: current.x + x, y: current.y + y) : SVGPoint(x: x, y: y)
        readArcTo(from: current, to: end, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep)
    }

    private mutating func readClose() {
        elements.append(.close)
        current = origin
        lastCubic = nil
        lastQuadratic = nil
    }

    // MARK: The arcs

    /// An arc, from one point to another: the browser's own conversion, into
    /// cubic curves of at most a quarter of a turn.
    private mutating func readArcTo(from p0: SVGPoint, to p1: SVGPoint,
                                    rx rawRx: Double, ry rawRy: Double,
                                    rotation: Double, large: Bool, sweep: Bool) {
        var rx = abs(rawRx)
        var ry = abs(rawRy)
        if rx == 0 || ry == 0 {
            elements.append(.line(p1))
            current = p1
            return
        }
        let phi = rotation * Double.pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2
        let dy = (p0.y - p1.y) / 2
        let xp = cosPhi * dx + sinPhi * dy
        let yp = -sinPhi * dx + cosPhi * dy
        // The radii are grown when they are too small to hold the arc.
        let lambda = (xp * xp) / (rx * rx) + (yp * yp) / (ry * ry)
        if lambda > 1 {
            let k = sqrt(lambda)
            rx *= k
            ry *= k
        }
        let sign = (large != sweep) ? 1.0 : -1.0
        let numerator = rx * rx * ry * ry - rx * rx * yp * yp - ry * ry * xp * xp
        let denominator = rx * rx * yp * yp + ry * ry * xp * xp
        var factor = 0.0
        if denominator > 0 && numerator > 0 {
            factor = sign * sqrt(numerator / denominator)
        }
        let cxp = factor * rx * yp / ry
        let cyp = factor * -ry * xp / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
        let ux = (xp - cxp) / rx
        let uy = (yp - cyp) / ry
        let vx = (-xp - cxp) / rx
        let vy = (-yp - cyp) / ry
        let theta = angle(from: (1, 0), to: (ux, uy))
        var delta = angle(from: (ux, uy), to: (vx, vy))
        if !sweep && delta > 0 { delta -= 2 * Double.pi }
        if sweep && delta < 0 { delta += 2 * Double.pi }
        // A quarter of a turn at a time.
        let steps = max(1, Int(ceil(abs(delta) / (Double.pi / 2))))
        let step = delta / Double(steps)
        var from = p0
        var angleNow = theta
        for _ in 0..<steps {
            let next = angleNow + step
            let pB = onEllipse(cosPhi, sinPhi, rx, ry, cx, cy, next)
            let dA = onEllipseDerivative(cosPhi, sinPhi, rx, ry, angleNow)
            let dB = onEllipseDerivative(cosPhi, sinPhi, rx, ry, next)
            let alpha = 4.0 / 3.0 * tan(step / 4)
            let c1 = SVGPoint(x: from.x + alpha * dA.x, y: from.y + alpha * dA.y)
            let c2 = SVGPoint(x: pB.x - alpha * dB.x, y: pB.y - alpha * dB.y)
            elements.append(.cubic(c1, c2, pB))
            from = pB
            angleNow = next
        }
        current = p1
    }

    private func onEllipse(_ cosPhi: Double, _ sinPhi: Double,
                            _ rx: Double, _ ry: Double,
                            _ cx: Double, _ cy: Double, _ t: Double) -> SVGPoint {
        let x = rx * cos(t)
        let y = ry * sin(t)
        return SVGPoint(x: cosPhi * x - sinPhi * y + cx, y: sinPhi * x + cosPhi * y + cy)
    }

    private func onEllipseDerivative(_ cosPhi: Double, _ sinPhi: Double,
                                     _ rx: Double, _ ry: Double, _ t: Double) -> SVGPoint {
        let x = -rx * sin(t)
        let y = ry * cos(t)
        return SVGPoint(x: cosPhi * x - sinPhi * y, y: sinPhi * x + cosPhi * y)
    }

    private func angle(from u: (Double, Double), to v: (Double, Double)) -> Double {
        let dot = u.0 * v.0 + u.1 * v.1
        let len = sqrt((u.0 * u.0 + u.1 * u.1) * (v.0 * v.0 + v.1 * v.1))
        guard len > 0 else { return 0 }
        var a = acos(max(-1, min(1, dot / len)))
        if u.0 * v.1 - u.1 * v.0 < 0 { a = -a }
        return a
    }

    // MARK: The cursor

    private func isCommand(_ c: Character) -> Bool {
        "MmLlHhVvCcSsQqTtAaZz".contains(c)
    }

    private mutating func skipSpaces() {
        while at < chars.count {
            let c = chars[at]
            if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," {
                at += 1
            } else {
                break
            }
        }
    }

    private mutating func readNumber() -> Double? {
        skipSpaces()
        let start = at
        if at < chars.count && (chars[at] == "+" || chars[at] == "-") { at += 1 }
        var digits = false
        while at < chars.count && chars[at].isNumber { at += 1; digits = true }
        if at < chars.count && chars[at] == "." {
            at += 1
            while at < chars.count && chars[at].isNumber { at += 1; digits = true }
        }
        guard digits else {
            at = start
            return nil
        }
        // The exponent, when there is one.
        if at < chars.count && (chars[at] == "e" || chars[at] == "E") {
            let mark = at
            at += 1
            if at < chars.count && (chars[at] == "+" || chars[at] == "-") { at += 1 }
            var expDigits = false
            while at < chars.count && chars[at].isNumber { at += 1; expDigits = true }
            if !expDigits { at = mark }
        }
        let text = String(chars[start..<at])
        return Double(text)
    }

    /// The flags of an arc are a single character each, and they can be
    /// written without a space in between.
    private mutating func readFlag() -> Bool? {
        skipSpaces()
        guard at < chars.count else { return nil }
        let c = chars[at]
        if c == "0" {
            at += 1
            return false
        }
        if c == "1" {
            at += 1
            return true
        }
        return nil
    }
}
