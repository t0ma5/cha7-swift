// The chat list: the sidebar.
//
// The order is the store's (`chatList`: pinned first, then by what arrived
// last), the badge is the store's (`unreadTotal`), and the preview of each
// chat is the plain text the planner wrote — the same one the web client
// shows, marker for marker.
//
// What a row says is ChatList.svelte's, in its order of precedence: an avatar
// that is the same person's colour on both clients, the name, then the preview
// (a block first, because it outranks the last message; then "You: "; then
// "No messages yet"), and on the right when it was, the pin and mute marks and
// the unread count. A request is the same row, quieter: a "?" avatar instead of
// a letter, its last line with no "You:", and no pin or mute mark. What a row
// does NOT say yet is what a call, a P2P chat or a group's mention would say
// ("Is calling", the "@"), because none of those exist in this port yet.
//
// The actions live in a context menu on the row, and in that same menu in the
// sidebar's toolbar for whichever chat is selected: on the web they are in the
// chat's own info panel, a screen this port does not have, and a menu that only
// a right-click opens is otherwise invisible to a keyboard.

import SwiftUI
import Cha7Core

struct ChatListView: View {
    @EnvironmentObject var model: AppModel

    /// The chat a "Delete chat" is waiting to be confirmed. Deleting is the one
    /// action here that no menu item undoes — the history and the contact are
    /// gone — so it asks for the same two answers the web asks for inline, "Yes,
    /// delete chat" and "Keep". Inline is not an option in a menu, so on this
    /// platform the question is a dialog.
    @State private var pendingDelete: Contact?

