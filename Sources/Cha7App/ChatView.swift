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

import SwiftUI
import Cha7Core

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    let peer: String

    /// Whether a file is being dragged over the chat (the web's
    /// `Drop a file to send`).
    @State private var dropping = false

    /// The contact of this chat (for the title, and for what may be said here).
    private var contact: Contact? {
        model.chats.first { $0.pub == peer } ?? model.requests.first { $0.pub == peer }
    }

    var body: some View {
        VStack(spacing: 0) {
            hairline
            notice
            // The search over this chat (the web's Ctrl/Cmd+F). It is over the
            // log, as in the web, and it takes the keyboard when it appears.
            if model.chatSearchVisible {
                ChatSearchBar()
            }
            log
            hairline
            // The banner the web client puts over the field while the box is
            // answering one message or rewriting one of mine, with the cross
            // that puts it away. It is the same draft the bubbles' menus set, so
            // this is only where it becomes visible.
            ReplyBar(draft: model.draft)
            ComposerView(peer: peer)
                // Painted, like the log: the composer is part of the chat's own
                // surface, and an unpainted one is a hole in the app's picture.
                .background(Cha7Palette.bg)
        }
        // The whole column is painted: what the log does not cover must not
        // show the window's own background (which is not the theme's).
        .background(Cha7Palette.bg)
        .navigationTitle(contact?.displayName ?? peer)
        .navigationSubtitle(contact.map { $0.pub } ?? "")
        .onAppear {
            // A quote picked in another chat belongs to that chat.
            model.draft.clear()
            Task { await model.openChat(peer) }
        }
        // The content of a view-once message that was just opened. It is in
        // memory and nowhere else, so it is a sheet of its own: closing it is
        // what makes it go.
        .sheet(item: $model.onceContent) { content in
            OnceViewer(content: content)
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
                LazyVStack(spacing: Cha7Metrics.gap) {
                    // The older page, when the window is scrolled to the top.
                    Color.clear.frame(height: 1).onAppear { model.loadOlder() }
                    if model.messages.isEmpty {
                        EmptyLog(name: contact?.displayName)
                    }
                    let rows = albumRuns(model.messages,
                                         albumId: { model.albumId(for: $0) },
                                         breakAt: model.unreadFrom)
                    ForEach(rows, id: \.i) { row in
                        let messages = Array(model.messages[row.i..<(row.i + row.n)])
                        let first = messages[0]
                        // A day separator always starts a new row; an album
                        // never crosses one (the same-day rule in the grouping).
                        if row.i > 0, !ChatView.sameDay(model.messages[row.i - 1].ts, first.ts) {
                            DaySeparator(ts: first.ts)
                        }
                        if first.id == model.unreadFrom {
                            UnreadSeparator()
                        }
                        if row.n > 1 {
                            // An album: the photos of one pick, as one grid.
                            AlbumGrid(messages: messages, mineName: model.myName,
                                      mediaFolder: model.mediaFolder)
                                .id(messages.last!.id)
                        } else {
                            MessageBubble(message: first, mineName: model.myName,
                                          mediaFolder: model.mediaFolder)
                                .id(first.id)
                        }
                    }
                }
                .padding(.horizontal, Cha7Metrics.inset)
                .padding(.vertical, Cha7Metrics.gap)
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
            .onChange(of: model.messages.count) { _, _ in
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
            // A file dragged over the chat is taken, exactly as if it had been
            // picked (the web's `Drop a file to send`).
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                loadDropped(providers)
            }
        }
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
                    Text("Blocked.")
                    Spacer()
                    Button { Task { await model.unblockContact(pub: peer) } } label: {
                        Text("Unblock").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
                .cha7Note()
            }
            if !model.online {
                // The web's status line: a quiet line, not a card.
                Text("Waiting for connection")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, Cha7Metrics.inset)
        .padding(.vertical, Cha7Metrics.gap)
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

    /// Whether two messages are of the same day (the calendar's day, not the
    /// clock's: a message at 23:50 and one at 00:10 are of different days).
    static func sameDay(_ a: Double, _ b: Double) -> Bool {
        let calendar = Calendar.current
        return calendar.isDate(calendar.startOfDay(for: Date(timeIntervalSince1970: a / 1000)),
                              inSameDayAs: Date(timeIntervalSince1970: b / 1000))
    }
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
        Text(Date(timeIntervalSince1970: ts / 1000).formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
            .font(Cha7Type.note)
            .foregroundStyle(Cha7Palette.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
    }
}

/// Where the messages that were not looked at begin.
struct UnreadSeparator: View {
    var body: some View {
        HStack {
            Spacer()
            Text("Unread messages")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.accent)
                .padding(.horizontal, Cha7Metrics.gap)
                .padding(.vertical, 2)
                .background(Cha7Palette.panel)
                .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                    .strokeBorder(Cha7Palette.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
