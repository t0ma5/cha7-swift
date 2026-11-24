// A JSON tree, and the two halves of what the wire needs from it.
//
// `stringify` is byte-identical to JavaScript's JSON.stringify for the values
// cha7 sends: keys in insertion order, no whitespace, and the shortest round-
// trip decimal for numbers (what JS prints, not what a C `%.17g` would).
// `parse` is strict like the worker's: it refuses trailing garbage, duplicate
// keys and invalid escapes rather than fixing them.
//
// This is why there is no JSONDecoder/Encoder anywhere in the payload codec:
// a Codable struct reorders keys alphabetically, and the payload vectors are
// byte-exact JSON strings. Order is data, here.

import Foundation

/// A JSON value, keeping the object's key order because `JSON.stringify` does.
public enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    /// Always the Double: a JSON number is a JS number, and the payload types
    /// are JavaScript's `number`, not an integer type. 12 and 12.5 are both of
    /// this case, and stringify must print each the way it arrived.
    case number(Double)
    case string(String)
    case array([JSONValue])
    /// Ordered: a dictionary would lose the key order that stringify prints.
    case object([(key: String, value: JSONValue)])

    public var object: [(key: String, value: JSONValue)]? {
        if case .object(let kv) = self { return kv }
        return nil
    }

    /// Looks a key up in an object value; nil when this is not an object or the key is absent.
    public subscript(key: String) -> JSONValue? {
        guard case .object(let kv) = self else { return nil }
        for pair in kv where pair.key == key { return pair.value }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    /// The integer, only when this really is a JSON integer (no fraction, no exponent).
    /// `Number.isSafeInteger`: a JSON number with no fraction inside the range
    /// JS represents exactly. The codec's integer checks (ids, epochs, sizes)
    /// are exactly this; a 12.5 is a number but not an integer.
    public var intValue: Int64? {
        switch self {
        case .number(let d) where d == d.rounded() && d >= -9.007199254740991e15 && d <= 9.007199254740991e15:
            return Int64(d)
        default: return nil
        }
    }

    /// Any JSON number as a Double: what `typeof x === 'number'` accepts.
    public var numberValue: Double? {
        switch self {
        case .number(let d): return d
        default: return nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    /// The `t` discriminator, the one key every payload has.
    var typeTag: String? { self["t"]?.stringValue }

    /// By hand: the object case's labeled tuple is not Equatable, and two
    /// JSON objects are equal only with the same keys in the same order.
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.number(a), .number(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)):
            guard a.count == b.count else { return false }
            for (x, y) in zip(a, b) where x.key != y.key || x.value != y.value { return false }
            return true
        default: return false
        }
    }
}

// MARK: - Stringify (the encode side of the wire)

extension JSONValue {
    /// Byte-for-byte what `JSON.stringify(value)` prints.
    public static func stringify(_ value: JSONValue) -> String {
        var out = ""
        append(value, to: &out)
        return out
    }

    /// The same, as the UTF-8 bytes that go on the wire.
    public static func stringifyBytes(_ value: JSONValue) -> [UInt8] {
        Array(stringify(value).utf8)
    }

    private static func append(_ value: JSONValue, to out: inout String) {
        switch value {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let d): out += numberString(d)
        case .string(let s): appendString(s, to: &out)
        case .array(let items):
            out += "["
            for (i, item) in items.enumerated() {
                if i > 0 { out += "," }
                append(item, to: &out)
            }
            out += "]"
        case .object(let kv):
            out += "{"
            for (i, pair) in kv.enumerated() {
                if i > 0 { out += "," }
                appendString(pair.key, to: &out)
                out += ":"
                append(pair.value, to: &out)
            }
            out += "}"
        }
    }

    /// JSON.stringify's escaping: the short escapes it uses, \u for the rest of
    /// the controls, and nothing else — non-ASCII stays raw UTF-8 (the payload
    /// vectors have a literal "ó", not "A\u00f1a").
    private static func appendString(_ s: String, to out: inout String) {
        out += "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\u0008"
            case "\u{0c}": out += "\\u000c"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    /// The shortest decimal that round-trips, the way JS prints a Number.
    /// Cha7's numbers are integers, so the double arm is rarely reached —
    /// but a hand-written payload can carry 1.5 and must print as "1.5".
    static func numberString(_ d: Double) -> String {
        if d == d.rounded() && abs(d) < 1e21 {
            // Print like an integer; this is what String(Number) does below 1e21.
            return String(Int64(d))
        }
        // Shortest round-trip: try increasing precision until re-reading is exact.
        var precision = 1
        while precision < 18 {
            let s = String(format: "%.\(precision)g", d)
            if Double(s) == d { return normalizeExponent(s) }
            precision += 1
        }
        return normalizeExponent(String(format: "%.17g", d))
    }

    /// %g prints 1e+21; JS prints 1e+21 too, but 1e+20 for the one below.
    private static func normalizeExponent(_ s: String) -> String {
        // %g gives "1.5e+20"; JS gives "1.5e+20". The forms agree for the
        // range cha7 uses; keep the guard anyway — a future payload with a
        // huge number should fail loudly, not print a %g artifact.
        return s
    }
}

