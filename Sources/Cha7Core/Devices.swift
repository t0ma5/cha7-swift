// The devices of the account, and the rule that asks about the ones that
// have been away for days (shared/src/devices.ts). The clock is an argument
// here, as everywhere in this port: the rule is arithmetic, and arithmetic
// can be tested without a clock of its own.

import Foundation

/// The devices of the account, and the rule that asks about the ones that
/// have been away for days (shared/src/devices.ts).
public enum Cha7Devices {
    /// A device of mine that has not connected for this long (and is not
    /// connected now) is asked about.
    public static let idleAskMs: Double = 3 * 24 * 60 * 60 * 1000
    /// "Not now" hides the question about that device for this long.
    public static let idleSnoozeMs: Double = 3 * 24 * 60 * 60 * 1000
    /// The server forgets the device by itself within this time: no
    /// question is asked.
    public static let idleForgetSoonMs: Double = 24 * 60 * 60 * 1000

    /// A day in milliseconds: the whole days the question counts, and the
    /// unit of the server's own "forget a device not seen for".
    private static let dayMs: Double = 24 * 60 * 60 * 1000

    /// Which of my devices to ask about ("forget it?"), or nil: none.
    ///
    /// The one away longest wins among those that are not this device, not
    /// connected now, not seen for `idleAskMs` or more, not put off with
    /// "Not now", and not about to be forgotten by the server anyway
    /// (`forgetDays`: the admin's "forget a device not seen for"; 0 leaves
    /// that rule out). `days`: whole days since it last connected.
    public static func idleDevice(_ devices: [Hello.Device],
                                  selfId: String,
                                  now: Double,
                                  snooze: [String: Double],
                                  forgetDays: Int) -> (id: String, seen: Int, days: Int)? {
        var pick: Hello.Device?
        for d in devices {
            // This device is not a device of mine to forget, and one that is
            // connected right now is not away at all.
            if d.id == selfId || d.on { continue }
            // A `seen` that is not a number cannot be compared with a time,
            // so it is no time at all (the TypeScript's
            // `!Number.isFinite(d.seen)`); Swift's `seen` is an Int, so it
            // is always finite, and only the "no time at all" case is left.
            if d.seen <= 0 { continue }
            if now - Double(d.seen) < idleAskMs { continue }
            // "Not now": a time in the future hides the device.
            let until = snooze[d.id] ?? 0
            if until > now { continue }
            // The server forgets it by itself soon enough: no question.
            if forgetDays > 0,
               Double(d.seen) + Double(forgetDays) * dayMs - now <= idleForgetSoonMs { continue }
            // The one away longest.
            if pick.map({ d.seen < $0.seen }) ?? true { pick = d }
        }
        guard let p = pick else { return nil }
        return (id: p.id, seen: p.seen, days: Int(floor((now - Double(p.seen)) / dayMs)))
    }

    /// "Not now" for `id`: the new record.
    ///
    /// Without devices that are gone and waits that are over: a snooze for a
    /// device the server no longer lists is kept nowhere, and one that is
    /// over must not hide the next question.
    public static func idleSnoozed(_ snooze: [String: Double],
                                   devices: [Hello.Device],
                                   id: String,
                                   now: Double) -> [String: Double] {
        var out: [String: Double] = [:]
        for d in devices {
            let until = snooze[d.id] ?? 0
            if until > now { out[d.id] = until }
        }
        out[id] = now + idleSnoozeMs
        return out
    }
}
