//
//  AppModel+MessageActions.swift
//  cha7
//
//  What a message's menu does that the message itself cannot: answer a
//  member of a group in the chat with them alone ("Reply privately"), add
//  the contact of a card, and copy the coordinates of a place.
//
//  These are the web's `replyPrivately` (ChatView.svelte:1741), `addCard`
//  (:889) and `copyCoords` (:942), with the web's words and the web's
//  rules: nobody is added without a tap, and the coordinates that go to the
//  pasteboard are the ones the card shows.
//
//  The one of them that needs a state of its own is "Reply privately": the
//  quote of the message waits for the chat it belongs in (the web's
//  `chats.replyDraft`), because that chat is a different one and the chat
//  view clears the draft when it opens.
//

import AppKit
import SwiftUI
import Combine
import Cha7Core

/// The decisions of a message's menu, and the words of the card of a shared
/// contact: the parts that need no model, no window and no network, and are
/// therefore the parts that can be checked on their own.
enum MessageActions {
    /// Whether "Reply privately" belongs in the menu of this message (the
    /// web's entry, ChatView.svelte:3191): in a group, on the message of
    /// another member who is a contact of mine.
    ///
    /// Not in a 1:1 (there is nobody else there), not on a message of mine,
    /// and not on a line about the group itself.
    static func canReplyPrivately(message: Message, isGroup: Bool,
                                   isContact: (String) -> Bool) -> Bool {
        guard isGroup, !message.out, !message.deleted, message.sys == nil else { return false }
        // Who sent it: a message of a group says, a message of a 1:1 does not.
        guard let from = message.sender else { return false }
        return isContact(from)
    }

    /// The coordinates of a place as text (the web's `coordsText`): five
    /// decimals, a comma, a space, and nothing else.
    static func coordinatesText(_ place: Payload.LocInfo) -> String {
        String(format: "%.5f, %.5f", place.lat, place.lon)
    }

    /// What the card of a shared contact offers (the web's card,
    /// ChatView.svelte:3519).
    enum ContactAction: Equatable {
        /// My own card: the word "You".
        case you
        /// Someone I blocked: the word "Blocked".
        case blocked
        /// A contact of mine: the chat with them opens.
        case openChat
        /// A stranger: the contact can be added.
        case add
    }

    /// The action of the card of a shared contact, in the web's order: my own
    /// card first, then someone I blocked, then a contact of mine, and last
    /// the one who can be added.
    static func contactAction(pub: String, myPub: String, status: ContactStatus?) -> ContactAction {
        if pub == myPub { return .you }
        guard let status else { return .add }
        switch status {
        case .blocked: return .blocked
        case .accepted: return .openChat
        case .request: return .add
        }
    }
}

/// A reply waiting for the chat it belongs in (the web's `replyDraft`).
///
/// The web leaves the quote in `chats.replyDraft` and the chat view takes it
/// when it opens (ChatView.svelte:606). Here the chat view clears the draft
/// when it appears (ChatView.swift's `onAppear`), so the quote waits here
/// and the reply bar of the new chat puts it in the draft once that chat is
/// on screen.
@MainActor
final class PrivateReply {
    /// The one of them: one chat window is open at a time.
    static let shared = PrivateReply()

    /// The chat the quote belongs to.
    private(set) var peer: String?
    /// The quote that is waiting.
    private(set) var quote: Quote?
    /// Whether the quote is already in the draft.
    private var placed = false
    /// The watch on the draft: the quote is left behind when it is used.
    private var watch: AnyCancellable?

    /// Arms the quote for the chat that is about to open.
    func arm(peer: String, quote: Quote) {
        self.peer = peer
        self.quote = quote
        self.placed = false
        if watch == nil {
            watch = ComposerDraft.shared.$reply.sink { [weak self] reply in
                self?.draftChanged(reply)
            }
        }
    }

    /// Puts the waiting quote in the draft, if it still belongs to the chat
    /// that is on screen.
    ///
    /// The reply bar of the chat calls this when the chat appears: the chat
    /// view has cleared the draft by then, and the quote is what the box is
    /// going to answer.
    func place(in peer: String?) {
        guard let peer, self.peer == peer, !placed, let quote else { return }
        placed = true
        ComposerDraft.shared.beginReply(quote)
    }

    /// What the draft did: the quote is left behind when it is used, and
    /// another quote takes its place.
    private func draftChanged(_ reply: Quote?) {
        guard let quote else { return }
        guard let reply else {
            // The draft was cleared: the quote went out, or it was
            // cancelled. The clear of the chat that was opening is not this
            // one: the quote is not in the draft yet then.
            if placed { forget() }
            return
        }
        if reply.id != quote.id { forget() }
    }

    /// The waiting quote is not wanted any more.
    private func forget() {
        peer = nil
        quote = nil
        placed = false
    }
}

@MainActor
extension AppModel {
    /// "Reply privately" on the message of another member of a group: opens
    /// the chat with that member alone, with that message quoted in the box.
    ///
    /// The web does it in two steps (`replyPrivately`, ChatView.svelte:1741):
    /// the quote is left waiting for the chat it belongs in, and then the chat
    /// opens. Here the quote waits in `PrivateReply`, and the chat view
    /// takes it when it opens.
    func replyPrivately(to message: Message) {
        guard let from = message.sender else { return }
        PrivateReply.shared.arm(peer: from, quote: quote(of: message))
        openPeer = from
    }

    /// The contact of a card, added (the web's `addCard`).
    ///
    /// Nobody is added without this tap: the card only offers it. The card
    /// itself turns into the chat that opens, because the contact is one of
    /// mine now.
    func addSharedContact(pub: String, name: String) async {
        do {
            _ = try await addContact(pub: pub, name: name)
        } catch {
            errorText = "Could not add the contact."
        }
    }

    /// The coordinates of a place, on the pasteboard (the web's `copyCoords`).
    ///
    /// The text is the one the card shows, so what goes to the pasteboard is
    /// what the person saw.
    @discardableResult
    func copyCoordinates(_ place: Payload.LocInfo) -> String {
        let text = MessageActions.coordinatesText(place)
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        return text
    }

    /// The chat with someone, opened (the web's `onOpenChat`).
    func openChat(with pub: String) {
        openPeer = pub
    }

    /// Whether this key is a contact of mine: accepted, and not a group (the
    /// web's `isContact`).
    func isContact(_ pub: String) -> Bool {
        chats.contains { $0.pub == pub && $0.group == nil && $0.status == .accepted }
    }

    /// The contact this device knows for a key (the web's `contactOf`).
    func contactRecord(_ pub: String) -> Contact? {
        chats.first { $0.pub == pub && $0.group == nil }
            ?? requests.first { $0.pub == pub && $0.group == nil }
    }

    /// The name on a card: the one I know the person by, or the one that came
    /// with the card (the web's `cardName`).
    func cardName(_ card: Payload.CardInfo) -> String {
        if card.pub == myPub { return myName }
        if let known = contactRecord(card.pub), known.status != .request {
            return known.displayName
        }
        if !card.name.isEmpty { return card.name }
        // Nobody I know and nobody who said a name: the shortest thing that
        // still tells two keys apart.
        let head = String(card.pub.prefix(6))
        let tail = String(card.pub.suffix(4))
        return head + "…" + tail
    }
}
