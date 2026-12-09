// View once, the pure part (no storage, no network, no clock): what such a
// message row looks like in each state, and what is left of it afterwards.
//
// The port of the web client's `once.ts`. A view-once message is a text,
// photo, audio or file whose payload carries `once: true`. The receiving app
// keeps it closed ("Photo · view once"), shows it one time, and deletes the
// content from the device: the text from the row, the file from the media
// store. What stays is a row that says what it was and that it was opened.
// The sender's app does the same to its own copy once every copy has left.
//
// This is the app keeping a promise, not a lock: whoever sees a message can
// photograph the screen, and a modified app can keep what it was sent.

import Foundation

public enum Once {
    /// An unopened view-once message is deleted from the receiving device
    /// after this long (once.ts's `ONCE_TTL_MS`).
    public static let ttlMs: Double = 14 * 24 * 3600 * 1000

    /// What the chat list, a notification, a reply quote and an export say
    /// instead of the content.
    public static let preview = "View once message"

    /// Shown once, the first time the toggle is switched on.
    public static let hint = "View once: cha7 deletes it after one view. "
        + "It can't stop a screenshot or another camera."

    /// The word for what a message is. An audio file has a name ("Audio"); a
    /// recorded voice note has none ("Voice message"), and that is the whole
    /// difference between the two.
    public static func name(_ kind: OnceKind) -> String {
        switch kind {
        case .image: return "Photo"
        case .audio: return "Audio"
        case .voice: return "Voice message"
        case .video: return "Video"
        case .file: return "File"
        case .text: return "Message"
        }
    }

    /// The icon of a closed bubble (once.ts's `onceIcon`, as an SF Symbol).
    public static func icon(_ kind: OnceKind) -> String {
        switch kind {
        case .image: return "photo"
        case .audio: return "music.note"
        case .voice: return "mic"
        case .video: return "video"
        case .file: return "doc"
        case .text: return "eye"
        }
    }

    /// What kind of view-once message a payload (or a message about to be
    /// sent) is (once.ts's `onceKindOf`).
    public static func kind(of kind: MessageKind, fname: String?) -> OnceKind {
        switch kind {
        case .image: return .image
        case .file: return .file
        case .video: return .video
        case .audio: return (fname?.isEmpty == false) ? .audio : .voice
        case .text: return .text
        }
    }

    /// A received view-once message nobody opened in time.
    public static func expired(_ message: Message, now: Double) -> Bool {
        guard !message.out, message.once?.st == .closed else { return false }
        return now - message.ts > ttlMs
    }

    /// The state to show: a closed message past its time is expired, even
    /// before the sweep got to it (once.ts's `onceState`).
    public static func state(_ message: Message, now: Double) -> OnceStatus? {
        guard let once = message.once else { return nil }
        return expired(message, now: now) ? .expired : once.st
    }

    /// May this message be opened now? Only a received one, still closed, in
    /// time (once.ts's `canOpenOnce`).
    public static func canOpen(_ message: Message, now: Double) -> Bool {
        !message.deleted && !message.out && state(message, now: now) == .closed
    }

    /// How many of the members a view-once message of mine went to opened it
    /// (once.ts's `onceOpened`, once.ts:78).
    public struct OpenedCount: Sendable, Equatable {
        /// How many of them opened it.
        public var opened: Int
        /// How many it went to.
        public var of: Int

        public init(opened: Int, of: Int) {
            self.opened = opened
            self.of = of
        }
    }

    /// How many of the members a view-once message of mine went to opened it
    /// (once.ts's `onceOpened`, once.ts:78).
    ///
    /// The members are the row's `mem`: one entry per member the message went
    /// to, each with the stamp of the moment they opened it (`o`). Nobody
    /// opened it: zero, and the bubble says what it was and nothing more.
    public static func openedCount(_ mem: [String: MemberState]?) -> OpenedCount {
        let all = mem ?? [:]
        return OpenedCount(opened: all.values.filter { $0.o != nil }.count, of: all.count)
    }

    /// The words on a view-once bubble (once.ts's `onceLabel`).
    ///
    ///   mine, 1:1     "Photo · view once", then "Opened" once they opened it
    ///   mine, group   "Photo · view once", then "Photo · view once · Opened 2/4"
    ///   theirs        "Photo · view once" until opened here ("Opened"), or never in
    ///                 time ("Expired"), or "Photo · view once · not on this device"
    ///                 when the content never reached this device
    public static func label(_ message: Message, now: Double) -> String {
        guard let once = message.once else { return "" }
        let closed = "\(name(once.k)) · view once"
        if message.out {
            // In a group: how many of the members it went to opened it (the
            // web's `onceOpened`, once.ts:78). The words are the web's:
            // "Photo · view once · Opened 2/4".
            if let mem = message.mem {
                let count = openedCount(mem)
                return count.opened > 0
                    ? "\(closed) · Opened \(count.opened)/\(count.of)" : closed
            }
            // Mine says "Opened" the moment THEY opened it — their receipt
            // wrote the stamp — and theirs says it once it was opened HERE.
            return once.at == nil ? closed : "Opened"
        }
        switch state(message, now: now) {
        case .opened: return "Opened"
        case .expired: return "Expired"
        case .noOnce: return "\(name(once.k)) · view once · not on this device"
        case .out, .closed: return closed
        case nil: return closed
        }
    }

    /// Does this row still hold what the message said? A closed one, or mine
    /// before it has left (once.ts's `hasOnceContent`).
    public static func hasContent(_ message: Message) -> Bool {
        guard message.once != nil else { return false }
        guard let kind = message.kind, kind != .text else { return !message.text.isEmpty }
        return message.media != nil
    }

    /// The row without its content: no text, no file, no "edited". What stays
    /// is the once information — what it was, and that it was opened.
    ///
    /// The web's `onceScrub` (once.ts). The file the media names is the
    /// caller's to delete: this only says what the row is.
    public static func scrub(_ message: Message, to st: OnceStatus? = nil, at: Double? = nil) -> Message {
        var out = message
        out.text = ""
        out.media = nil
        out.edited = nil
        let kind = message.once?.k ?? kind(of: message.kind ?? .text, fname: message.media?.fname)
        let stt: OnceStatus = st ?? message.once?.st ?? .noOnce
        // The web's rule (once.ts): the stamp is kept when the state is
        // unchanged and no explicit stamp is passed; otherwise it is dropped.
        let keep = at ?? (stt == message.once?.st ? message.once?.at : nil)
        out.once = OnceInfo(st: stt, k: kind, at: keep)
        return out
    }
}
