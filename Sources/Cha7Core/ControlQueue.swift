// The controls that wait to go out: a reaction, an edit, a delete.
//
// The web client keeps them in its outbox beside the messages
// (`web/src/lib/outbox.ts`, the `ctrl` entries): each control has its own
// key (`ctrl:<id>`) and its own envelope, and `replacesQueued` decides when
// a new control makes an older one, still waiting, pointless. A reaction
// replaces a reaction about the same message that is still waiting (tapping
// through the row offline, or on and off again), so one reaction goes out,
// with the last choice.
//
// This is that rule, and the message a control speaks about. The queue
// itself is the app's (`AppModel+ControlQueue`): over there the rows of the
// messages are the queue (`AppModel+Outbox`), and a control has no row of
// its own.

import Foundation

/// The rule the queue of controls follows.
public enum ControlQueue {
    /// Does a newly queued control make an older one, still waiting for the
    /// same inbox, pointless?
    ///
    /// The same kind about the same message: a reaction replaces a reaction,
    /// an edit replaces an edit (the newer text is the one that counts), and
    /// a delete replaces a delete. Two different kinds never replace each
    /// other — an edit and a delete are two different sentences about the
    /// same message, and both of them have to go.
    ///
    /// The group counts too: in a group the same message has a copy per
    /// member, and a control about one member's copy is not about another's.
    public static func replacesQueued(_ newer: Payload, _ older: Payload) -> Bool {
        switch (newer, older) {
        case let (.react(a), .react(b)):
            return a.id == b.id && a.g == b.g
        case let (.edit(a), .edit(b)):
            return a.id == b.id && a.g == b.g
        case let (.delete(a), .delete(b)):
            return a.id == b.id && a.g == b.g
        default:
            return false
        }
    }

    /// The message a control speaks about, when it speaks about one: the
    /// reaction, the edit and the delete name the message they are about.
    ///
    /// A control with no message (a timer, a pin) is about the chat itself,
    /// and it waits for nothing.
    public static func target(of payload: Payload) -> String? {
        switch payload {
        case let .react(p): return p.id
        case let .edit(p): return p.id
        case let .delete(p): return p.id
        default: return nil
        }
    }
}
