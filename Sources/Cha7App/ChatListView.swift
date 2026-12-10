// The chat list: the sidebar.
//
// The web client's sidebar (ChatList.svelte) is a column: the brand, the
// search field, the tabs (All / Unread / Groups), and then the rows — the
// requests first, the chats under them. A row is the avatar, the name and the
// preview in the middle, and on the right the marks and the time over the
// unread badge.
//
// What a row says is ChatList.svelte's, in its order of precedence: an avatar
// that is the same person's colour on both clients (or the photo the contact
// has, in the circle), the name, then the preview (a block first, because it
// outranks the last message; then "You: "; then "No messages yet"), and on the
// right when it was, the timer, the pin and mute marks, and the unread count
// with the "@" of a mention. A request is the same row, quieter: a "?" avatar
// instead of a letter, its last line with no "You:", and no pin, mute or timer
// mark.
//
// The actions live in a context menu on the row, and in that same menu in the
// sidebar's toolbar for whichever chat is selected: on the web they are in the
// chat's own info panel, a screen this port does not have, and a menu that only
// a right-click opens is otherwise invisible to a keyboard.

import AppKit
import SwiftUI
import Cha7Core

/// The word on the pill of a tab (the web's own labels).
extension ChatTab {
    var label: String {
        switch self {
        case .all: return "All"
        case .unread: return "Unread"
        case .groups: return "Groups"
        }
    }
}

struct ChatListView: View {
    @EnvironmentObject var model: AppModel
    /// The group whose panel is open.
    @ObservedObject private var panel = AppModel.groupPanelState
    /// The "No backup yet" reminder at the top of the list (the web's
    /// `backupDue` note, Home.svelte:821).
    @ObservedObject private var note = AppModel.backupReminderState
    /// The account's devices: the reminder needs to know whether this Mac is
    /// the only one (the web's `oneDevice`).
    @ObservedObject private var devices = AppModel.devicesState

    /// The chat a "Delete chat" is waiting to be confirmed. Deleting is the one
    /// action here that no menu item undoes — the history and the contact are
    /// gone — so it asks for the same two answers the web asks for inline, "Yes,
    /// delete chat" and "Keep". Inline is not an option in a menu, so on this
    /// platform the question is a dialog.
    @State private var pendingDelete: Contact?
    /// The chat being renamed: the rename row of the web's chat panel is a
    /// field with a Save beside it, and a menu has no field in it.
    @State private var renaming: Contact?
    /// The archived chats are behind their own entry, open or closed.
    @State private var showingArchived = false
    /// The words typed in that field.
    @State private var renameText: String = ""
    /// The chat whose history is about to be cleared: the menu asks first
    /// ("Yes, clear history" and "Keep").
    @State private var clearing: Contact?


    /// The search field has the focus: the web's field grows a green edge.
    @FocusState private var filtering: Bool

    /// The place of a chat among my contacts, the oldest first: the web's
    /// order for the avatar's colour (`ChatList.svelte`'s `tints`).
    private func tintIndex(of chat: Contact) -> Int? {
        let order = model.chats.sorted {
            $0.added != $1.added ? $0.added < $1.added : $0.pub < $1.pub
        }
        return order.firstIndex { $0.pub == chat.pub }
    }

