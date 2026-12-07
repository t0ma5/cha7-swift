// The swipe of a bubble.
//
// The web client offers reply, edit and delete with a horizontal drag on a
// bubble (web/src/lib/swipe.ts): the drag is horizontal or it is not a drag
// at all, the bubble travels as far as the action needs and no more, and the
// action is only done when the bubble has gone far enough.
//
// This is that file, rule for rule: the same slop, the same distances, the
// same decision table. What is left out is the browser's part (the letter
// under the pointer, the selection): that is the DOM's, and here the text of
// a bubble is selected by the system, as it is in the web.
//
// The words are in English because the port follows the web's file, whose
// comments are in English: the two are read side by side.

import Foundation

/// The swipe of a message bubble, as the web client does it.
public enum Swipe {
    /// Movement below this is a tap, not a drag. Same slop on both axes.
    public static let slop: Double = 8
    /// Distance a bubble must travel before its action is armed.
    public static let trigger: Double = 56
    /// Deleting is destructive and local-only (no undo of the file), so it
    /// needs a longer pull.
    public static let deleteTrigger: Double = 104

    /// What a drag can do.
    public enum Action: String, Sendable, CaseIterable {
        case edit
        case delete
        case reply
    }

    /// What the bubble is allowed to do, derived from the message and the
    /// contact.
    public struct Allowed: Sendable, Equatable, Codable {
        /// The message is mine.
        public var out: Bool
        /// The message is gone.
        public var deleted: Bool
        /// I may rewrite it.
        public var canEdit: Bool
        /// I may answer it.
        public var canReply: Bool

        public init(out: Bool, deleted: Bool, canEdit: Bool, canReply: Bool) {
            self.out = out
            self.deleted = deleted
            self.canEdit = canEdit
            self.canReply = canReply
        }
    }

    /// The axis of the drag: 0 still undecided, 1 horizontal (we handle it),
    /// -1 vertical (the gesture goes back to the log). A clear diagonal is
    /// enough to lock.
    public static func axis(dx: Double, dy: Double) -> Int {
        let ax = abs(dx)
        let ay = abs(dy)
        if ax < slop && ay < slop { return 0 }
        return ax > ay ? 1 : -1
    }

    /// The action a drag of `dx` would perform right now, or nil when that
    /// direction does nothing (swipe left on a received message, swipe right
    /// when editing is not allowed).
    public static func action(dx: Double, ctx: Allowed) -> Action? {
        if ctx.deleted { return nil }
        if dx > 0 {
            if ctx.out { return ctx.canEdit ? .edit : nil }
            return ctx.canReply ? .reply : nil
        }
        if dx < 0 { return ctx.out ? .delete : nil }
        return nil
    }

    /// The distance that commits the action.
    public static func threshold(_ action: Action) -> Double {
        action == .delete ? deleteTrigger : trigger
    }

    /// True while the bubble has travelled far enough to commit the action
    /// on release.
    public static func armed(dx: Double, action: Action?) -> Bool {
        guard let action else { return false }
        return abs(dx) >= threshold(action)
    }

    /// Caps the travel so the bubble cannot be dragged off the row.
    public static func clamp(dx: Double, action: Action) -> Double {
        let limit = threshold(action) + 32
        return (dx < 0 ? -1 : 1) * min(abs(dx), limit)
    }

    /// What a double-click needs to know of the message: is it gone (deleted,
    /// a system line), can I write in this chat.
    public struct DblAllowed: Sendable, Equatable, Codable {
        public var deleted: Bool
        public var canReply: Bool

        public init(deleted: Bool, canReply: Bool) {
            self.deleted = deleted
            self.canReply = canReply
        }
    }

    /// Does a double-click start a reply? `pointer`: the kind of pointer that
    /// pressed the bubble last. `onText`: the click was on a letter (the
    /// system selects the word; no reply).
    public static func dblReply(pointer: String, selecting: Bool,
                                allowed: DblAllowed, onText: Bool = false) -> Bool {
        pointer == "mouse" && !selecting && !onText && !allowed.deleted && allowed.canReply
    }
}
