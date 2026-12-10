// The first screen: this device has no account of its own yet.
//
// The web client asks for an invitation (or a device link) before it shows
// anything: an account that is not a member of the server's registry cannot
// do anything at all. The native app says the same thing, in the same words,
// with the same three ways in:
//
//  - the link of another device of the same account (with the code it shows);
//  - an invitation (`#invite=…`);
//  - the bootstrap secret of a new server (`#admin=…`).
//
// The link of another device is the one that matters most: it is how a second
// Mac becomes the same account, and the code is what makes it safe — the
// link alone opens nothing.

import SwiftUI
import Cha7Core

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    /// What was pasted: the link, the invitation or the bootstrap secret.
    @State private var pasted: String = ""
    /// The code the other device shows, when the link is a device's.
    @State private var code: String = ""
    /// The name other people will see (only for a new account).
    @State private var name: String = ""
    /// While the bundle comes.
    @State private var busy = false
    /// What went wrong, in the web client's words.
    @State private var error: String?

    /// What the pasted thing is, read.
    private var input: AppModel.LinkInput? {
        AppModel.readLink(pasted)
    }

    /// The account's name, cleaned the way the web client cleans it.
    private var cleanName: String {
        Names.cleanName(name)
    }

    var body: some View {
        VStack(spacing: Cha7Metrics.gap * 2) {
            VStack(spacing: 6) {
                // The brand, the web's h1 (1.75rem) a little larger here: this
                // is the one screen with nothing else on it.
                Text("cha7")
                    .font(Cha7Type.title)
                    .tracking(-0.56)
                    .foregroundStyle(Cha7Palette.text)
                // The web's tagline, word for word.
                Text("A private messenger you host yourself.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                    .multilineTextAlignment(.center)
                // The web's three chips: what cha7 is, in one line each. The
                // list wraps like the web's does; a chip's own words never
                // break.
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    chip("lock", "End-to-end encrypted")
                    chip("add-user", "Invite only")
                    chip("incognito", "No phone number")
                }
            }
            .padding(.bottom, 6)

            // Why this device has no account (when the app knows).
            if let note = model.welcomeNote {
                Text(note)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.danger)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            // The passkey backup: one tap and the account is back, with no
            // file and no passphrase (the web's "Restore with passkey").
            PasskeyRestoreButton()

            // The link, the invitation or the bootstrap secret.
            TextField("Paste the link from your other device", text: $pasted)
                .cha7Field()
                .frame(maxWidth: 460)

            if case .device = input {
                // The code the other device shows next to the link.
                TextField("XXXX-XXXX", text: $code)
                    .cha7Field(monospaced: true)
                    .frame(maxWidth: 200)
                Text("Code shown on your other device")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }

            if case .invite = input {
                TextField("Your name, as contacts will see it", text: $name)
                    .cha7Field()
                    .frame(maxWidth: 460)
            }

            Button(action: go) {
                // The web's `.btn`: 44 px tall, 10×20 of padding.
                Text(busy ? "Linking…" : buttonTitle)
                    .font(Cha7Type.button)
                    .foregroundStyle(Cha7Palette.accentInk)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(Cha7Palette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                    .frame(minWidth: 160)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .disabled(!canGo)

            if let error {
                Text(error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .frame(maxWidth: 460)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Cha7Palette.panel)
                    .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                        .strokeBorder(Cha7Palette.danger.opacity(0.55), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
            }
        }
        .padding(28)
        // The web's `.welcome` is 440 px wide (Welcome.svelte:580).
        .frame(maxWidth: 440, maxHeight: 420)
        // Painted: the screen is the app's own surface, and an unpainted one
        // is a hole in the window's picture (the snapshot shows it white).
        .background(Cha7Palette.bg)
    }

    /// One of the web's chips: its icon and its words, side by side.
    private func chip(_ icon: String, _ words: String) -> some View {
        HStack(spacing: 4) {
            FaIcon(icon, size: 11)
                .foregroundStyle(Cha7Palette.muted)
            Text(words)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Cha7Palette.panel)
        .clipShape(Capsule())
    }

    /// What the button says: the web client's own words for each way in.
    private var buttonTitle: String {
        switch input {
        case .device: return "Link this device"
        case .invite: return "Create my account"
        case .bootstrap: return "Set up the admin account"
        case nil: return "Link this device"
        }
    }

    /// Whether the button does anything: the link has to be there, the code
    /// has to be eight characters, and a new account needs a name.
    private var canGo: Bool {
        guard !busy else { return false }
        switch input {
        case .device: return DeviceLink.normalizeCode(code).count == 8
        case .invite: return !cleanName.isEmpty
        case .bootstrap: return true
        case nil: return false
        }
    }

    /// The work.
    private func go() {
        guard let input else { return }
        busy = true
        error = nil
        Task {
            let failure: String?
            switch input {
            case .device(let id, let secret):
                failure = await model.linkDevice(id: id, secret: secret, code: code)
            case .invite(let token):
                failure = await model.joinAccount(kind: "invite", secret: token, name: cleanName)
            case .bootstrap(let secret):
                failure = await model.joinAccount(kind: "bootstrap", secret: secret, name: cleanName)
            }
            busy = false
            if let failure { error = failure }
        }
    }
}
