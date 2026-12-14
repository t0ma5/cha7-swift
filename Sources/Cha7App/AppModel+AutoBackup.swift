// The automatic backup: a copy of the account written into a folder of
// the person's own, without being asked (the web's `lib/autobackup.ts` and
// `components/AutoBackup.svelte`).
//
// The passphrase is asked once, when the automatic backup is turned on, and
// is not kept: the key it makes is (the web's scrypt, the same N, r and p as
// a backup by hand) and the key is kept in the system's Keychain, not in the
// database: the rows of this app are plain text.
//
// The files are the normal backup format, with the salt in the header, so
// "Restore" opens them with the passphrase.

import AppKit
import Foundation
import Cha7Core

extension AppModel {
    /// The row with the settings of the automatic backup.
    static let autoBackupRow = "autoBackup"
    /// The row with the folder's path.
    static let autoBackupDirRow = "autoBackupDir"
    /// The Keychain item with the key.
    static let autoBackupSecret = "autoBackup"

    /// What a run of the automatic backup did.
    enum AutoBackupResult: Equatable {
        /// It is not set up.
        case off
        /// Nothing was due.
        case notDue
        /// The file was written, under this name.
        case done(String)
        /// It did not work, and this is why.
        case failed(String)
    }

    // MARK: - The settings

    /// The settings, when the automatic backup is on.
    ///
    /// The row is read the way the web reads its own (`isAutoBackup`): the
    /// shape has to be right, or the automatic backup is "off".
    func loadAutoBackup() async -> AutoBackupSettings? {
        guard let store, let row = await store.get(Self.autoBackupRow) else { return nil }
        guard let v = row["v"]?.numberValue, v == 1,
              let salt = row["salt"]?.stringValue,
              let everyText = row["every"]?.stringValue,
              let every = AutoBackup.Every(rawValue: everyText),
              let history = row["history"]?.boolValue,
              let folder = row["folder"]?.stringValue else { return nil }
        return AutoBackupSettings(v: 1, salt: salt, every: every, history: history, folder: folder,
                                  last: row["last"]?.numberValue,
                                  lastFile: row["lastFile"]?.stringValue,
                                  error: row["error"]?.stringValue,
                                  errorAt: row["errorAt"]?.numberValue)
    }

    /// The settings are written back (the last one that worked, or why the
    /// last try failed).
    private func saveAutoBackup(_ cfg: AutoBackupSettings) async {
        guard let store else { return }
        var pairs: [(String, JSONValue)] = [
            ("v", .number(Double(cfg.v))),
            ("salt", .string(cfg.salt)),
            ("every", .string(cfg.every.rawValue)),
            ("history", .bool(cfg.history)),
            ("folder", .string(cfg.folder)),
        ]
        if let last = cfg.last { pairs.append(("last", .number(last))) }
        if let file = cfg.lastFile { pairs.append(("lastFile", .string(file))) }
        if let error = cfg.error { pairs.append(("error", .string(error))) }
        if let at = cfg.errorAt { pairs.append(("errorAt", .number(at))) }
        await store.set(Self.autoBackupRow, .object(pairs))
    }

    // MARK: - Turning it on and off

    /// Turns it on: the folder is remembered, and the key is made from the
    /// passphrase and kept in the Keychain. The passphrase itself is not
    /// kept.
    func turnOnAutoBackup(folder: URL, passphrase: String,
                          every: AutoBackup.Every, history: Bool) async throws {
        guard let store else { throw BackupFailure.noIdentity }
        let salt = cha7RandomBytes(BackupCodec.saltLen)
        guard let key = Scrypt.derive(password: Data(passphrase.precomposedStringWithCompatibilityMapping.utf8),
                                      salt: salt, N: BackupCodec.kdfN, r: BackupCodec.kdfR,
                                      p: BackupCodec.kdfP, dkLen: 32) else {
            throw BackupFailure.refused("The key could not be made.")
        }
        // The key goes to the Keychain: it opens the files, and the rows of
        // this app are plain text.
        try KeychainItem(account: Self.autoBackupSecret).write(key)
        await store.set(Self.autoBackupDirRow, .string(folder.path))
        await saveAutoBackup(AutoBackupSettings(salt: Base64URL.encode(salt), every: every,
                                                history: history, folder: folder.lastPathComponent))
    }

    /// Stops it: the folder and the key are forgotten. The files that were
    /// written stay where they are (the web's `turnOffAutoBackup`).
    func turnOffAutoBackup() async {
        try? KeychainItem(account: Self.autoBackupSecret).clear()
        guard let store else { return }
        await store.del(Self.autoBackupRow)
        await store.del(Self.autoBackupDirRow)
    }

    /// Changes the options (how often, and whether the history goes in).
    func setAutoBackupOptions(every: AutoBackup.Every? = nil, history: Bool? = nil) async {
        guard var cfg = await loadAutoBackup() else { return }
        if let every { cfg.every = every }
        if let history { cfg.history = history }
        await saveAutoBackup(cfg)
    }

