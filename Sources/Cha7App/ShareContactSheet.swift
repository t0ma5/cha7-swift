// The contact picker: who to share as a card.
//
// The web's "Contact" item of the attach menu does not open the address
// book: it asks for one of MY contacts — the ones with a cha7 key — and
// shares that one as a card (`chats.shareContact`, `ChatView.svelte`'s
// `shareable`). A card is a key and a name, so a card can only be about
// somebody who has a cha7 inbox; a stranger of the address book has none.
//
// The sheet below is that list, and nothing else.

import SwiftUI
import Cha7Core

/// The people whose card can be shared into the open chat.
///
/// The web excludes the person of the chat: they know themselves.
struct ShareContactSheet: View {
    @EnvironmentObject private var model: AppModel
    /// The chat the card goes into.
    let peer: String
    /// The sheet goes away.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Share a contact")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
                .padding(.horizontal, Cha7Metrics.inset)
                .padding(.vertical, Cha7Metrics.gap)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(shareable) { contact in
                        Button {
                            // The card carries the name they gave themselves,
                            // never the alias I gave them (the web's rule).
                            let name = contact.name
                            dismiss()
                            Task { await model.sendContactCard(pub: contact.pub, name: name) }
                        } label: {
                            HStack(spacing: Cha7Metrics.gap) {
                                Text(contact.displayName)
                                    .font(Cha7Type.body)
                                    .foregroundStyle(Cha7Palette.text)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.custom(Cha7Font.family, size: 12))
                                    .foregroundStyle(Cha7Palette.muted)
                            }
                            .padding(.horizontal, Cha7Metrics.inset)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                    if shareable.isEmpty {
                        Text("You have no contacts to share yet.")
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.muted)
                            .padding(Cha7Metrics.inset)
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 320)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Cha7Metrics.inset)
            .padding(.vertical, Cha7Metrics.gap)
        }
        .frame(width: 360)
        .background(Cha7Palette.bg)
    }

    /// The people whose card can be shared: my accepted contacts, without
    /// the person of the open chat (they know themselves), by name.
    ///
    /// The web's `chats.people`: accepted only, no groups, not me.
    private var shareable: [Contact] {
        model.chats
            .filter { $0.status == .accepted && $0.pub != peer }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}
