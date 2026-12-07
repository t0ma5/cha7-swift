// Disappearing messages: the pure part (no storage, no network, no clock).
//
// A chat can have a timer (1 hour, 1 day, 1 week, or off). It is part of
// the chat's row on each device and travels only inside encrypted payloads:
// a `timer` payload when someone changes it, and `ttl` on every message sent
// while it is on.
//
// The port of the web client's `lib/expire.ts`. The web's choices, its words
// and its arithmetic are the same here, so a chat with a timer behaves the
// same on both sides.

import Foundation

/// What a chat's timer can be, and what it says.
public enum Cha7Expire {
    /// The choices on a chat's screen (seconds; 0 is off) — the web's
    /// `TTL_CHOICES`.
    public static let choices: [(ttl: Int, label: String)] = [
        (0, "Off"),
        (3600, "1 hour"),
        (86400, "1 day"),
        (604800, "1 week"),
    ]

    /// The timers a chat can have, in seconds (0 is off). The protocol's own
    /// list (`Cha7Protocol.ttlOptions`), with the off that the protocol
    /// allows but does not list.
    public static let timers: [Int] = [0, 3600, 86400, 604800]

    /// What a timer says ("1 day", or nothing when it is off or unknown) —
    /// the web's `ttlLabel`.
    public static func label(_ ttl: Int?) -> String {
        guard let ttl, ttl != 0 else { return "" }
        return choices.first { $0.ttl == ttl }?.label ?? ""
    }

    /// Is this one of the timers a chat can have?
    public static func isTimer(_ ttl: Int) -> Bool {
        timers.contains(ttl)
    }

    /// When a message with this timer goes: `ttl` seconds after it was sent.
    ///
    /// The sender's stamp counts, but never one that lies in this device's
    /// future (a clock that runs ahead must not make a message live longer) —
    /// the web's `expiryOf`.
    public static func expiry(sent: Double, ttl: Int?, now: Double) -> Double? {
        guard let ttl, ttl != 0 else { return nil }
        return min(sent, now) + Double(ttl) * 1000
    }

    /// Is this row past its time?
    public static func isExpired(_ expiry: Double?, now: Double) -> Bool {
        guard let expiry else { return false }
        return expiry <= now
    }

    /// The line in the chat when the timer changes (the web's `timerText`).
    ///
    /// `by` is who changed it: "You" or a name.
    public static func timerText(by: String, ttl: Int?) -> String {
        let label = self.label(ttl)
        return label.isEmpty
            ? "\(by) turned off disappearing messages"
            : "\(by) set disappearing messages to \(label)"
    }
}


/// The words a reply quote, a chat export and a search say instead of a
/// disappearing message's content (the web's `EXP_PREVIEW`).
public let cha7ExpPreview = "Disappearing message"