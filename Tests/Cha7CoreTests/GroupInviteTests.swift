// An invitation to a group: someone adds me (or adds me back) and the app
// asks before I am in it.
//
// The web's side is `gstate`, `gstateOut`, `invite` and `uninvite` in
// `web/src/lib/batch.ts`, `acceptInvite` and `earlyJoin` in
// `web/src/lib/groups.ts`, and `ignoreInvite` in `web/src/lib/chats.svelte.ts`.

import XCTest
@testable import Cha7Core

final class GroupInviteTests: XCTestCase {
    /// One person's account: a seed, the key it makes, and the power to sign.
    private struct Person {
        let identity: Identity
        var pub: String { identity.publicKeyB64 }

        init(_ byte: UInt8) throws {
            self.identity = try Identity(seed: Data(repeating: byte, count: 32))
        }

        /// A state of this person's group, signed by them.
        func sign(name: String, members: [String], owner: String, ver: Int) -> GroupState {
            GroupFlow.sign(GroupState(id: "AAAAAAAAAAAAAAAAAAAAAA", name: name,
                                      members: members, owner: owner, ver: ver, sig: ""),
                            by: identity)
        }
    }

    private let ann = try! Person(0xA1)   // the owner, and my contact
    private let beto = try! Person(0xB2)  // me
    private let cara = try! Person(0xC3)  // another member
    private let xena = try! Person(0xE4)  // a stranger

    private let gid = "AAAAAAAAAAAAAAAAAAAAAA"
    private let now: Double = 1_700_000_000_000

    private func ctx(active: String? = nil, hidden: Bool = false) -> BatchCtx {
        BatchCtx(me: beto.pub, now: now, active: active, hidden: hidden, autoOk: { _ in false })
    }

    /// The state of the group, signed by its owner.
    private func state(ver: Int = 1, name: String = "Trip",
                       members: [String]? = nil) -> GroupState {
        ann.sign(name: name, members: members ?? [ann.pub, beto.pub, cara.pub],
                 owner: ann.pub, ver: ver)
    }

    /// The state's frame, as it arrives.
    private func stateFrame(_ s: GroupState, from: String? = nil) -> Incoming {
        Incoming(id: "s\(s.ver)", from: from ?? ann.pub, ts: now - 1000, at: now - 999,
                 payload: .groupState(.init(state: s)))
    }

    /// A "yes" to being added, as it arrives.
    private func joinFrame(from: String) -> Incoming {
        Incoming(id: "j1", from: from, ts: now - 1000, at: now - 999,
                 payload: .groupJoin(.init(g: gid, ver: 2)))
    }

    // ---------- the invitation ----------

