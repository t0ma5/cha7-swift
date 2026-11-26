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
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("cha7")
                    .font(.system(size: 34, weight: .semibold))
                Text("Private messages that only you and the people you invite can read.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 6)

            // The link, the invitation or the bootstrap secret.
            TextField("Paste the link from your other device", text: $pasted)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 460)

            if case .device = input {
                // The code the other device shows next to the link.
                TextField("XXXX-XXXX", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                Text("Code shown on your other device")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if case .invite = input {
                TextField("Your name, as contacts will see it", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 460)
            }

            Button(action: go) {
                Text(busy ? "Linking…" : buttonTitle)
                    .frame(minWidth: 160)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!canGo)

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: 460)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(28)
        .frame(maxWidth: 560, maxHeight: 420)
        // Painted: the screen is the app's own surface, and an unpainted one
        // is a hole in the window's picture (the snapshot shows it white).
        .background(Color(nsColor: .windowBackgroundColor))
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
