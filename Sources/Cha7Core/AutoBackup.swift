// The automatic backup: the rules of the web's `lib/autobackup.ts`.
//
// The web writes a backup into a folder of the person's own, without being
// asked: every day or every week, keeping the last four files, and only the
// ones this feature named. This file is those rules, rule for rule: when one
// is due, when a failed try may be repeated, the name of the file (the local
// date), which files go, and the words the status line says.
//
// The words are in English because the port follows the web's file, whose
// comments are in English: the two are read side by side.

import Foundation

/// The automatic backup of the app, as the web client does it.
public enum AutoBackup {
    /// How often a backup is written.
    public enum Every: String, Codable, Sendable, CaseIterable {
        case day
        case week
    }

    /// The distance between two backups of each kind, in milliseconds.
    public static func everyMs(_ every: Every) -> Double {
        switch every {
        case .day: return 24 * 3600_000
        case .week: return 7 * 24 * 3600_000
        }
    }

    /// This many automatic backup files are kept in the folder; the older
    /// ones go.
    public static let keep = 4

    /// After a failed try, the next one waits this long (a full disk or a
    /// missing folder is not hammered).
    public static let retryMs: Double = 3600_000

    /// Is a backup due? Never made, the time since the last one is up, or the
    /// account's keys changed since (`backedUpAt` is then null: the last file
    /// no longer brings the account back). A clock that was set back counts
    /// as due.
    public static func due(every: Every, last: Double?, now: Double, backedUpAt: Double?) -> Bool {
        guard let last, backedUpAt != nil else { return true }
        return now - last >= everyMs(every) || last > now + 3600_000
    }

    /// Whether a try may be made again after a failure.
    public static func mayRetry(errorAt: Double?, now: Double) -> Bool {
        guard let errorAt else { return true }
        return now - errorAt >= retryMs || errorAt > now
    }

    /// The name of the file of a day (local date):
    /// `cha7-auto-backup-2026-11-28.json`. One file per day.
    public static func name(at: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: at)
        return String(format: "cha7-auto-backup-%04d-%02d-%02d.json",
                      parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// Is this a file automatic backups made? Only these are ever deleted:
    /// nothing else in the folder is touched, a backup saved by hand included.
    public static func isAutoBackupName(_ name: String) -> Bool {
        // ^cha7-auto-backup-(\d{4})-(\d{2})-(\d{2})\.json$
        let prefix = "cha7-auto-backup-"
        let suffix = ".json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        guard middle.count == 10 else { return false }
        let digits = Array(middle)
        guard digits[4] == "-", digits[7] == "-" else { return false }
        for (i, c) in digits.enumerated() {
            if i == 4 || i == 7 { continue }
            guard c.isASCII, c.isNumber else { return false }
        }
        return true
    }

    /// Which files of a folder go: the automatic backup files beyond the
    /// newest `keep` (by the date in their name). Every other name is left
    /// alone.
    public static func prune(names: [String], keep: Int = AutoBackup.keep) -> [String] {
        let mine = Array(Set(names.filter(isAutoBackupName))).sorted().reversed()
        return Array(mine.dropFirst(max(1, keep)))
    }

    /// "today", "yesterday", "5 days ago", for the status line.
    public static func agoText(at: Date, now: Date, calendar: Calendar = .current) -> String {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfThen = calendar.startOfDay(for: at)
        let days = calendar.dateComponents([.day], from: startOfThen, to: startOfToday).day ?? 0
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        return "\(days) days ago"
    }
}

/// The settings of the automatic backup (the web's `AutoBackup` row, without
/// the key: that one lives in the system's Keychain, and the rows of this
/// app are plain text).
public struct AutoBackupSettings: Codable, Equatable, Sendable {
    /// The version of the row.
    public var v: Int
    /// The salt of the key, base64url (16 bytes): it goes into the header of
    /// every file, so the passphrase opens them all.
    public var salt: String
    /// How often a backup is written.
    public var every: AutoBackup.Every
    /// The chat history goes into the files too.
    public var history: Bool
    /// The folder's name, for the screen (its path is in its own row).
    public var folder: String
    /// When the last automatic backup was written, and under which name.
    public var last: Double?
    public var lastFile: String?
    /// Why the last try failed (cleared by the next one that works), and when.
    public var error: String?
    public var errorAt: Double?

    public init(v: Int = 1, salt: String, every: AutoBackup.Every = .week, history: Bool = false,
                folder: String, last: Double? = nil, lastFile: String? = nil,
                error: String? = nil, errorAt: Double? = nil) {
        self.v = v
        self.salt = salt
        self.every = every
        self.history = history
        self.folder = folder
        self.last = last
        self.lastFile = lastFile
        self.error = error
        self.errorAt = errorAt
    }
}
