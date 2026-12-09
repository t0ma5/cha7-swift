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
    /// is sealed, and then every row that is still plain is sealed too.
    func sealRows(with dk: Data) {
        guard let store else { return }
        setSealedKey(dk)
        try? store.recryptAll(to: .sealed)
    }

    /// Opens the rows of this device again (the lock is going off).
    ///
    /// The key is needed to open what is sealed: without it the rows can
    /// not be read, and they stay sealed.
    func openRows(with dk: Data?) {
        guard let store else { return }
        if let dk { setSealedKey(dk) }
        try? store.recryptAll(to: .plain)
        setSealedKey(nil)
    }

    /// The key the rows are sealed with, in the model and in the store.
    ///
    /// The model keeps it because a store that is opened later (the app
    /// starts again after the unlock) has to know it too.
    func setSealedKey(_ dk: Data?) {
        sealedDbKey = dk
        store?.setDbKey(dk)
    }

    /// Finishes a sealing that was interrupted (the web's `finishMigration`).
    ///
    /// The flag says the rows have to be sealed: the app was closed in the
    /// middle of the work, and this seals what is left.
    func finishSealing(rec: LockRecord, dk: Data) async {
        guard rec.mig == "on" else { return }
        sealRows(with: dk)
        var next = rec
        next.mig = nil
        await saveLockRecord(next)
        NSLog("cha7: the sealing of the rows is finished")
    }
}