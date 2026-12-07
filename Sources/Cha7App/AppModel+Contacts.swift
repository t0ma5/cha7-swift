// Adding a contact.
//
// It is the other end of the contact link: someone shares their link, the
// other side pastes it, and the contact appears. The web client does it in
// `chats.svelte.ts`'s `add`, and the steps are the same here:
//
//   * the key is canonicalised (base64url has more than one spelling for the
//     same bytes, and only one of them names an inbox),
//   * my own key is refused ("that's your own link"),
//   * the contact is written as accepted, with the name from the link if the
//     contact has none,
//   * the server is told (the `contact` frame),
//   * and my other devices are told (a `sync`), so the contact is the same on
//     all of them.

import Foundation
import Cha7Core

extension AppModel {
    /// The contact of a pasted link, added.
    ///
    /// Returns the key of the contact that was added, or throws with the
    /// words the web client uses.
    func addContact(pub raw: String, name: String) async throws -> String {
        guard let pub = Base64URL.canonical(raw, bytes: 32) else {
            throw ContactError.notAKey
        }
        if pub == myPub {
            throw ContactError.ownLink
        }
        guard let store else { throw ContactError.noStore }
        let existing = try store.contact(pub: pub)
        var c = existing ?? Contact(pub: pub, name: Names.cleanName(name), status: .accepted,
                                    added: Date().millisSinceEpoch)
        c.status = .accepted
        if c.name.isEmpty { c.name = Names.cleanName(name) }
        try store.save(c)
        // The server: so the other side learns that I accept them.
        await driver?.send(.contact(pub: pub, state: .accepted))
        // And my other devices, so the contact is the same on all of them.
        await syncContact(c)
        reload()
        // A chat that begins on this device starts with the default timer (the
        // web's `startTimer`).
        await startTimer(peer: pub)
        return pub
    }

    /// My other devices are told about a contact (the web client's
    /// `syncContact`): a contact that is not waiting for an answer.
    func syncContact(_ c: Contact) async {
        guard c.status != .request else { return }
        let payload = Payload.sync(.contact(peer: c.pub, status: c.status == .blocked ? .blocked : .accepted,
                                             name: c.name, alias: c.alias))
        let id = Base64URL.encode(cha7RandomBytes(16))
        // To myself: the sync goes to my own inbox, like every other sync.
        _ = await driver?.send(to: myPub, id: id, ts: DeviceClock.now(), payload: payload)
    }
}

/// What can go wrong when a contact is added.
enum ContactError: Error, Equatable {
    case notAKey
    case ownLink
    case noStore
}
