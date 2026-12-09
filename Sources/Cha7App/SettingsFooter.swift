// The rules at the foot of the settings window.
//
// The web keeps each of these next to the row it belongs to: the page is
// long, and the text is read where it matters. On macOS the window is the
// place for them — the rules that are read once go to the end of the
// window, where they are read and then do not get in the way.
//
// The security ones are never hidden: the PIN is not stored, the local file
// is encrypted while the lock is on, and an invite link goes to one person
// and no further.
//
// The text is the web's, word for word.

import SwiftUI

/// The rules of the settings window: the ones that are read once.
struct SettingsFooter: View {
    /// The rules, one per line.
    let rules: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The system's own separator between the cards above and the
            // rules below.
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rules, id: \.self) { rule in
                    Text(rule)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .background(Cha7Palette.bg)
    }
}