    // MARK: - The run

    /// Writes a backup into the folder when one is due, and deletes the
    /// automatic backup files beyond the newest few.
    ///
    /// Never throws: what happened is the answer (the web's `AutoResult`).
    @discardableResult
    func runAutoBackup(force: Bool = false) async -> AutoBackupResult {
        guard let store else { return .off }
        guard var cfg = await loadAutoBackup() else { return .off }
        let identityRow = await store.get("identity") ?? .object([])
        // The seed is in the Keychain (or in the row, in an install from
        // before it): the file carries it, sealed with the key.
        guard let seed = await Account.seed(store: store, seeds: AppModel.seeds), seed.count == 32 else {
            return .off
        }
        let now = Date().millisSinceEpoch
        let backedUpAt = identityRow["backedUpAt"]?.numberValue
        if !force {
            guard AutoBackup.due(every: cfg.every, last: cfg.last, now: now, backedUpAt: backedUpAt) else {
                return .notDue
            }
            // A failed try is not hammered: the next one waits an hour.
            guard AutoBackup.mayRetry(errorAt: cfg.errorAt, now: now) else { return .notDue }
        }
        /// The try failed: why is kept, and the next one waits.
        let fail: (String) async -> AutoBackupResult = { text in
            cfg.error = text
            cfg.errorAt = now
            await self.saveAutoBackup(cfg)
            return .failed(text)
        }

        // The folder.
        guard let path = await store.get(Self.autoBackupDirRow)?.stringValue else {
            return await fail("The folder is no longer known. Stop automatic backups and choose it again.")
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return await fail("The folder is gone (moved, renamed or deleted). Stop automatic backups and choose it again.")
        }
        let folder = URL(fileURLWithPath: path)

        // The key.
        let secret = KeychainItem(account: Self.autoBackupSecret)
        guard let key = try? secret.read(), key.count == 32 else {
            return await fail("The key of the automatic backup is gone. Stop it and turn it on again.")
        }
        guard let salt = Base64URL.decode(cfg.salt), salt.count == BackupCodec.saltLen else {
            return await fail("The automatic backup is broken. Stop it and turn it on again.")
        }

        // The chain of the keys: a device that has not got them yet waits.
        // The web's rule: a device still waiting for the account's keys does
        // not fail, the schedule just waits with it (only a run asked for by
        // hand says so).
        let fsRow = await store.get("fs")
        guard let e = fsRow?["e"]?.intValue, e > 0,
              let ckText = fsRow?["ck"]?.stringValue,
              let ck = Base64URL.decode(ckText), ck.count == 32,
              fsRow?["ok"]?.boolValue == true else {
            if !force { return .notDue }
            return await fail("This device has no keys yet. Open cha7 on your other device once.")
        }

        // The file.
        let name = identityRow["name"]?.stringValue ?? ""
        let cert = identityRow["cert"]?.stringValue ?? ""
        let admin = identityRow["admin"]?.boolValue == true
        let created = identityRow["created"]?.numberValue ?? now
        let chats = (try? store.chatList()) ?? []
        let requests = (try? store.requestList()) ?? []
        let contacts = chats + requests
        // The history goes into the files only when it is asked for.
        let messages = cfg.history ? backupMessages(for: contacts) : []
        let invites = await backupInvites()
        // The view-once messages are scrubbed here, not off the main thread.
        let scrubbed = messages.map { Self.scrubForBackup($0) }
        let file: Data
        do {
            file = try await Task.detached(priority: .userInitiated) {
                try BackupCodec.makeFileText(seed: seed, name: name, cert: cert, admin: admin,
                                             created: created, chain: .init(e: Int(e), ck: ck),
                                             contacts: contacts, messages: scrubbed,
                                             invites: invites, key: key, salt: salt)
            }.value
        } catch {
            return await fail("The backup could not be made.")
        }

        // Written into the folder, with the name of the day.
        let fileName = AutoBackup.name(at: Date())
        do {
            try file.write(to: folder.appendingPathComponent(fileName), options: .atomic)
        } catch {
            return await fail("The backup could not be written there.")
        }

        // The old automatic backups go; only the files this feature named,
        // never anything else in the folder.
        if let names = try? FileManager.default.contentsOfDirectory(atPath: path) {
            for old in AutoBackup.prune(names: names) where old != fileName {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
            }
        }

        cfg.last = now
        cfg.lastFile = fileName
        cfg.error = nil
        cfg.errorAt = nil
        await saveAutoBackup(cfg)

        // The account's own row: a backup has been made, so the file brings
        // the account back (the web's `backedUpAt`).
        var newRow = identityRow
        if var pairs = newRow.object {
            pairs.removeAll { $0.key == "backedUpAt" }
            pairs.append(("backedUpAt", .number(now)))
            newRow = .object(pairs)
        }
        await store.set("identity", newRow)
        return .done(fileName)
    }
}
