// The chat list: the sidebar.
//
// The order is the store's (`chatList`: pinned first, then by what arrived
// last), the badge is the store's (`unreadTotal`), and the preview of each
// chat is the plain text the planner wrote — the same one the web client
// shows, marker for marker.

import SwiftUI
import Cha7Core

struct ChatListView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.openPeer) {
            if !model.chats.isEmpty {
                Section {
                    ForEach(model.chats) { chat in
                        ChatRow(chat: chat).tag(chat.pub)
                    }
                }
            }
            if !model.requests.isEmpty {
                // The chats waiting for an answer: they are not in the list
                // above (that is the web client's rule too), and they count
                // towards the badge.
                Section("Requests") {
                    ForEach(model.requests) { chat in
                        ChatRow(chat: chat).tag(chat.pub)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("cha7")
    }
}

/// One chat in the list: the name, the preview, when it was, and how many are
/// waiting.
struct ChatRow: View {
    let chat: Contact

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if chat.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(chat.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if chat.muted {
                        Image(systemName: "bell.slash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if chat.lastTs > 0 {
                        Text(ChatRow.when(chat.lastTs))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    Text(chat.lastOut ? "You: \(chat.lastText)" : chat.lastText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if chat.unread > 0 {
                        Text(chat.unread > 99 ? "99+" : String(chat.unread))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// When the chat was: the time today, the day this week, and the date
    /// before that — what macOS does, and what a chat list needs.
    static func when(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
