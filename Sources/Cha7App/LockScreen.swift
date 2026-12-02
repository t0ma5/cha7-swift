// The lock screen: all there is of the window until the PIN unlocks it.
//
// The web client is a page that reloads into this screen (nothing decrypted
// survives, no socket, no timers).  Here the screen is an overlay over the
// window and the lock is the model's flag (`AppModel.locked`): the model
// stops the inbox and waits behind it, and the window draws nothing else
// until the PIN is right again.
//
// The PIN is not kept.  What the store keeps is the *proof* the PIN gives,
// derived the same way the web client derives it — Cha7Core's scrypt over
// the PIN and this record's salt, HKDF under the "cha7-lock-proof" label —
// plus the salt, the record's id and how long cha7 holds the lock in the
// background.  The panic PIN, the biometric passkey and the inbox's half of
// the key are not in the app yet: unlocking is a local check, so the screen
// says what the web cannot (the PIN needs no internet here).  A wrong PIN
// is counted locally, and ten wrong tries end the PIN for good — after
// that the only way past is "Forgot the PIN?", which wipes this device the
// way the web's panic PIN does.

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

    /// The web's default: lock one minute after the window goes to the background.
    static let defaultAfter = 60_000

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
        return LockRecord(id: id, pub: pub, salt: salt, proof: proof, after: after, tries: tries)
    }
}

/// The lock screen: the one thing on screen until the PIN is right.
struct LockScreen: View {
    @EnvironmentObject private var model: AppModel
    @State private var pin = ""
    @State private var busy = false
    @State private var wipeOpen = false
    @State private var wipeText = ""
    @State private var wiping = false

    private var left: Int { LOCK_MAX_TRIES - (model.lockRecord?.tries ?? 0) }
    private var gone: Bool { left <= 0 }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.fill")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("cha7 is locked")
                .font(.title2.weight(.semibold))
            if gone { goneView } else { pinView }
            if let error = model.errorText {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(Color(.windowBackgroundColor))
    }

    private var goneView: some View {
        VStack(spacing: 8) {
            Text("The PIN can't open this device any more: it was wrong \(LOCK_MAX_TRIES) times.")
                .font(.callout)
                .foregroundStyle(.secondary)
            wipeBox
        }
    }

    private var pinView: some View {
        VStack(spacing: 12) {
            TextField("PIN", text: $pin)
                .textFieldStyle(.roundedBorder)
                .font(.title2.monospaced())
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.primary)
                .frame(maxWidth: 240)
                .onSubmit(unlock)
            Button(busy ? "Checking…" : "Unlock", action: unlock)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(busy || pin.isEmpty)
            if left < LOCK_MAX_TRIES {
                Text("Wrong PIN. \(left) \(left == 1 ? "try" : "tries") left.")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            wipeBox
        }
    }

    /// The web's "Forgot the PIN?": a second screen in the middle of this one,
    /// and typing DELETE takes the data.
    private var wipeBox: some View {
        Group {
            if wipeOpen {
                VStack(spacing: 8) {
                    Text("Deletes everything stored on this device: the account, the chats, the files. Nothing here can be read without the PIN.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("Type DELETE to confirm", text: $wipeText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    HStack(spacing: 10) {
                        Button(wiping ? "Deleting…" : "Delete data on this device", role: .destructive) { wipe() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(wipeText != "DELETE" || wiping)
                        Button("Cancel") { wipeOpen = false; wipeText = "" }
                            .keyboardShortcut(.cancelAction)
                            .disabled(wiping)
                    }
                }
            } else {
                Button("Forgot the PIN?") { wipeOpen = true }
                    .buttonStyle(.link)
                    .font(.callout)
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
