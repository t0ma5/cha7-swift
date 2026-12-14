// Forwarding a file to several chats: which chats can share one upload.
//
// The rule is the web client one (web/src/lib/forward.ts), and so are the
// tests (scripts/forward-test.ts): a forwarded file is uploaded once, to my
// own inbox, with the people of every chosen chat as its readers (like group
// media), instead of once per chat.
//
// Two things limit what one upload can carry:
//   - a file has at most Blob.maxReaders readers, and a chat is never split
//     (its one message names one file);
//   - nobody gets the same file in two chats: their app stores a file under
//     its id, and the server lets a file go once each reader has it, so the
//     second chat copy could be gone when they tap it.
//
// Chats that do not fit together go into another upload, in as few as needed.

import Foundation

/// The words the web client says after a forward (the web's `forwardGo`).
///
/// They are here because they are rules about what happened — how many went,
/// how many did not, and why — and a rule that says something to the person
/// is worth keeping in one place.
public enum ForwardWords {
    /// What went, and where.
    public static func done(sent: Int, skipped: Int, names: [String]) -> String {
        let what = sent == 1 ? "Forwarded" : "Forwarded \(sent) messages"
        let where_ = names.count == 1 ? names[0] : "\(names.count) chats"
        let left = skipped > 0 ? " \(skipped) skipped (deleted or not loaded on this device)." : ""
        return "\(what) to \(where_).\(left)"
    }

    /// Too many messages to forward at once (the web's `openForward`).
    public static func tooManyMessages(_ count: Int) -> String {
        "You can forward at most \(ForwardLimits.maxMessages) messages at once (\(count) selected). Unpick some first."
    }

    /// Why nothing went.
    public static func nothing(_ ms: [Message]) -> String {
        if ms.count > 1 {
            return "Nothing was forwarded: those messages are deleted, or their photo, video, audio or file is not loaded on this device."
        }
        guard let m = ms.first else { return "That message can't be forwarded." }
        if let media = m.media, !m.deleted {
            let what: String
            switch media.kind {
            case .file: what = "file"
            case .video: what = "video"
            default: what = "photo or audio"
            }
            return "Load the \(what) first, then forward it."
        }
        return "That message can't be forwarded."
    }
}

/// Where a file is uploaded, and who may read it there.
///
/// A file that lives in my own inbox (a group's file, or a file forwarded to
/// several chats) is shared: the server is told who may read it, and the
/// readers are the people of every chat it went to.
public struct BlobDestination: Sendable, Equatable {
    /// Whose inbox holds the chunks.
    public var to: String
    /// Who may download them. nil for a plain upload (the file goes to the
    /// recipient's own inbox and nobody else reads it); a list — empty is a
    /// list — for a shared upload (the file lives in my own inbox).
    public var readers: [String]?
    public init(to: String, readers: [String]?) {
        self.to = to
        self.readers = readers
    }
}

/// The two rules a forward needs, and nothing else: who reads a file in a
/// chat, and where a file goes.
///
/// They are here, and not in the app, because they are the rules the web
/// client has in `fileReaders` and in the middle of `payloadFor`, and
/// because a rule that decides where bytes go is a rule worth testing.
public enum ForwardRules {
    /// Who reads a file sent to this chat (the web's `fileReaders`).
    ///
    /// My notes: nobody — a note never leaves this device. A 1:1: the
    /// contact. A group I am in: its other members. A group I am out of:
    /// nobody, because it is read-only.
    public static func readers(peer: String, isNotes: Bool, group: GroupInfo?, me: String) -> [String] {
        if isNotes { return [] }
        if let group {
            return group.out != nil ? [] : Groups.otherMembers(group, me: me)
        }
        return [peer]
    }

    /// Where a file goes, and who reads it there.
    ///
    /// The inbox is decided by the file's own `at`, not by the kind of chat:
    /// a file that says it lives in my inbox is a shared file (a group's, or
    /// one forwarded to several chats), and it is uploaded once, to my own
    /// inbox, for everybody who is to read it.
    ///
    /// The readers are the ones the row names (`rd`: the union of the
    /// chats of a shared upload), or, when the row names none, the group's
    /// other members — or the contact, for a 1:1.
    public static func destination(peer: String, at: String?, myPub: String,
                                  readers: [String]?, group: GroupInfo?, me: String) -> BlobDestination {
        guard let at, at == myPub else {
            // A file that goes to the person it was sent to: it is theirs,
            // and nobody else reads it.
            return BlobDestination(to: peer, readers: nil)
        }
        let who = readers ?? (group.map { Groups.otherMembers($0, me: me) } ?? [peer])
        return BlobDestination(to: myPub, readers: who)
    }
}

