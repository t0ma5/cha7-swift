// The names of my devices (shared/src/devices.ts, "Device names").
//
// Every device names itself from its platform ("cha7 for Mac"), and I can
// give any of my devices a name of my own. A name never reaches the server
// in clear: it travels as a `sync` item of op 'devname' to my own devices
// and is kept here, in backups and in a device link.
//
// The rules below are the TypeScript's, character for character: the newest
// change wins, a name the user typed beats the one the device gave itself,
// and a name is one line of at most 40 characters without control or format
// characters.

import Foundation

/// What a device knows about the name of one of my devices.
public struct DeviceNameEntry: Sendable, Equatable {
    /// The name the device gave itself.
    public var auto: String?
    /// When that name was set (ms).
    public var autoAt: Double?
    /// The name the user typed ('' once it was taken away again).
    public var name: String?
    /// When the user set it (ms).
    public var at: Double?
    /// An empty entry: a device this one has not heard of yet.
    public init(auto: String? = nil, autoAt: Double? = nil, name: String? = nil, at: Double? = nil) {
        self.auto = auto
        self.autoAt = autoAt
        self.name = name
        self.at = at
    }
}

/// One change of a name: what a `sync` item of op 'devname' says.
public struct DeviceNameChange: Sendable, Equatable {
    public var dev: String
    public var name: String
    /// true: the name the device gave itself; false: one the user typed.
    public var auto: Bool
    /// When it was set (ms).
    public var at: Double
    public init(dev: String, name: String, auto: Bool, at: Double) {
        self.dev = dev
        self.name = name
        self.auto = auto
        self.at = at
    }
}

/// The names of my devices: device id -> its names.
public typealias DeviceNames = [String: DeviceNameEntry]

/// What this device remembers about telling my other devices its own name.
public struct DeviceNameTold: Sendable, Equatable {
    public var name: String
    public var ids: [String]
    public init(name: String, ids: [String]) {
        self.name = name
        self.ids = ids
    }
}

/// The names of the devices of the account, and the rules that keep them
/// (shared/src/devices.ts, "Device names").
public enum Cha7DeviceNames {
    /// The longest device name, in characters.
    public static let maxNameChars = 40
    /// The names kept at most: the oldest go first.
    public static let maxNames = 32
    /// A name for a device the server does not list (yet, or any more) is
    /// kept this long.
    public static let keepMs: Double = 24 * 60 * 60 * 1000
    /// Where the names are kept on this device (the kv table's key).
    public static let namesKey = "deviceNames"
    /// Where the record of whom this device told is kept (the kv row).
    public static let toldKey = "deviceNameTold2"

    /// A device name, clean: one line, no control or format characters, at
    /// most `maxNameChars` characters.
    public static func clean(_ raw: String) -> String {
        // NFC first: two spellings of one name should clean to one string.
        let normalized = Array(raw.precomposedStringWithCanonicalMapping.unicodeScalars)

        // A line break or a tab is a space, not a joint: the name stays on
        // one line. (The TypeScript: [\t\n\v\f\r\p{Zl}\p{Zp}]+ -> " ")
        var oneLine: [Unicode.Scalar] = []
        oneLine.reserveCapacity(normalized.count)
        for s in normalized {
            if isLineBreak(s) { oneLine.append(" ") } else { oneLine.append(s) }
        }

        // The control and format characters go: they are invisible, and one
        // of them (a zero width joiner, a direction override) could make
        // two different names look like one.
        var kept: [Unicode.Scalar] = []
        kept.reserveCapacity(oneLine.count)
        for s in oneLine where !isInvisible(s) { kept.append(s) }

        // \s+ -> one space, then trim.
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(kept.count)
        var afterSpace = false
        for s in kept {
            if isJSWhitespace(s) {
                if !afterSpace { out.append(" "); afterSpace = true }
            } else {
                out.append(s)
                afterSpace = false
            }
        }
        var head = 0
        while head < out.count && isJSWhitespace(out[head]) { head += 1 }
        var tail = out.count
        while tail > head && isJSWhitespace(out[tail - 1]) { tail -= 1 }

        // At most `maxNameChars` characters, counted the way JavaScript
        // counts them: by code point, not by grapheme cluster (Names.swift
        // says why). A device and the web must cut the same name at the
        // same place, or they show different names for one device.
        var body = Array(out[head..<tail])
        if body.count > maxNameChars { body = Array(body.prefix(maxNameChars)) }
        // A cut may leave a space at the end: it goes too.
        while let last = body.last, isJSWhitespace(last) { body.removeLast() }
        return String(String.UnicodeScalarView(body))
    }