    /// A group that already existed (not its first version) is an
    /// invitation, not a membership: nobody is told until I say yes.
    func testAGroupThatAlreadyExistsIsAnInvitation() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        await store.store([stateFrame(state(ver: 2))], ctx: ctx())

        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertEqual(chat.group?.out, "invited", "I was never in it")
        XCTAssertEqual(chat.group?.invite?.state.ver, 2)
        XCTAssertEqual(chat.group?.invite?.by, ann.pub)
        // Nothing of the group arrived: no line about the group, no message.
        let rows = try store.listMessages(peer: gid)
        XCTAssertTrue(rows.isEmpty, "no line, no message")
    }

    /// A group made with me in it is joined at once: that is the one I asked
    /// for.
    func testAGroupMadeWithMeIsJoinedAtOnce() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        await store.store([stateFrame(state(ver: 1))], ctx: ctx())

        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertNil(chat.group?.out, "I am in it")
        XCTAssertNil(chat.group?.invite, "and nobody asks me")
        XCTAssertEqual(chat.group?.members, [ann.pub, beto.pub, cara.pub])
    }

    /// Into a group only by someone I accepted as a contact: otherwise
    /// anyone who knows my key could put me in a group and write to me around
    /// the message-request limits.
    func testAStrangerCannotAddMe() async throws {
        let store = try Store(path: ":memory:")
        await store.store([stateFrame(state(ver: 2), from: xena.pub)], ctx: ctx())
        XCTAssertNil(try store.contact(pub: gid))
    }

    /// A later version of the group asks again: the newest invitation
    /// replaces the older one.
    func testALaterVersionAsksAgain() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        await store.store([stateFrame(state(ver: 2))], ctx: ctx())
        XCTAssertEqual(try store.contact(pub: gid)?.group?.invite?.state.ver, 2)

        await store.store([stateFrame(state(ver: 3, name: "Viaje"))], ctx: ctx())
        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertEqual(chat.group?.invite?.state.ver, 3)
        XCTAssertEqual(chat.group?.invite?.state.name, "Viaje")
    }

    /// A state that no longer has me takes the invitation back: a row that
    /// was nothing but the invitation goes with it.
    func testTheInvitationTakenBack() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        await store.store([stateFrame(state(ver: 2))], ctx: ctx())
        XCTAssertNotNil(try store.contact(pub: gid))

        // A newer state without me: the invitation is gone.
        let without = ann.sign(name: "Trip", members: [ann.pub, cara.pub], owner: ann.pub, ver: 3)
        await store.store([stateFrame(without)], ctx: ctx())
        XCTAssertNil(try store.contact(pub: gid), "the row was only the invitation")
    }

    // ---------- the yes ----------

    /// The invitation is taken: I am in the group and the chat says so.
    func testTheInvitationAccepted() throws {
        let inv = GroupInvite(state: state(ver: 2), by: ann.pub, at: now)
        var group = GroupInfo(id: gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub],
                              owner: ann.pub, ver: 1, sig: "s")
        group.out = "invited"
        group.invite = inv
        let chat = GroupChat(contact: Contact(pub: gid, name: "Trip", status: .accepted, added: now),
                             group: group)

        let done = try XCTUnwrap(GroupFlow.acceptInvite(chat, me: beto.pub, now: now))
        XCTAssertNil(done.chat.contact.group?.out, "I am in it")
        XCTAssertNil(done.chat.contact.group?.invite, "the invitation is taken")
        XCTAssertEqual(done.chat.contact.group?.members, [ann.pub, beto.pub, cara.pub])
        // The chat says "You joined".
        XCTAssertTrue(done.lines.contains(.join(who: beto.pub)))
    }

    /// Nothing to accept: no invitation, or one that does not have me.
    func testThereIsNothingToAccept() throws {
        let group = GroupInfo(id: gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub],
                              owner: ann.pub, ver: 1, sig: "s")
        let chat = GroupChat(contact: Contact(pub: gid, name: "Trip", status: .accepted, added: now),
                             group: group)
        XCTAssertNil(GroupFlow.acceptInvite(chat, me: beto.pub, now: now))
    }

    /// Another device of mine tapped Join: the invitation this device holds
    /// is accepted here too.
    func testTheYesOfMyOwnKey() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        await store.store([stateFrame(state(ver: 2))], ctx: ctx())
        XCTAssertEqual(try store.contact(pub: gid)?.group?.out, "invited")

        await store.store([joinFrame(from: beto.pub)], ctx: ctx())
        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertNil(chat.group?.out, "I am in it")
        XCTAssertNil(chat.group?.invite, "and nobody asks me again")
    }

    /// A member who was waiting says yes: they are in, and the chat says
    /// "X joined".
    func testAMemberWhoWasWaitingSaysYes() async throws {
        let store = try Store(path: ":memory:")
        var group = GroupInfo(id: gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub],
                              owner: ann.pub, ver: 2, sig: "s")
        group.pending = [cara.pub]
        var c = Contact(pub: gid, name: "Trip", status: .accepted, added: now)
        c.group = group
        try store.save(c)

        await store.store([joinFrame(from: cara.pub)], ctx: ctx())
        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertNil(chat.group?.pending, "they are in")
        // The chat says so.
        let rows = try store.listMessages(peer: gid)
        XCTAssertEqual(rows.first { $0.sys == .join(who: cara.pub) }?.sys, .join(who: cara.pub))
    }

    /// A "yes" from someone the list does not name yet: remembered, so the
    /// state that adds them finds it.
    func testTheYesOfSomeoneTheListDoesNotName() async throws {
        let store = try Store(path: ":memory:")
        var group = GroupInfo(id: gid, name: "Trip", members: [ann.pub, beto.pub],
                              owner: ann.pub, ver: 1, sig: "s")
        var c = Contact(pub: gid, name: "Trip", status: .accepted, added: now)
        c.group = group
        try store.save(c)

        await store.store([joinFrame(from: xena.pub)], ctx: ctx())
        XCTAssertEqual(try store.contact(pub: gid)?.group?.early, [xena.pub])
    }

    // ---------- lo que el planificador avisa ----------

    /// Los miembros del grupo han cambiado: mi inbox tiene que saber quien
    /// esta en el, para que sus mensajes no se tombolen como los de un
    /// desconocido (the web's `members`).
    func testTheMembersAreTold() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        let answer = await store.store([stateFrame(state(ver: 1))], ctx: ctx())
        let told = answer.effects.compactMap { effect -> [String]? in
            if case .members(let pubs) = effect { return pubs }
            return nil
        }
        // Sin yo: los demas son los que mi inbox tiene que conocer.
        XCTAssertEqual(told.first, [ann.pub, cara.pub].sorted())
    }

    /// El aviso de la invitacion: la app esta en segundo plano, y un pop-up
    /// dice quien me anadio y pregunta.
    func testTheInvitationSaysSo() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        let answer = await store.store([stateFrame(state(ver: 2))], ctx: ctx(hidden: true))
        let notes = answer.effects.compactMap { effect -> String? in
            if case .notify(let title, let body, _) = effect { return title + ": " + body }
            return nil
        }
        XCTAssertEqual(notes.first, "Trip: Ann added you. Join?")
        // Con la app delante no hay pop-up: la invitacion se ve en la barra.
        let front = await store.store([stateFrame(state(ver: 3))], ctx: ctx(hidden: false))
        let none = front.effects.filter { if case .notify = $0 { return true } else { return false } }
        XCTAssertTrue(none.isEmpty)
    }

    /// El temporizador del grupo no es parte del estado firmado: el dueno le
    /// dice a quien entra (the web's `gtimer`).
    func testTheTimerOfTheGroupIsTold() async throws {
        let store = try Store(path: ":memory:")
        // Un grupo mio, con temporizador, y un miembro esperando.
        var group = GroupInfo(id: gid, name: "Trip", members: [beto.pub, cara.pub],
                              owner: beto.pub, ver: 2, sig: "s")
        group.pending = [cara.pub]
        var c = Contact(pub: gid, name: "Trip", status: .accepted, added: now)
        c.group = group
        try store.save(c)
        try store.setChatState(gid, [("ttl", .number(3600)), ("ttlAt", .number(now))])

        let answer = await store.store([joinFrame(from: cara.pub)], ctx: ctx())
        let timers = answer.effects.compactMap { effect -> (String, String)? in
            if case .groupTimer(let g, let who) = effect { return (g, who) }
            return nil
        }
        XCTAssertEqual(timers.first?.0, gid)
        XCTAssertEqual(timers.first?.1, cara.pub)
    }

    /// El temporizador de un grupo que no es mio: no se avisa a nadie (el
    /// dueno es el que lo cuenta).
    func testTheTimerOfAnotherGroupIsNotTold() async throws {
        let store = try Store(path: ":memory:")
        var group = GroupInfo(id: gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub],
                              owner: ann.pub, ver: 2, sig: "s")
        group.pending = [cara.pub]
        var c = Contact(pub: gid, name: "Trip", status: .accepted, added: now)
        c.group = group
        try store.save(c)
        try store.setChatState(gid, [("ttl", .number(3600)), ("ttlAt", .number(now))])

        let answer = await store.store([joinFrame(from: cara.pub)], ctx: ctx())
        let timers = answer.effects.filter { if case .groupTimer = $0 { return true } else { return false } }
        XCTAssertTrue(timers.isEmpty)
    }

    /// Alguien que ya dijo que se iba no vuelve con un "si".
    func testTheYesOfSomeoneWhoLeft() async throws {
        let store = try Store(path: ":memory:")
        var group = GroupInfo(id: gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub],
                              owner: ann.pub, ver: 2, sig: "s")
        group.pending = [cara.pub]
        group.gone = [cara.pub]
        var c = Contact(pub: gid, name: "Trip", status: .accepted, added: now)
        c.group = group
        try store.save(c)

        await store.store([joinFrame(from: cara.pub)], ctx: ctx())
        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertEqual(chat.group?.pending, [cara.pub], "siguen esperando a su si")
        XCTAssertTrue(try store.listMessages(peer: gid).isEmpty, "y el chat no dice nada")
    }
}