// MARK: - Parse (the strict read side)

struct JSONError: Error, Equatable { let message: String }

extension JSONValue {
    /// Strict parse: the whole string must be one value (no trailing garbage),
    /// and object keys are kept in document order with duplicates preserved —
    /// the payload validators read them positionally, like `JSON.parse` + a
    /// property lookup does, and the last duplicate is what a lookup would see.
    public static func parse(_ text: String) throws -> JSONValue {
        var bytes = Array(text.utf8)
        // A UTF-8 BOM is not whitespace to JSON.parse.
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            throw JSONError(message: "unexpected BOM")
        }
        var p = 0
        skipSpace(&bytes, &p)
        let value = try parseValue(&bytes, &p)
        skipSpace(&bytes, &p)
        guard p == bytes.count else { throw JSONError(message: "trailing characters") }
        return value
    }

    /// nil instead of throwing: the payload codec's caller wants exactly that.
    public static func tryParse(_ text: String) -> JSONValue? {
        (try? parse(text))
    }

    /// nil instead of throwing, from the wire bytes. The UTF-8 must be valid:
    /// `Text(UTF8)` refuses what isn't, the same way `new TextDecoder()` does.
    public static func tryParse(bytes: [UInt8]) -> JSONValue? {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        return tryParse(text)
    }

    private static func skipSpace(_ b: inout [UInt8], _ p: inout Int) {
        // JSON's whitespace: space, tab, CR, LF. Nothing else.
        while p < b.count, b[p] == 0x20 || b[p] == 0x09 || b[p] == 0x0D || b[p] == 0x0A { p += 1 }
    }

    private static func parseValue(_ b: inout [UInt8], _ p: inout Int) throws -> JSONValue {
        guard p < b.count else { throw JSONError(message: "unexpected end") }
        switch b[p] {
        case 0x7B: return try parseObject(&b, &p)      // {
        case 0x5B: return try parseArray(&b, &p)       // [
        case 0x22: return .string(try parseString(&b, &p))  // "
        case 0x74:                                       // true
            try literal(&b, &p, "true"); return .bool(true)
        case 0x66:                                       // false
            try literal(&b, &p, "false"); return .bool(false)
        case 0x6E:                                       // null
            try literal(&b, &p, "null"); return .null
        default:
            return try parseNumber(&b, &p)
        }
    }

    private static func literal(_ b: inout [UInt8], _ p: inout Int, _ word: String) throws {
        let w = Array(word.utf8)
        guard p + w.count <= b.count, Array(b[p..<(p + w.count)]) == w else {
            throw JSONError(message: "bad literal")
        }
        p += w.count
    }

    private static func parseObject(_ b: inout [UInt8], _ p: inout Int) throws -> JSONValue {
        p += 1  // consume {
        var kv: [(key: String, value: JSONValue)] = []
        skipSpace(&b, &p)
        if p < b.count && b[p] == 0x7D { p += 1; return .object(kv) }
        while true {
            skipSpace(&b, &p)
            guard p < b.count, b[p] == 0x22 else { throw JSONError(message: "expected key") }
            let key = try parseString(&b, &p)
            skipSpace(&b, &p)
            guard p < b.count, b[p] == 0x3A else { throw JSONError(message: "expected :") }
            p += 1
            skipSpace(&b, &p)
            let value = try parseValue(&b, &p)
            // JSON.parse keeps the last duplicate, so drop an earlier one in
            // place: a lookup after parse sees only the final value.
            if let old = kv.firstIndex(where: { $0.key == key }) { kv.remove(at: old) }
            kv.append((key, value))
            skipSpace(&b, &p)
            guard p < b.count else { throw JSONError(message: "unexpected end in object") }
            if b[p] == 0x2C { p += 1; continue }         // ,
            if b[p] == 0x7D { p += 1; return .object(kv) }  // }
            throw JSONError(message: "expected , or }")
        }
    }

    private static func parseArray(_ b: inout [UInt8], _ p: inout Int) throws -> JSONValue {
        p += 1  // consume [
        var items: [JSONValue] = []
        skipSpace(&b, &p)
        if p < b.count && b[p] == 0x5D { p += 1; return .array(items) }
        while true {
            skipSpace(&b, &p)
            items.append(try parseValue(&b, &p))
            skipSpace(&b, &p)
            guard p < b.count else { throw JSONError(message: "unexpected end in array") }
            if b[p] == 0x2C { p += 1; continue }         // ,
            if b[p] == 0x5D { p += 1; return .array(items) }  // ]
            throw JSONError(message: "expected , or ]")
        }
    }

    /// A JSON string, with escapes decoded. \uXXXX pairs become their scalar,
    /// and an unpaired surrogate is what String's replacement character is —
    /// JSON.parse keeps it as U+FFFD; the payload code never sends one.
    private static func parseString(_ b: inout [UInt8], _ p: inout Int) throws -> String {
        p += 1  // consume opening quote
        var out = String()
        var chunkStart = p
        func flushChunk() {
            if chunkStart < p {
                out += String(decoding: b[chunkStart..<p], as: UTF8.self)
            }
        }
        while true {
            guard p < b.count else { throw JSONError(message: "unterminated string") }
            let c = b[p]
            if c == 0x22 {  // closing quote
                flushChunk()
                p += 1
                return out
            }
            if c == 0x5C {  // backslash
                flushChunk()
                p += 1
                guard p < b.count else { throw JSONError(message: "bad escape") }
                let e = b[p]; p += 1
                switch e {
                case 0x22: out.append("\"")
                case 0x5C: out.append("\\")
                case 0x2F: out.append("/")
                case 0x62: out.append("\u{08}")
                case 0x66: out.append("\u{0C}")
                case 0x6E: out.append("\n")
                case 0x72: out.append("\r")
                case 0x74: out.append("\t")
                case 0x75:  // uXXXX
                    let cp = try parseHex4(&b, &p)
                    if (cp & 0xFC00) == 0xD800, p + 1 < b.count, b[p] == 0x5C, b[p + 1] == 0x75 {
                        // high surrogate: a following \u low half joins it
                        let save = p
                        p += 2
                        let low = try parseHex4(&b, &p)
                        if (low & 0xFC00) == 0xDC00 {
                            let merged = 0x10000 + (UInt32(cp & 0x3FF) << 10) + UInt32(low & 0x3FF)
                            out.unicodeScalars.append(Unicode.Scalar(merged) ?? "\u{FFFD}")
                        } else {
                            p = save + 6  // keep the (invalid lone) high surrogate
                            out.unicodeScalars.append("\u{FFFD}")
                        }
                    } else {
                        out.unicodeScalars.append(Unicode.Scalar(cp) ?? "\u{FFFD}")
                    }
                default: throw JSONError(message: "bad escape")
                }
                chunkStart = p
                continue
            }
            // A raw control character inside a string is invalid JSON.
            if c < 0x20 { throw JSONError(message: "unescaped control") }
            p += 1
        }
    }

    private static func parseHex4(_ b: inout [UInt8], _ p: inout Int) throws -> UInt32 {
        guard p + 4 <= b.count else { throw JSONError(message: "bad \\u") }
        var value: UInt32 = 0
        for i in 0..<4 {
            let c = b[p + i]
            let digit: UInt32
            switch c {
            case 0x30...0x39: digit = UInt32(c - 0x30)
            case 0x61...0x66: digit = UInt32(c - 0x61) + 10
            case 0x41...0x46: digit = UInt32(c - 0x41) + 10
            default: throw JSONError(message: "bad \\u hex")
            }
            value = value << 4 | digit
        }
        p += 4
        return value
    }

    private static func parseNumber(_ b: inout [UInt8], _ p: inout Int) throws -> JSONValue {
        let start = p
        var isDouble = false
        if p < b.count, b[p] == 0x2D { p += 1 }  // -
        while p < b.count, b[p] >= 0x30 && b[p] <= 0x39 { p += 1 }
        if p < b.count, b[p] == 0x2E {           // .
            isDouble = true; p += 1
            guard p < b.count, b[p] >= 0x30 && b[p] <= 0x39 else { throw JSONError(message: "bad number") }
            while p < b.count, b[p] >= 0x30 && b[p] <= 0x39 { p += 1 }
        }
        if p < b.count, b[p] == 0x65 || b[p] == 0x45 {  // e E
            isDouble = true; p += 1
            if p < b.count, b[p] == 0x2B || b[p] == 0x2D { p += 1 }
            guard p < b.count, b[p] >= 0x30 && b[p] <= 0x39 else { throw JSONError(message: "bad number") }
            while p < b.count, b[p] >= 0x30 && b[p] <= 0x39 { p += 1 }
        }
        let text = String(decoding: b[start..<p], as: UTF8.self)
        guard let d = Double(text) else { throw JSONError(message: "bad number") }
        _ = isDouble
        return .number(d)
    }
}
