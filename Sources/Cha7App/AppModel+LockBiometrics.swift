// The lock's biometric unlock: the finger that opens it, and the secret the
// finger keeps.
//
// The web client unlocks with a passkey whose PRF output unwraps the database
// key (web/src/lib/lockcrypto.ts: bioWrapKey + wrapDbKey/unwrapDbKey), and
// that unlock works without a network. This app seals its database with
// that key too, and the finger's copy of the key travels with the unlock
// secret, so the native equivalent of "a key only the finger can release"
// is the system's own Keychain: the lock's unlock
// secret goes into an item of this app behind the biometry of this Mac
// (.biometryCurrentSet, .userPresence when no finger is enrolled), and the
// finger is asked by LocalAuthentication — the same gate the seed's uses (see
// Biometrics.swift). This is a documented platform adaptation of the web's
// PRF unlock: the browser's passkey is the browser's own keychain, this item
// is the Mac's.
//
// What the item holds is the lock record's id, the proof the PIN gives and
// the current unlock token. Never the PIN: a proof is not a PIN, and what is
// not stored cannot be typed by anybody who takes the item.
//
// The unlock itself is the same `open` call the PIN uses
// (AppModel+LockServer.swift): the inbox sees the same proof and the same
// token, and the token is refreshed and the record updated exactly as after
// a right PIN.
//
// The web's words for the states of the lock screen are in
// web/src/components/LockScreen.svelte, and its answers in
// web/src/lib/lock.svelte.ts. The decisions that are pure live here, so they
// can be checked without a finger and without a network.

import Foundation
import LocalAuthentication
import Security
import Cha7Core

// MARK: - what the finger of this Mac is called

/// The finger of this Mac, as the system names it.
enum LockBiometryKind: String, Sendable, Equatable {
    case touchID
    case faceID

    /// The system's own name for it: "Touch ID", "Face ID".
    var title: String {
        switch self {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        }
    }

    /// The kind of finger a Mac has, as the system says it. nil when it has
    /// none (or one this app does not know).
    static func kind(_ type: LABiometryType) -> LockBiometryKind? {
        switch type {
        case .touchID: return .touchID
        case .faceID: return .faceID
        default: return nil
        }
    }
}

/// What the system said about the finger of this Mac.
enum LockBiometryAvailability: Sendable, Equatable {
    /// A finger is enrolled and can be asked.
    case available(LockBiometryKind)
    /// This Mac has no finger enrolled: the PIN is the only way in.
    case notEnrolled
    /// This Mac cannot ask for a finger at all.
    case unavailable

    /// The decision, out of two facts: what kind of finger this Mac has and
    /// whether one is enrolled on it.
    static func decide(kind: LockBiometryKind?, enrolled: Bool) -> LockBiometryAvailability {
        guard enrolled else { return .notEnrolled }
        guard let kind else { return .unavailable }
        return .available(kind)
    }

    /// What the system says right now. Nothing is asked of the person: the
    /// system is only asked what it has.
    static func current() -> LockBiometryAvailability {
        let context = LAContext()
        var error: NSError?
        let canAsk = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        var enrolled = canAsk
        if let failure = error as? LAError, failure.code == .biometryNotEnrolled { enrolled = false }
        return decide(kind: LockBiometryKind.kind(context.biometryType), enrolled: enrolled)
    }

    /// The Keychain's own flag for the secret: the biometry of this Mac when
    /// there is one, the person themselves when there is not.
    static func protection(for availability: LockBiometryAvailability) -> SecAccessControlCreateFlags {
        if case .available(_) = availability { return .biometryCurrentSet }
        return .userPresence
    }
}

// MARK: - what the lock screen shows

/// What the lock screen shows: the answer the last try got.
///
/// The web's `PinResult` (`ok` / `wrong` / `stale` / `gone`) is the
/// same thing: a stale answer is NOT a wrong PIN. The inbox no longer takes
/// this copy's unlock token, so the PIN was not even looked at — the try was
/// counted all the same.
enum LockScreenState: Sendable, Equatable {
    /// The PIN field, and nothing said about it.
    case pin
    /// The PIN was wrong; this many tries are left.
    case wrong(left: Int)
    /// This copy of the data is older than the last unlock: the PIN was not
    /// looked at (the try was counted all the same).
    case stale(left: Int)
    /// The record is gone at the inbox.
    case gone

    /// The state of an answer of the inbox.
    static func state(for answer: LockOpenAnswer) -> LockScreenState {
        switch answer {
        case .ok:
            return .pin
        case .wrong(let left):
            // The web's rule: the last try used up is the gone state.
            return left <= 0 ? .gone : .wrong(left: left)
        case .stale(let left):
            // The web keeps the stale state, whatever the count says.
            return .stale(left: left)
        case .gone, .wiped:
            return .gone
        case .error:
            // The message is shown as an error; the PIN field stays.
            return .pin
        }
    }
}

