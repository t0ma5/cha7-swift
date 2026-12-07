// Jumping to a day of the chat (the web's Calendar tool).
//
// The calendar button of the header opens a date picker; a day picks the
// messages around it, and the log goes there. A day that is not in the
// loaded window is loaded first: the web's `jumpToDay`.
//
import Foundation
import Cha7Core

@MainActor
extension AppModel {
    /// The first message of a chat on or after a moment (the web's
    /// `firstMessageFrom`).
    ///
    /// The row the log has to bring on screen, and the rows around it, so
    /// the day that is picked is a day with something in it.
    func firstMessageFrom(peer: String, start: Double) -> Message? {
        guard let store else { return nil }
        let cursor = ChatCursor(ts: start, id: "")
        let page = (try? store.listMessagesNewerThan(peer: peer, cursor: cursor, limit: 1)) ?? []
        return page.first
    }

    /// Goes to a day of the chat (the web's `jumpToDay`).
    ///
    /// The rows around the day are loaded when they are not on screen yet,
    /// and the log is told to scroll to the first of them.
    func jumpToDay(_ day: Date) {
        guard let peer = openPeer, let store else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day).timeIntervalSince1970 * 1000
        let end = start + 86_400_000
        // The first message of that day (or the next one after it),
        // straight from the database.
        guard let target = firstMessageFrom(peer: peer, start: start) else {
            errorText = "There are no messages on that day."
            return
        }
        // The rows around it are loaded when they are not on screen yet.
        if !messages.contains(where: { $0.id == target.id }) {
            let page = (try? store.listMessagesNewerThan(peer: peer,
                cursor: ChatCursor(ts: start, id: ""), limit: 200)) ?? []
            if !page.isEmpty {
                messages = page
            }
        }
        // A message after the day asked for: the last one of that day is
        // nearer to what the person asked for.
        let inDay = messages.filter { $0.ts >= start && $0.ts < end }
        scroll(to: inDay.last?.id ?? target.id)
    }
}