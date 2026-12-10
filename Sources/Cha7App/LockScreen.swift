// The lock screen: all there is of the window until the PIN unlocks it.
//
// The web client is a page that reloads into this screen (nothing decrypted
// survives, no socket, no timers).  Here the screen is an overlay over the
// window and the lock is the model's flag (`AppModel.locked`): the model
// stops the inbox and waits behind it, and the window draws nothing else
// until the PIN is right again.
//
// Unlocking is the server's call, not a local one: the record carries the
// proof the PIN gives (the same scrypt + "cha7-lock-proof" HKDF the web
// derives) and the token the inbox hands out, and the PIN is checked by the
// inbox — a wrong PIN is counted there (10 tries, then the inbox deletes the
// record). What this device keeps locally: the salt, the proof, the id, the
// token, the inbox's secret (the half that wraps the database key),
// and the panic PIN's own hash (the panic PIN is recognised here, without
// the network, and wipes the device). A wrong answer shows the count; ten
// wrong tries show the gone state, and only "Forgot the PIN?" gets past it.
//
// The web keeps the two refusals apart (web/src/lib/lock.svelte.ts:
// `PinResult`), and this screen does too: a wrong PIN shows the count, while
// a stale answer — the inbox no longer takes this copy's unlock token, so
// the PIN was not even looked at, though the try was counted — says so in
// the web's own words and keeps the way out the web offers.
//
// The finger is the native of the web's passkey unlock (there the passkey's
// PRF unwraps the database key; here the database key travels with the
// unlock secret, which is kept in the Keychain behind the biometry of this Mac —
// see AppModel+LockBiometrics.swift). The button carries the system's own
// name for the finger of this Mac: Touch ID or Face ID.

import SwiftUI
import Cha7Core

/// The record of this device's lock, as the kv holds it ("lock").
///
/// Nothing in it opens the data by itself: the only thing it holds that can
/// open anything is the proof, and a proof is not the PIN.
struct LockRecord: Sendable, Equatable {
    /// The lock's id: 16 random bytes, base64url (22 characters).
    var id: String
    /// The account key the lock belongs to (the inbox id).
    var pub: String
    /// The scrypt salt of the PIN: 16 random bytes, base64url.
    var salt: String
    /// The proof the PIN gives: HKDF(scrypt(PIN, salt), "cha7-lock-proof"), base64url.
    var proof: String
    /// How long cha7 holds the lock after the window goes to the background.
    var after: Int
    /// Tries used on this record (the web counts them server-side).
    var tries: Int
    /// The unlock token the inbox handed out: 32 random bytes, base64url
    /// (43 characters). The record is meaningless without it — the server
    /// refuses a proof for a record it doesn't know or that shows no token.
    var tok: String?
    /// The inbox's secret for the PIN: the half that, together with the PIN's
    /// own half, wraps the database key. Stored in the kv row, never logged.
    var s: String?
    /// The panic PIN's own salt and local hash: 16-byte salt, HKDF
    /// (cha7-lock-panic-local) base64url. nil when no panic PIN is set.
    var panicSalt: String?
    var panicHash: String?
    /// The database key, wrapped for the PIN: the rows of this device are
    /// sealed with it while the lock is on, and the PIN opens it (the web's
    /// `pinWrap`). base64url of the sealed key. nil for a record from before
    /// the sealing (the rows of that one are plain).
    var dkWrap: String?
    /// Whether a sealing or an unsealing was interrupted: "on" (the rows
    /// have to be sealed) or "off" (they have to be opened again). The web's
    /// `mig`: the flag is there so a device that was closed in the middle of
    /// the work finishes it on the next unlock.
    var mig: String?

    /// The web's default: lock one minute after the window goes to the background.
    static let defaultAfter = 60_000

    /// Convenience init with the older, pre-token records (the token and the
    /// secret are filled in from the kv row at save time).
    init(id: String, pub: String, salt: String, proof: String, after: Int, tries: Int, tok: String? = nil, s: String? = nil, panicSalt: String? = nil, panicHash: String? = nil, dkWrap: String? = nil, mig: String? = nil) {
        self.id = id
        self.pub = pub
        self.salt = salt
        self.proof = proof
        self.after = after
        self.tries = tries
        self.tok = tok
        self.s = s
        self.panicSalt = panicSalt
        self.panicHash = panicHash
        self.dkWrap = dkWrap
        self.mig = mig
    }

