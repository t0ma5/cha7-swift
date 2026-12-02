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

    /// The contact of this chat (for the title, and for what may be said here).
    private var contact: Contact? {
        model.chats.first { $0.pub == peer } ?? model.requests.first { $0.pub == peer }
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            notice
            log
            Divider()
            // The banner the web client puts over the field while the box is
            // answering one message or rewriting one of mine, with the cross
            // that puts it away. It is the same draft the bubbles' menus set, so
            // this is only where it becomes visible.
            ReplyBar(draft: model.draft)
            ComposerView(peer: peer)
                // Painted, like the log: the composer is part of the chat's own
                // surface, and an unpainted one is a hole in the app's picture.
                .background(Color(nsColor: .windowBackgroundColor))
        }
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

    /// The messages, oldest first, with the two lines that go between them.
    private var log: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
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
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onChange(of: model.messages.count) { _, _ in
                if let last = model.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            // The log's own background, painted on purpose. A chat is the one
            // part of the window a person stares at, and the scroll view does not
            // give one that reads in both appearances here: without it the
            // messages sit on whatever the split view left showing, and the
            // secondary colour of a timestamp lands on a white panel in a dark
            // window and disappears (which is what the app's own picture caught).
            .background(Color(nsColor: .textBackgroundColor))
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
        VStack(spacing: 0) {
            if let contact, contact.status == .request {
                HStack(spacing: 8) {
                    Text("Not in your contacts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Accept") { Task { await model.acceptRequest(pub: peer) } }
                    Button("Block") { Task { await model.blockContact(pub: peer) } }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }
            if let contact, contact.status == .blocked {
                // A blocked chat still shows its messages; the composer is the
                // part that goes quiet (its box says why).
                HStack(spacing: 8) {
                    Text("Blocked.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Unblock") { Task { await model.unblockContact(pub: peer) } }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }
            if !model.online {
                Text("Waiting for connection")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .controlBackgroundColor))
            }
        }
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
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
    }
}

/// The day a message is from, between two days.
struct DaySeparator: View {
    let ts: Double

    var body: some View {
        Text(Date(timeIntervalSince1970: ts / 1000).formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
    }
}

/// Where the messages that were not looked at begin.
struct UnreadSeparator: View {
    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color.accentColor).frame(height: 1)
            Text("Unread messages")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
            Rectangle().fill(Color.accentColor).frame(height: 1)
        }
        .padding(.vertical, 6)
    }
}
