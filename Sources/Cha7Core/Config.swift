// The server settings the admin can change (shared/src/config.ts): the app
// learns them at connect and enforces the ones it cares about (largest file)
// from the inbox's hello. Every value is clamped on the way in — this is not a
// validator that rejects, it is one that cannot produce an out-of-range config.
//
// The wire form is the same JSON the registry stores, in this exact key order;
// the `config` vectors check a default config round-trips byte for byte.

import Foundation

public struct ServerConfig: Sendable, Equatable {
    // Free-plan safety
    /// SQL rows one inbox may read per UTC day; past it the inbox pauses until midnight UTC.
    public var inboxDailyReads: Int
    /// SQL rows the registry may read per UTC day (joins, invites, admin, device links).
    public var registryDailyReads: Int
    /// Share of an inbox's daily read limit that one sender (anyone but the
    /// inbox's owner) may use up, in percent. Past it that sender gets 429
    /// until 00:00 UTC.
    public var senderReadShare: Int
    /// WebSocket connects per minute per inbox.
    public var connectsPerMinute: Int
    // Messages
    /// Messages per minute one sender may send to one inbox.
    public var sendsPerMinute: Int
    /// Messages a stranger can send before being accepted.
    public var strangerMessages: Int
    /// Days an undelivered message or file waits on the server.
    public var retentionDays: Int
    // Files
    /// Largest photo, video, audio or other file, in MB.
    public var maxFileMB: Int
    /// File space a stranger (not accepted yet) may use in an inbox, in MB.
    public var strangerFileMB: Int
    // Groups
    /// Most members a group chat can have, owner included (checked by the apps: the server can't see groups).
    public var maxGroupSize: Int
    // Members and invites
    /// Members (not only the admin) can create invites.
    public var membersCanInvite: Bool
    /// Nobody new can join (invites stop working) until switched off again.
    public var joinsPaused: Bool
    /// Days an invite link stays valid.
    public var inviteDays: Int
    /// Open invites a member can have at once.
    public var memberOpenInvites: Int
    /// Invites a member can create per day.
    public var memberInvitesPerDay: Int
    // Devices
    /// Days after which a device that never connected again is forgotten.
    public var deviceForgetDays: Int

    public init(
        inboxDailyReads: Int = 300_000,
        registryDailyReads: Int = 1_000_000,
        senderReadShare: Int = 10,
        connectsPerMinute: Int = 30,
        sendsPerMinute: Int = 60,
        strangerMessages: Int = 10,
        retentionDays: Int = 30,
        maxFileMB: Int = 10,
        strangerFileMB: Int = 2,
        maxGroupSize: Int = 3,
        membersCanInvite: Bool = true,
        joinsPaused: Bool = false,
        inviteDays: Int = 7,
        memberOpenInvites: Int = 3,
        memberInvitesPerDay: Int = 5,
        deviceForgetDays: Int = 30
    ) {
        self.inboxDailyReads = inboxDailyReads
        self.registryDailyReads = registryDailyReads
        self.senderReadShare = senderReadShare
        self.connectsPerMinute = connectsPerMinute
        self.sendsPerMinute = sendsPerMinute
        self.strangerMessages = strangerMessages
        self.retentionDays = retentionDays
        self.maxFileMB = maxFileMB
        self.strangerFileMB = strangerFileMB
        self.maxGroupSize = maxGroupSize
        self.membersCanInvite = membersCanInvite
        self.joinsPaused = joinsPaused
        self.inviteDays = inviteDays
        self.memberOpenInvites = memberOpenInvites
        self.memberInvitesPerDay = memberInvitesPerDay
        self.deviceForgetDays = deviceForgetDays
    }

    /// The wire JSON: the interface's key order, no spaces — the order the
    /// config vectors' `minimal` string prints.
    public func jsonString() -> String {
        JSONValue.stringify(.object([
            ("inboxDailyReads", .number(Double(inboxDailyReads))),
            ("registryDailyReads", .number(Double(registryDailyReads))),
            ("senderReadShare", .number(Double(senderReadShare))),
            ("connectsPerMinute", .number(Double(connectsPerMinute))),
            ("sendsPerMinute", .number(Double(sendsPerMinute))),
            ("strangerMessages", .number(Double(strangerMessages))),
            ("retentionDays", .number(Double(retentionDays))),
            ("maxFileMB", .number(Double(maxFileMB))),
            ("strangerFileMB", .number(Double(strangerFileMB))),
            ("maxGroupSize", .number(Double(maxGroupSize))),
            ("membersCanInvite", .bool(membersCanInvite)),
            ("joinsPaused", .bool(joinsPaused)),
            ("inviteDays", .number(Double(inviteDays))),
            ("memberOpenInvites", .number(Double(memberOpenInvites))),
            ("memberInvitesPerDay", .number(Double(memberInvitesPerDay))),
            ("deviceForgetDays", .number(Double(deviceForgetDays))),
        ]))
    }