    // ---------- storage: the kv "lock" row ----------

    var kvValue: JSONValue {
        .object([
            ("v", .number(1)),
            ("id", .string(id)),
            ("pub", .string(pub)),
            ("salt", .string(salt)),
            ("proof", .string(proof)),
            ("after", .number(Double(after))),
            ("tries", .number(Double(tries))),
            ("tok", tok.map { .string($0) } ?? .null),
            ("s", s.map { .string($0) } ?? .null),
            ("panicSalt", panicSalt.map { .string($0) } ?? .null),
            ("panicHash", panicHash.map { .string($0) } ?? .null),
            ("dkWrap", dkWrap.map { .string($0) } ?? .null),
            ("mig", mig.map { .string($0) } ?? .null),
        ])
    }

    /// nil when the row is not a lock record of this app's own making.
    static func fromJSON(_ v: JSONValue?) -> LockRecord? {
        guard let v = v, v["v"]?.intValue == 1,
              let id = v["id"]?.stringValue, isLockID(id),
              let pub = v["pub"]?.stringValue, !pub.isEmpty,
              let salt = v["salt"]?.stringValue,
              let saltBytes = Base64URL.decode(salt), saltBytes.count == 16,
              let proof = v["proof"]?.stringValue, isLockProof(proof)
        else { return nil }
        let after = v["after"]?.intValue.map(Int.init) ?? LockRecord.defaultAfter
        let tries = v["tries"]?.intValue.map(Int.init) ?? 0
        guard after >= 0, tries >= 0 else { return nil }
        // A token that isn't one is left out (the record itself still says the lock is on).
        var tok: String? = nil
        if let tokValue = v["tok"], case .string(let s) = tokValue, isLockToken(s) { tok = s }
        // The secret is kept apart: it is never logged and the app doesn't use it.
        var s: String? = nil
        if let sValue = v["s"], case .string(let s2) = sValue, Base64URL.decode(s2)?.count == 32 { s = s2 }
        // Panic PIN: its own salt and local hash, nothing more.
        var panicSalt: String? = nil
        var panicHash: String? = nil
        if let saltValue = v["panicSalt"], case .string(let salt2) = saltValue,
           let saltBytes2 = Base64URL.decode(salt2), saltBytes2.count == 16 {
            if let hashValue = v["panicHash"], case .string(let hash2) = hashValue, isLockProof(hash2) {
                panicSalt = salt2
                panicHash = hash2
            }
        }
        // The wrapped database key: only when it is a sealed key of 32 bytes.
        var dkWrap: String? = nil
        if let dkValue = v["dkWrap"], case .string(let dkString) = dkValue,
           let dkBytes = Base64URL.decode(dkString), dkBytes.count > 16 {
            dkWrap = dkString
        }
        // The migration flag: only "on" and "off" are the ones of the web.
        var mig: String? = nil
        if let migValue = v["mig"], case .string(let migString) = migValue,
           migString == "on" || migString == "off" {
            mig = migString
        }
        return LockRecord(id: id, pub: pub, salt: salt, proof: proof, after: after, tries: tries,
                          tok: tok, s: s, panicSalt: panicSalt, panicHash: panicHash,
                          dkWrap: dkWrap, mig: mig)
    }
}

/// The lock screen: the one thing on screen until the PIN is right.
struct LockScreen: View {
    @EnvironmentObject private var model: AppModel
    @State private var pin = ""
    @State private var busy = false
    /// The finger is being asked (a second prompt of its own).
    @State private var bioBusy = false
    @State private var wipeOpen = false
    @State private var wipeText = ""
    @State private var wiping = false

    private var left: Int { LOCK_MAX_TRIES - (model.lockRecord?.tries ?? 0) }
    private var gone: Bool { left <= 0 }
    /// Whether the finger can open the lock: the web asks for it in the same
    /// words it offers the way out.
    private var hasFinger: Bool { model.biometricUnlockOn }

