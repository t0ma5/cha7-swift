// The admin panel: the server settings, the members of the account and the
// invites nobody has used yet (the web's "Me > Admin" tab, Home.svelte).
//
// The web draws it as one tab of the settings page; here it is a window of
// its own, like the devices screen: the settings window keeps one card per
// thing, and this one has too much in it to be a card.
//
// The words are the web's: the same labels, the same hints and the same
// notes under each list.

import SwiftUI
import Cha7Core

/// The admin's screen.
struct AdminView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = AdminState.shared

    /// The settings as they are edited here. The server's answer replaces
    /// them (the web's `cfg`).
    @State private var draft: ServerConfig?
    /// The member whose name is being changed.
    @State private var renaming: String?
    /// The name being typed.
    @State private var renameText = ""
    /// The member whose removal waits for an answer.
    @State private var confirmRemove: String?
    /// The invite whose deletion waits for an answer.
    @State private var confirmUninvite: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // The web's admin panel opens with the usage of the plan.
                UsageView()
                settingsCard
                membersCard
                invitesCard
            }
            .padding(16)
        }
        .background(Cha7Palette.bg)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, maxHeight: 900)
        .task { await load() }
    }

    /// The first load: what the panel shows that it does not have yet.
    ///
    /// The web asks for the members and for the settings only when it has
    /// none (the effect that watches the tab), and the two "Refresh"
    /// buttons ask again. Here it is the same: what is on screen stays,
    /// and what is missing is asked for.
    private func load() async {
        if state.config == nil { await model.loadAdminConfig(set: nil) }
        if state.members == nil { await model.loadAdminMembers() }
        if state.invites == nil { await model.loadAdminInvites() }
        draft = state.config
    }

    // ---------- the server settings ----------

    /// The settings, by groups, and the two buttons.
    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("shield", "Server settings")
            if let draft {
                ForEach(AdminConfig.groups, id: \.title) { group in
                    groupView(group)
                }
                HStack(spacing: 8) {
                    Button {
                        save()
                    } label: {
                        Text(state.busy ? "Saving…" : "Save settings").cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.busy)
                    if state.defaults != nil {
                        Button {
                            reset()
                        } label: {
                            Text("Reset to defaults").cha7Button(.link)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.busy)
                    }
                    Spacer(minLength: 0)
                }
            } else if state.configMessage.isEmpty {
                Text("Loading…")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if !state.configMessage.isEmpty {
                Text(state.configMessage)
                    .font(Cha7Type.small)
                    .foregroundStyle(state.configMessage.hasPrefix("Saved") ? Cha7Palette.text : Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cha7Card()
    }

    /// One group of settings: its name over its fields.
    private func groupView(_ group: ConfigGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(group.title)
                .font(Cha7Type.cardTitle)
                .tracking(0.69)
                .textCase(.uppercase)
                .foregroundStyle(Cha7Palette.muted)
            ForEach(group.fields, id: \.key) { field in
                fieldView(field)
            }
        }
    }

    /// One setting: a switch, or a number with its unit and its range.
    @ViewBuilder
    private func fieldView(_ field: ConfigField) -> some View {
        if field.isBool {
            Toggle(isOn: boolBinding(field)) {
                Text(field.label)
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.text)
            }
            .toggleStyle(.switch)
            .tint(Cha7Palette.accent)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label)
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                HStack(spacing: 6) {
                    TextField("", value: intBinding(field), format: .number)
                        .cha7Field()
                        .frame(width: 120)
                    if let unit = field.unit {
                        Text(unit)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    Spacer(minLength: 0)
                }
                Text(rangeNote(field))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The line under a number: what it means, what it may be and what a
    /// reset would set it to (the web's `muted small`).
    private func rangeNote(_ field: ConfigField) -> String {
        var text = ""
        if let hint = field.hint { text += hint + " " }
        text += number(field.lo) + "\u{2013}" + number(field.hi)
        if let value = state.defaults?.intValue(for: field.key) {
            text += ", default " + number(value)
        }
        return text + "."
    }

    /// A number, with the thousands the web writes.
    private func number(_ value: Int) -> String {
        Self.groupFormatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static let groupFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()

    /// The value of a number, and where a change goes.
    private func intBinding(_ field: ConfigField) -> Binding<Int> {
        Binding(
            get: { draft?.intValue(for: field.key) ?? field.lo },
            set: { value in
                var config = draft ?? ServerConfig()
                config.setInt(value, for: field.key)
                draft = config
            }
        )
    }

    /// The value of a switch, and where a change goes.
    private func boolBinding(_ field: ConfigField) -> Binding<Bool> {
        Binding(
            get: { draft?.boolValue(for: field.key) ?? false },
            set: { value in
                var config = draft ?? ServerConfig()
                config.setBool(value, for: field.key)
                draft = config
            }
        )
    }

    /// The settings go to the server, and the answer is what is drawn.
    private func save() {
        guard let draft else { return }
        Task {
            await model.loadAdminConfig(set: draft)
            self.draft = state.config
        }
    }

    /// A reset: the defaults go to the server, the same way.
    private func reset() {
        guard let defaults = state.defaults else { return }
        draft = defaults
        save()
    }

    // ---------- the members ----------

    /// The members of the account, and what can be done to each.
    private var membersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("user", "Members" + count(state.members?.count))
            Text("The server only knows keys, not names. Names come from your contacts, or from Rename: those stay on this device and in your backups.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let members = state.members {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(members, id: \.pub) { member in
                        memberRow(member)
                    }
                }
                Text("Removing wipes their server inbox and stops their messages within about 2 minutes. It can't be undone; they'd need a new invite and a new account.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await model.loadAdminMembers() }
            } label: {
                Text("Refresh").cha7Button(.ghost)
            }
            .buttonStyle(.plain)
            if !state.membersError.isEmpty {
                Text(state.membersError)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cha7Card()
    }

    /// One member: the name, when it joined, and the two buttons.
    private func memberRow(_ member: MemberRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if renaming == member.pub {
                HStack(spacing: 8) {
                    TextField("", text: $renameText)
                        .cha7Field()
                        .onSubmit { saveRename(member.pub) }
                    Button {
                        saveRename(member.pub)
                    } label: {
                        Text("Save").cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    Button {
                        renaming = nil
                    } label: {
                        Text("Cancel").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.adminMemberName(member.pub))
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.text)
                    if member.admin {
                        Text("admin").cha7Tag()
                    }
                    Spacer(minLength: 0)
                }
            }
            Text(memberMeta(member))
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if member.pub != model.myPub && renaming != member.pub {
                    Button {
                        startRename(member.pub)
                    } label: {
                        Text("Rename").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
                if !member.admin {
                    if confirmRemove == member.pub {
                        Button {
                            Task {
                                _ = await model.removeAdminMember(pub: member.pub)
                                confirmRemove = nil
                            }
                        } label: {
                            Text("Yes, remove").cha7Button(.danger)
                        }
                        .buttonStyle(.plain)
                        Button {
                            confirmRemove = nil
                        } label: {
                            Text("Keep").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            confirmRemove = member.pub
                        } label: {
                            Text("Remove").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// The line under a member: the key, when it joined and who invited it.
    private func memberMeta(_ member: MemberRow) -> String {
        var parts: [String] = []
        let short = AppModel.shortKey(member.pub)
        if model.adminMemberName(member.pub) != short {
            parts.append(short)
        }
        parts.append("joined " + day(member.joined))
        if let by = member.invitedBy {
            parts.append("invited by " + model.adminMemberName(by))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The name of a member is changed here, on this device only.
    private func startRename(_ pub: String) {
        renaming = pub
        renameText = state.labels[pub] ?? ""
    }

    /// The new name is kept (an empty one takes the name away).
    private func saveRename(_ pub: String) {
        let text = renameText
        renaming = nil
        Task { await model.saveMemberLabel(pub: pub, name: text) }
    }

    // ---------- the open invites ----------

    /// The invites nobody has used yet.
    private var invitesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("add-user", "Pending invites" + count(state.invites?.count))
            Text("Invite links not used yet. Deleting one makes its link stop working at once.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let invites = state.invites {
                if invites.isEmpty {
                    Text("No pending invites.")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(invites, id: \.id) { invite in
                            inviteRow(invite)
                        }
                    }
                }
            } else if state.invitesError.isEmpty {
                Text("Loading…")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Button {
                Task { await model.loadAdminInvites() }
            } label: {
                Text("Refresh").cha7Button(.ghost)
            }
            .buttonStyle(.plain)
            if !state.invitesError.isEmpty {
                Text(state.invitesError)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cha7Card()
    }

    /// One invite: who made it, when, and until when.
    private func inviteRow(_ invite: InviteRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("by " + (invite.by.map { model.adminMemberName($0) } ?? "the admin"))
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                Text("made " + dateTime(invite.created) + " \u{00B7} expires " + day(invite.exp))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if confirmUninvite == invite.id {
                Button {
                    Task {
                        _ = await model.deleteAdminInvite(id: invite.id)
                        confirmUninvite = nil
                    }
                } label: {
                    Text("Yes, delete").cha7Button(.danger)
                }
                .buttonStyle(.plain)
                Button {
                    confirmUninvite = nil
                } label: {
                    Text("Keep").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    confirmUninvite = invite.id
                } label: {
                    Text("Delete").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // ---------- the small parts ----------

    /// The web's h2, with its icon.
    private func heading(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            FaIcon(icon, size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
            Text(title)
                .font(Cha7Type.heading)
                .foregroundStyle(Cha7Palette.text)
        }
    }

    /// The count after a title, when there is one.
    private func count(_ n: Int?) -> String {
        guard let n else { return "" }
        return " (" + String(n) + ")"
    }

    /// The day, as the web writes it: the day, the short month, the year.
    private func day(_ ms: Int) -> String {
        Self.dayFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// The day and the hour, as the web writes it.
    private func dateTime(_ ms: Int) -> String {
        Self.dateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "d MMM yyyy, HH:mm"
        return f
    }()
}
