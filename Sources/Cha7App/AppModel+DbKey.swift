// The database key: the rows of this device are sealed with it while the
// lock is on.
//
// The web seals the rows in the browser's IndexedDB (`lib/lockcrypto.ts` and
// the `setDbKey`/`recryptAll` of `lib/db.ts`); here they are sealed inside
// SQLite's own triggers (`Cha7Core/DbCrypto.swift` and `Store.setDbKey`),
// so the text never reaches the file.
//
// The key itself is wrapped for the PIN: the PIN's half (the slow hash of
// the PIN) and the inbox's half (`s`, the secret the inbox handed out) make
// the key that opens it, and the PIN alone is not enough. The wrapped key
// lives in the lock record; the finger's copy lives in the Keychain, behind
// the finger (`AppModel+LockBiometrics.swift`).

import Foundation
import Cha7Core

/// The change of the lock that is being finished (the web's `progress`).
///
/// The web shows it while an interrupted change is being completed: the rows
/// are being sealed (`Encrypting…`) or opened again (`Removing the lock…`),
/// and there is a bar that says how far it has gone. When the work does not
/// finish, the state is `stuck` and the screen offers to try again.
enum LockMigration: Equatable {
    /// The rows are being sealed.
    case sealing
    /// The rows are being opened again (the lock is going off).
    case removing
    /// The work did not finish.
    case stuck
}

extension AppModel {
    // ---------- the key and its wrapping ----------

    /// A new database key, wrapped for this PIN and this lock record.
    ///
    /// nil when the record can not carry it: without the inbox's secret
    /// there is no way to wrap the key, and without a key the rows stay
    /// plain (the web's `lockTurnOn` refuses the same way).
    func newSealedKey(pin: String, rec: LockRecord) -> (dk: Data, wrapped: String)? {
        guard let salt = Base64URL.decode(rec.salt),
              let stretched = DbCrypto.pinStretch(pin: pin, salt: salt),
              let secret = rec.s.flatMap({ Base64URL.decode($0) }),
              let wrapKey = DbCrypto.pinWrapKey(stretched, serverSecret: secret)
        else { return nil }
        // One key, and that same key is the one that is wrapped.
        let dk = DbCrypto.newDbKey()
        guard let wrapped = DbCrypto.wrapDbKey(wrapKey: wrapKey, how: .pin, lockId: rec.id, dk: dk)
        else { return nil }
        return (dk, Base64URL.encode(wrapped))
    }

    /// The key the rows were sealed with, opened with the PIN.
    ///
    /// nil when the record has no wrapped key (a lock from before the
    /// sealing: its rows are plain) or when the PIN is not the one that
    /// wrapped it.
    func sealedKey(pin: String, rec: LockRecord) -> Data? {
        guard let salt = Base64URL.decode(rec.salt),
              let secret = rec.s.flatMap({ Base64URL.decode($0) }),
              let wrapped = rec.dkWrap.flatMap({ Base64URL.decode($0) }),
              let stretched = DbCrypto.pinStretch(pin: pin, salt: salt),
              let wrapKey = DbCrypto.pinWrapKey(stretched, serverSecret: secret)
        else { return nil }
        return DbCrypto.unwrapDbKey(wrapKey: wrapKey, how: .pin, lockId: rec.id, wrapped: wrapped)
    }

    /// The key the rows are sealed with, wrapped again for another lock
    /// record (the PIN changed: the record has another id, and the wrapped
    /// key names the record it belongs to).
    ///
    /// nil when the key can not be wrapped: the rows stay as they are.
    func rewrapSealedKey(dk: Data, pin: String, rec: LockRecord) -> String? {
        guard let salt = Base64URL.decode(rec.salt),
              let secret = rec.s.flatMap({ Base64URL.decode($0) }),
              let stretched = DbCrypto.pinStretch(pin: pin, salt: salt),
              let wrapKey = DbCrypto.pinWrapKey(stretched, serverSecret: secret),
              let wrapped = DbCrypto.wrapDbKey(wrapKey: wrapKey, how: .pin, lockId: rec.id, dk: dk)
        else { return nil }
        return Base64URL.encode(wrapped)
    }

    // ---------- sealing and opening the rows ----------

