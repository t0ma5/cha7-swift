// The server settings the admin can change, as the admin panel shows them:
// the groups, the labels, the units, the hints and the allowed range of
// every one.
//
// The web keeps the ranges in shared/src/config.ts (CONFIG_RANGES) and the
// panel's own words in Home.svelte (cfgGroups). Here both live in one file,
// next to ServerConfig, so the panel and the clamp that guards the values
// can never disagree: a setting the panel shows is a setting the server
// accepts, and no other.

import Foundation

/// One setting of the server: what it is called, what it means and the
/// values it may take.
public struct ConfigField: Sendable, Equatable {
    /// The key in the config JSON.
    public var key: String
    /// The name of the setting, as the panel shows it.
    public var label: String
    /// The unit after the value ("rows", "days", "%").
    public var unit: String?
    /// The explanation under the field.
    public var hint: String?
    /// The smallest value the setting may take.
    public var lo: Int
    /// The biggest one.
    public var hi: Int
    /// A setting that is on or off, not a number.
    public var isBool: Bool

    public init(key: String, label: String, unit: String? = nil, hint: String? = nil,
                lo: Int = 0, hi: Int = 0, isBool: Bool = false) {
        self.key = key
        self.label = label
        self.unit = unit
        self.hint = hint
        self.lo = lo
        self.hi = hi
        self.isBool = isBool
    }
}

/// A group of settings, as the panel draws them: a name over its fields.
public struct ConfigGroup: Sendable, Equatable {
    public var title: String
    public var fields: [ConfigField]

    public init(title: String, fields: [ConfigField]) {
        self.title = title
        self.fields = fields
    }
}

/// The panel's catalogue: every setting, in the order the panel shows them.
public enum AdminConfig {
    /// The groups, as the web's panel draws them.
    public static let groups: [ConfigGroup] = [
        ConfigGroup(title: "Free-plan safety", fields: [
            ConfigField(
                key: "inboxDailyReads",
                label: "Daily read limit per inbox",
                unit: "rows",
                hint: "Past it, that inbox pauses until 00:00 UTC, so one runaway inbox can never use up the Free plan for everyone (5,000,000 rows a day in total).",
                lo: 10_000, hi: 4_000_000),
            ConfigField(
                key: "senderReadShare",
                label: "Share of an inbox's daily reads one sender may use",
                unit: "%",
                hint: "Past it, that sender is refused at that inbox until 00:00 UTC, so one member can't pause someone else's inbox. The owner's own devices are never limited.",
                lo: 1, hi: 100),
            ConfigField(
                key: "registryDailyReads",
                label: "Daily read limit for the registry",
                unit: "rows",
                hint: "Joins, invites, admin and device links. Settings always stay reachable.",
                lo: 50_000, hi: 4_000_000),
            ConfigField(
                key: "connectsPerMinute",
                label: "Connects per minute per inbox",
                hint: "Each app open or reconnect counts.",
                lo: 5, hi: 120),
        ]),
        ConfigGroup(title: "Messages", fields: [
            ConfigField(
                key: "sendsPerMinute",
                label: "Messages per minute from one sender",
                hint: "Per inbox. Receipts and sync copies count too.",
                lo: 5, hi: 600),
            ConfigField(
                key: "strangerMessages",
                label: "Messages a stranger can send before being accepted",
                hint: "0 = message requests are dropped.",
                lo: 0, hi: 100),
            ConfigField(
                key: "retentionDays",
                label: "Keep undelivered messages and files",
                unit: "days",
                hint: "Then they are deleted from the server.",
                lo: 1, hi: 30),
        ]),
        ConfigGroup(title: "Files", fields: [
            ConfigField(
                key: "maxFileMB",
                label: "File sharing limit (photo, video, audio, files)",
                unit: "MB",
                hint: "The largest one file can be, in chats. A video is shrunk to fit it, so a lower limit means shorter videos. One contact can have 50 MB of files waiting in an inbox: two files at 25 MB. P2P chat has its own limit.",
                lo: 1, hi: 25),
            ConfigField(
                key: "strangerFileMB",
                label: "File space for a stranger (message request)",
                unit: "MB",
                hint: "0 = strangers can send no files.",
                lo: 0, hi: 25),
        ]),
        ConfigGroup(title: "Groups", fields: [
            ConfigField(
                key: "maxGroupSize",
                label: "Max group size",
                unit: "members",
                hint: "Members of one group chat, owner included. Each group message is sent once per member, so bigger groups cost that many times more requests. Groups that are already bigger keep working.",
                lo: 3, hi: 10),
        ]),
        ConfigGroup(title: "Members and invites", fields: [
            ConfigField(
                key: "joinsPaused",
                label: "Pause new members (invite links stop working)",
                isBool: true),
            ConfigField(
                key: "membersCanInvite",
                label: "Members can invite (off: only the admin)",
                isBool: true),
            ConfigField(
                key: "inviteDays",
                label: "Invite links stay valid for",
                unit: "days",
                lo: 1, hi: 30),
            ConfigField(
                key: "memberOpenInvites",
                label: "Open invites per member",
                hint: "Unused, not expired invites at once.",
                lo: 1, hi: 20),
            ConfigField(
                key: "memberInvitesPerDay",
                label: "New invites per member per day",
                lo: 1, hi: 100),
        ]),
        ConfigGroup(title: "Devices", fields: [
            ConfigField(
                key: "deviceForgetDays",
                label: "Forget a device not seen for",
                unit: "days",
                hint: "Messages are kept for every known device until then.",
                lo: 3, hi: 90),
        ]),
    ]

    /// Every field, in the order of the groups.
    public static var fields: [ConfigField] { groups.flatMap { $0.fields } }

    /// The field of one key.
    public static func field(_ key: String) -> ConfigField? {
        fields.first { $0.key == key }
    }

    /// The range of a numeric setting (nil for a switch or an unknown key).
    public static func range(_ key: String) -> (lo: Int, hi: Int)? {
        guard let field = field(key), !field.isBool else { return nil }
        return (field.lo, field.hi)
    }
}