/// What came of asking the finger.
enum LockBiometricOutcome: Sendable, Equatable {
    /// The person said no. Nothing is lost: the PIN still works.
    case refused
    /// There is no unlock secret in the Keychain for this lock.
    case notSetUp
    /// The secret is for another lock record (the PIN was changed, or this is
    /// another copy of the data).
    case olderSecret
    /// The inbox decided: its answer is the lock's answer.
    case answered(LockOpenAnswer)
}

extension LockScreenState {
    /// The state the lock screen shows after the finger was asked for.
    static func state(for outcome: LockBiometricOutcome) -> LockScreenState {
        switch outcome {
        case .refused, .notSetUp, .olderSecret:
            // The PIN is still there: nothing was lost.
            return .pin
        case .answered(let answer):
            return state(for: answer)
        }
    }
}

/// What the lock screen offers about the finger.
enum LockBiometryButton: Sendable, Equatable {
    /// Nothing: the PIN is the way in.
    case none
    /// The finger opens the lock.
    case unlock(LockBiometryKind)
    /// The finger can be turned on.
    case turnOn(LockBiometryKind)

    /// The decision: what the system said about the finger, and whether the
    /// secret is already in the Keychain.
    static func button(availability: LockBiometryAvailability, setUp: Bool) -> LockBiometryButton {
        switch availability {
        case .available(let kind):
            return setUp ? .unlock(kind) : .turnOn(kind)
        case .notEnrolled, .unavailable:
            return .none
        }
    }
}

/// The words of the lock screen.
///
/// The stale state says the web's words, word for word (the web's
/// LockScreen.svelte). The rest is this port's own.
enum LockScreenWording {
    /// The stale state: the inbox no longer takes this copy's unlock token,
    /// so the PIN was not even looked at (the try was counted all the same).
    ///
    /// The web offers two ways out of it and picks one: the passkey still
    /// works (then the PIN is set again in Settings), or the data on this
    /// device is deleted. Here the finger is checked by the inbox with this
    /// copy's token, like the PIN is, so it cannot open a stale copy either:
    /// the way out is the second one, and these are the web's words for it.
    static let stale = "The PIN can't open this copy of cha7's data: it is older than the last PIN unlock (for example a restored browser profile or a copied phone). Nothing was checked, and the try was counted. Delete the data on this device, then restore a backup or link this device again."

    /// Why the finger is not offered here.
    static let noBiometry = "This Mac has no Touch ID or Face ID set up, so the PIN is the only way in."

    /// The person said no. Nothing is lost.
    static func refused(_ kind: LockBiometryKind?) -> String {
        guard let kind else { return "The finger was not accepted. The PIN still works." }
        return "\(kind.title) was not accepted. The PIN still works."
    }

    /// There is no unlock secret for this lock on this Mac.
    static func notSetUp(_ kind: LockBiometryKind?) -> String {
        guard let kind else { return "Biometric unlock is not set up on this device. The PIN still works." }
        return "\(kind.title) unlock is not set up on this device. The PIN still works."
    }

    /// The secret in the Keychain is for another lock record.
    static func olderSecret(_ kind: LockBiometryKind?) -> String {
        guard let kind else { return "The saved biometric unlock is for another copy of this lock. The PIN still works." }
        return "The saved \(kind.title) unlock is for another copy of this lock. The PIN still works."
    }

    /// The Keychain would not keep the secret.
    static let notKept = "The Keychain would not keep the unlock secret. The PIN still works."
}

// MARK: - the secret the finger keeps

/// The lock's unlock secret: what the Keychain holds for the finger.
///
/// It is the lock record's id, the proof the PIN gives and the unlock token
/// the inbox handed out. The PIN itself is not here, and is nowhere: the
/// proof is not the PIN.
struct LockBiometricPayload: Sendable, Equatable, Codable {
    /// The lock record's id: the secret belongs to one lock.
    var id: String
    /// The proof the PIN gives (the same HKDF the web derives).
    var proof: String
    /// The unlock token the inbox handed out, nil for a record from before
    /// tokens.
    var tok: String?
    /// The database key, when the rows are sealed: the finger opens the
    /// rows as well as the lock (base64url of the 32 bytes).
    var dk: String?

    init(id: String, proof: String, tok: String?, dk: String? = nil) {
        self.id = id
        self.proof = proof
        self.tok = tok
        self.dk = dk
    }

    /// The secret of a lock record, with the key the rows are sealed with.
    init(rec: LockRecord, dk: Data? = nil) {
        self.id = rec.id
        self.proof = rec.proof
        self.tok = rec.tok
        self.dk = dk.map { Base64URL.encode($0) }
    }