    /// The names as they are kept, cleaned: only well-formed entries, the
    /// newest first, at most `maxNames` of them.
    public static func cleanAll(_ x: JSONValue?) -> DeviceNames {
        guard let pairs = x?.object else { return [:] }
        var rows: [(id: String, entry: DeviceNameEntry, order: Int)] = []
        for (i, pair) in pairs.prefix(1000).enumerated() {
            guard FieldPattern.isDeviceId(pair.key), pair.value.object != nil else { continue }
            let fields = pair.value
            var entry = DeviceNameEntry()
            // The name the device gave itself: only with its time.
            if let raw = fields["auto"]?.stringValue {
                let auto = clean(raw)
                if !auto.isEmpty, let autoAt = stamp(fields["autoAt"]) {
                    entry.auto = auto
                    entry.autoAt = autoAt
                }
            }
            // A name the user typed: '' means "taken away again", and it
            // keeps its time, so an older name cannot come back.
            if let raw = fields["name"]?.stringValue, let at = stamp(fields["at"]) {
                entry.name = clean(raw)
                entry.at = at
            }
            // An entry without a time says nothing about when it was set.
            guard entry.autoAt != nil || entry.at != nil else { continue }
            rows.append((pair.key, entry, i))
        }
        // The newest first. Names that are as old as each other keep the
        // order they came in (the TypeScript's sort is stable).
        rows.sort { a, b in
            let ta = touched(a.entry), tb = touched(b.entry)
            if ta != tb { return ta > tb }
            return a.order < b.order
        }
        var out: DeviceNames = [:]
        for row in rows.prefix(maxNames) { out[row.id] = row.entry }
        return out
    }

