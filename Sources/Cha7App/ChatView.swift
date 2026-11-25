// The open chat: the messages and the field to write in.
//
// The messages come from the store as a page (`listMessages`), oldest first,
// and the older page is fetched when the window is scrolled to the top.

import SwiftUI
import Cha7Core

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    let peer: String

    /// What to write.
    @State private var draft: String = ""
    /// The contact of this chat (for the title).
    private var contact: Contact? {
        model.chats.first { $0.pub == peer } ?? model.requests.first { $0.pub == peer }
    }

    /// Whether two messages are of the same day (the calendar's day, not the
    /// clock's: a message at 23:50 and one at 00:10 are of different days).
    static func sameDay(_ a: Double, _ b: Double) -> Bool {
        let calendar = Calendar.current
        return calendar.isDate(calendar.startOfDay(for: Date(timeIntervalSince1970: a / 1000)),
                              inSameDayAs: Date(timeIntervalSince1970: b / 1000))
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        // The older page, when the window is at the top.
                        Button("") {}
                            .labelStyle(.iconOnly)
                            .opacity(0)
                            .frame(height: 1)
                            .onAppear { model.loadOlder() }
                        if model.messages.isEmpty {
                            // The web client's words: the chat is empty, so
                            // the window says what to do about it.
                            Text(contact.map { "Say hi to \($0.displayName)." } ?? "No messages yet.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                        }
                        ForEach(Array(model.messages.enumerated()), id: \.element.id) { index, message in
                            // The day a message is from, between the days: the
                            // web client draws the same line.
                            if index > 0, !ChatView.sameDay(model.messages[index - 1].ts, message.ts) {
                                DaySeparator(ts: message.ts)
                            }
                            // And the line that says where the unread started.
                            if message.id == model.unreadFrom {
                                UnreadSeparator()
                            }
                            MessageBubble(message: message, mineName: model.myName,
                                          mediaFolder: model.mediaFolder)
                                .id(message.id)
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
            }
            Divider()
            Composer(text: $draft) {
                let text = draft
                draft = ""
                Task { await model.send(text) }
            }
        }
        .navigationTitle(contact?.displayName ?? peer)
        .navigationSubtitle(contact.map { $0.pub } ?? "")
        .onAppear { Task { await model.openChat(peer) } }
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

/// The field to write in.
struct Composer: View {
    @Binding var text: String
    let send: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Write a message", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(10)
    }
}
