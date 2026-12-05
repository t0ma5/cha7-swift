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
// token, the inbox's secret (unused — this app does not seal its database),
// and the panic PIN's own hash (the panic PIN is recognised here, without
// the network, and wipes the device). A wrong answer shows the count; ten
// wrong tries show the gone state, and only "Forgot the PIN?" gets past it.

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
    /// The inbox's secret for the PIN. Stored in the kv row, never logged;
    /// unused here — this app does not seal its database.
    var s: String?
    /// The panic PIN's own salt and local hash: 16-byte salt, HKDF
    /// (cha7-lock-panic-local) base64url. nil when no panic PIN is set.
    var panicSalt: String?
    var panicHash: String?

    /// The web's default: lock one minute after the window goes to the background.
    static let defaultAfter = 60_000

    /// Convenience init with the older, pre-token records (the token and the
    /// secret are filled in from the kv row at save time).
    init(id: String, pub: String, salt: String, proof: String, after: Int, tries: Int, tok: String? = nil, s: String? = nil, panicSalt: String? = nil, panicHash: String? = nil) {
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
        return LockRecord(id: id, pub: pub, salt: salt, proof: proof, after: after, tries: tries,
                          tok: tok, s: s, panicSalt: panicSalt, panicHash: panicHash)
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
        VStack(spacing: Cha7Metrics.gap * 2) {
            // The web's lock screen shows the logo disc, not a padlock
            // (LockScreen.svelte:170).
            Cha7Logo(size: 22)
            Text("cha7 is locked")
                .font(Cha7Type.brand)
                .tracking(-0.38)
                .foregroundStyle(Cha7Palette.text)
            if gone { goneView } else { pinView }
            if let error = model.errorText {
                Text(error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(Cha7Palette.bg)
    }

    private var goneView: some View {
        VStack(spacing: Cha7Metrics.gap) {
            Text("The server no longer takes this PIN: the record at the inbox is gone.")
                .cha7Note()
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
                    .cha7Button(.primary)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 160)
            .keyboardShortcut(.return, modifiers: [])
            .disabled(busy || pin.isEmpty)
            if left < LOCK_MAX_TRIES {
                Text("Wrong PIN. \(left) \(left == 1 ? "try" : "tries") left.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            wipeBox
        }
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