    /// The bytes in the Keychain.
    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// The bytes out of the Keychain.
    static func decoded(_ data: Data) throws -> LockBiometricPayload {
        try JSONDecoder().decode(LockBiometricPayload.self, from: data)
    }
}

/// What the Keychain said.
enum LockBiometricError: Error {
    /// The person said no.
    case refused
    /// There is no secret here (or not for this lock).
    case notSetUp
    /// This Mac cannot ask for a finger.
    case noBiometry
    /// The Keychain said no.
    case keychain
}

/// The lock's unlock secret, behind the finger.
///
/// The app talks to the system's Keychain through this, so a test can put its
/// own secret there instead of asking a Mac for a finger.
protocol LockSecretVault: Sendable {
    /// Whether the secret is here, without asking the finger.
    func exists() -> Bool
    /// The secret, with the finger's answer.
    func open(reason: String) async throws -> LockBiometricPayload
    /// Asks the person for the finger, and throws when the answer was no.
    func ask(reason: String) async throws
    /// Keeps the secret, behind the finger.
    func save(_ payload: LockBiometricPayload, protection: SecAccessControlCreateFlags) throws
    /// The secret is written again (the record's token changed).
    func update(_ payload: LockBiometricPayload) throws
    /// The secret is gone.
    func clear()
}

/// The lock's unlock secret, in the system's Keychain.
///
/// The item belongs to this app and never leaves this Mac
/// (kSecAttrAccessibleWhenUnlockedThisDeviceOnly), and the finger of this
/// Mac opens it. The app asks the finger itself (LocalAuthentication) and
/// the answer travels to the Keychain as the context that says "this person
/// was already verified": the item opens without the password of the Mac and
/// without a second prompt.
struct LockBiometricVault: LockSecretVault {
    /// The item's account: this app's lock.
    static let account = "lock-biometric"

    /// The item's query. The data protection keychain is the one that knows
    /// about biometry; the login keychain is the fallback for a build with no
    /// keychain access group (the finger is asked by the app either way).
    private func query(dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainItem.service,
            kSecAttrAccount as String: Self.account,
        ]
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        return q
    }

    /// Whether the secret is here, without asking the finger: the system says
    /// "it is there and it wants you" instead of opening it.
    func exists() -> Bool {
        for home in [true, false] {
            var q = query(dataProtection: home)
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            let status = SecItemCopyMatching(q as CFDictionary, nil)
            if status == errSecSuccess || status == errSecInteractionNotAllowed { return true }
        }
        return false
    }

    /// The secret, with the finger's answer.
    ///
    /// One prompt: the system is asked, and the answer travels to the
    /// Keychain as the context that opens the item.
    func open(reason: String) async throws -> LockBiometricPayload {
        let context = LAContext()
        context.localizedFallbackTitle = "Use the password"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw LockBiometricError.noBiometry
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else { throw LockBiometricError.refused }
        } catch let failure as LAError {
            // The person said no, or the finger is locked out: nothing is lost.
            switch failure.code {
            case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                throw LockBiometricError.noBiometry
            default:
                throw LockBiometricError.refused
            }
        }
        guard let data = try readData(context: context) else { throw LockBiometricError.notSetUp }
        return try LockBiometricPayload.decoded(data)
    }

    /// Asks the person for the finger, and throws when the answer was no.
    func ask(reason: String) async throws {
        let context = LAContext()
        context.localizedFallbackTitle = "Use the password"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw LockBiometricError.noBiometry
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else { throw LockBiometricError.refused }
        } catch let failure as LAError {
            // The person said no, or the finger is locked out: nothing is lost.
            switch failure.code {
            case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                throw LockBiometricError.noBiometry
            default:
                throw LockBiometricError.refused
            }
        }
    }

    /// Keeps the secret, behind the finger.
    ///
    /// The item is written with an access control of its own: the finger of
    /// this Mac opens it, and no other Mac ever can.
    func save(_ payload: LockBiometricPayload, protection: SecAccessControlCreateFlags) throws {
        let data = try payload.encoded()
        // The old one goes first: the access control of an item cannot be
        // changed, so the item has to be written again with the new one.
        clear()
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, protection, &error)
        else { throw LockBiometricError.keychain }
        var q = query(dataProtection: true)
        q[kSecValueData as String] = data
        q[kSecAttrAccessControl as String] = access
        if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
        // The system said no (this build carries no keychain access group for
        // the data protection keychain): the login keychain takes it, and the
        // app asks the finger itself before every read.
        var fallback = query(dataProtection: false)
        fallback[kSecValueData as String] = data
        fallback[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(fallback as CFDictionary, nil) == errSecSuccess else {
            throw LockBiometricError.keychain
        }
    }

    /// The secret is written again (the record's token changed).
    ///
    /// The item stays where it is: the access control of an item cannot be
    /// changed, and it does not have to be.
    func update(_ payload: LockBiometricPayload) throws {
        let data = try payload.encoded()
        for home in [true, false] {
            let status = SecItemUpdate(query(dataProtection: home) as CFDictionary,
                                       [kSecValueData as String: data] as CFDictionary)
            if status == errSecSuccess { return }
        }
        throw LockBiometricError.notSetUp
    }

    /// The secret is gone.
    func clear() {
        for home in [true, false] {
            SecItemDelete(query(dataProtection: home) as CFDictionary)
        }
    }

    /// The bytes of the item, with the answer the person gave.
    private func readData(context: LAContext) throws -> Data? {
        for home in [true, false] {
            var q = query(dataProtection: home)
            q[kSecUseAuthenticationContext as String] = context
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecSuccess, let data = out as? Data { return data }
            if status == errSecAuthFailed || status == errSecUserCanceled
                || status == errSecInteractionNotAllowed {
                throw LockBiometricError.refused
            }
        }
        return nil
    }
}

