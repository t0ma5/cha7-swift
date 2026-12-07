// The group of a chat: its members, and what its owner can do with them.
//
// The web has this in the chat's info page (the group half of
// `components/ChatView.svelte`). This app has no info page, so it is a
// sheet of its own, opened from the chat's menu.

import SwiftUI
import Cha7Core

/// Which group's panel is open (the web's group page). The chat's menu opens
/// it, and the picture mode takes its picture of it.
@MainActor
final class GroupPanelState: ObservableObject {
    /// The group that is open.
    @Published var target: GroupPanelTarget?
}

/// The group of a panel: its id is the chat's.
struct GroupPanelTarget: Identifiable {
    let gid: String
    var id: String { gid }
}

extension AppModel {
    /// The group panel's state.
    static let groupPanelState = GroupPanelState()
}

struct GroupPanelView: View {
    /// The group: its id is the chat's.
    let gid: String
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The name is being typed.
    @State private var renaming = false
    @State private var newName = ""
    /// The people to add are being picked.
    @State private var adding = false
    /// What went wrong, if anything.
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(groupName)
                .font(Cha7Type.heading)
                .tracking(-0.16)
                .foregroundStyle(Cha7Palette.text)

            Text("Members · \(members.count) of \(model.maxGroup)")
                .font(Cha7Type.smallMedium)
                .foregroundStyle(Cha7Palette.text)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(members, id: \.pub) { member in
                        row(member)
                    }
                }
            }
            .frame(maxHeight: 220)

            if let error {
                Text(error).cha7Note(tone: .danger)
            }

            HStack(spacing: 8) {
                if isOwner {
                    Button {
                        renaming = true
                    } label: {
                        Label {
                            Text("Rename")
                        } icon: {
                            FaIcon("edit", size: 13.6)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Rename the group")
                    Button {
                        adding = true
                    } label: {
                        Label {
                            Text("Add member")
                        } icon: {
                            FaIcon("add-user", size: 13.6)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Add a contact to the group")
                    .disabled(roomLeft <= 0)
                }
                Spacer()
                Button {
                    leave()
                } label: {
                    Label {
                        Text("Leave group")
                    } icon: {
                        FaIcon("leave", size: 13.6)
                    }
                }
                .buttonStyle(.plain)
                .help("Leave the group")
                Button {
                    dismiss()
                } label: {
                    Text("Done").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(Cha7Palette.bg)
        // The name of the group, in the web's own screen.
        .sheet(isPresented: $renaming) {
            RenameGroupSheet(name: groupName) { name in
                Task { await rename(name) }
            }
        }
        .sheet(isPresented: $adding) {
            MemberPickerSheet(excluded: Set(members.map { $0.pub })) { picks in
                Task { await add(picks) }
            }
        }
    }

    // ---------- one member ----------

    /// A member: their name with their colour, and what the owner can do with
    /// them.
    private func row(_ member: (pub: String, name: String)) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.memberColour(member.pub))
                .frame(width: 10, height: 10)
            Text(member.name)
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.text)
                .lineLimit(1)
            if member.pub == model.myPub {
                Text("You")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if member.pub == owner {
                Text("owner")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Spacer(minLength: 0)
            if isOwner, member.pub != model.myPub {
                Menu {
                    Button("Make owner") { Task { await transfer(member.pub) } }
                    Button("Remove from group", role: .destructive) {
                        Task { await remove(member.pub) }
                    }
                } label: {
                    FaIcon("more", size: 16)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22)
            }
        }
        .padding(.vertical, 4)
    }

    // ---------- the group itself ----------

    /// The group of the chat, when it is one.
    private var group: GroupInfo? { model.groupInfo(of: gid) }

    /// The group's name.
    private var groupName: String { group?.name ?? "" }

    /// Its owner.
    private var owner: String { group?.owner ?? "" }

    /// Whether I am its owner (and still in it).
    private var isOwner: Bool { model.isGroupOwner(gid) }

    /// The members of the group, with their names.
    private var members: [(pub: String, name: String)] { model.members(of: gid) }

    /// How many more people fit in it.
    private var roomLeft: Int { model.maxGroup - model.members(of: gid).count }

    // ---------- the actions ----------

    /// The group takes a new name.
    private func rename(_ name: String) async {
        error = nil
        do {
            try await model.renameGroup(gid: gid, name: name)
        } catch let e as GroupCreateError {
            error = e.message
        } catch {
            self.error = "Could not rename the group."
        }
    }

    /// These people join the group's list.
    private func add(_ picks: [String]) async {
        error = nil
        do {
            try await model.addMembers(gid: gid, picks: picks)
        } catch let e as GroupCreateError {
            error = e.message
        } catch {
            self.error = "Could not add the members."
        }
    }

    /// This member is not in the group any more.
    private func remove(_ pub: String) async {
        error = nil
        do {
            try await model.removeMember(gid: gid, pub: pub)
        } catch let e as GroupCreateError {
            error = e.message
        } catch {
            self.error = "Could not remove the member."
        }
    }

    /// This member is the owner now.
    private func transfer(_ pub: String) async {
        error = nil
        do {
            try await model.transferGroup(gid: gid, pub: pub)
        } catch let e as GroupCreateError {
            error = e.message
        } catch {
            self.error = "Could not change the owner."
        }
    }

    /// I leave the group.
    private func leave() {
        Task { await model.leaveGroup(gid: gid) }
        dismiss()
    }
}

/// The group's new name: a field and a Save, the web's way.
private struct RenameGroupSheet: View {
    let name: String
    /// The new name.
    let save: (String) -> Void
    @State private var text: String = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename the group")
                .font(Cha7Type.heading)
                .foregroundStyle(Cha7Palette.text)
            TextField("Name", text: $text)
                .cha7Field()
                .frame(height: Cha7Metrics.fieldHeight)
                .onSubmit { commit() }
                .onChange(of: text) { _, value in
                    if value.count > 32 { text = String(value.prefix(32)) }
                }
            HStack(spacing: 8) {
                Spacer()
                Button { dismiss() } label: { Text("Cancel").cha7Button(.ghost) }
                    .buttonStyle(.plain)
                Button(action: commit) { Text("Save").cha7Button(.primary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Cha7Palette.bg)
        .onAppear { text = name }
    }

    private func commit() {
        save(text)
        dismiss()
    }
}

/// The people to add to a group: my contacts, the ones that are not in it
/// yet, with a box each.
private struct MemberPickerSheet: View {
    /// The ones that are already in the group.
    let excluded: Set<String>
    /// The ones that were picked.
    let done: ([String]) -> Void
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add member")
                .font(Cha7Type.heading)
                .foregroundStyle(Cha7Palette.text)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(people, id: \.pub) { person in
                        row(person)
                    }
                }
            }
            .frame(maxHeight: 240)
            HStack(spacing: 8) {
                Spacer()
                Button { dismiss() } label: { Text("Cancel").cha7Button(.ghost) }
                    .buttonStyle(.plain)
                Button(action: commit) { Text("Add").cha7Button(.primary) }
                    .buttonStyle(.plain)
                    .disabled(picked.isEmpty)
                    .opacity(picked.isEmpty ? 0.4 : 1)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(Cha7Palette.bg)
    }

    /// The contacts that can be added.
    private var people: [Contact] {
        model.people.filter { !excluded.contains($0.pub) }
    }

    private func row(_ person: Contact) -> some View {
        let on = picked.contains(person.pub)
        return Button {
            if on { picked.remove(person.pub) } else { picked.insert(person.pub) }
        } label: {
            HStack(spacing: 10) {
                FaCheck(on: on, size: 13.6)
                    .foregroundStyle(on ? Cha7Palette.accent : Cha7Palette.muted)
                Text(person.displayName)
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func commit() {
        done(Array(picked))
        dismiss()
    }
}
