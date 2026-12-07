// The group chats: what a group is, who is in it, the names its members are
// drawn with, how a group is made, and how it is changed.
//
// The rules are in the core (`Cha7Core/Groups.swift` for the members, the
// tallies and the lines; `Cha7Core/GroupFlow.swift` for the state, the
// mentions and the rule that says when a group can be made). This file is the
// part that is a Mac: the group of the chat that is open, the names the chat
// draws, and the group that is made and changed from here.

import SwiftUI
import Cha7Core

/// Why a group could not be made or changed (the web's own words).
enum GroupCreateError: Error, Equatable {
    /// The group has no name.
    case noName
    /// Fewer people than a group needs.
    case tooFew
    /// More people than the admin allows here.
    case tooMany(Int)
    /// Someone who is not a contact of mine.
    case notContacts
    /// The app is not ready yet (no account, no key).
    case notReady
    /// I am not the owner of this group.
    case notOwner
    /// The owner cannot be removed: they have to leave.
    case ownerCannotBeRemoved
    /// The member to pick is not one of the group's.
    case pickMember
    /// The owner has to hand the group over before leaving it.
    case ownerMustHandOver

    /// What it says, in the web's words.
    var message: String {
        switch self {
        case .noName: return "Give the group a name."
        case .tooFew: return "A group needs at least 3 people: you and two contacts."
        case .tooMany(let max): return "A group can have at most \(max) people here."
        case .notContacts: return "Only your contacts can be added to a group."
        case .notReady: return "The app is not ready yet."
        case .notOwner: return "Only the owner can change the group."
        case .ownerCannotBeRemoved: return "To go yourself, leave the group."
        case .pickMember: return "Pick another member of the group."
        case .ownerMustHandOver: return "You own this group. Make another member the owner first, then leave."
        }
    }
}

