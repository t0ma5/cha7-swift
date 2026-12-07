// The screen of the waiting finger.

// The seed is behind the finger. The system asked and the person did not
// put it on, so the app says so and asks again. The account is NOT lost:
// the seed is still there, and this is the same thing the web's lock screen
// does when the PIN is not right, only that here the answer is the finger.

import SwiftUI
import Cha7Core

struct FingerprintView: View {
    @EnvironmentObject private var model: AppModel
    @State private var busy = false

    var body: some View {
        VStack(spacing: Cha7Metrics.gap * 2) {
            Cha7Logo(size: 22)
            Text("cha7 is waiting for the fingerprint")
                .font(Cha7Type.brand)
                .tracking(-0.38)
                .foregroundStyle(Cha7Palette.text)
            Text("This device's key is behind the fingerprint. Nothing was lost: put your finger on it to open the account.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button(action: ask) {
                Text(busy ? "Asking…" : "Use the fingerprint")
                    .cha7Button(.primary)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 180)
            .disabled(busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(Cha7Palette.bg)
    }

    private func ask() {
        guard !busy else { return }
        busy = true
        Task {
            await model.unlockWithFingerprint()
            busy = false
        }
    }
}
