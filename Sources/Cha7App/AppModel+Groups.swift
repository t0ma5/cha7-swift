// The group chats: what a group is, who is in it, the names its members are
// drawn with, and how a group is made.
//
// The rules are in the core (`Cha7Core/Groups.swift` for the members, the
// tallies and the lines; `Cha7Core/GroupFlow.swift` for the state, the
// mentions and the rule that says when a group can be made). This file is the
// part that is a Mac: the group of the chat that is open, the names the chat
// draws, and the group that is made from here.

import SwiftUI
import Cha7Core

/// Why a group could not be made (the web's own words).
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

    /// What it says, in the web's words.
    var message: String {
        switch self {
        case .noName: return "Give the group a name."
        case .tooFew: return "A group needs at least 3 people: you and two contacts."
        case .tooMany(let max): return "A group can have at most \(max) people here."
        case .notContacts: return "Only your contacts can be added to a group."
        case .notReady: return "The app is not ready yet."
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
        let now = DeviceClock.now()
        let names = groupNames(for: members)
        // The chat appears here, with the line about the group itself.
        let update = GroupFlow.applyState(nil, next: state, me: myPub, now: now,
                                          out: false, names: names)
        try? store.save(update.chat.contact)
        for (i, line) in update.lines.enumerated() {
            let row = GroupFlow.sysRow(gid: id, ver: state.ver, tag: String(i), line: line, ts: now)
            try? store.save(row)
        }
        // And every member is told (the web's `publishState`): the state
        // travels to each of them, sealed for them alone.
        let payload = Payload.groupState(.init(state: state, names: names))
        for member in members where member != myPub {
            await queueGroupState(to: member, payload: payload)
        }
        // My own inbox, for my other devices (the web's `this.multi`).
        await queueGroupState(to: myPub, payload: payload)
        await flushGroupStates()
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
            guard let contact = chats.first(where: { $0.pub == pub }) else { continue }
            let name = contact.alias.isEmpty ? contact.name : contact.alias
            guard !name.isEmpty else { continue }
            out.append((key: pub, value: name))
        }
        return out
    }

    // MARK: - The states that did not go out

    /// The queue of the group states: the ones that did not reach the server
    /// yet.
    ///
    /// The web keeps a control payload in its outbox (`queueControl`) and
    /// flushes it when it can; here the queue is a row in the kv table — the
    /// payload and who it is for — and it survives a restart the way the
    /// web's does. The envelope id is kept, so a retry is the same envelope
    /// and the other side drops the copy it already has.
    static let groupStateQueueKey = "groupStates"

    /// The queue, as it is on the disk.
    private func groupStateQueue() async -> [(peer: String, id: String, payload: String)] {
        guard let store, let row = await store.get(AppModel.groupStateQueueKey),
              case .array(let items) = row else { return [] }
        return items.compactMap { item in
            guard let peer = item["peer"]?.stringValue,
                  let id = item["id"]?.stringValue,
                  let payload = item["payload"]?.stringValue else { return nil }
            return (peer, id, payload)
        }
    }

    /// The queue, written back.
    private func saveGroupStateQueue(_ queue: [(peer: String, id: String, payload: String)]) async {
        guard let store else { return }
        if queue.isEmpty {
            await store.del(AppModel.groupStateQueueKey)
            return
        }
        await store.set(AppModel.groupStateQueueKey, .array(queue.map { entry in
            .object([("peer", .string(entry.peer)),
                     ("id", .string(entry.id)),
                     ("payload", .string(entry.payload))])
        }))
    }

    /// Puts a group state in the queue, for one member.
    private func queueGroupState(to peer: String, payload: Payload) async {
        guard store != nil else { return }
        var queue = await groupStateQueue()
        queue.append((peer, Base64URL.encode(cha7RandomBytes(16)), payload.jsonString()))
        await saveGroupStateQueue(queue)
    }

    /// The queue goes out, one envelope at a time: the ones that go are taken
    /// off it and the ones that fail stay (the web's `flushOutbox`).
    func flushGroupStates() async {
        guard let driver else { return }
        let queue = await groupStateQueue()
        guard !queue.isEmpty else { return }
        var left: [(peer: String, id: String, payload: String)] = []
        for entry in queue {
            guard let payload = Payload.decode(json: entry.payload).payload else { continue }
            let error = await driver.send(to: entry.peer, id: entry.id,
                                          ts: DeviceClock.now(), payload: payload)
            if let error {
                NSLog("cha7: group state not sent (%d): %@", error.status, error.message)
                left.append(entry)
            }
        }
        await saveGroupStateQueue(left)
    }
}