/// A chat a file is forwarded to, and who reads the file there (1:1: the
/// contact; a group: its other members; my notes: nobody).
public struct ForwardTarget: Sendable, Equatable {
    public var pub: String
    public var readers: [String]
    public init(pub: String, readers: [String]) {
        self.pub = pub
        self.readers = readers
    }
}

/// One upload: the chats whose messages point at it, and everyone who may
/// download it.
public struct ForwardUpload: Sendable, Equatable {
    public var chats: [String]
    public var readers: [String]
    public init(chats: [String], readers: [String]) {
        self.chats = chats
        self.readers = readers
    }
}

/// The limits of one forward (the web MAX_FORWARD_CHATS and
/// MAX_FORWARD_MESSAGES).
public enum ForwardLimits {
    /// At most this many chats in one forward.
    public static let maxChats = 3
    /// At most this many messages in one forward.
    public static let maxMessages = 30
}

/// Sorts the chats into as few uploads as possible: within one upload no
/// reader twice, and at most `max` readers. A chat with nobody to read the
/// file (my notes, a group of one) or with more than `max` readers stands
/// alone. The order of the chats is kept, in and between uploads.
public enum ForwardPlanner {
    /// Above this many chats the plan is made greedily (first fit, largest
    /// first) instead of trying every split.
    public static let exactUpTo = 8

    public static func planUploads(_ targets: [ForwardTarget], max: Int = Blob.maxReaders) -> [ForwardUpload] {
        let sets = targets.map { unique($0.readers) }
        func alone(_ i: Int) -> Bool {
            sets[i].isEmpty || sets[i].count > max
        }
        func fits(_ bin: [Int], _ i: Int) -> Bool {
            if alone(i) { return false }
            for j in bin where alone(j) { return false }
            var have = Set<String>()
            for j in bin { have.formUnion(sets[j]) }
            if have.count + sets[i].count > max { return false }
            for r in sets[i] where have.contains(r) { return false }
            return true
        }
        var best: [[Int]]?
        if targets.count <= exactUpTo {
            // Every way to put chat i into one of the bins so far, or a new
            // one; a branch that cannot beat the best is dropped.
            var bins: [[Int]] = []
            func walk(_ i: Int) {
                if let found = best, bins.count >= found.count { return }
                if i == targets.count {
                    best = bins.map { $0 }
                    return
                }
                for index in bins.indices {
                    guard fits(bins[index], i) else { continue }
                    bins[index].append(i)
                    walk(i + 1)
                    bins[index].removeLast()
                }
                bins.append([i])
                walk(i + 1)
                bins.removeLast()
            }
            walk(0)
        } else {
            // Many chats: the first bin that fits takes the chat, and the
            // biggest chats go first.
            var bins: [[Int]] = []
            // The order, spelled out: the biggest chats first, and the
            // earlier one when two are the same size. (Written with an
            // `if` and two counts, because the one-liner with a ternary
            // was more than the compiler could type-check in time.)
            let counts: [Int] = sets.map { $0.count }
            let order: [Int] = (0..<targets.count).sorted { a, b in
                let ca = counts[a]
                let cb = counts[b]
                if ca != cb { return ca > cb }
                return a < b
            }
            for i in order {
                var placed = false
                for index in bins.indices {
                    guard fits(bins[index], i) else { continue }
                    bins[index].append(i)
                    placed = true
                    break
                }
                if !placed { bins.append([i]) }
            }
            best = bins
        }
        guard let bins = best else { return [] }
        let ordered = bins.map { $0.sorted() }.sorted { $0[0] < $1[0] }
        return ordered.map { bin in
            var readers: [String] = []
            for i in bin { readers += sets[i] }
            return ForwardUpload(chats: bin.map { targets[$0].pub }, readers: readers)
        }
    }

    /// The readers of a chat, once each, in the order they were given.
    private static func unique(_ readers: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for r in readers where seen.insert(r).inserted { out.append(r) }
        return out
    }
}