// MARK: - the model

extension AppModel {
    // ---------- what the system says about the finger ----------

    /// What this Mac has, and whether the secret is kept. Nothing is asked of
    /// the person: the system is only asked what it has.
    func refreshLockBiometry() {
        lockBiometry = LockBiometryAvailability.current()
        biometricUnlockOn = lockVault.exists()
    }

    // ---------- turning it on and off ----------

    /// Turns the biometric unlock on.
    ///
    /// The system is asked once, and the lock's unlock secret goes into the
    /// Keychain behind the finger. The PIN keeps working all the time: the
    /// finger is a second door, not the only one.
    ///
    /// Returns nil when it is on, or the words of why it is not.
    @discardableResult
    func enableBiometricUnlock() async -> String? {
        guard let rec = lockRecord else { return "The lock is not on." }
        let availability = LockBiometryAvailability.current()
        guard case .available(let kind) = availability else {
            return LockScreenWording.noBiometry
        }
        let vault = lockVault
        do {
            try await vault.ask(reason: "Turn on \(kind.title) unlock for cha7")
        } catch {
            return LockScreenWording.refused(kind)
        }
        do {
            try vault.save(LockBiometricPayload(rec: rec, dk: store?.currentDbKey),
                           protection: LockBiometryAvailability.protection(for: availability))
        } catch {
            return LockScreenWording.notKept
        }
        biometricUnlockOn = true
        lockBiometry = availability
        return nil
    }

    /// Turns the biometric unlock off: the secret goes out of the Keychain.
    /// The PIN is untouched.
    func disableBiometricUnlock() {
        lockVault.clear()
        biometricUnlockOn = false
    }

    // ---------- unlocking with the finger ----------

    /// Unlocks with the finger.
    ///
    /// The same `open` call the PIN uses: the inbox sees the proof the PIN
    /// gives and the token this device holds, and answers as it does for the
    /// PIN — the token is refreshed and the record updated exactly as after a
    /// right PIN (the web's `unlockWithPin`).
    ///
    /// A refused finger loses nothing: the PIN is still there.
    func unlockWithBiometrics() async {
        guard let rec = lockRecord else { return }
        errorText = nil
        lockState = .pin
        let kind: LockBiometryKind? = {
            if case .available(let k) = lockBiometry { return k }
            return nil
        }()
        let payload: LockBiometricPayload
        do {
            payload = try await lockVault.open(reason: "Unlock cha7")
        } catch LockBiometricError.refused {
            errorText = LockScreenWording.refused(kind)
            return
        } catch LockBiometricError.noBiometry {
            errorText = LockScreenWording.noBiometry
            lockBiometry = .notEnrolled
            return
        } catch {
            errorText = LockScreenWording.notSetUp(kind)
            biometricUnlockOn = false
            return
        }
        guard payload.id == rec.id, payload.proof == rec.proof else {
            // The secret belongs to another lock record (the PIN was changed,
            // or this is another copy of the data).
            errorText = LockScreenWording.olderSecret(kind)
            return
        }
        let answer = await lockOpen(rec: rec, proof: payload.proof, tok: payload.tok)
        // The finger brings the key the rows are sealed with, the same way
        // the PIN brings it wrapped in the record.
        await handleLockAnswer(answer, rec: rec, dk: payload.dk.flatMap({ Base64URL.decode($0) }))
    }

    /// The secret in the Keychain carries the token the record holds now: a
    /// right PIN hands out a new one, and the finger has to show it.
    func refreshBiometricSecret(rec: LockRecord) {
        guard biometricUnlockOn else { return }
        do {
            try lockVault.update(LockBiometricPayload(rec: rec, dk: store?.currentDbKey))
        } catch {
            NSLog("cha7: the biometric secret could not be written again")
        }
    }
}