    /// Seals the rows of this device with the key (the lock is on).
    ///
    /// The key goes into the store first, so everything written from now on
    /// is sealed, and then every row that is still plain is sealed too. The
    /// files of the media go with them: the photo of a chat is part of what
    /// this device keeps.
    ///
    /// `progress` says how far the work has gone, from 0 to 1 (the web's
    /// `recryptAll` progress): the screen of the lock draws it while an
    /// interrupted change is being finished.
    func sealRows(with dk: Data, progress: ((Double) -> Void)? = nil) throws {
        guard let store else { return }
        setSealedKey(dk)
        try store.recryptAll(to: .sealed) { p in progress?(p * 0.5) }
        try mediaStore?.recryptAll(to: .sealed) { p in progress?(0.5 + p * 0.5) }
        progress?(1)
    }

    /// Opens the rows of this device again (the lock is going off).
    ///
    /// The key is needed to open what is sealed: without it the rows can
    /// not be read, and they stay sealed.
    func openRows(with dk: Data?, progress: ((Double) -> Void)? = nil) throws {
        guard let store else { return }
        if let dk { setSealedKey(dk) }
        try store.recryptAll(to: .plain) { p in progress?(p * 0.5) }
        try mediaStore?.recryptAll(to: .plain) { p in progress?(0.5 + p * 0.5) }
        progress?(1)
        setSealedKey(nil)
    }

    /// Tries the interrupted change of the lock again (the web's "Try
    /// again", which reloads the page).
    ///
    /// The key is still in the model (it was never thrown away), so the work
    /// starts again from the top.
    func retryLockMigration() async {
        guard let rec = lockRecord, let dk = sealedDbKey else { return }
        lockMigrationError = nil
        await finishSealing(rec: rec, dk: dk)
    }

    /// The key the rows are sealed with, in the model, in the store and in the
    /// media folder.
    ///
    /// The model keeps it because a store that is opened later (the app
    /// starts again after the unlock) has to know it too.
    ///
    /// `sealing: false` is the web's "the key is known, but the rows go
    /// plain": that is what a lock that is being removed writes while the
    /// rest is still being opened (`setDbKey(dk, rec.mig !== 'off')` in the
    /// web's `opened`).
    func setSealedKey(_ dk: Data?, sealing: Bool = true) {
        sealedDbKey = dk
        store?.setDbKey(dk, sealing: sealing)
        mediaStore?.setDbKey(dk, sealing: sealing)
    }

    /// Finishes a change of the lock that was interrupted (the web's
    /// `finishMigration`).
    ///
    /// The flag says what is left to do: "on" means the rows have to be
    /// sealed (the app was closed in the middle of turning the lock on), and
    /// "off" means they have to be opened again (the app was closed in the
    /// middle of taking the lock off). In the second case the record goes
    /// away with it: the lock is off, which is what the web does too
    /// (`lockRemove` saves the record with `mig: 'off'` BEFORE it opens
    /// anything, and `finishMigration` opens the rest and drops the record).
    func finishSealing(rec: LockRecord, dk: Data) async {
        switch rec.mig {
        case "on":
            lockMigration = .sealing
            do {
                try sealRows(with: dk) { [weak self] p in self?.lockMigrationProgress = p }
                var next = rec
                next.mig = nil
                await saveLockRecord(next)
                lockMigration = nil
                lockMigrationProgress = nil
                NSLog("cha7: the sealing of the rows is finished")
            } catch {
                // The web's stuck state: the work did not finish, and the
                // screen offers to try again.
                lockMigration = .stuck
                lockMigrationError = "Could not finish."
                NSLog("cha7: the sealing of the rows did not finish: %@", String(describing: error))
            }
        case "off":
            // The lock was going off when the app closed: the rows and the
            // files are opened again, and then the record goes.
            //
            // The inbox is told too: the record it holds for this device has
            // to go there as well (the web's `openEverything` queues the
            // delete and `dropOldLocks` sends it). A delete that does not
            // arrive is queued and sent on the next start.
            lockMigration = .removing
            do {
                try openRows(with: dk) { [weak self] p in self?.lockMigrationProgress = p }
            } catch {
                lockMigration = .stuck
                lockMigrationError = "Could not finish."
                NSLog("cha7: the rows could not be opened: %@", String(describing: error))
                return
            }
            let id = rec.id
            await saveLockRecord(nil)
            disableBiometricUnlock()
            let gone = await lockDel(id: id)
            if !gone { await queueLockDrop(id) }
            lockMigration = nil
            lockMigrationProgress = nil
            NSLog("cha7: the lock is off")
        default:
            break
        }
    }
}