    /// The names as they are written to the kv row.
    public static func encode(_ names: DeviceNames) -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = []
        // Sorted: the row is written as text, and two devices that keep the
        // same names must write the same bytes.
        for id in names.keys.sorted() {
            guard let entry = names[id] else { continue }
            var fields: [(key: String, value: JSONValue)] = []
            if let auto = entry.auto { fields.append(("auto", .string(auto))) }
            if let autoAt = entry.autoAt { fields.append(("autoAt", .number(autoAt))) }
            if let name = entry.name { fields.append(("name", .string(name))) }
            if let at = entry.at { fields.append(("at", .number(at))) }
            kv.append((id, .object(fields)))
        }
        return .object(kv)
    }

    /// Takes one change. The newest wins, by its time (never one in this
    /// device's future); of two with the same time, the name that sorts
    /// later. Returns the new record, or nil if nothing changed.
    public static func apply(_ names: DeviceNames, _ change: DeviceNameChange, now: Double) -> DeviceNames? {
        guard FieldPattern.isDeviceId(change.dev) else { return nil }
        guard isTime(change.at) else { return nil }
        let name = clean(change.name)
        // A device always has a name for itself.
        if change.auto && name.isEmpty { return nil }
        // Its clock may run ahead of mine: never place it in my future, or a
        // wrong clock would pin a name for good.
        let at = min(change.at, now)
        let had = names[change.dev] ?? DeviceNameEntry()
        let oldName = change.auto ? had.auto : had.name
        let oldAt = change.auto ? (had.autoAt ?? 0) : (had.at ?? 0)
        // The same time twice: the name that sorts later wins, so that every
        // device ends with the same name.
        if at < oldAt || (at == oldAt && jsStringCompare(name, oldName ?? "") <= 0) { return nil }
        var entry = had
        if change.auto {
            entry.auto = name
            entry.autoAt = at
        } else {
            entry.name = name
            entry.at = at
        }
        var next = names
        next[change.dev] = entry
        if next.count <= maxNames { return next }
        // Too many: the ones untouched longest go (never the one just set).
        let sorted = next.keys.sorted { a, b in
            let ta = touched(next[a] ?? entry), tb = touched(next[b] ?? entry)
            if ta != tb { return ta > tb }
            return a < b
        }
        var out: DeviceNames = [change.dev: entry]
        for id in sorted where id != change.dev {
            if out.count >= maxNames { break }
            out[id] = next[id] ?? entry
        }
        return out
    }

    /// The names without those of devices that are gone: not in the
    /// server's list and not touched for `keepMs`. Returns nil if nothing
    /// goes.
    public static func prune(_ names: DeviceNames, ids: [String], now: Double) -> DeviceNames? {
        var out: DeviceNames = [:]
        var cut = false
        for (id, entry) in names {
            // A name can arrive before the list names its device, so a name
            // that was touched recently stays.
            if ids.contains(id) || now - touched(entry) < keepMs {
                out[id] = entry
            } else {
                cut = true
            }
        }
        return cut ? out : nil
    }

    /// The name a person typed for a device, as it is kept.
    ///
    /// The one they wrote, unless it is the name the device gave itself: then
    /// my name for it goes away and its own shows again (the web's
    /// `renameDevice`).
    public static func typedName(_ raw: String, had: DeviceNameEntry?) -> String {
        let typed = clean(raw)
        return typed == clean(had?.auto ?? "") ? "" : typed
    }

    /// The name the app shows for a device of mine: the name the user
    /// typed, else the name the device gave itself, else "Device " and the
    /// first 4 characters of its id.
    public static func label(_ id: String, _ names: DeviceNames) -> String {
        let entry = names[id]
        let typed = (entry?.name).map { clean($0) } ?? ""
        if !typed.isEmpty { return typed }
        let auto = (entry?.auto).map { clean($0) } ?? ""
        if !auto.isEmpty { return auto }
        return "Device " + String(id.prefix(4))
    }

    /// Must this device tell its own name now? `others`: my other
    /// devices, by the server's list.
    public static func mustTell(_ told: JSONValue?, auto: String, others: [String]) -> Bool {
        // No name of our own, or nobody to tell: nothing to do.
        if auto.isEmpty || others.isEmpty { return false }
        guard let record = told, record.object != nil else { return true }
        guard record["name"]?.stringValue == auto else { return true }
        guard case .array(let ids)? = record["ids"] else { return true }
        let toldIds = ids.compactMap { $0.stringValue }
        return others.contains { !toldIds.contains($0) }
    }

    /// The record of whom this device told, as it is kept (the kv row).
    public static func toldJSON(_ told: DeviceNameTold) -> JSONValue {
        .object([("name", .string(told.name)), ("ids", .array(told.ids.map { .string($0) }))])
    }

    // MARK: - The rules underneath

    /// The largest whole number JavaScript counts exactly
    /// (`Number.MAX_SAFE_INTEGER`): a bigger time is not a time.
    private static let maxSafeInteger: Double = 9_007_199_254_740_991

    /// The time a value carries, if it carries one: a whole number,
    /// positive. Anything else is no time at all (the TypeScript's `stamp`).
    private static func stamp(_ x: JSONValue?) -> Double? {
        guard let d = x?.numberValue, isTime(d) else { return nil }
        return d
    }

    /// Is this a time? A whole number, positive, and inside the range
    /// JavaScript counts exactly.
    private static func isTime(_ t: Double) -> Bool {
        t == t.rounded() && t > 0 && t <= maxSafeInteger
    }

    /// When an entry was last touched: the newer of its two names.
    private static func touched(_ e: DeviceNameEntry) -> Double {
        max(e.at ?? 0, e.autoAt ?? 0)
    }

    /// Two names as JavaScript compares them: by UTF-16 code unit. Swift's
    /// own comparison would order some names the other way round, and the
    /// two devices of one account have to pick the same name.
    private static func jsStringCompare(_ a: String, _ b: String) -> Int {
        let x = Array(a.utf16), y = Array(b.utf16)
        for i in 0..<min(x.count, y.count) where x[i] != y[i] {
            return x[i] < y[i] ? -1 : 1
        }
        if x.count == y.count { return 0 }
        return x.count < y.count ? -1 : 1
    }

    /// A tab, a line break or a paragraph break: the characters that would
    /// make a name two lines.
    private static func isLineBreak(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x2028, 0x2029: return true
        default: return false
        }
    }

    /// \p{Cc} (control) and \p{Cf} (format): the characters that are
    /// invisible, or that make a name look like another one.
    private static func isInvisible(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format: return true
        default: return false
        }
    }

    /// The characters JavaScript's \s matches.
    private static func isJSWhitespace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680, 0x202f, 0x205f, 0x3000, 0xfeff: return true
        case 0x2000...0x200a, 0x2028, 0x2029: return true
        default: return false
        }
    }
}