    var body: some View {
        VStack(spacing: Cha7Metrics.gap * 2) {
            // The web's lock screen shows the logo disc, not a padlock
            // (LockScreen.svelte:170).
            Cha7Logo(size: 22)
            Text("cha7 is locked")
                .font(Cha7Type.brand)
                .tracking(-0.38)
                .foregroundStyle(Cha7Palette.text)
            biometricView
            // The web's screen while an interrupted change of the lock is
            // being finished (LockScreen.svelte:167): it takes the place of
            // the PIN, not of the rest of the screen.
            if let migration = model.lockMigration {
                migrationView(migration)
            } else if case .stale = model.lockState {
                // The web's three states: the PIN, the copy that is too old,
                // and the record that is gone.
                staleView
            } else if model.lockState == .gone || gone {
                goneView
            } else {
                pinView
            }
            if let error = model.errorText {
                Text(error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(Cha7Palette.bg)
        .task { model.refreshLockBiometry() }
    }

    /// The web's screen while an interrupted change of the lock is being
    /// finished (`LockScreen.svelte:167-176`): the title says what is being
    /// done, the bar says how far it has gone, and when it does not finish
    /// there is a way to try again.
    private func migrationView(_ migration: LockMigration) -> some View {
        VStack(spacing: Cha7Metrics.gap) {
            Text(migration == .removing ? "Removing the lock…" : "Encrypting…")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
            ProgressView(value: model.lockMigrationProgress ?? 0)
                .frame(width: 240)
            Text("Finishing what was interrupted. Keep cha7 open.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            if migration == .stuck {
                if let error = model.lockMigrationError {
                    Text(error)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.danger)
                }
                Button("Try again") { tryAgain() }
                    .cha7Button(.primary)
                    .buttonStyle(.plain)
            }
        }
    }

    /// The web's "Try again": the page is reloaded and the work is tried
    /// again from the start.
    private func tryAgain() {
        Task { await model.retryLockMigration() }
    }

    /// The finger's button, with the system's own name for the finger of this
    /// Mac ("Touch ID", "Face ID") — never one of them hardcoded.
    @ViewBuilder
    private var biometricView: some View {
        switch LockBiometryButton.button(availability: model.lockBiometry, setUp: model.biometricUnlockOn) {
        case .none:
            EmptyView()
        case .unlock(let kind):
            Button(action: unlockWithFinger) {
                Text("Unlock with \(kind.title)")
                    .cha7Button(.primary)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 160)
            .disabled(bioBusy)
        case .turnOn(let kind):
            Button(action: turnOnFinger) {
                Text("Turn on \(kind.title) unlock")
                    .cha7Button(.ghost)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 160)
            .disabled(bioBusy)
        }
    }

    /// The stale state: the inbox no longer takes this copy's unlock token,
    /// so the PIN was not even looked at (the try was counted all the same).
    /// The web's words, and the web's way out: the data on this device goes.
    private var staleView: some View {
        VStack(spacing: Cha7Metrics.gap) {
            Text(LockScreenWording.stale)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.danger)
            wipeBox
        }
    }

    /// The record that is gone: the PIN will never open this device again.
    /// The web's words, and the web's two ways out (the web's LockScreen.svelte).
    private var goneView: some View {
        VStack(spacing: Cha7Metrics.gap) {
            Text("The PIN can't open this device any more: it was wrong \(LOCK_MAX_TRIES) times, or this device was forgotten from another one.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.danger)
            Text(hasFinger
                 ? "Face ID / fingerprint still works."
                 : "What is stored here can never be read again. Delete it, then restore a backup or link this device again.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            wipeBox
        }
    }

    private var pinView: some View {
        VStack(spacing: Cha7Metrics.inset) {
            TextField("PIN", text: $pin)
                .cha7Field(monospaced: true)
                .font(.custom(Cha7Font.family, size: 22).monospacedDigit())
                .multilineTextAlignment(.center)
                // The web's PIN field: centred, with the letters spread out.
                .tracking(6.6)
                .foregroundStyle(Cha7Palette.text)
                .frame(maxWidth: 240)
                .onSubmit(unlock)
            Button(action: unlock) {
                Text(busy ? "Checking…" : "Unlock")
                    // The web makes the PIN's button the quiet one when the
                    // finger can open the lock too.
                    .cha7Button(model.biometricUnlockOn ? .ghost : .primary)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 160)
            .keyboardShortcut(.return, modifiers: [])
            .disabled(busy || pin.isEmpty)
            // The web's warning: the last tries say what happens after them.
            if left < LOCK_MAX_TRIES {
                Text(wrongPinWarning)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            // The web's notice when there is no connection: the PIN is
            // checked by the server, so it needs the internet. The state
            // comes from the system's own path monitor, not from the socket:
            // the socket is stopped while the app is locked. And it is only
            // drawn when the monitor has answered and says there is no route
            // (nil means "not known yet").
            if model.networkReachable == false {
                Text(offlineNotice)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            wipeBox
        }
    }

    /// The web's warning after a wrong PIN: with three tries left or fewer
    /// it says what happens when they are gone, and whether what is stored
    /// here can still be read.
    private var wrongPinWarning: String {
        let base = "Wrong PIN. \(left) \(left == 1 ? "try" : "tries") left"
        guard left <= 3 else { return base + "." }
        let after = "after that the PIN stops working for good"
        let lost = hasFinger ? "" : ", and what is stored here can never be read again"
        return base + ": " + after + lost + "."
    }

    /// The web's notice when the device has no connection: the PIN is
    /// checked by the server, so it needs the internet — but the finger does
    /// not.
    private var offlineNotice: String {
        hasFinger
        ? "No connection. The PIN is checked with the server, so it needs the internet; Face ID / fingerprint works without."
        : "No connection. The PIN is checked with the server, so it needs the internet."
    }

    /// The web's "Forgot the PIN?": a second screen in the middle of this one,
    /// and typing DELETE takes the data.
    private var wipeBox: some View {
        Group {
            if wipeOpen {
                VStack(spacing: Cha7Metrics.gap) {
                    Text("Deletes everything stored on this device: the account, the chats, the files. Nothing here can be read without the PIN.")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                    TextField("Type DELETE to confirm", text: $wipeText)
                        .cha7Field()
                        .frame(maxWidth: 260)
                    HStack(spacing: 10) {
                        Button(wiping ? "Deleting…" : "Delete data on this device", role: .destructive) { wipe() }
                            .cha7Button(.danger)
                            .buttonStyle(.plain)
                            .keyboardShortcut(.defaultAction)
                            .disabled(wipeText != "DELETE" || wiping)
                        Button("Cancel") { wipeOpen = false; wipeText = "" }
                            .cha7Button(.ghost)
                            .buttonStyle(.plain)
                            .keyboardShortcut(.cancelAction)
                            .disabled(wiping)
                    }
                }
            } else {
                // The web's link is centred under the form.
                HStack {
                    Spacer(minLength: 0)
                    Button("Forgot the PIN?") { wipeOpen = true }
                        .cha7Button(.link)
                        .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func unlock() {
        guard !busy, !pin.isEmpty else { return }
        let candidate = pin
        busy = true
        Task {
            await model.unlock(pin: candidate)
            if model.locked { pin = "" }   // refused: erase it, like the web does
            busy = false
        }
    }

    /// The finger opens the lock: the same call the PIN makes, so the token
    /// is refreshed and the record updated as after a right PIN.
    private func unlockWithFinger() {
        guard !bioBusy else { return }
        bioBusy = true
        Task {
            await model.unlockWithBiometrics()
            bioBusy = false
        }
    }

    /// The finger is turned on: the system is asked once and the unlock
    /// secret goes into the Keychain behind it. The PIN keeps working.
    private func turnOnFinger() {
        guard !bioBusy else { return }
        bioBusy = true
        Task {
            if let problem = await model.enableBiometricUnlock() {
                model.errorText = problem
            }
            bioBusy = false
        }
    }

    private func wipe() {
        guard !wiping else { return }
        wiping = true
        Task {
            await model.wipeDevice()
            wiping = false
            wipeText = ""
            wipeOpen = false
        }
    }
}
