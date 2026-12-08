// "Restore with passkey", the one tap that brings the account back on a
// device that has nothing (the web's Welcome.svelte).
//
// The button is only there when this Mac knows a passkey: there is nothing
// to restore from otherwise. The secret lives in the Keychain and only the
// finger opens it; what the server holds is ciphertext.

import SwiftUI
import Cha7Core

struct PasskeyRestoreButton: View {
    @EnvironmentObject private var model: AppModel

    /// The passkeys of this Mac: the list is short, and the Keychain is
    /// the user's, not ours to write on.
    @State private var passkeys: [PasskeyRecord] = []
    /// While the account comes back.
    @State private var busy = false
    /// What went wrong, in the web client's words.
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 8) {
            if !passkeys.isEmpty {
                Button(action: restore) {
                    HStack(spacing: 6) {
                        FaIcon("key", size: 13.6)
                        Text(busy ? "Restoring…" : "Restore with passkey")
                            .font(Cha7Type.button)
                            .foregroundStyle(Cha7Palette.accentInk)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(Cha7Palette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(busy)
                Text("or")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let errorText {
                Text(errorText)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
        }
        .onAppear {
            passkeys = (try? AppModel.passkeyVault().records()) ?? []
        }
    }

    /// The account comes back from what the server holds for the passkey:
    /// one tap, no file, no passphrase.
    private func restore() {
        guard !busy else { return }
        busy = true
        errorText = nil
        Task {
            do {
                let restored = try await model.restoreWithPasskey()
                _ = try await model.applyRestoredPasskey(restored)
            } catch {
                let failure = error as? PasskeyFailure
                errorText = failure?.message ?? PasskeyStore.pkLine(error)
            }
            busy = false
        }
    }
}
