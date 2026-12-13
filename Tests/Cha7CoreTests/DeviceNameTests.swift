// The names of my devices (shared/src/devices.ts, "Device names"), and the
// `sync` item of op 'devname' that carries them between my devices.
// Mirrors scripts/devname-test.ts, the TypeScript's own test of the same
// thing: cleaning, the newest-wins rule, what is kept, the name shown, and
// when a device tells its own name. No server, no clock, no device.

import Foundation
import XCTest
@testable import Cha7Core

final class DeviceNameTests: XCTestCase {
    /// Three devices of one account: the ids are the server's (22 base64url
    /// characters).
    private let a = "dev" + String(repeating: "A", count: 19)
    private let b = "dev" + String(repeating: "B", count: 19)
    private let c = "dev" + String(repeating: "C", count: 19)
    /// My own account key.
    private let me = String(repeating: "M", count: 43)
    /// A moment in UTC, in milliseconds.
    private let t = 1_800_000_000_000.0

    // ---------- cleaning ----------

    func testTheNameIsCleaned() throws {
        // A tab or a line break is a space: the name stays on one line.
        XCTAssertEqual(Cha7DeviceNames.clean("My\r\nphone\tblue"), "My phone blue")
        // The control characters go.
        XCTAssertEqual(Cha7DeviceNames.clean("Lap\u{0}top\u{7}\u{1B}[31m"), "Laptop[31m")
        // The format characters go too (zero width, a direction override, a
        // BOM): they are invisible, and they could make two names look like
        // one.
        XCTAssertEqual(Cha7DeviceNames.clean("Pho\u{200B}ne\u{202E}\u{FEFF}\u{2066}x"), "Phonex")
        // Runs of whitespace are one space, and the name is trimmed.
        XCTAssertEqual(Cha7DeviceNames.clean("   My   work    laptop  "), "My work laptop")
        // At most 40 characters.
        XCTAssertEqual(Cha7DeviceNames.clean(String(repeating: "x", count: 100)),
                       String(repeating: "x", count: 40))
        // A cut never leaves a space at the end.
        XCTAssertEqual(Cha7DeviceNames.clean(String(repeating: "x", count: 39) + " yz"),
                       String(repeating: "x", count: 39))
        // The count is in characters, not bytes: an emoji is one character.
        let phones = Cha7DeviceNames.clean(String(repeating: "\u{1F4F1}", count: 60))
        XCTAssertEqual(phones.unicodeScalars.count, 40)
        // Other scripts and emoji stay.
        XCTAssertEqual(Cha7DeviceNames.clean("\u{041C}\u{043E}\u{0439} \u{0442}\u{0435}\u{043B}\u{0435}\u{0444}\u{043E}\u{043D} \u{1F4F1}"),
                       "\u{041C}\u{043E}\u{0439} \u{0442}\u{0435}\u{043B}\u{0435}\u{0444}\u{043E}\u{043D} \u{1F4F1}")
    }

    // ---------- what is kept ----------

    func testWhatIsKept() throws {
        let raw = JSONValue.object([
            (key: a, value: .object([("auto", .string("Chrome on Windows")), ("autoAt", .number(t)),
                                     ("name", .string("Work\u{0} laptop")), ("at", .number(t + 1))])),
            (key: b, value: .object([("name", .string("")), ("at", .number(t + 2))])),
            // No time: nothing is known about when this name was set.
            (key: c, value: .object([("auto", .string("Safari on iPhone"))])),
            // Not a device id.
            (key: "short", value: .object([("name", .string("x")), ("at", .number(t))])),
        ])
        let names = Cha7DeviceNames.cleanAll(raw)
        // Only the well-formed entries are kept, and they are cleaned.
        XCTAssertEqual(Set(names.keys), Set([a, b]))
        XCTAssertEqual(names[a]?.auto, "Chrome on Windows")
        XCTAssertEqual(names[a]?.autoAt, t)
        XCTAssertEqual(names[a]?.name, "Work laptop")
        XCTAssertEqual(names[a]?.at, t + 1)
        // A name taken away is kept as taken away, with its time.
        XCTAssertEqual(names[b]?.name, "")
        XCTAssertEqual(names[b]?.at, t + 2)
        // Junk gives no names.
        XCTAssertTrue(Cha7DeviceNames.cleanAll(nil).isEmpty)
        XCTAssertTrue(Cha7DeviceNames.cleanAll(JSONValue.string("x")).isEmpty)
        XCTAssertTrue(Cha7DeviceNames.cleanAll(JSONValue.array([])).isEmpty)
        // At most 32 names are kept: the newest.
        var many: [(key: String, value: JSONValue)] = []
        for i in 0..<100 {
            many.append((key: "k" + String(format: "%03d", i) + String(repeating: "z", count: 18),
                         value: .object([("name", .string("n\(i)")), ("at", .number(t + Double(i)))])))
        }
        let cut = Cha7DeviceNames.cleanAll(JSONValue.object(many))
        XCTAssertEqual(cut.count, 32)
        XCTAssertNotNil(cut[many[99].key], "the newest is kept")
        XCTAssertNil(cut[many[0].key], "the oldest goes")
    }