    var body: some View {
        VStack(spacing: 0) {
            brand
            backupReminder
            filter
            if tabsShown { tabPills }
            rows
        }
        // The list vibrates: the material of macOS, with the veil over it
        // that keeps the words on top readable. The open chat does not (the
        // chat log paints its own opaque background): the list vibrates, the
        // document does not.
        .background(Cha7Glass())
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    if let chat = model.selectedChat { actions(chat) }
                } label: {
                    Label {
                        Text("Chat")
                    } icon: {
                        FaIcon("more", size: 13.6)
                    }
                }
                .help("Actions for the selected chat")
                .disabled(model.selectedChat == nil)
            }
        }
        .confirmationDialog(deleteQuestion, isPresented: confirmingDelete, titleVisibility: .visible) {
            if let chat = pendingDelete {
                Button("Yes, delete chat", role: .destructive) {
                    Task { await model.deleteChat(pub: chat.pub) }
                }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("The messages go, and so does the contact: they are a stranger to your inbox again.")
        }
        // The rename row: a field with a Save beside it, the web's way.
        .sheet(item: $renaming) { chat in
            RenameSheet(chat: chat, text: $renameText) { name in
                model.rename(peer: chat.pub, alias: name)
            }
        }
        // The group of a chat: its members and what its owner can do with them.
        .sheet(item: $panel.target) { target in
            GroupPanelView(gid: target.gid)
                .environmentObject(model)
        }
        // The reminder's rules are read once the app knows the account's
        // devices: the list comes with the hello frame, and the reminder is
        // only for an account that has this one device.
        .task {
            await model.ensureDeviceList()
            await model.refreshBackupReminder()
        }
        .onChange(of: devices.loaded) { _, _ in
            Task { await model.refreshBackupReminder() }
        }
    }

    // ---------- the backup reminder ----------

    /// The yellow bar above the list (the web's `.note warn` above the chat
    /// list, Home.svelte:821-835).
    ///
    /// It is here when the account is only in this Mac and there is no backup
    /// to get it back with: no passkey backup that works, and no backup file
    /// for thirty days (the web's `backupDue`).
    @ViewBuilder
    private var backupReminder: some View {
        if note.due {
            VStack(alignment: .leading, spacing: 8) {
                Text(reminderText)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.text)
                HStack(spacing: 8) {
                    // The web's own two buttons: the passkey first, then the
                    // file (Home.svelte:831-832).
                    if note.passkeyCanSave {
                        Button(action: savePasskeyBackup) {
                            Text("Save to passkey").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                    Button(action: openBackup) {
                        Text("Backup file").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Button(action: putAwayReminder) {
                        FaIcon("close", size: 13.6)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss for 30 days")
                    .accessibilityLabel("Dismiss for 30 days")
                }
                if let error = note.errorText {
                    Text(error)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.danger)
                }
            }
            .cha7Note(tone: .warn)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
    }

    /// The bar's own words (the web's, Home.svelte:825-829): the Mac in place
    /// of the browser.
    private var reminderText: String {
        guard let days = note.days else {
            return "No backup yet. Lose this Mac, lose the account."
        }
        return "Last backup \(days) days ago. Contacts added since aren't in it."
    }

    /// The bar's "Backup file": the settings window, on the backup card (the
    /// web's `show('me'); mePanel = 'backup'`).
    private func openBackup() {
        note.showBackup = true
        AppModel.settingsState.shown = true
    }

    /// The bar's "Save to passkey": the passkey is made and the account's data
    /// goes up (the web's `pkFromNote`).
    private func savePasskeyBackup() {
        Task {
            do {
                _ = try await model.savePasskeyBackup()
                note.errorText = nil
            } catch {
                note.errorText = (error as? PasskeyFailure)?.message
                    ?? "The passkey backup could not be saved."
            }
            await model.refreshBackupReminder()
        }
    }

    /// The bar is put away for thirty days (the web's `hideBackupNote`).
    private func putAwayReminder() {
        note.putAway()
        Task { await model.refreshBackupReminder() }
    }

    // ---------- the brand ----------

    /// The web's brand line (Home.svelte:671): the logo disc and the name,
    /// and beside it the status (Home.svelte:672).
    private var brand: some View {
        HStack(spacing: 8) {
            Cha7Logo(size: 22)
            Text("cha7")
                .font(Cha7Type.brand)
                .tracking(-0.58)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 0)
            status
        }
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    /// The connection, in the sidebar's own header (the web's `.status`): a
    /// dot and the status word — green with a ring when online, red when
    /// offline, grey while it is connecting.
    private var status: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.online ? Cha7Palette.accent
                      : (model.statusWord == "offline" ? Cha7Palette.danger : Cha7Palette.muted))
                .frame(width: 8, height: 8)
                .shadow(color: model.online ? Cha7Palette.accent.opacity(0.25) : .clear, radius: 3)
            Text(model.statusWord)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Connection: \(model.statusWord)")
    }

    // ---------- the search field ----------

    /// The web's `.filter`: a raised surface with a magnifier in it, and a
    /// green edge while it has the focus.
    private var filter: some View {
        HStack(spacing: 8) {
            FaIcon("search", size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
            TextField("Search chats", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.text)
                .focused($filtering)
            if !model.searchText.isEmpty {
                Button { model.searchText = "" } label: {
                    FaIcon("close", size: 13.6)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .fill(Cha7Palette.panel2))
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(filtering ? Cha7Palette.accent : .clear, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    // ---------- the tabs ----------

    /// The tabs show from this many chats on (the web's `TAB_MIN_CHATS`):
    /// below it there is nothing worth filtering. The archived ones count.
    private var tabsShown: Bool {
        model.chats.count + model.archivedChats.count >= ChatFilter.tabMinChats
    }

    /// The tab in use: the remembered one only while the tabs are on screen
    /// (the web's `tab`).
    private var tabInUse: ChatTab { tabsShown ? model.chatTab : .all }

    /// All, Unread and Groups, as the web's pills: a raised grey, and the
    /// chosen one in green over it.
    private var tabPills: some View {
        HStack(spacing: 6) {
            ForEach(ChatTab.allCases, id: \.rawValue) { pill in
                Button {
                    model.chatTab = pill
                } label: {
                    HStack(spacing: 6) {
                        Text(pill.label)
                        if pill == .unread, unreadCount > 0 {
                            Text(String(unreadCount))
                                .font(Cha7Type.count)
                                .foregroundStyle(Cha7Palette.yellow)
                        }
                    }
                    .font(Cha7Type.smallMedium)
                    .foregroundStyle(tabInUse == pill ? Cha7Palette.text : Cha7Palette.muted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(pillBackground(pill)))
                }
                .buttonStyle(.plain)
                .help(tabInUse == pill ? "\(pill.label) chats" : "Show \(pill.label) chats")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    /// The chosen pill is green over the raised grey; the others are the grey.
    private func pillBackground(_ pill: ChatTab) -> Color {
        tabInUse == pill ? Cha7Palette.accent.opacity(0.22) : Cha7Palette.panel2
    }

    /// The chats with something unread in them (the web's `unreadChats`):
    /// the list and the archived ones.
    private var unreadCount: Int {
        (model.chats + model.archivedChats).filter {
            ChatFilter.isUnreadChat(model.tabChat($0))
        }.count
    }

    // ---------- the rows ----------

    /// The list itself: the requests first, the chats under them, and only the
    /// chats scroll.
    ///
    /// It is a real `List` now (UI-UX.md, 2.8): the selection, the focus with
    /// the keyboard, the hover and the separators are the system's, and the
    /// rows keep the marks the web draws on them.
    private var rows: some View {
        List(selection: listSelection) {
            listContent
        }
        // The list of macOS: its own separators and its own selection, with
        // the material of the app behind them (the vibrancy of the step
        // before).
        .scrollContentBackground(.hidden)
        .tint(Cha7Palette.accent)
    }

    /// What is in the list: the requests, the chats under them, and the
    /// archived ones behind their own entry.
    @ViewBuilder
    private var listContent: some View {
        if !requestsShown.isEmpty {
            Section {
                ForEach(requestsShown) { chat in
                    chatRow(chat)
                        .tag(chat.pub)
                }
            } header: {
                sectionTitle("Requests")
            }
        }
        if !chatsShown.isEmpty {
            if requestsShown.isEmpty {
                Section {
                    ForEach(chatsShown) { chat in
                        chatRow(chat)
                            .tag(chat.pub)
                    }
                }
            } else {
                Section {
                    ForEach(chatsShown) { chat in
                        chatRow(chat)
                            .tag(chat.pub)
                    }
                } header: {
                    // The web only names the second list when there is a first
                    // one: a heading called "Chats" over an unheaded list is
                    // noise, and "Requests" over "Chats" is the pair.
                    sectionTitle("Chats")
                }
            }
        }
        // The archived chats: behind their own entry, at the end of
        // the list, and out of it while it is closed.
        if !archivedAll.isEmpty {
            Section {
                archivedEntry
                if showingArchived {
                    ForEach(archivedShown) { chat in
                        chatRow(chat)
                            .tag(chat.pub)
                    }
                }
            }
        }
        if chatsShown.isEmpty && requestsShown.isEmpty {
            EmptyChatList(query: model.searchText, tab: tabInUse)
        }
    }

    /// The list's selection: the chat that is open.
    ///
    /// The selection of the list and the open chat are the same thing, so
    /// picking a row opens the chat (the web's rule) and the row of the open
    /// chat is the one the system highlights. The opening itself is the
    /// model's (`openChat`), because opening a chat is more than moving a
    /// selection: it reads the chat, tells the server it was read and
    /// reloads the lists.
    private var listSelection: Binding<String?> {
        Binding(get: { model.openPeer },
                set: { peer in
                    guard let peer, peer != model.openPeer else { return }
                    Task { await model.openChat(peer) }
                })
    }

    /// The requests the tab leaves standing: in "Groups", only the groups
    /// that ask (the web's `requestsShown`).
    private var requestsShown: [Contact] {
        model.filteredRequests.filter { tabInUse != .groups || $0.group != nil }
    }

    /// The chats the tab leaves standing (the web's `inView`): a chat with
    /// something unread in it, or the one that is open (reading it must not
    /// make it jump away), and in "Groups" only the groups.
    private var chatsShown: [Contact] {
        model.filteredChats.filter {
            ChatFilter.inTab(model.tabChat($0), tabInUse, active: model.openPeer)
        }
    }

    /// The archived chats of this tab (the web's `archivedAll`).
    private var archivedAll: [Contact] {
        model.archivedChats.filter {
            ChatFilter.inTab(model.tabChat($0), tabInUse, active: model.openPeer)
        }
    }

    /// The archived chats of this tab that the search leaves standing (the
    /// web's `archivedShown`).
    private var archivedShown: [Contact] {
        archivedAll.filter { model.matchesSearch($0) }
    }

    /// The “Archived” entry: one row under the chats, with the unread
    /// count of what is inside it (the web’s `.archrow`).
    private var archivedEntry: some View {
        // The web's `archivedUnread`: the messages not read yet, or one for a
        // chat marked as unread, and nothing for a blocked contact.
        let unread = archivedAll.reduce(0) { total, chat in
            guard chat.status != .blocked else { return total }
            return total + (chat.unread > 0 ? chat.unread
                            : (model.isMarkedUnread(chat.pub) ? 1 : 0))
        }
        return Button {
            showingArchived.toggle()
        } label: {
            HStack(spacing: 8) {
                FaIcon("archive", size: 11)
                    .foregroundStyle(Cha7Palette.muted)
                Text("Archived")
                    .font(Cha7Type.body.weight(.semibold))
                    .foregroundStyle(Cha7Palette.text)
                Spacer(minLength: 0)
                if unread > 0 {
                    Text("\(unread)")
                        .font(Cha7Type.badge)
                        .foregroundStyle(Cha7Palette.bg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Cha7Palette.accent))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Archived chats")
    }

    /// A section's name: the web's `.section` — small, quiet, in capitals.
    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Cha7Type.section)
            .tracking(0.46)
            .foregroundStyle(Cha7Palette.muted)
            .textCase(.uppercase)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One chat: the avatar, the name and the preview, and on the right the
    /// marks and the time over the badge.
    private func chatRow(_ chat: Contact) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ChatAvatar(chat: chat, index: tintIndex(of: chat))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(chat.displayName)
                        .font(Cha7Type.body.weight(.semibold))
                        .tracking(-0.08)
                        .foregroundStyle(Cha7Palette.text)
                        .lineLimit(1)
                    // The web's tick next to a contact whose safety number I
                    // compared (ChatList.svelte:73). A request has none: it is
                    // not a contact of mine yet.
                    if chat.verified && chat.status != .request {
                        FaIcon("verified", size: 12.8)
                            .foregroundStyle(Cha7Palette.accent)
                            .help("Safety number verified")
                            .accessibilityLabel("Safety number verified")
                    }
                }
                Text(preview(of: chat))
                    .font(Cha7Type.last)
                    .foregroundStyle(Cha7Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 4) {
                    // The Requests section draws neither mark: a chat that is
                    // not mine yet has nothing to pin, to mute or to make
                    // disappear.
                    if chat.status != .request {
                        // The timer of a chat whose messages disappear (the
                        // web's `c.ttl`, ChatList.svelte:116).
                        if model.timer(of: chat.pub) > 0 {
                            FaIcon("timer", size: 12)
                                .foregroundStyle(Cha7Palette.muted)
                                .help("Disappearing messages")
                                .accessibilityLabel("Disappearing messages")
                        }
                        if chat.pinned {
                            FaIcon("pin", size: 12)
                                .foregroundStyle(Cha7Palette.muted)
                                .help("Pinned")
                        }
                        if chat.muted {
                            FaIcon("mute", size: 12)
                                .foregroundStyle(Cha7Palette.muted)
                                .help("Muted")
                        }
                    }
                    if chat.lastTs > 0 {
                        Text(ChatRow.when(chat.lastTs))
                            .font(Cha7Type.time)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                }
                HStack(spacing: 4) {
                    // The "@" of a mention: a message of the group names me.
                    // It is shown even when the group is silenced (the web's
                    // row, ChatList.svelte:120).
                    if (chat.group?.mentions ?? 0) > 0 {
                        FaIcon("at", size: 10)
                            .foregroundStyle(Cha7Palette.attentionInk)
                            .padding(.horizontal, 5)
                            .frame(minHeight: 18)
                            .background(Capsule().fill(Cha7Palette.yellow))
                            .help("You were mentioned")
                            .accessibilityLabel("You were mentioned")
                    }
                    if chat.unread > 0 && chat.status != .blocked {
                        // A muted chat keeps its own count — it just does not nag
                        // from outside, and so it is drawn quietly instead of in
                        // the colour that asks for attention.
                        Text(chat.unread > 99 ? "99+" : String(chat.unread))
                            .font(Cha7Type.badge)
                            .foregroundStyle(chat.muted ? Cha7Palette.muted : Cha7Palette.attentionInk)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 20)
                            .background(Capsule().fill(chat.muted ? Cha7Palette.panel2 : Cha7Palette.yellow))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        // The whole row is the target, not just the pixels of its text: a
        // sidebar row you have to hit exactly is a row you right-click twice.
        .contentShape(Rectangle())
        .contextMenu { actions(chat) }
    }

    /// What goes under the name.
    ///
    /// A request is its raw last line and nothing else (ChatList.svelte:65): no
    /// "You:" — you have not replied to a chat you have not answered — and no
    /// wording standing in for an empty one.
    ///
    /// A chat that is mine follows the web's order of precedence: a block
    /// outranks the last message, `You: ` only goes in front of a preview that
    /// exists, and a chat with nothing in it says so.
    private func preview(of chat: Contact) -> String {
        if chat.status == .blocked { return "Blocked" }
        // A call that is on with this person (the web's row): "Is calling"
        // while it rings, "Call" once it is going on.
        if let call = model.calls.call, call.peer == chat.pub {
            return call.state == .ringing ? "Is calling" : "Call"
        }
        // And the call of a group.
        if let call = model.groupCalls.call, call.group == chat.pub {
            return call.state == .ringing ? "Group call is ringing" : "Group call"
        }
        // The last call with this person was missed.
        if model.calls.notes[chat.pub]?.kind == .missed {
            return "Missed call"
        }
        // A P2P chat with this person: the request, or the chat that is open
        // (the web's rows).
        if model.p2p.invites[chat.pub] != nil {
            return "Wants a P2P chat"
        }
        if model.p2p.session?.peer == chat.pub {
            return "P2P chat open"
        }
        // A group that waits for my answer says who added me (the web's row).
        if let group = chat.group, let invite = group.invite {
            let who = model.memberName(invite.by, in: group)
            return "\(who) added you\(group.out == "invited" ? "" : " back")"
        }
        // With the previews hidden the line says what is waiting and never
        // what was said: a request reads "Message request", a chat "New
        // message" (the model's own wording).
        if model.hidePreviews { return model.previewText(for: chat) }
        if chat.status == .request { return shown(chat.lastText) }
        if chat.lastText.isEmpty { return "No messages yet" }
        return chat.lastOut ? "You: \(shown(chat.lastText))" : shown(chat.lastText)
    }

    /// The last message's line with its links drawn short, as in a bubble
    /// (the web's `lastShown`). The stored line is cut at 120 characters,
    /// and a link that runs to its end may then be half an address.
    private func shown(_ line: String) -> String {
        TextLinks.shortLinks(line, cut: line.utf16.count >= 120)
    }

    /// The menu of one chat, built once for both places it appears.
    private func actions(_ chat: Contact) -> some View {
        ChatActions(model: model, chat: chat,
                    clearing: clearing?.pub == chat.pub,
                    askClear: { clearing = chat },
                    keepClear: { clearing = nil },
                    askRename: {
                        renaming = chat
                        renameText = chat.alias
                    },
                    askSafety: { AppModel.safetyState.peer = chat.pub },
                    askDelete: { pendingDelete = chat },
                    openGroup: { AppModel.groupPanelState.target = GroupPanelTarget(gid: chat.pub) })
    }

    /// The dialog's own question, with the name in it: two chats can be called
    /// "Ana" and only one of them is this one.
    private var deleteQuestion: String {
        "Delete the chat with \(pendingDelete?.displayName ?? "")?"
    }

    /// The dialog wants a Bool and the list wants to know WHICH chat; one
    /// optional is both, and dismissing it is clearing it.
    private var confirmingDelete: Binding<Bool> {
        Binding(get: { pendingDelete != nil },
                set: { showing in if !showing { pendingDelete = nil } })
    }
}

/// The circle the web draws: the first letter of the name on one of the eight
/// colours of the logo (its four, then orange, purple, lime and teal).
///
/// The colour is by the ORDER the chats were added (the oldest first), so no
/// two chats share a colour until there are more than eight — the web's rule
/// (ChatList.svelte's `TINTS` and `tints`), not the old one that hashed the
/// key. A request has no colour and no letter yet: nobody is accepted, and
/// the web draws a "?".
private struct ChatAvatar: View {
    let chat: Contact
    /// Its place among my contacts (the oldest first), for the colour.
    let index: Int?
    /// The model: the photo of a contact is the model's.
    @EnvironmentObject private var model: AppModel
    /// The photo, once it is decoded (the web's `Avatar.svelte`).
    @State private var photo: NSImage?

    /// The logo's four, then the four the web added, with the ink it puts on
    /// each (`.avatar.t0` … `.avatar.t7`).
    private static let palette: [(fill: Color, ink: Color)] = [
        (Color(red: 0x6c / 255, green: 0x8f / 255, blue: 0xeb / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0xd8 / 255, green: 0x1e / 255, blue: 0x05 / 255), .white),
        (Color(red: 0x22 / 255, green: 0xb2 / 255, blue: 0x6a / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0xfc / 255, green: 0xd1 / 255, blue: 0x16 / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0xf0 / 255, green: 0x8c / 255, blue: 0x3c / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0xa9 / 255, green: 0x8b / 255, blue: 0xf0 / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0x9b / 255, green: 0xc5 / 255, blue: 0x3d / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0x2f / 255, green: 0x8f / 255, blue: 0x86 / 255), .white),
    ]

    var body: some View {
        ZStack {
            Circle().fill(background)
            if let photo {
                // The photo of a contact, cropped in the circle (the web's
                // `object-fit: cover` in a round box).
                Image(nsImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
            } else {
                Text(letter)
                    .font(Cha7Type.avatar)
                    .foregroundStyle(ink)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
        // The photo is read away from the list: a list of chats is never
        // stopped by a picture (the web's `avUrls`).
        .task(id: source) {
            photo = await AppModel.avatarPhotos.photo(of: chat.pub, source: source)
        }
        .accessibilityHidden(true)
    }

    /// The photo of this chat, as it travels (base64url), when there is one
    /// to draw.
    private var source: String? {
        model.avatarSource(for: chat)
    }

    /// The colour of this chat: its place in the list of my contacts (the
    /// oldest first), taken mod the number of colours. The web's rule.
    private var tint: (fill: Color, ink: Color) {
        let n = (index ?? 0) % Self.palette.count
        return Self.palette[n]
    }

    private var background: Color {
        // Neutral for a request (they are not in my list yet) and for someone
        // I blocked (the colour is theirs, and that channel is closed): the
        // web's `.avatar.req` and `.avatar.blocked` are both panel-2.
        if chat.status == .request || chat.status == .blocked { return Cha7Palette.panel2 }
        return tint.fill
    }

    private var ink: Color {
        if chat.status == .blocked { return Cha7Palette.danger }
        if chat.status == .request { return Cha7Palette.muted }
        return tint.ink
    }

    private var letter: String {
        if chat.status == .request { return "?" }
        guard let first = chat.displayName.first else { return "?" }
        return String(first).uppercased()
    }
}

/// When the chat was: the time for today, the date for anything older — the
/// web's `when` (ChatList.svelte:21), and the rule the UI spec names as one
/// not to get wrong. macOS's own relative forms are not it: "Mon" is a day
/// of an unstated week, and the two clients are meant to say the same thing
/// about the same row.
enum ChatRow {
    static func when(_ ms: Double) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: ms / 1000)
        if Calendar.current.isDateInToday(date) {
            // The web asks for `hourCycle: 'h23'`, so this is a 24-hour clock on
            // every Mac, whatever the locale's habit with AM and PM is.
            return Self.clock.string(from: date)
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// The menu of one chat — the decisions the web's chat panel offers. Accept
/// only exists while the chat waits for an answer; block and unblock are one
/// item read backwards, because a block is a state and not an act.
private struct ChatActions: View {
    let model: AppModel
    let chat: Contact
    /// Whether this chat's history is waiting for the second answer.
    let clearing: Bool
    /// The first tap: the menu asks.
    let askClear: () -> Void
    /// The second answer: keep the history.
    let keepClear: () -> Void
    /// The rename row opens.
    let askRename: () -> Void
    /// The safety number's screen opens.
    let askSafety: () -> Void
    let askDelete: () -> Void
    /// The group of the chat opens (the web's group page).
    let openGroup: () -> Void

    var body: some View {
        if chat.status == .request {
            Button("Accept") { Task { await model.acceptRequest(pub: chat.pub) } }
        }
        // 1. Rename: the web's label, with the name of the chat in it.
        Button("Rename \u{201C}\(chat.displayName)\u{201D} on this device") { askRename() }
        // 2. Mute and pin: this device's own, and the menu says which way it
        // is now.
        Button(chat.muted ? "Unmute" : "Mute") {
            model.setMuted(pub: chat.pub, muted: !chat.muted)
        }
        Button(chat.pinned ? "Unpin" : "Pin to top") {
            model.setPinned(pub: chat.pub, pinned: !chat.pinned)
        }
        // Mark as unread: a dot in the chat list until the chat is opened.
        if model.isMarkedUnread(chat.pub) {
            Button("Mark as read") { model.markRead(peer: chat.pub) }
        } else {
            Button("Mark as unread") { model.markUnread(peer: chat.pub) }
        }
        // The group of the chat: its members, and what its owner can do with
        // them (the web's group page, in the chat's info panel).
        if chat.group != nil {
            Button("Group members…") { openGroup() }
        }
        // 4. The safety number: the sixty digits, and the mark. The web has
        // them in the chat's info page, which this app does not have.
        if chat.status != .request {
            Button("Safety number") { askSafety() }
        }
        // Export: the web's two buttons in the chat's info page ("Export .txt"
        // and "Export .json"). This app has no chat info page, so they live in
        // the chat's own menu.
        Button("Export .txt") { model.exportChat(peer: chat.pub, kind: .text) }
        Button("Export .json") { model.exportChat(peer: chat.pub, kind: .json) }
        // Archive: out of the list, behind its "Archived" entry (the web’s
        // own item, in the chat’s info page).
        if chat.status != .request {
            Button(chat.archived ? "Unarchive" : "Archive") {
                Task { await model.setArchived(pub: chat.pub, archived: !chat.archived) }
            }
        }
        Divider()
        // 5. Clear history: two steps, the web's way.
        if clearing {
            Button("Yes, clear history", role: .destructive) {
                keepClear()
                model.clearHistory(peer: chat.pub)
            }
            Button("Keep") { keepClear() }
        } else {
            Button("Clear history") { askClear() }
        }
        Button(chat.status == .blocked ? "Unblock" : "Block") {
            if chat.status == .blocked {
                Task { await model.unblockContact(pub: chat.pub) }
            } else {
                Task { await model.blockContact(pub: chat.pub) }
            }
        }
        Button("Delete chat", role: .destructive) { askDelete() }
    }
}

/// The web's rename row: a field with a Save beside it, and the name of the
/// chat in the label. It is a sheet because a menu has no field in it.
private struct RenameSheet: View {
    let chat: Contact
    @Binding var text: String
    /// The new name for this chat, on this device only.
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \u{201C}\(chat.displayName)\u{201D} on this device")
                .font(Cha7Type.heading)
                .foregroundStyle(Cha7Palette.text)
            TextField("Name", text: $text)
                .cha7Field()
                .onSubmit { commit() }
                .onChange(of: text) { _, value in
                    // The web's field: 64 characters, no more.
                    if value.count > 64 { text = String(value.prefix(64)) }
                }
            HStack(spacing: 8) {
                Button(action: commit) {
                    Text("Save").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                Button {
                    dismiss()
                } label: {
                    Text("Cancel").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 380)
        .background(Cha7Palette.bg)
    }

    private func commit() {
        save(text)
        dismiss()
    }
}

/// An empty list says WHY it is empty, because the two reasons need different
/// answers: nothing matched, or there is nothing to match yet.
private struct EmptyChatList: View {
    let query: String
    /// The tab the list is showing: the empty list says something different
    /// in each of them (the web's ChatList.svelte:195).
    let tab: ChatTab

    var body: some View {
        Text(message)
            .font(Cha7Type.small)
            .foregroundStyle(Cha7Palette.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
    }

    /// The web's own words: "No unread chats." in the unread tab, "No group
    /// chats yet." in the groups one, and the sentence of the first tab when
    /// there is nothing at all.
    private var message: String {
        ChatStates.emptyListText(tab: tab, query: query)
    }
}