@MainActor
extension AppModel {
    /// The people a group can be made of: my contacts, the accepted ones, by
    /// name (the web's `chats.people`).
    var people: [Contact] {
        chats
            .filter { $0.group == nil && $0.status == .accepted && $0.pub != myPub }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// A member's name: mine for them if they are a contact, else the name
    /// they gave themselves, else a short key (the web's `memberName`).
    func memberName(_ pub: String, in group: GroupInfo?) -> String {
        // My own name is mine (the web's `memberName` says so too).
        if pub == myPub, !myName.isEmpty { return myName }
        let contact = chats.first { $0.pub == pub } ?? requests.first { $0.pub == pub }
        return Groups.memberName(pub: pub, alias: contact?.alias, name: contact?.name, group: group)
    }

    /// The members of a group's chat, as the composer and the header show
    /// them: the ones who are in it now, with their names.
    func members(of peer: String) -> [(pub: String, name: String)] {
        guard let group = groupInfo(of: peer) else { return [] }
        return Groups.activeMembers(group).map { ($0, memberName($0, in: group)) }
    }

    /// The colour of a member's name: one per member, the same wherever their
    /// name shows (the web's `memberColour`).
    func memberColour(_ pub: String) -> Color {
        Cha7Palette.member(Groups.memberColour(pub))
    }

    /// The members a text names with @, when the chat is a group: the members
    /// whose "@Name" is in the words (the web's `mentionsIn`).
    ///
    /// Empty for a 1:1 chat: there are no members to name there.
    func mentions(in text: String, of peer: String) -> [String] {
        let members = members(of: peer).map { MentionCandidate(pub: $0.pub, name: $0.name) }
        return GroupFlow.mentionsIn(text, members: members)
    }

    // MARK: - Making a group

    /// Creates a group with these contacts, and returns its id.
    ///
    /// The web's `createGroup` (chats.svelte.ts:2195), in its order: the
    /// name is cleaned, only my contacts can be picked, the group needs three
    /// people and no more than the admin's "max group size", the state is
    /// signed by me, the chat appears here with the line "You created the
    /// group", every member is told, and the group starts with my default
    /// timer.
    func createGroup(name: String, picks: [String]) async throws -> String {
        guard let store, let identity, !myPub.isEmpty else { throw GroupCreateError.notReady }
        let clean = Names.cleanName(name)
        guard !clean.isEmpty else { throw GroupCreateError.noName }
        // Only my contacts can be picked (the web's `pickable`).
        let mine = Set(people.map { $0.pub })
        for pub in picks where !mine.contains(pub) { throw GroupCreateError.notContacts }
        var members = [myPub]
        for pub in picks where !members.contains(pub) { members.append(pub) }
        guard members.count >= Cha7Protocol.minGroupCreate else { throw GroupCreateError.tooFew }
        guard members.count <= maxGroup else { throw GroupCreateError.tooMany(maxGroup) }

        // The state, signed by me: I am its owner and the first member.
        let id = GroupFlow.newGroupId()
        let state = GroupFlow.newGroup(id: id, name: clean, members: members,
                                       owner: myPub, identity: identity)
        let names = groupNames(for: members)
        // The chat appears here, with the line about the group itself.
        let update = GroupFlow.applyState(nil, next: state, me: myPub, now: DeviceClock.now(),
                                          out: false, names: names)
        try? store.save(update.chat.contact)
        for (i, line) in update.lines.enumerated() {
            let row = GroupFlow.sysRow(gid: id, ver: state.ver, tag: String(i), line: line,
                                       ts: DeviceClock.now())
            try? store.save(row)
        }
        // And every member is told (the web's `publishState`): the state
        // travels to each of them, sealed for them alone.
        let payload = Payload.groupState(.init(state: state, names: names))
        for member in members where member != myPub {
            await queueGroupPayload(to: member, payload: payload)
        }
        // My own inbox, for my other devices (the web's `this.multi`).
        await queueGroupPayload(to: myPub, payload: payload)
        await flushGroupPayloads()
        // The chat is in the list now: the timer of a group is told to the
        // members, and the group has to be there to be asked for them.
        reload()
        // A group I made starts with my default timer (the web's
        // `startTimer(id, true)`).
        await startGroupTimer(gid: id)
        reload()
        return id
    }

    /// The names the members have, for the ones I know: the owner's list
    /// travels with the state, so a member who is not my contact can still be
    /// named (the web's `groupNames`).
    private func groupNames(for members: [String]) -> [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        for pub in members {
            guard let contact = storedContact(pub) else { continue }
            let name = contact.alias.isEmpty ? contact.name : contact.alias
            guard !name.isEmpty else { continue }
            out.append((key: pub, value: name))
        }
        return out
    }

    // MARK: - Changing a group

    /// The group of a chat, when it is one and I am its owner (the web's
    /// `owned`).
    func ownedGroup(_ gid: String) -> GroupChat? {
        guard let identity, let contact = storedContact(gid),
              let group = contact.group, group.out == nil, group.owner == myPub else { return nil }
        return GroupChat(contact: contact, group: group)
    }

    /// Whether I am the owner of this group (and still in it).
    func isGroupOwner(_ gid: String) -> Bool {
        guard let contact = storedContact(gid),
              let group = contact.group, group.out == nil else { return false }
        return group.owner == myPub
    }

    /// A state I signed: applied here, sent to the members (and to whoever
    /// was just removed), and to my other devices (the web's `publishState`).
    private func publishGroupState(_ next: GroupState, to recipients: [String], before: GroupChat?) async {
        guard let store else { return }
        let now = DeviceClock.now()
        let names = groupNames(for: next.members)
        let update = GroupFlow.applyState(before, next: next, me: myPub, now: now,
                                          out: !next.members.contains(myPub), names: names)
        try? store.save(update.chat.contact)
        for (i, line) in update.lines.enumerated() {
            let row = GroupFlow.sysRow(gid: next.id, ver: next.ver, tag: String(i), line: line, ts: now)
            try? store.save(row)
        }
        // The state that made me the owner goes along, for a member who missed
        // it; and who hasn't said yes yet goes along too, so a member who is
        // new to the group knows it.
        let via = (update.chat.contact.group?.via?.owner == myPub) ? update.chat.contact.group?.via : nil
        let pending = update.chat.contact.group?.pending
        let payload = Payload.groupState(.init(state: next, via: via, names: names, pending: pending))
        for member in Set(recipients) where member != myPub {
            await queueGroupPayload(to: member, payload: payload)
        }
        await queueGroupPayload(to: myPub, payload: payload)
        await flushGroupPayloads()
        reload()
    }

    /// The owner renames the group (the web's `renameGroup`).
    func renameGroup(gid: String, name: String) async throws {
        guard let chat = ownedGroup(gid), let identity = identity else { throw GroupCreateError.notOwner }
        let clean = Names.cleanName(name)
        guard !clean.isEmpty else { throw GroupCreateError.noName }
        guard clean != chat.contact.name else { return }
        let next = GroupFlow.nextState(chat, name: clean, identity: identity)
        await publishGroupState(next, to: Groups.listedMembers(chat.group), before: chat)
    }

    /// The owner adds contacts to the group (the web's `addMembers`): they
    /// are on the list at once, and they are in the group when their app says
    /// yes.
    func addMembers(gid: String, picks: [String]) async throws {
        guard let chat = ownedGroup(gid), let identity = identity else { throw GroupCreateError.notOwner }
        let mine = Set(people.map { $0.pub })
        for pub in picks where !mine.contains(pub) { throw GroupCreateError.notContacts }
        let now = Groups.listedMembers(chat.group)
        let add = picks.filter { !now.contains($0) }
        guard !add.isEmpty else { return }
        guard now.count + add.count <= maxGroup else { throw GroupCreateError.tooMany(maxGroup) }
        let next = GroupFlow.nextState(chat, members: now + add, identity: identity)
        await publishGroupState(next, to: now + add, before: chat)
    }

    /// The owner removes a member (the web's `removeMember`): they get the
    /// new state too, so their app says "You were removed", and nothing after
    /// it.
    func removeMember(gid: String, pub: String) async throws {
        guard let chat = ownedGroup(gid), let identity = identity else { throw GroupCreateError.notOwner }
        guard pub != myPub else { throw GroupCreateError.ownerCannotBeRemoved }
        let now = Groups.listedMembers(chat.group)
        guard now.contains(pub) else { return }
        let next = GroupFlow.nextState(chat, members: now.filter { $0 != pub }, identity: identity)
        await publishGroupState(next, to: now, before: chat)
    }

    /// The owner hands the group to another member (the web's
    /// `transferGroup`): signed by me, and from then on only they can change
    /// the group.
    func transferGroup(gid: String, pub: String) async throws {
        guard let chat = ownedGroup(gid), let identity = identity else { throw GroupCreateError.notOwner }
        guard pub != myPub, Groups.activeMembers(chat.group).contains(pub) else {
            throw GroupCreateError.pickMember
        }
        let next = GroupFlow.nextState(chat, owner: pub, identity: identity)
        await publishGroupState(next, to: Groups.listedMembers(chat.group), before: chat)
    }

    /// I leave the group (the web's `leaveGroup`): the chat stays, and it is
    /// read-only from now on. The others are told, so their next version of
    /// the state drops me.
    func leaveGroup(gid: String) async {
        guard let store else { return }
        guard let contact = storedContact(gid), var group = contact.group,
              group.out == nil else { return }
        let others = Groups.otherMembers(group, me: myPub)
        // The owner leaves only when there is nobody to leave it to.
        if group.owner == myPub && !others.isEmpty {
            errorText = GroupCreateError.ownerMustHandOver.message
            return
        }
        let now = DeviceClock.now()
        group.out = "left"
        var row = contact
        row.group = group
        row.lastTs = max(row.lastTs, now)
        row.lastText = Groups.sysPreview(.leave(who: myPub))
        row.lastOut = false
        try? store.save(row)
        let line = Groups.SysLine.leave(who: myPub)
        let sys = GroupFlow.sysRow(gid: gid, ver: group.ver, tag: "L" + String(myPub.prefix(11)),
                                    line: line, ts: now)
        try? store.save(sys)
        // And the others are told (the `gleave`).
        for member in others {
            await queueGroupPayload(to: member, payload: .groupLeave(.init(g: gid)))
        }
        await flushGroupPayloads()
        reload()
    }

    // MARK: - The receipts of a group

    /// Whether this person is blocked (the web's `isBlocked`). A blocked member
    /// of a group does not count for the ticks.
    func isBlocked(_ pub: String) -> Bool {
        storedContact(pub)?.status == .blocked
    }

    /// Are read receipts sent, and theirs shown, in this kind of chat? The
    /// web's `readOn`: two-way, like WhatsApp — where I do not send "read",
    /// I do not see theirs either. A group has its own switch, and it only
    /// counts while the main one is on.
    func readOn(group: Bool) -> Bool {
        Receipts.readOn(read: readReceipts, groupRead: groupReadReceipts, group: group)
    }

    // MARK: - An invitation

    /// The group of a chat, with its row: what an invitation lives in.
    ///
    /// The row comes from the store, not from the list on screen: a group that
    /// waits for my answer is in the requests, not in the chats.
    func groupChat(of peer: String) -> GroupChat? {
        guard let contact = storedContact(peer), let group = contact.group else { return nil }
        return GroupChat(contact: contact, group: group, early: group.early, invite: group.invite,
                         declined: group.declined, via: group.via)
    }

    /// The invitation of a group, when it is waiting for my answer.
    func groupInvite(_ gid: String) -> GroupInvite? {
        groupInfo(of: gid)?.invite
    }

    /// My "yes": the invitation is taken, the chat says "You joined", and
    /// everyone is told (the web's `joinGroup`).
    ///
    /// Nothing of the group arrived before: the state was only kept as an
    /// invitation, and now it is taken as if it had just arrived.
    func joinGroup(gid: String) async {
        guard let store, let chat = groupChat(of: gid) else { return }
        let now = DeviceClock.now()
        guard let done = GroupFlow.acceptInvite(chat, me: myPub, now: now) else { return }
        try? store.save(done.chat.contact)
        let group = done.chat.contact.group ?? chat.group
        let ver = group.ver
        for line in done.lines {
            let row = GroupFlow.sysRow(gid: gid, ver: ver, tag: Groups.joinTag(myPub), line: line, ts: now)
            try? store.save(row)
        }
        // Everyone is told (the `gjoin`): that is when their apps start
        // writing to me and say "X joined".
        let payload = Payload.groupJoin(.init(g: gid, ver: ver))
        for member in Groups.listedMembers(group) where member != myPub {
            await queueGroupPayload(to: member, payload: payload)
        }
        await queueGroupPayload(to: myPub, payload: payload)
        await flushGroupPayloads()
        reload()
    }

    /// Ignore: nobody is told, and the group stays dropped. Only a later
    /// version of the group that still has me asks again (the web's
    /// `ignoreInvite`).
    func ignoreInvite(gid: String) async {
        guard let store else { return }
        guard let contact = storedContact(gid), var group = contact.group,
              let invite = group.invite else { return }
        if group.out == "invited" {
            // Never was in it: the row was only the invitation.
            try? store.deleteChat(peer: gid)
            if openPeer == gid { openPeer = nil }
        } else {
            group.invite = nil
            group.declined = max(group.declined ?? 0, invite.state.ver)
            var row = contact
            row.group = group
            try? store.save(row)
        }
        // My other devices are told, so they drop it too.
        await syncToSelf(.groupIgnore(peer: gid, ver: invite.state.ver))
        reload()
    }

    // MARK: - The payloads that did not go out

    /// The queue of the group's payloads: the ones that did not reach the
    /// server yet.
    ///
    /// The web keeps a control payload in its outbox (`queueControl`) and
    /// flushes it when it can; here the queue is a row in the kv table — the
    /// payload and who it is for — and it survives a restart the way the
    /// web's does. The envelope id is kept, so a retry is the same envelope
    /// and the other side drops the copy it already has.
    static let groupQueueKey = "groupQueue"

    /// The queue, as it is on the disk.
    private func groupPayloadQueue() async -> [(peer: String, id: String, payload: String)] {
        guard let store, let row = await store.get(AppModel.groupQueueKey),
              case .array(let items) = row else { return [] }
        return items.compactMap { item in
            guard let peer = item["peer"]?.stringValue,
                  let id = item["id"]?.stringValue,
                  let payload = item["payload"]?.stringValue else { return nil }
            return (peer, id, payload)
        }
    }

    /// The queue, written back.
    private func saveGroupPayloadQueue(_ queue: [(peer: String, id: String, payload: String)]) async {
        guard let store else { return }
        if queue.isEmpty {
            await store.del(AppModel.groupQueueKey)
            return
        }
        await store.set(AppModel.groupQueueKey, .array(queue.map { entry in
            .object([("peer", .string(entry.peer)),
                     ("id", .string(entry.id)),
                     ("payload", .string(entry.payload))])
        }))
    }

    /// Puts a group payload in the queue, for one member.
    private func queueGroupPayload(to peer: String, payload: Payload) async {
        guard store != nil else { return }
        var queue = await groupPayloadQueue()
        queue.append((peer, Base64URL.encode(cha7RandomBytes(16)), payload.jsonString()))
        await saveGroupPayloadQueue(queue)
    }

    /// The queue goes out, one envelope at a time: the ones that go are taken
    /// off it and the ones that fail stay (the web's `flushOutbox`).
    func flushGroupPayloads() async {
        guard driver != nil else { return }
        let queue = await groupPayloadQueue()
        guard !queue.isEmpty else { return }
        var left: [(peer: String, id: String, payload: String)] = []
        for entry in queue {
            guard let payload = Payload.decode(json: entry.payload).payload else { continue }
            // The receipts waiting for this member ride along with it (the
            // web's `queueControl`).
            let error = await sendWithReceipts(to: entry.peer, id: entry.id,
                                               ts: DeviceClock.now(), payload: payload)
            if let error {
                NSLog("cha7: group payload not sent (%d): %@", error.status, error.message)
                left.append(entry)
            }
        }
        await saveGroupPayloadQueue(left)
    }
}
