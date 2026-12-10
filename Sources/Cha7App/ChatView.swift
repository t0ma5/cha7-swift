// The open chat: the messages, the note over them, and the field to write in.
//
// The messages come from the store as a page (`listMessages`), oldest first,
// and the older page is fetched when the window is scrolled to the top. What
// is drawn between them is the web client's: a line for each day, and one line
// that says where the unread began.
//
// The three screens this file is made of are one view each (`log`, `notice`,
// `ComposerView`) and the body itself stays short — a `body` that SwiftUI
// cannot type-check in one piece is a build error, not a style preference.

import AppKit
import SwiftUI
import Cha7Core

/// The layers the Escape key unwinds that are not the model's own state: the
/// media preview (the open video player) is the only one.
@MainActor
final class Cha7Layers: ObservableObject {
    static let shared = Cha7Layers()
    /// A media preview is on screen.
    @Published var mediaPreviewOpen = false
}

/// Where a day separator is on screen, so the chat window can float the day
/// that is at the top of the log (the web's `floatday`).
struct DaySeparatorMark: Equatable {
    var ts: Double
    /// The separator's top edge, in the log's own coordinate space: below
    /// zero means it is scrolled past.
    var y: CGFloat
}

struct DaySeparatorMarkKey: PreferenceKey {
    static var defaultValue: [DaySeparatorMark] { [] }
    static func reduce(value: inout [DaySeparatorMark], nextValue: () -> [DaySeparatorMark]) {
        value.append(contentsOf: nextValue())
    }
}

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    let peer: String

    /// The forward picker: the one panel that asks which chats a copy goes to.
    @ObservedObject private var forwardPicker = ForwardPicker.shared

    /// Whether a file is being dragged over the chat (the web's
    /// `Drop a file to send`).
    @State private var dropping = false
    /// The width of the log: the web caps a row at 85% of it.
    @State private var logWidth: CGFloat = 0
    /// The width of the window: the log's own inset reads it.
    @Environment(\.cha7WindowWidth) private var windowWidth

    /// Whether the log is at its bottom: a new message only pulls the view
    /// down when the reader is already there (the web's `stick`).
    @State private var atBottom = true
    /// How many messages arrived while the reader was scrolled up.
    @State private var unseen = 0
    /// How many messages the log had the last time it changed.
    @State private var seen = 0
    /// An older page is being fetched.
    @State private var loadingOlder = false
    /// A newer page is being fetched.
    @State private var loadingNewer = false
    /// The loaded window leaves newer messages behind (the web's `hasNewer`).
    @State private var hasNewer = false
    /// The window is being changed by a page, not by a new message.
    @State private var paging = false
    /// The day of the separator at the top of the log.
    @State private var floatDay: Double?
    /// The date picker of the header (the web's Calendar tool): the day the
    /// person picked, or nil when the picker is closed.
    @State private var pickingDay = false
    /// The gallery of this chat, open.
    @State private var galleryOpen = false
    /// The nearby chat that is open: the app's own state, and this view has
    /// to watch it, or the sheet would only open when something else moved.
    @ObservedObject private var nearby = AppModel.nearbyState
    /// The P2P chat that is open: the app's own state, and this view has to
    /// watch it, or the sheet would only open when something else moved.
    @ObservedObject private var p2pState = AppModel.p2pState
    /// The importer, open.
    @State private var importOpen = false
    /// The day in the picker.
    @State private var pickedDay = Date()
    /// Bumped when the log must show its newest message: the chat opens
    /// there, and the jump button goes there.
    @State private var bottomTick = 0

    /// The contact of this chat (for the title, and for what may be said here).
    private var contact: Contact? {
        model.chats.first { $0.pub == peer } ?? model.requests.first { $0.pub == peer }
    }

    var body: some View {
        VStack(spacing: 0) {
            hairline
            notice
            // The chat's pinned message, in a bar under the header.
            pinnedBar
            // The search over this chat (the web's Ctrl/Cmd+F). It is over the
            // log, as in the web, and it takes the keyboard when it appears.
            if model.chatSearchVisible {
                ChatSearchBar()
            }
            log
            // The bar that says what was deleted here, and offers the way back.
            if let ids = model.deletedForYou {
                undoBar(ids)
            }
            hairline
            // The banner the web client puts over the field while the box is
            // answering one message or rewriting one of mine, with the cross
            // that puts it away. It is the same draft the bubbles' menus set, so
            // this is only where it becomes visible.
            ReplyBar(draft: model.draft)
            // What the web puts INSTEAD of the composer when nothing can be
            // sent: the account is gone, or I am out of the group (the chat
            // stays readable). The composer is not drawn at all then, so
            // nothing can be sent from it either.
            if let block = model.chatBlock(for: peer) {
                Text(block.text)
                    .cha7Note(tone: block.danger ? Cha7Note.Tone.danger : Cha7Note.Tone.plain)
                    // The insets the composer's own row has, so the line sits
                    // where the field was.
                    .padding(.horizontal, windowWidth >= 880 ? 24 : Cha7Metrics.inset)
                    .padding(.vertical, Cha7Metrics.gap)
            } else {
                ComposerView(peer: peer)
                    // Painted, like the log: the composer is part of the chat's own
                    // surface, and an unpainted one is a hole in the app's picture.
                    .background(Cha7Palette.bg)
            }
        }
        // The whole column is painted: what the log does not cover must not
        // show the window's own background (which is not the theme's).
        .background(Cha7Palette.bg)
        // The window's title is the chat's name (what the title bar and the
        // window menu say), and the header's own block is the toolbar's item:
        // the name with the tick of a contact whose safety number I compared,
        // and the sub-line under it (the web's header, ChatView.svelte:2650).
        .navigationTitle(title)
        .toolbar { headerTitle; selectionTools; searchTools; dateTools; timerTools; galleryTools; callTools; p2pTools; nearbyTools; importTools }
        .onAppear {
            // A quote picked in another chat belongs to that chat.
            model.draft.clear()
            seen = model.messages.count
            Task {
                await model.openChat(peer)
                // The chat opens at its newest message.
                bottomTick += 1
            }
        }
        // The content of a view-once message that was just opened. It is in
        // memory and nowhere else, so it is a sheet of its own: closing it is
        // what makes it go.
        .sheet(item: $model.onceContent) { content in
            OnceViewer(content: content)
        }
        // The importer of a WhatsApp or Telegram history.
        .sheet(isPresented: $importOpen) {
            ImportChatSheet(peer: peer)
                .environmentObject(model)
        }
        // The P2P chat with this contact: the page that starts it and the
        // chat itself (the web's P2PInfo and P2PChat).
        .sheet(item: p2pPeer) { peer in
            P2PChatView(peer: peer.id, peerName: contact?.displayName ?? peer.id) {
                p2pState.peer = nil
            }
            .environmentObject(model)
        }
        // The nearby chat: a P2P chat with no server at all, set up by QR
        // codes (the web opens it from the P2P page of the contact).
        .sheet(item: nearbyPeer) { peer in
            if let key = model.nearbyKey(with: peer.id) {
                NearbyView(peer: peer.id, peerName: contact?.displayName ?? peer.id,
                           key: key, myPub: model.myPub)
                    .environmentObject(model)
            } else {
                // The web says the same when the two accounts have no key to
                // talk with.
                Text("Nearby isn't possible with this contact.")
                    .padding()
            }
        }
        // The photo that is open: it goes over the chat, as in the web (the
        // web's `ImageViewer`).
        .overlay {
            if let viewer = model.photoViewer {
                PhotoViewer(state: viewer) {
                    model.closePhoto()
                }
                    .environmentObject(model)
            }
        }
        // The picker belongs to the chat it was opened in: another chat
        // opens another one.
        .onChange(of: peer) { _, _ in
            forwardPicker.close()
        }
        // The forward picker: which chats a copy goes to (the web's forward
        // panel). It is opened by a bubble's menu, by the selection bar and by
        // an album's menu, and all three share the one picker.
        .sheet(isPresented: Binding(
            get: { forwardPicker.open },
            set: { if !$0 { forwardPicker.close() } })) {
            ForwardPickerSheet(picker: forwardPicker)
                .environmentObject(model)
        }
        // The gallery of the chat (the web's "Media" button).
        .sheet(isPresented: $galleryOpen) {
            ChatGalleryView(peer: peer, onShow: { id in
                galleryOpen = false
                model.showInChat(peer: peer, messageId: id)
            })
            .environmentObject(model)
        }
    }

    // ---------- the header ----------

    /// The header's title. In selection mode it says what is picked (the
    /// web's `selhead`).
    private var title: String {
        if model.selecting { return "\(model.selected.count) selected" }
        return contact?.displayName ?? peer
    }

    /// The header's sub-line: the same, in the web's words (ChatView.svelte:
    /// 2744) — `only on your devices` for my own notes chat, `encrypted` for
    /// a 1:1 contact, and for a group the number of members and the state of
    /// my own place in it (`4 members · encrypted`, `you left`,
    /// `you were removed`, `invited`).
    private var subtitle: String {
        if model.selecting { return "tap messages to pick more" }
        return model.chatSubtitle(for: peer)
    }

    /// The title block of the chat: the name, the tick of a verified contact
    /// and the sub-line under it.
    @ToolbarContentBuilder
    private var headerTitle: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.text)
                    // The web's tick next to the name (ChatView.svelte:2650).
                    if contact?.verified == true {
                        FaIcon("verified", size: 12.8)
                            .foregroundStyle(Cha7Palette.accent)
                            .help("Safety number verified")
                            .accessibilityLabel("Safety number verified")
                    }
                }
                Text(subtitle)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    /// The search over this chat (the web's Search tool): the very same
    /// search the Cmd+F of the Edit menu opens, over the log of this chat.
    ///
    /// It is the first of the header's tools, as in the web (the spec's
    /// `Search, Media, P2P Chat, P2P Call, Calendar`).
    @ToolbarContentBuilder
    private var searchTools: some ToolbarContent {
        // The picking bar has its own tools: the search is not one of them.
        if !model.selecting {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.openSearch()
                } label: {
                    FaIcon("search", size: 16)
                }
                .help("Search")
                .accessibilityLabel("Search")
            }
        }
    }

    /// The calendar (the web's Calendar tool): pick a day and the log
    /// goes to it.
    @ToolbarContentBuilder
    private var dateTools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                pickingDay.toggle()
            } label: {
                FaIcon("calendar", size: 16)
                    .foregroundStyle(pickingDay ? Cha7Palette.accent : Cha7Palette.muted)
            }
            .help("Jump to a date")
            .accessibilityLabel("Jump to a date")
            .popover(isPresented: $pickingDay, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Jump to a date")
                        .font(Cha7Type.note.weight(.semibold))
                        .foregroundStyle(Cha7Palette.text)
                    DatePicker("",
                               selection: $pickedDay,
                               displayedComponents: .date)
                        .datePickerStyle(.field)
                        .labelsHidden()
                    HStack(spacing: 8) {
                        Button("Today") {
                            pickedDay = Date()
                            model.jumpToDay(pickedDay)
                            pickingDay = false
                        }
                        .buttonStyle(.plain)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.accent)
                        Spacer(minLength: 0)
                        Button("Go") {
                            model.jumpToDay(pickedDay)
                            pickingDay = false
                        }
                        .buttonStyle(.plain)
                        .font(Cha7Type.note.weight(.semibold))
                        .foregroundStyle(Cha7Palette.text)
                    }
                }
                .padding(12)
                .frame(width: 220)
                .background(Cha7Palette.bg)
            }
        }
    }

    /// The disappearing-messages timer of this chat (the web's timer
    /// segment in the chat's info page).
    ///
    /// The icon says that a timer is on; the menu says which one.
    @ToolbarContentBuilder
    private var timerTools: some ToolbarContent {
        let current = model.timer(of: peer)
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(Cha7Expire.choices, id: \.ttl) { choice in
                    Button {
                        Task { await model.setTimer(peer: peer, ttl: choice.ttl) }
                    } label: {
                        if choice.ttl == current {
                            Label {
                                Text(choice.label)
                            } icon: {
                                FaIcon("check", size: 13.6)
                            }
                        } else {
                            Text(choice.label)
                        }
                    }
                }
            } label: {
                FaIcon("timer", size: 16)
                    .foregroundStyle(current > 0 ? Cha7Palette.accent : Cha7Palette.muted)
            }
            .help(current > 0 ? "Disappearing messages: \(Cha7Expire.label(current))" : "Disappearing messages: off")
            .accessibilityLabel("Disappearing messages")
        }
    }

    /// The gallery of this chat (the web's "Media" button of the header).
    ///
    /// It is a sheet of the window: the four tabs, the counts, and the
    /// grouping by month.
    /// The import of a WhatsApp or Telegram history (the web's two buttons
    /// in the chat's info page).
    @ToolbarContentBuilder
    private var importTools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                importOpen = true
            } label: {
                FaIcon("download", size: 16)
            }
            .help("Import a chat history")
            .accessibilityLabel("Import a chat history")
        }
    }
    /// The P2P chat of this contact: the sheet is the app's own, so the
    /// picture that shows it is the same door the chat opens.
    private var p2pPeer: Binding<P2PPeer?> {
        Binding(get: {
            guard p2pState.peer?.id == peer else { return nil }
            return p2pState.peer
        }, set: { p2pState.peer = $0 })
    }

    /// The nearby chat of this contact: the sheet is the app's own, so the
    /// picture that shows it is the same door the chat opens.
    private var nearbyPeer: Binding<NearbyPeer?> {
        Binding(get: {
            guard nearby.peer?.id == peer else { return nil }
            return nearby.peer
        }, set: { nearby.peer = $0 })
    }

    /// The button that opens a nearby chat: a P2P chat with no server, set
    /// up by QR codes (the web opens it from the P2P page of the contact).
    private var nearbyTools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let contact, contact.status == .accepted, contact.group == nil, peer != model.myPub {
                Button {
                    nearby.peer = NearbyPeer(id: peer)
                } label: {
                    FaIcon("qr", size: 16)
                }
                .help("Nearby (no internet)")
                .accessibilityLabel("Nearby (no internet)")
            }
        }
    }

    /// The P2P chat button (the web's "P2P Cha7"): only for a contact of
    /// mine, never for a group nor for my own devices.
    private var p2pTools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let contact, contact.status == .accepted, contact.group == nil, peer != model.myPub {
                Button {
                    p2pState.peer = P2PPeer(id: peer)
                } label: {
                    FaIcon("p2p", size: 16)
                }
                .help("P2P Cha7")
                .accessibilityLabel("P2P Cha7")
            }
        }
    }

    /// The call button (the web's "P2P Call"): only for a contact of
    /// mine, never for a group nor for my own devices.
    @ToolbarContentBuilder
    private var callTools: some ToolbarContent {
        if let contact, contact.status == .accepted, contact.group == nil, peer != model.myPub {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.call(peer) }
                } label: {
                    FaIcon("phone", size: 16)
                }
                .help("Call")
                .accessibilityLabel("Call")
            }
        } else if let contact, contact.group != nil, contact.group?.invite == nil, peer != model.myPub {
            // A group: the call goes to the members of it (the web's group
            // call, up to four people).
            let live = model.groupCalls.isLive(peer)
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.groupCalls.start(group: peer, title: contact.displayName) }
                } label: {
                    FaIcon("phone", size: 16)
                }
                .help(live ? "Join the call" : "Call the group")
                .accessibilityLabel(live ? "Join the call" : "Call the group")
            }
        }
    }

    @ToolbarContentBuilder
    private var galleryTools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                galleryOpen = true
            } label: {
                FaIcon("photos", size: 16)
            }
            .help("Media shared in this chat")
            .accessibilityLabel("Media shared in this chat")
        }
    }
    /// The selection mode's three buttons: forward, copy, delete.
    @ToolbarContentBuilder
    private var selectionTools: some ToolbarContent {
        if model.selecting {
            ToolbarItemGroup(placement: .primaryAction) {
                forwardPicked
                copyPicked
                deletePicked
            }
        }
    }

    /// Forward: the button opens the picker, where up to three chats are
    /// ticked (the web's forward panel).
    private var forwardPicked: some View {
        Button {
            forwardPicker.begin(pickedMessages)
        } label: {
            FaIcon("forward", size: 16)
        }
        .help("Forward selected messages")
        .disabled(model.selected.isEmpty)
    }

    /// Copy: the picked messages' text, on the pasteboard (the web's
    /// `copyPicked`).
    private var copyPicked: some View {
        Button {
            copyPickedText()
        } label: {
            FaIcon("copy", size: 16)
        }
        .help("Copy selected messages")
        .disabled(model.selected.isEmpty)
    }

    /// Delete: the picked messages go from this device only, and the undo bar
    /// says so (the web's `deletePicked`).
    private var deletePicked: some View {
        Button {
            let ids = Array(model.selected)
            model.endSelect()
            model.deleteForMe(ids: ids)
        } label: {
            FaIcon("trash", size: 16)
        }
        .help("Delete selected messages")
        .disabled(model.selected.isEmpty)
    }

    /// The picked messages, in the order they are in the log.
    private var pickedMessages: [Message] {
        model.messages.filter { model.selected.contains($0.id) }
    }

    /// The text of the picked messages, on the pasteboard.
    private func copyPickedText() {
        let text = pickedMessages
            .filter { !$0.deleted && $0.once == nil && !$0.text.isEmpty }
            .map(\.text)
            .joined(separator: "\n\n")
        guard !text.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    // ---------- the pinned bar ----------

    /// The chat's pinned message: a tap goes to it, the cross unpins it for
    /// everyone in the chat (the web's `pinbar`).
    @ViewBuilder
    private var pinnedBar: some View {
        if let pinned = model.pinnedMessage {
            HStack(spacing: 8) {
                FaIcon("pin", size: 12.8)
                    .foregroundStyle(Cha7Palette.muted)
                Button {
                    model.scroll(to: pinned.id)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pinned message")
                            .font(Cha7Type.note.weight(.semibold))
                            .foregroundStyle(Cha7Palette.text)
                        Text(pinnedText(pinned))
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Go to the pinned message")
                Button {
                    model.unpinMessage()
                } label: {
                    FaIcon("close", size: 12.8)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .help("Unpin")
                .accessibilityLabel("Unpin")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Cha7Palette.panel)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Cha7Palette.border).frame(height: 1)
            }
        }
    }

    /// The pinned message's one line (the web's `pinText`): its own preview,
    /// and "Message" when it has none.
    private func pinnedText(_ message: Message) -> String {
        let text = Cha7Core.messagePreview(message)
        return text.isEmpty ? "Message" : text
    }

    // ---------- the undo bar ----------

    /// The bar under the log (the web's `undo`): what was deleted here, and
    /// the way back.
    private func undoBar(_ ids: [String]) -> some View {
        HStack(spacing: 8) {
            FaIcon("trash", size: 12.8)
                .foregroundStyle(Cha7Palette.muted)
            // My notes: the message was only ever on my devices, so there is
            // nobody else to say it was deleted for (the web's `undo`).
            Text(ids.count == 1 ? (model.isNotes(peer) ? "Deleted" : "Deleted for you")
                 : "\(ids.count) messages deleted")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 0)
            Button {
                model.undoDeleteForMe()
            } label: {
                Text("Undo").cha7Button(.ghost)
            }
            .buttonStyle(.plain)
            Button {
                model.dismissDeletedForYou()
            } label: {
                FaIcon("close", size: 12.8)
                    .foregroundStyle(Cha7Palette.muted)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Cha7Palette.panel)
        .overlay(alignment: .top) {
            Rectangle().fill(Cha7Palette.border).frame(height: 1)
        }
    }

    // ---------- the log ----------

    /// The hairline that separates the log from the chrome around it.
    private var hairline: some View {
        Rectangle()
            .fill(Cha7Palette.border)
            .frame(height: 1)
    }

    /// The messages, oldest first, with the two lines that go between them.
    private var log: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The web's gap between the rows: 6 px (ChatView.svelte:4136).
                LazyVStack(spacing: 6) {
                    // The older page, when the window is scrolled to the top.
                    if hasOlder {
                        pagingRow(title: "Earlier messages", loading: loadingOlder) {
                            loadOlder()
                        }
                        .onAppear { loadOlder() }
                    }
                    if model.messages.isEmpty {
                        EmptyLog(name: contact?.displayName)
                    }
                    let rows = albumRuns(model.messages,
                                         albumId: { model.albumId(for: $0) },
                                         breakAt: model.unreadFrom)
                    ForEach(rows, id: \.i) { row in
                        logRow(row)
                    }
                    // The newer page, when the window is not at the newest.
                    if hasNewer {
                        pagingRow(title: "Later messages", loading: loadingNewer) {
                            loadNewer()
                        }
                    }
                }
                .padding(.horizontal, logInset)
                .padding(.vertical, 4)
                // While a file is over the chat, the web says what will happen.
                .overlay {
                    if dropping {
                        Text("Drop a file to send")
                            .font(Cha7Type.bodyMedium)
                            .foregroundStyle(Cha7Palette.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Cha7Palette.panel)
                            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                                .strokeBorder(Cha7Palette.accent, lineWidth: 2))
                            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                    }
                }
            }
            // The one floating day label: the day of the separator at the top.
            .overlay(alignment: .top) {
                if let day = floatDay {
                    Text(Cha7Day.label(day))
                        .font(Cha7Type.time.weight(.medium))
                        .foregroundStyle(Cha7Palette.muted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Cha7Palette.panel))
                        .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                        .padding(.top, 6)
                        .accessibilityHidden(true)
                }
            }
            // The jump button: what arrived while the reader was scrolled up.
            .overlay(alignment: .bottomTrailing) {
                if !atBottom && !model.messages.isEmpty {
                    jumpButton(proxy)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                }
            }
            .onChange(of: model.messages.count) { _, count in
                let added = count - seen
                seen = count
                if paging {
                    // A page is not new news.
                    paging = false
                    refreshNewer()
                    return
                }
                guard added > 0 else { return }
                if atBottom {
                    if let last = model.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                } else {
                    // The reader is scrolled up: the log stays where it is and
                    // the button says how much arrived.
                    unseen += added
                }
                refreshNewer()
            }
            // Where the log is: near the bottom, or not.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height
                    >= geometry.contentSize.height - 80
            } action: { _, near in
                atBottom = near
            }
            // The chat opens at its newest message.
            .onChange(of: bottomTick) { _, _ in
                if let last = model.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            // Somebody asked for a message to come on screen: the row a quote
            // names, or the hit the search is on. The web scrolls to it and
            // flashes it; here the scroll is the same and the flash is the
            // accent ring the row gets for a moment.
            .onChange(of: model.scrollToMessageId) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
                model.scrollToMessageId = nil
            }
            .onChange(of: model.chatSearchIndex) { _, _ in
                guard let id = model.currentSearchHit else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
            // The log's own background, painted on purpose: the web client paints
            // its log with --bg, and a chat is the one part of the window a person
            // stares at. Without it the messages sit on whatever the split view
            // left showing — the same failure the app's own picture caught.
            .background(Cha7Palette.bg)
            // The log's own width: a bubble is at most 85% of it (the web's
            // `max-width: min(85%, 620px)`).
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { logWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, width in logWidth = width }
            })
            // The day separators say where they are, so the floating label can
            // mirror the one at the top.
            .coordinateSpace(name: "log")
            .onPreferenceChange(DaySeparatorMarkKey.self) { marks in
                floatDay = marks.filter { $0.y <= 0 }.max(by: { $0.y < $1.y })?.ts
            }
            // A file dragged over the chat is taken, exactly as if it had been
            // picked (the web's `Drop a file to send`).
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                loadDropped(providers)
            }
        }
    }

    /// One paging row (the web's `older`): the name of the page, and
    /// `Loading…` while it is being fetched.
    private func pagingRow(title: String, loading: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text(loading ? "Loading…" : title)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(Cha7Palette.panel))
                .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(title)
    }

    /// Whether there are older messages to fetch: the page that opened the
    /// chat holds 200 rows, and a full page may have more behind it.
    private var hasOlder: Bool {
        model.messages.count >= 200
    }

    /// The older page.
    private func loadOlder() {
        guard !loadingOlder else { return }
        loadingOlder = true
        paging = true
        Task { @MainActor in
            // A turn of the run loop, so the row says "Loading…" before the
            // page lands.
            try? await Task.sleep(for: .milliseconds(40))
            model.loadOlder()
            loadingOlder = false
        }
    }

    /// The newer page: what the loaded window leaves behind.
    private func loadNewer() {
        guard !loadingNewer, let store = model.store, let open = model.openPeer,
              let last = model.messages.last else { return }
        loadingNewer = true
        paging = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            let cursor = ChatCursor(ts: last.ts, id: last.id)
            if let page = try? store.listMessagesNewerThan(peer: open, cursor: cursor, limit: 100),
               !page.isEmpty {
                model.messages = model.messages + page
            }
            loadingNewer = false
            refreshNewer()
        }
    }

    /// Whether the loaded window reaches the newest message (the web's
    /// `hasNewer`, read from the store).
    private func refreshNewer() {
        guard let store = model.store, let open = model.openPeer else {
            hasNewer = false
            return
        }
        let newest = (try? store.listMessages(peer: open, limit: 1))?.first
        hasNewer = newest.map { $0.id != model.messages.last?.id } ?? false
    }

    /// The jump button (the web's `jump`): how much arrived while the reader
    /// was scrolled up, and the way to the bottom.
    private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            unseen = 0
            if let last = model.messages.last {
                withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        } label: {
            HStack(spacing: 4) {
                FaIcon("down", size: 13.6)
                Text(unseen > 0 ? "\(unseen) new" : "Latest")
            }
            .font(Cha7Type.smallMedium)
            .foregroundStyle(unseen > 0 ? Cha7Palette.accentInk : Cha7Palette.text)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(unseen > 0 ? Cha7Palette.accent : Cha7Palette.panel))
            .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// One row of the log: the lines that go above it, and the message (or
    /// the album) itself.
    @ViewBuilder
    private func logRow(_ row: AlbumRow) -> some View {
        let messages = Array(model.messages[row.i..<(row.i + row.n)])
        let first = messages[0]
        // A day separator always starts a new row; an album never crosses one
        // (the same-day rule in the grouping).
        if row.i > 0, !ChatView.sameDay(model.messages[row.i - 1].ts, first.ts) {
            DaySeparator(ts: first.ts)
        }
        if first.id == model.unreadFrom {
            UnreadSeparator()
        }
        let spot = place(in: row)
        // The time line belongs to the last bubble of a run.
        let last = spot.run == .last || spot.run == .alone
        Group {
            if row.n > 1 {
                // An album: the photos of one pick, as one grid.
                AlbumGrid(messages: messages, mineName: model.myName,
                          mediaFolder: model.mediaFolder,
                          logWidth: logWidth, run: spot.run, isLastOfRun: last)
                    .id(messages.last!.id)
            } else {
                MessageBubble(message: first, mineName: model.myName,
                              mediaFolder: model.mediaFolder,
                              logWidth: logWidth, run: spot.run, isLastOfRun: last)
                    .id(first.id)
            }
        }
        // A row that continues the run above it sits closer: the web's
        // `li.msg.g-cont { margin-top: -4px }`.
        .padding(.top, spot.continued ? -4 : 0)
    }

    // ---------- the note over the log ----------

    /// The one thing the web client puts ABOVE the log: a chat that is not in
    /// the contacts says so, and offers the two answers (`ChatView.svelte`'s
    /// `Not in your contacts.` with Accept and Block). It is not in the list's
    /// rows — the list only shows, this is where a person decides.
    ///
    /// Below that, the line the web shows when the socket is down: the messages
    /// are being written to a database and nothing is coming in, and a person
    /// is entitled to know which of the two it is.
    @ViewBuilder
    private var notice: some View {
        VStack(spacing: Cha7Metrics.gap) {
            if let contact, contact.status == .request {
                HStack(spacing: Cha7Metrics.gap) {
                    Text("Not in your contacts.")
                    Spacer()
                    Button { Task { await model.acceptRequest(pub: peer) } } label: {
                        Text("Accept").cha7Button()
                    }
                    .buttonStyle(.plain)
                    Button { Task { await model.blockContact(pub: peer) } } label: {
                        Text("Block").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
                .cha7Note()
            }
            if let contact, contact.status == .blocked {
                // A blocked chat still shows its messages; the composer is the
                // part that goes quiet (its box says why).
                HStack(spacing: Cha7Metrics.gap) {
                    Text("Blocked. Their messages are dropped.")
                    Spacer()
                    Button { Task { await model.unblockContact(pub: peer) } } label: {
                        Text("Unblock").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
                .cha7Note()
            }
            // A group that waits for my answer: nobody is told until I say yes,
            // and nothing of the group arrives here (the web's `p2preq`).
            if let invite = model.groupInvite(peer) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        FaIcon("group", size: 13.6)
                            .foregroundStyle(Cha7Palette.accent)
                        Text(inviteTitle(invite))
                            .font(Cha7Type.body.weight(.semibold))
                            .foregroundStyle(Cha7Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("\(invite.state.members.count) people. Until you join, nothing from this group "
                         + "arrives here: no messages, no changes. Ignore tells nobody.")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button { Task { await model.joinGroup(gid: peer) } } label: {
                            Text("Join").cha7Button()
                        }
                        .buttonStyle(.plain)
                        Button { Task { await model.ignoreInvite(gid: peer) } } label: {
                            Text("Ignore").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .cha7Note()
            }
            // A request for a P2P chat: it lasts a minute, so it is big
            // and plain, with one tap to join (the web's `p2preq`).
            if model.p2p.invites[peer] != nil, canP2p {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        FaIcon("p2p", size: 13.6)
                            .foregroundStyle(Cha7Palette.accent)
                        Text("\(contact?.displayName ?? peer) wants a P2P chat")
                            .font(Cha7Type.body.weight(.semibold))
                            .foregroundStyle(Cha7Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("A P2P chat goes straight between the two devices: you both see each other's IP address, and nothing is saved. It ends when either of you closes it.")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.p2p.notes[peer] == .norelay {
                        Text("The relay isn't available right now (relay only is on): try Join again in a moment.")
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.yellow)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button { Task { await model.p2p.join(peer) } } label: {
                            Text("Join").cha7Button()
                        }
                        .buttonStyle(.plain)
                        Button { model.p2p.decline(peer) } label: {
                            Text("Decline").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .cha7Note()
            }
            // The P2P chat with this contact is open: the way in, and the way
            // out (the web's own line).
            if model.p2p.session?.peer == peer {
                HStack(spacing: Cha7Metrics.gap) {
                    FaIcon("p2p", size: 13.6)
                        .foregroundStyle(Cha7Palette.accent)
                    Text("P2P chat is open")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.text)
                    Spacer()
                    Button { p2pState.peer = P2PPeer(id: peer) } label: {
                        Text("Open").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    Button { model.p2p.end() } label: {
                        Text("End").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
                .cha7Note()
            }
            // How the last P2P chat with this person ended: a line in this
            // chat, never a stored message (the web's p2pNote).
            if let note = model.p2p.notes[peer] {
                HStack(spacing: Cha7Metrics.gap) {
                    FaIcon("p2p", size: 13.6)
                        .foregroundStyle(Cha7Palette.accent)
                    Text(p2pNoteLine(note, name: contact?.displayName ?? peer))
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.text)
                    Spacer()
                    Button { model.p2p.clearNote(peer) } label: {
                        FaIcon("close", size: 13.6)
                    }
                    .buttonStyle(.plain)
                    .help("Put it away")
                }
                .cha7Note()
            }
            // The line about the last call with this person, and the one
            // about the last call of the group (the web's callNote).
            if let note = model.calls.notes[peer] {
                HStack(spacing: Cha7Metrics.gap) {
                    FaIcon("phone", size: 13.6)
                        .foregroundStyle(Cha7Palette.accent)
                    Text(note.line)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.text)
                    Spacer()
                    Button { model.calls.clearNote(peer) } label: {
                        FaIcon("close", size: 13.6)
                    }
                    .buttonStyle(.plain)
                    .help("Put it away")
                }
                .cha7Note()
            }
            if let note = model.groupCalls.notes[peer] {
                HStack(spacing: Cha7Metrics.gap) {
                    FaIcon("phone", size: 13.6)
                        .foregroundStyle(Cha7Palette.accent)
                    Text(note.line)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.text)
                    Spacer()
                    Button { model.groupCalls.clearNote(peer) } label: {
                        FaIcon("close", size: 13.6)
                    }
                    .buttonStyle(.plain)
                    .help("Put it away")
                }
                .cha7Note()
            }
        }
        .padding(.horizontal, logInset)
        .padding(.vertical, Cha7Metrics.gap)
    }

    /// Whether a P2P chat can be started with this contact at all (the
    /// web's `canP2p`).
    private var canP2p: Bool {
        guard let contact else { return false }
        return contact.status == .accepted && contact.group == nil && peer != model.myPub
    }

    /// Who added me to this group, and to which one (the web's own words).
    private func inviteTitle(_ invite: GroupInvite) -> String {
        let group = model.groupInfo(of: peer)
        let who = model.memberName(invite.by, in: group)
        let back = group?.out == "invited" ? "" : " back"
        return "\(who) added you\(back) to \(invite.state.name)"
    }

    /// The file that was dropped: the URL it carries, and the model that
    /// stages it. The provider's answer arrives on another thread, so the
    /// reading of the file happens on the main actor.
    private func loadDropped(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            Task { @MainActor in
                await model.stageDropped([url])
            }
        }
        return true
    }

    /// The web's `--pane-x`: 12 px, and 24 px once the window is 880 pt
    /// wide (Home.svelte:1366, a media query on the viewport).
    private var logInset: CGFloat {
        windowWidth >= 880 ? 24 : 12
    }

    /// Where a row sits in its run of messages from one side (the web's
    /// `startsRun` / `endsRun`, in lib/group.ts).
    private func place(in row: AlbumRow) -> RunSpot {
        let list = model.messages
        let first = row.i == 0 || !ChatView.sameRun(list[row.i - 1], list[row.i])
        let lastIndex = row.i + row.n - 1
        let last = lastIndex == list.count - 1 || !ChatView.sameRun(list[lastIndex], list[lastIndex + 1])
        let run: BubbleRun
        if first && last { run = .alone }
        else if first { run = .first }
        else if last { run = .last }
        else { run = .middle }
        return RunSpot(run: run, continued: !first)
    }

    /// Does the second message continue the run the first one started? The
    /// web's rule (lib/group.ts): the same side, none of them deleted, within
    /// three minutes, on the same day, and the same author in a group.
    static func sameRun(_ a: Message, _ b: Message) -> Bool {
        guard a.out == b.out, !a.deleted, !b.deleted else { return false }
        // A line about the group is not part of a run.
        guard a.isBubble, b.isBubble else { return false }
        if (a.sender ?? "") != (b.sender ?? "") { return false }
        let gap = b.ts - a.ts
        guard gap >= 0, gap <= 3 * 60_000 else { return false }
        return sameDay(a.ts, b.ts)
    }

    /// Whether two messages are of the same day (the calendar's day, not the
    /// clock's: a message at 23:50 and one at 00:10 are of different days).
    static func sameDay(_ a: Double, _ b: Double) -> Bool {
        let calendar = Calendar.current
        return calendar.isDate(calendar.startOfDay(for: Date(timeIntervalSince1970: a / 1000)),
                              inSameDayAs: Date(timeIntervalSince1970: b / 1000))
    }
}

/// Where a row sits in its run: the bubble's corners, and whether it sits
/// closer to the row above it.
struct RunSpot {
    var run: BubbleRun
    var continued: Bool
}

/// A chat with nothing in it: the web client's words, which say what to do.
/// (`EmptyChat`, in `Cha7App.swift`, is the other empty state: no chat picked.)
struct EmptyLog: View {
    let name: String?

    var body: some View {
        Text(name.map { "Say hi to \($0)." } ?? "No messages yet.")
            .font(Cha7Type.bodyMedium)
            .foregroundStyle(Cha7Palette.muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
    }
}

/// The day a message is from, between two days.
struct DaySeparator: View {
    let ts: Double

    var body: some View {
        Text(Cha7Day.label(ts))
            .font(Cha7Type.time.weight(.medium))
            .foregroundStyle(Cha7Palette.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .background(Capsule().fill(Cha7Palette.panel))
            .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            // Where the separator is, so the chat window can float the day
            // that is at the top of the log.
            .background(GeometryReader { geo in
                Color.clear.preference(key: DaySeparatorMarkKey.self,
                                       value: [DaySeparatorMark(ts: ts,
                                                                y: geo.frame(in: .named("log")).minY)])
            })
    }
}

/// Where the messages that were not looked at begin.
struct UnreadSeparator: View {
    var body: some View {
        HStack {
            Spacer()
            Text("Unread messages")
                .font(Cha7Type.section)
                .foregroundStyle(Cha7Palette.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(Capsule().fill(Cha7Palette.panel))
                .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
