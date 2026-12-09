// The P2P chat with one contact: a second chat that runs straight between
// the two devices over a WebRTC data channel, with nothing in between.
// Mirrors web/src/lib/p2p.svelte.ts.
//
// The set up takes two sealed, signed envelopes over the normal send path
// (offer, answer; the whole SDP at once, no trickle ICE). The DTLS
// fingerprint is inside those envelopes, so the channel is authenticated end
// to end and needs no encryption layer of its own. STUN finds a direct path;
// where there is none, a TURN relay carries the (DTLS-encrypted) traffic.
// Nothing falls back to the cha7 server.
//
// Nothing here touches the disk: the session, its messages and its files live
// in memory and go when the chat ends.

import Foundation

/// Where the chat stands.
public enum P2pState: String, Sendable, Equatable {
    /// My offer is out, nobody joined yet.
    case calling
    /// Both sides are finding a path.
    case connecting
    /// The channel is open.
    case connected
}

/// Why the last P2P chat with someone ended (shown once in the normal chat,
/// never stored).
public enum P2pNote: String, Sendable, Equatable {
    /// It ended normally.
    case ended
    /// They said no.
    case declined
    /// Nobody joined.
    case noanswer
    /// It could not be set up.
    case failed
    /// It could not be sent.
    case nosend
    /// Only a relay was allowed and there was none.
    case norelay
    /// The nearby chat could not be set up.
    case nearfailed
}

/// The line the normal chat shows about the last P2P chat with a contact
/// (the web's own lines).
///
/// - Parameters:
///   - note: why it ended.
///   - name: the name of the contact, as the chat calls them.
public func p2pNoteLine(_ note: P2pNote, name: String) -> String {
    switch note {
    case .ended: return "P2P chat ended."
    case .declined: return "\(name) declined the P2P chat."
    case .noanswer: return "\(name) didn't join the P2P chat."
    case .failed: return "Couldn't connect the P2P chat. Try again, or keep using the normal chat."
    case .nosend: return "Couldn't start the P2P chat. Check your connection."
    case .norelay: return "Relay only is on, but the relay isn't available right now, so the P2P chat didn't start."
    case .nearfailed: return "Couldn't connect the nearby chat. Both devices must be on the same wifi or hotspot."
    }
}

/// The quote of a message, as a reply to it shows it.
public struct P2pQuote: Sendable, Equatable {
    /// The id of the message that is quoted.
    public var id: String
    /// I wrote the quoted message.
    public var out: Bool
    /// What it was: a text, or a file of that kind.
    public var kind: MessageKind
    /// The first words of it: the text, or the name of the file.
    public var snippet: String

    public init(id: String, out: Bool, kind: MessageKind, snippet: String) {
        self.id = id
        self.out = out
        self.kind = kind
        self.snippet = snippet
    }
}

/// Whether the id of a message is one of ours (the web's `MSG_ID_RE`):
/// base64url of exactly 22 characters and nothing else.
public func p2pValidId(_ id: String) -> Bool {
    FieldPattern.isMsgId(id)
}

/// The snippet of a message: the first words of the text, or the name of the
/// file (the web's `p2pQuote`).
///
/// A photo says "Photo" and a video says "Video": what it is, not the name
/// the file happens to have.
public func p2pSnippet(text: String, kind: MediaKind?, name: String?) -> String {
    let raw: String
    if let kind {
        switch kind {
        case .image: raw = "Photo"
        case .video: raw = "Video"
        default: raw = name ?? ""
        }
    } else {
        raw = text
    }
    return String(raw.prefix(Cha7Protocol.maxSnippetChars))
}