    // ---------- the newest wins ----------

    func testTheNewestWins() throws {
        var names: DeviceNames = [:]
        // A first name is taken.
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Chrome on Windows", auto: true, at: t), now: t + 1000))
        XCTAssertEqual(names[a]?.auto, "Chrome on Windows")
        XCTAssertEqual(names[a]?.autoAt, t)
        // The same again changes nothing.
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Chrome on Windows", auto: true, at: t), now: t + 1000))
        // An older one is ignored.
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Firefox on Windows", auto: true, at: t - 1), now: t + 1000))
        XCTAssertEqual(names[a]?.auto, "Chrome on Windows")
        // A newer one wins.
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Edge on Windows", auto: true, at: t + 1), now: t + 1000))
        XCTAssertEqual(names[a]?.auto, "Edge on Windows")
        XCTAssertEqual(names[a]?.autoAt, t + 1)
        // A typed name is its own thing: it lives beside the device's own,
        // whatever its time.
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Work laptop", auto: false, at: t - 500), now: t + 1000))
        XCTAssertEqual(names[a]?.name, "Work laptop")
        XCTAssertEqual(names[a]?.auto, "Edge on Windows")
        // A device always has a name for itself.
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "", auto: true, at: t + 5), now: t + 1000))
        // A bad device id or time is refused.
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: "short", name: "x", auto: false, at: t), now: t + 1000))
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "x", auto: false, at: 0), now: t + 1000))
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "x", auto: false, at: 1.5), now: t + 1000))
        // A time in the future counts as now: a clock that runs ahead pins
        // nothing.
        let ahead = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Ahead", auto: false, at: t + 10_000), now: t + 100))
        XCTAssertEqual(ahead[a]?.at, t + 100)
    }

    func testTheSameTimeTwice() throws {
        // The name that sorts later wins, so that every device of the account
        // ends with the same name.
        var names = try XCTUnwrap(Cha7DeviceNames.apply(
            [:], DeviceNameChange(dev: a, name: "alpha", auto: false, at: t), now: t + 1000))
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "beta", auto: false, at: t), now: t + 1000))
        XCTAssertEqual(names[a]?.name, "beta")
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "alpha", auto: false, at: t), now: t + 1000))
        XCTAssertEqual(names[a]?.name, "beta")
    }

    func testManyNamesMakeRoom() throws {
        // Too many: the ones untouched longest go, never the one just set.
        var many: DeviceNames = [:]
        for i in 0..<40 {
            let id = "d" + String(format: "%03d", i) + String(repeating: "x", count: 18)
            many = Cha7DeviceNames.apply(
                many, DeviceNameChange(dev: id, name: "Phone \(i)", auto: false, at: t + Double(i)),
                now: t + 1000) ?? many
        }
        XCTAssertEqual(many.count, 32)
        XCTAssertNotNil(many["d039" + String(repeating: "x", count: 18)], "the newest is kept")
        XCTAssertNil(many["d000" + String(repeating: "x", count: 18)], "the oldest goes")
        // The one just set stays, however old its time.
        let late = try XCTUnwrap(Cha7DeviceNames.apply(
            many, DeviceNameChange(dev: "old" + String(repeating: "y", count: 19), name: "Late news", auto: false, at: t - 99),
            now: t + 1000))
        XCTAssertEqual(late.count, 32)
        XCTAssertEqual(late["old" + String(repeating: "y", count: 19)]?.name, "Late news")
        XCTAssertNil(late["d008" + String(repeating: "x", count: 18)], "the oldest one goes instead")
    }

    // ---------- names of devices that are gone ----------

    func testNamesOfDevicesThatAreGone() throws {
        let names: DeviceNames = [
            a: DeviceNameEntry(auto: "Chrome on Windows", autoAt: t),
            b: DeviceNameEntry(name: "Old phone", at: t),
            c: DeviceNameEntry(auto: "Firefox on Linux", autoAt: t + Cha7DeviceNames.keepMs),
        ]
        let now = t + Cha7DeviceNames.keepMs + 5
        // Every device is listed: nothing goes.
        XCTAssertNil(Cha7DeviceNames.prune(names, ids: [a, b, c], now: now))
        // A device that is gone and untouched loses its name...
        let cut = try XCTUnwrap(Cha7DeviceNames.prune(names, ids: [a], now: now))
        XCTAssertNotNil(cut[a], "a listed device keeps its name")
        XCTAssertNil(cut[b], "a gone device loses it")
        // ...but one named just now stays: its entry in the list may still
        // come.
        XCTAssertNotNil(cut[c])
        // A listed device keeps its name however old it is.
        XCTAssertNil(Cha7DeviceNames.prune([a: DeviceNameEntry(auto: "x", autoAt: 1)], ids: [a], now: now))
    }

    // ---------- the name shown ----------

    func testTheNameShown() throws {
        // No name known: "Device" and the first 4 characters of the id.
        XCTAssertEqual(Cha7DeviceNames.label(a, [:]), "Device " + String(a.prefix(4)))
        // The device's own name.
        XCTAssertEqual(Cha7DeviceNames.label(a, [a: DeviceNameEntry(auto: "Chrome on Windows", autoAt: t)]),
                       "Chrome on Windows")
        // A name the user typed beats it.
        XCTAssertEqual(Cha7DeviceNames.label(a, [a: DeviceNameEntry(auto: "Chrome on Windows", autoAt: t + 9,
                                                                   name: "Work laptop", at: t)]),
                       "Work laptop")
        // A name taken away: the device's own shows again.
        XCTAssertEqual(Cha7DeviceNames.label(a, [a: DeviceNameEntry(auto: "Safari on iPhone", autoAt: t,
                                                                   name: "", at: t + 5)]),
                       "Safari on iPhone")
        XCTAssertEqual(Cha7DeviceNames.label(a, [a: DeviceNameEntry(name: "", at: t)]),
                       "Device " + String(a.prefix(4)))
        // A stored name is cleaned when it is shown.
        XCTAssertEqual(Cha7DeviceNames.label(a, [a: DeviceNameEntry(name: "Lap\u{202E}top\n", at: t)]), "Laptop")
    }

    /// The name a person types for a device: the one they wrote, unless it
    /// is the name the device gave itself (then mine goes away and its own
    /// shows again), and an empty one takes mine away too.
    func testTheNameAPersonTypes() throws {
        let had = DeviceNameEntry(auto: "Safari on iPhone", autoAt: t)
        // A name of my own.
        XCTAssertEqual(Cha7DeviceNames.typedName("Work laptop", had: had), "Work laptop")
        // The name the device gave itself: mine goes away, so its own shows
        // again.
        XCTAssertEqual(Cha7DeviceNames.typedName("Safari on iPhone", had: had), "")
        // The same, with the spaces around it that the cleaning takes away.
        XCTAssertEqual(Cha7DeviceNames.typedName("  Safari on iPhone  ", had: had), "")
        // Another spelling of it is a name of my own: the comparison is exact.
        XCTAssertEqual(Cha7DeviceNames.typedName("safari on iphone", had: had), "safari on iphone")
        // Empty: mine goes away too.
        XCTAssertEqual(Cha7DeviceNames.typedName("", had: had), "")
        // A device with no name of its own: what I write is what is kept.
        XCTAssertEqual(Cha7DeviceNames.typedName("Work laptop", had: nil), "Work laptop")
        XCTAssertEqual(Cha7DeviceNames.typedName("Safari on iPhone", had: nil), "Safari on iPhone")
    }

    /// A name taken away (an empty one) does not come back: it keeps its
    /// time, and the device's own name shows again.
    func testTheNameTakenAwayDoesNotComeBack() throws {
        var names: DeviceNames = [:]
        // The name the device gave itself, and the one the person typed.
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Chrome on Windows", auto: true, at: t), now: t + 1000))
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Work laptop", auto: false, at: t + 1), now: t + 1000))
        XCTAssertEqual(Cha7DeviceNames.label(a, names), "Work laptop")
        // Taken away: the field is saved empty.
        names = try XCTUnwrap(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "", auto: false, at: t + 2), now: t + 1000))
        XCTAssertEqual(names[a]?.name, "", "the name is gone")
        XCTAssertEqual(names[a]?.at, t + 2, "and it keeps its time")
        XCTAssertEqual(Cha7DeviceNames.label(a, names), "Chrome on Windows",
                       "the device's own name shows again")
        // An older name does not come back.
        XCTAssertNil(Cha7DeviceNames.apply(
            names, DeviceNameChange(dev: a, name: "Work laptop", auto: false, at: t + 1), now: t + 1000))
        // And it survives the round trip through the row it is kept in.
        let kept = Cha7DeviceNames.cleanAll(Cha7DeviceNames.encode(names))
        XCTAssertEqual(kept[a]?.name, "")
        XCTAssertEqual(kept[a]?.at, t + 2)
        XCTAssertNil(Cha7DeviceNames.apply(
            kept, DeviceNameChange(dev: a, name: "Work laptop", auto: false, at: t + 1), now: t + 1000))
    }

    // ---------- telling my other devices ----------

    func testTellingMyOtherDevices() throws {
        let name = "cha7 for Mac"
        // One device: nothing to tell.
        XCTAssertFalse(Cha7DeviceNames.mustTell(nil, auto: name, others: []))
        // Never told: tell.
        XCTAssertTrue(Cha7DeviceNames.mustTell(nil, auto: name, others: [b]))
        XCTAssertTrue(Cha7DeviceNames.mustTell(JSONValue.null, auto: name, others: [b]))
        XCTAssertTrue(Cha7DeviceNames.mustTell(JSONValue.string("x"), auto: name, others: [b]))
        XCTAssertTrue(Cha7DeviceNames.mustTell(JSONValue.object([("name", .string(name))]), auto: name, others: [b]))
        // Told the same name to the same devices: nothing.
        let told = Cha7DeviceNames.toldJSON(DeviceNameTold(name: name, ids: [b, c]))
        XCTAssertFalse(Cha7DeviceNames.mustTell(told, auto: name, others: [b, c]))
        // The name changed: tell.
        let renamed = Cha7DeviceNames.toldJSON(DeviceNameTold(name: "cha7 for Windows", ids: [b]))
        XCTAssertTrue(Cha7DeviceNames.mustTell(renamed, auto: name, others: [b]))
        // A device that was not told: tell.
        let one = Cha7DeviceNames.toldJSON(DeviceNameTold(name: name, ids: [b]))
        XCTAssertTrue(Cha7DeviceNames.mustTell(one, auto: name, others: [b, c]))
        // No name of our own: nothing.
        XCTAssertFalse(Cha7DeviceNames.mustTell(nil, auto: "", others: [b]))
        // The record as it is kept.
        XCTAssertEqual(JSONValue.stringify(Cha7DeviceNames.toldJSON(DeviceNameTold(name: name, ids: [b, c]))),
                       "{\"name\":\"\(name)\",\"ids\":[\"\(b)\",\"\(c)\"]}")
    }

    // ---------- the sync item ----------

    func testTheSyncItem() throws {
        let payload = Payload.sync(.devName(peer: me, dev: a, name: "cha7 for Mac", auto: true, at: 1_700_000_000_000))
        XCTAssertEqual(payload.jsonString(),
                       "{\"t\":\"sync\",\"op\":\"devname\",\"peer\":\"\(me)\",\"dev\":\"\(a)\"," +
                       "\"name\":\"cha7 for Mac\",\"auto\":true,\"at\":1700000000000}")
        // A typed name is cleaned on the way in.
        let typed = Payload.decode(json: "{\"t\":\"sync\",\"op\":\"devname\",\"peer\":\"\(me)\"," +
                                   "\"dev\":\"\(a)\",\"name\":\"  Work\\u202E laptop\\n\",\"auto\":false," +
                                   "\"at\":1700000000000}").payload
        guard case .sync(.devName(_, let dev, let name, let auto, let at)) = typed else {
            return XCTFail("a devname is a devname")
        }
        XCTAssertEqual(dev, a)
        XCTAssertEqual(name, "Work laptop")
        XCTAssertFalse(auto)
        XCTAssertEqual(at, 1_700_000_000_000)
        // An empty own name is refused: a device always has a name for itself.
        XCTAssertNil(Payload.decode(json: "{\"t\":\"sync\",\"op\":\"devname\",\"peer\":\"\(me)\"," +
                                    "\"dev\":\"\(a)\",\"name\":\"\",\"auto\":true,\"at\":1700000000000}").payload)
        // A group is not where a device's name belongs.
        XCTAssertNil(Payload.decode(json: "{\"t\":\"sync\",\"op\":\"devname\",\"peer\":\"\(a)\"," +
                                    "\"dev\":\"\(a)\",\"name\":\"x\",\"auto\":true,\"at\":1700000000000}").payload)
    }
}