    /// Any input -> a complete, in-range config (unknown keys dropped, missing
    /// ones defaulted). `parseConfig` in the TypeScript: a non-object reads as
    /// the defaults, numbers outside their range are clamped, and a number is
    /// rounded the way Math.round does — half toward +Infinity.
    public static func parse(_ root: JSONValue?) -> ServerConfig {
        var out = ServerConfig()
        guard case .object? = root else { return out }
        let o = root!
        func num(_ key: String, _ lo: Int, _ hi: Int, _ current: Int) -> Int {
            guard let v = o[key]?.numberValue, v.isFinite else { return current }
            return min(hi, max(lo, Int(jsRound(v))))
        }
        out.inboxDailyReads = num("inboxDailyReads", 10_000, 4_000_000, out.inboxDailyReads)
        out.registryDailyReads = num("registryDailyReads", 50_000, 4_000_000, out.registryDailyReads)
        out.senderReadShare = num("senderReadShare", 1, 100, out.senderReadShare)
        out.connectsPerMinute = num("connectsPerMinute", 5, 120, out.connectsPerMinute)
        out.sendsPerMinute = num("sendsPerMinute", 5, 600, out.sendsPerMinute)
        out.strangerMessages = num("strangerMessages", 0, 100, out.strangerMessages)
        out.retentionDays = num("retentionDays", 1, 30, out.retentionDays)
        out.maxFileMB = num("maxFileMB", 1, 25, out.maxFileMB)
        out.strangerFileMB = num("strangerFileMB", 0, 25, out.strangerFileMB)
        out.maxGroupSize = num("maxGroupSize", 3, 10, out.maxGroupSize)
        out.inviteDays = num("inviteDays", 1, 30, out.inviteDays)
        out.memberOpenInvites = num("memberOpenInvites", 1, 20, out.memberOpenInvites)
        out.memberInvitesPerDay = num("memberInvitesPerDay", 1, 100, out.memberInvitesPerDay)
        out.deviceForgetDays = num("deviceForgetDays", 3, 90, out.deviceForgetDays)
        if let b = o["membersCanInvite"]?.boolValue { out.membersCanInvite = b }
        if let b = o["joinsPaused"]?.boolValue { out.joinsPaused = b }
        return out
    }

    /// Math.round: x.5 goes toward +Infinity (-2.5 becomes -2, 2.5 becomes 3).
    /// Swift's .rounded() rounds half away from zero, which is the opposite
    /// for the negatives the clamp will eat anyway — but the boundary case is
    /// still worth getting right, so it is a floor, which is exactly what
    /// Math.round is: the largest integer not greater than v + 0.5.
    static func jsRound(_ v: Double) -> Double { (v + 0.5).rounded(.down) }

    /// The same from the wire JSON string (what the config vectors carry).
    public static func parse(json text: String) -> ServerConfig {
        parse(JSONValue.tryParse(text))
    }

    public static let defaultConfig = ServerConfig()

    // MARK: - The panel's view of the settings

    /// The value of one numeric setting, by its key (nil for a switch or
    /// for a key that is not a setting).
    public func intValue(for key: String) -> Int? {
        switch key {
        case "inboxDailyReads": return inboxDailyReads
        case "registryDailyReads": return registryDailyReads
        case "senderReadShare": return senderReadShare
        case "connectsPerMinute": return connectsPerMinute
        case "sendsPerMinute": return sendsPerMinute
        case "strangerMessages": return strangerMessages
        case "retentionDays": return retentionDays
        case "maxFileMB": return maxFileMB
        case "strangerFileMB": return strangerFileMB
        case "maxGroupSize": return maxGroupSize
        case "inviteDays": return inviteDays
        case "memberOpenInvites": return memberOpenInvites
        case "memberInvitesPerDay": return memberInvitesPerDay
        case "deviceForgetDays": return deviceForgetDays
        default: return nil
        }
    }

    /// Sets one numeric setting, clamped to the range the panel allows: a
    /// value the server would refuse never leaves the app.
    public mutating func setInt(_ value: Int, for key: String) {
        let clamped: Int
        if let range = AdminConfig.range(key) {
            clamped = min(range.hi, max(range.lo, value))
        } else {
            clamped = value
        }
        switch key {
        case "inboxDailyReads": inboxDailyReads = clamped
        case "registryDailyReads": registryDailyReads = clamped
        case "senderReadShare": senderReadShare = clamped
        case "connectsPerMinute": connectsPerMinute = clamped
        case "sendsPerMinute": sendsPerMinute = clamped
        case "strangerMessages": strangerMessages = clamped
        case "retentionDays": retentionDays = clamped
        case "maxFileMB": maxFileMB = clamped
        case "strangerFileMB": strangerFileMB = clamped
        case "maxGroupSize": maxGroupSize = clamped
        case "inviteDays": inviteDays = clamped
        case "memberOpenInvites": memberOpenInvites = clamped
        case "memberInvitesPerDay": memberInvitesPerDay = clamped
        case "deviceForgetDays": deviceForgetDays = clamped
        default: break
        }
    }

    /// The value of one switch (nil for a number or an unknown key).
    public func boolValue(for key: String) -> Bool? {
        switch key {
        case "membersCanInvite": return membersCanInvite
        case "joinsPaused": return joinsPaused
        default: return nil
        }
    }

    /// Sets one switch.
    public mutating func setBool(_ value: Bool, for key: String) {
        switch key {
        case "membersCanInvite": membersCanInvite = value
        case "joinsPaused": joinsPaused = value
        default: break
        }
    }
}