    var body: some View {
        List(selection: $model.openPeer) {
            if !model.filteredRequests.isEmpty {
                // The chats waiting for an answer: not in the list below (that
                // is the web client's rule too), and they count towards the
                // badge.
                Section {
                    ForEach(model.filteredRequests) { chat in
                        ChatRow(chat: chat)
                            .tag(chat.pub)
                            .contextMenu { actions(chat) }
                    }
                } header: {
                    Text("Requests")
                        .font(Cha7Type.heading)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            if !model.filteredChats.isEmpty {
                Section {
                    ForEach(model.filteredChats) { chat in
                        ChatRow(chat: chat)
                            .tag(chat.pub)
                            .contextMenu { actions(chat) }
                    }
                } header: {
                    // The web only names the second list when there is a first
                    // one: a heading called "Chats" over an unheaded list is
                    // noise, and "Requests" over "Chats" is the pair.
                    if !model.filteredRequests.isEmpty {
                        Text("Chats")
                            .font(Cha7Type.heading)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                }
            }
            if model.filteredChats.isEmpty && model.filteredRequests.isEmpty {
                EmptyChatList(query: model.searchText)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("cha7")
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search chats")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    if let chat = model.selectedChat { actions(chat) }
                } label: {
                    Label("Chat", systemImage: "ellipsis.circle")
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
    }

    /// The menu of one chat, built once for both places it appears.
    private func actions(_ chat: Contact) -> some View {
        ChatActions(model: model, chat: chat) { pendingDelete = chat }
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

/// One chat in the list: the name, the preview, when it was, and how many are
/// waiting.
struct ChatRow: View {
    let chat: Contact

    var body: some View {
        HStack(alignment: .center, spacing: Cha7Metrics.gap) {
            ChatAvatar(chat: chat)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(chat.displayName)
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // The Requests section draws neither mark: a chat that is
                    // not mine yet has nothing to pin or mute.
                    if chat.status != .request {
                        if chat.pinned {
                            Image(systemName: "pin.fill")
                                .font(Cha7Type.small)
                                .foregroundStyle(Cha7Palette.muted)
                                .help("Pinned")
                        }
                        if chat.muted {
                            Image(systemName: "bell.slash")
                                .font(Cha7Type.small)
                                .foregroundStyle(Cha7Palette.muted)
                                .help("Muted")
                        }
                    }
                    if chat.lastTs > 0 {
                        Text(ChatRow.when(chat.lastTs))
                            .font(Cha7Type.digits(13.6))
                            .foregroundStyle(Cha7Palette.muted)
                    }
                }
                HStack(spacing: 6) {
                    Text(preview)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if chat.unread > 0 && chat.status != .blocked {
                        // A muted chat keeps its own count — it just does not
                        // nag from outside, and so it is drawn quietly instead
                        // of in the colour that asks for attention.
                        Text(chat.unread > 99 ? "99+" : String(chat.unread))
                            .font(Cha7Type.digits(13.6, .bold))
                            .foregroundStyle(chat.muted ? Cha7Palette.muted : Cha7Palette.accentInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(chat.muted ? Cha7Palette.muted.opacity(0.25)
                                                                   : Cha7Palette.accent))
                    }
                }
            }
        }
        .padding(.vertical, 2)
        // The whole row is the target, not just the pixels of its text: a
        // sidebar row you have to hit exactly is a row you right-click twice.
        .contentShape(Rectangle())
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
    private var preview: String {
        if chat.status == .request { return chat.lastText }
        if chat.status == .blocked { return "Blocked" }
        if chat.lastText.isEmpty { return "No messages yet" }
        return chat.lastOut ? "You: \(chat.lastText)" : chat.lastText
    }

    /// When the chat was: the time for today, the date for anything older — the
    /// web's `when` (ChatList.svelte:21), and the rule the UI spec names as one
    /// not to get wrong. macOS's own relative forms are not it: "Mon" is a day
    /// of an unstated week, and the two clients are meant to say the same thing
    /// about the same row.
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

/// The circle the web draws: the first letter of the name on one of the logo's
/// four colours, chosen by the key (`tint`, ChatList.svelte:19) — so the same
/// person is the same colour on both clients and on every device, and a row is
/// recognisable without reading it. A request has no colour and no letter yet:
/// nobody is accepted, and the web draws a "?".
private struct ChatAvatar: View {
    let chat: Contact

    /// The logo's four, in the web's order, with the ink it puts on each.
    private static let palette: [(fill: Color, ink: Color)] = [
        (Color(red: 0x6c / 255, green: 0x8f / 255, blue: 0xeb / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0xd8 / 255, green: 0x1e / 255, blue: 0x05 / 255), .white),
        (Color(red: 0x22 / 255, green: 0xb2 / 255, blue: 0x6a / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
        (Color(red: 0xfc / 255, green: 0xd1 / 255, blue: 0x16 / 255), Color(red: 0x0b / 255, green: 0x0d / 255, blue: 0x12 / 255)),
    ]

    var body: some View {
        ZStack {
            Circle().fill(background)
            Text(letter)
                .font(Cha7Type.small.bold())
                .foregroundStyle(ink)
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }

    /// The two first characters of the key, summed and taken mod 4 — UTF-16
    /// units, because those are the ones `charCodeAt` counts.
    private var tint: (fill: Color, ink: Color) {
        let units = Array(chat.pub.utf16)
        guard units.count >= 2 else { return (Cha7Palette.muted.opacity(0.25), Cha7Palette.muted) }
        let n = Int(units[0] + units[1]) % Self.palette.count
        return Self.palette[n]
    }

    private var background: Color {
        // Neutral for a request (they are not in my list yet) and for someone
        // I blocked (the colour is theirs, and that channel is closed).
        if chat.status == .request || chat.status == .blocked { return Cha7Palette.muted.opacity(0.2) }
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

/// The menu of one chat — the decisions the web's chat panel offers. Accept
/// only exists while the chat waits for an answer; block and unblock are one
/// item read backwards, because a block is a state and not an act.
private struct ChatActions: View {
    let model: AppModel
    let chat: Contact
    let askDelete: () -> Void

    var body: some View {
        if chat.status == .request {
            Button("Accept") { Task { await model.acceptRequest(pub: chat.pub) } }
        }
        Button(chat.status == .blocked ? "Unblock" : "Block") {
            if chat.status == .blocked {
                Task { await model.unblockContact(pub: chat.pub) }
            } else {
                Task { await model.blockContact(pub: chat.pub) }
            }
        }
        Divider()
        // Pin and mute are this device's: the menu says which way it is now,
        // and nothing about them goes to the server.
        Button(chat.pinned ? "Unpin" : "Pin to top") {
            model.setPinned(pub: chat.pub, pinned: !chat.pinned)
        }
        Button(chat.muted ? "Unmute" : "Mute") {
            model.setMuted(pub: chat.pub, muted: !chat.muted)
        }
        Divider()
        Button("Delete chat", role: .destructive) { askDelete() }
    }
}

/// An empty list says WHY it is empty, because the two reasons need different
/// answers: nothing matched, or there is nothing to match yet.
private struct EmptyChatList: View {
    let query: String

    var body: some View {
        Text(message)
            .font(Cha7Type.small)
            .foregroundStyle(Cha7Palette.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14)
    }

    private var message: String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { return "No chats match “\(q)”." }
        // The web's sentence, with the two controls named the way they are
        // named here: the sidebar's `Add` and the app's `Settings`.
        return "No chats yet. Press Add and paste a friend's contact link, "
            + "or share yours from Settings."
    }
}
