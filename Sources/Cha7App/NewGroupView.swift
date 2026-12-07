// Making a group: the web's `NewGroup.svelte`.
//
// A name, and the contacts who are in it: a group needs three people (the one
// who makes it and two contacts), and no more than the admin's "max group
// size". Only my contacts can be picked. The same words, because the same
// person reads them.

import SwiftUI
import Cha7Core

/// Whether the sheet that makes a group is open (the settings screen has one
/// of its own, and this is the same pattern).
@MainActor
final class NewGroupState: ObservableObject {
    @Published var shown = false
}

extension AppModel {
    /// The group's sheet state (`NewGroupState`).
    static let newGroupState = NewGroupState()
}

/// The sheet: it hangs on the window, wherever it was opened from.
private struct Cha7NewGroupModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var group = AppModel.newGroupState

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $group.shown) {
                NewGroupView()
                    .environmentObject(model)
            }
    }
}

extension View {
    /// The sheet that makes a group.
    func cha7NewGroup() -> some View {
        modifier(Cha7NewGroupModifier())
    }
}

struct NewGroupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The group's name.
    @State private var name: String = ""
    /// The contacts that are in it.
    @State private var picked: Set<String> = []
    /// What went wrong, if anything.
    @State private var error: String?
    /// While the group is being made.
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New group")
                .font(Cha7Type.heading)
                .tracking(-0.16)
                .foregroundStyle(Cha7Palette.text)

            VStack(alignment: .leading, spacing: 4) {
                Text("Group name")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                TextField("Name", text: $name)
                    .cha7Field()
                    .frame(height: Cha7Metrics.fieldHeight)
                    .onChange(of: name) { _, value in
                        error = nil
                        // The web's field: 32 characters, no more.
                        if value.count > 32 { name = String(value.prefix(32)) }
                    }
            }

            Text("Members · \(size) of \(model.maxGroup)")
                .font(Cha7Type.smallMedium)
                .foregroundStyle(Cha7Palette.text)

            if model.people.isEmpty {
                Text("A group needs at least 3 people: add two contacts first.")
                    .cha7Note()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.people) { person in
                            pick(person)
                        }
                    }
                }
                .frame(maxHeight: 180)
            }

            Text("Only your contacts can be picked. Every message goes to each member separately, "
                 + "end-to-end encrypted; you are the owner and can rename the group, add and remove members.")
                .cha7Note()
                // The note is three lines long: it is not cut to make room
                // for anything.
                .fixedSize(horizontal: false, vertical: true)

            if let reason {
                Text(reason).cha7Note()
            }
            if let error {
                Text(error).cha7Note(tone: .danger)
            }

            HStack(spacing: Cha7Metrics.gap) {
                Spacer()
                Button(action: { dismiss() }) {
                    Text("Cancel").cha7Button(.ghost)
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.plain)
                Button(action: create) {
                    Text("Create group").cha7Button(.primary)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.plain)
                .disabled(busy || reason != nil)
                .opacity(busy || reason != nil ? 0.4 : 1)
            }
        }
        .padding(20)
        .frame(width: 420)
        // The sheet paints the app's own background: the system's sheet is
        // light, and the words of a dark app on a light sheet cannot be read.
        .background(Cha7Palette.bg)
    }

    /// One contact, with the box that says whether it is in the group.
    private func pick(_ person: Contact) -> some View {
        let on = picked.contains(person.pub)
        return Button {
            toggle(person.pub)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(Cha7Type.small)
                    .foregroundStyle(on ? Cha7Palette.accent : Cha7Palette.muted)
                Text(person.displayName)
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(person.displayName)
        .accessibilityValue(on ? "In the group" : "Not in the group")
    }

    /// Me and the ones that were picked.
    private var size: Int { picked.count + 1 }

    /// Why the group cannot be made yet (nothing: it can).
    private var reason: String? {
        GroupFlow.createProblem(name: name, picked: picked.count,
                                pool: model.people.count, maxGroup: model.maxGroup)
    }

    /// A contact goes in or comes out.
    private func toggle(_ pub: String) {
        error = nil
        if picked.contains(pub) { picked.remove(pub) } else { picked.insert(pub) }
    }

    /// The group is made, and its chat opens.
    private func create() {
        busy = true
        error = nil
        Task { @MainActor in
            do {
                let id = try await model.createGroup(name: name, picks: Array(picked))
                busy = false
                dismiss()
                await model.openChat(id)
            } catch let e as GroupCreateError {
                error = e.message
                busy = false
            } catch {
                self.error = "Could not create the group."
                busy = false
            }
        }
    }
}
