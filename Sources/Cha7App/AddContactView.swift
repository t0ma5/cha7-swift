// Adding a contact from a pasted link.
//
// The web client's `AddContact.svelte`: a field for their contact link, and
// what it says when the link is not one. The same words, because the same
// person reads them.

import SwiftUI
import Cha7Core

struct AddContactView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// Their contact link: a whole URL, the fragment alone, or a bare key.
    @State private var pasted: String = ""
    /// The name they gave themselves, if the link carried one.
    @State private var name: String = ""
    /// What went wrong, if anything.
    @State private var error: String?
    /// While the contact is being added.
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add contact")
                .font(Cha7Type.heading)
                .tracking(-0.16)
                .foregroundStyle(Cha7Palette.text)

            VStack(alignment: .leading, spacing: 4) {
                Text("Their contact link")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                TextField("https://cha7.pages.dev/#c=…", text: $pasted)
                    .cha7Field()
                    .frame(height: Cha7Metrics.fieldHeight)
                    .onChange(of: pasted) { _, _ in
                        error = nil
                        // A link that carries a name fills the name field in.
                        if name.isEmpty, case .contact(_, let theirs)? = ContactLink.parse(pasted) {
                            name = theirs
                        }
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Name")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                TextField("Their name", text: $name)
                    .cha7Field()
                    .frame(height: Cha7Metrics.fieldHeight)
            }

            if let error {
                Text(error)
                    .cha7Note(tone: .danger)
            }

            HStack(spacing: Cha7Metrics.gap) {
                Spacer()
                Button(action: { dismiss() }) {
                    Text("Cancel").cha7Button(.ghost)
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.plain)
                Button(action: add) {
                    Text("Add").cha7Button(.primary)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.plain)
                .disabled(busy || pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(busy || pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
            }
        }
        .padding(20)
        .frame(width: 420)
        // The sheet paints the app's own background: the system's sheet is
        // light, and the words of a dark app on a light sheet cannot be read.
        .background(Cha7Palette.bg)
    }

    /// The contact is added, and the chat opens.
    private func add() {
        busy = true
        error = nil
        Task { @MainActor in
            do {
                guard case .contact(let pub, let theirs)? = ContactLink.parse(pasted) else {
                    error = "That is not a valid contact link."
                    busy = false
                    return
                }
                let key = try await model.addContact(pub: pub, name: name.isEmpty ? theirs : name)
                busy = false
                dismiss()
                model.openPeer = key
            } catch let e as ContactError {
                error = switch e {
                case .notAKey: "That is not a valid contact key."
                case .ownLink: "That's your own link."
                case .noStore: "Could not open the app's database."
                }
                busy = false
            } catch {
                self.error = "Could not add contact."
                busy = false
            }
        }
    }
}
