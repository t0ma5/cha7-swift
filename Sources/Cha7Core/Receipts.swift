// The receipts: what a message of mine did, and what the ticks say.
//
// The port of the web client's `web/src/lib/receipts.ts`: the two switches
// that say what a receipt means, the time a receipt may wait, the times they
// are noted at, and the words the ticks speak when they are pointed at.
//
// Nothing here touches the database or the network: these are the rules, and
// the app asks them the same way the web client does.

import Foundation

/// When the receipts of a message came: `d` delivered, `r` read.
public struct ReceiptTimes: Sendable, Equatable {
    public var d: Double?
    public var r: Double?

    public init(d: Double? = nil, r: Double? = nil) {
        self.d = d
        self.r = r
    }

    /// The JSON the row keeps them as.
    public func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = []
        if let d { kv.append(("d", .number(d))) }
        if let r { kv.append(("r", .number(r))) }
        return .object(kv)
    }

    /// The times, read back.
    public static func parse(_ v: JSONValue?) -> ReceiptTimes? {
        guard case .object = v else { return nil }
        return ReceiptTimes(d: v?["d"]?.numberValue, r: v?["r"]?.numberValue)
    }
}

/// The rules of the receipts.
public enum Receipts {
    /// How long a receipt waits for more of them (or for a message to the
    /// same person) before it goes out.
    public static let delayMs: Double = 3000

    /// How long a receipt of a group waits: every member answers the author
    /// for every message, so a run of messages from one author gets one
    /// answer.
    public static let groupDelayMs: Double = 60_000

    /// Are read receipts sent, and theirs shown, in this kind of chat?
    ///
    /// Two-way, like WhatsApp: where I do not send "read", I do not see
    /// theirs either. A group has its own switch, off unless turned on, and
    /// it only counts while the main one is on.
    public static func readOn(read: Bool, groupRead: Bool, group: Bool) -> Bool {
        read && (!group || groupRead)
    }

    /// The receipt that goes out for a message. Where read receipts are off,
    /// a message seen as it arrives still says "delivered". "Opened" (a
    /// view-once message) always goes: it is what tells the sender the one
    /// view was used.
    public static func receiptOut(_ kind: ReceiptKind, read: Bool, groupRead: Bool,
                                  group: Bool) -> ReceiptKind {
        kind == .read && !readOn(read: read, groupRead: groupRead, group: group) ? .delivered : kind
    }

    /// How long this receipt may wait.
    public static func receiptDelay(_ kind: ReceiptKind, group: Bool) -> Double {
        group && kind != .opened ? groupDelayMs : delayMs
    }

    /// The times with one more receipt noted at `at`. A time once noted
    /// stays: a repeat changes nothing. "Read" proves it arrived too.
    public static func times(_ rc: ReceiptTimes?, kind: ReceiptKind, at: Double) -> ReceiptTimes {
        var next = rc ?? ReceiptTimes()
        if next.d == nil { next.d = at }
        if kind == .read, next.r == nil { next.r = at }
        return next
    }

    /// What the ticks of a 1:1 message of mine say when pointed at:
    /// "Read 21:07", "Delivered 21:04", or just the word for a row from
    /// before the times were kept.
    public static func tickText(_ st: MessageStatus, _ rc: ReceiptTimes?,
                                clock: (Double) -> String) -> String {
        if st == .sent { return "Sent" }
        let at = st == .read ? rc?.r : rc?.d
        let word = st == .read ? "Read" : "Delivered"
        guard let at else { return word }
        return word + " " + clock(at)
    }

    /// The same for a group message of mine: "Read by 3 of 4 · last 21:07",
    /// or "Delivered to 2 of 4 · last 21:04" while nobody read it (or where
    /// read receipts are off).
    public static func groupTickText(_ mem: [String: MemberState], showRead: Bool,
                                     clock: (Double) -> String) -> String {
        let all = Array(mem.values)
        let read = showRead ? all.compactMap { $0.r } : []
        let got = all.compactMap { $0.d ?? $0.r }
        let times = read.isEmpty ? got : read
        if times.isEmpty { return "Sent" }
        let head = read.isEmpty ? "Delivered to" : "Read by"
        return head + " " + String(times.count) + " of " + String(all.count)
            + " · last " + clock(times.max() ?? 0)
    }
}
