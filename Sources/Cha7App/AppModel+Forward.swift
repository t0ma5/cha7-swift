// Forwarding: one message or several, to one chat or several.
//
// The web client's `forwardMany` (web/src/lib/chats.svelte.ts:3293) is the
// whole of it, and this file is its port: up to 30 messages, to up to 3
// chats, and a file that goes to several chats is uploaded ONCE — to my own
// inbox, for the people of every chat it went to (see `Forward.swift`).
//
// What can be forwarded is the web's list: not a deleted message, not a line
// about a group, not a view-once message (what was sent was shown once, and
// a copy would say the same thing twice), not somebody's place, and not a
// file that is not on this device. A shared contact is forwarded as the same
// card, and photos of one album that are forwarded together stay an album.

import Foundation
import Cha7Core

/// A file that several chats share: the reference their rows point at, and
/// who may read it.
struct SharedForward: Sendable {
    var ref: BlobRef
    var readers: [String]
}

extension AppModel {

    // ---------- one message ----------

    /// Send a copy of one message to another chat, as its own newest message
    /// with `fwd` set — which is what makes the other chat's bubble say
    /// "Forwarded".
    ///
    /// This is the web's `forwardMany` with one message and one chat: the
    /// same rules, and the same file (a fresh blob, uploaded again, never as
    /// the original upload).
    func forward(_ message: Message, to peer: String) async {
        await forwardMany([message], to: [peer])
    }

    // ---------- several messages, several chats ----------

    /// Forwards several messages, in the order given, to each of up to
    /// `ForwardLimits.maxChats` chats (one message is a list of one). What
    /// can't be forwarded is left out and counted in `skipped`.
    ///
    /// A file that goes to several chats is uploaded once, to my own inbox,
    /// for the people of all of them (the web's `forwardMany`).
    @discardableResult
    func forwardMany(_ ms: [Message], to pubs: [String]) async -> (sent: Int, skipped: Int) {
        guard ms.count <= ForwardLimits.maxMessages else {
            errorText = "Forward at most \(ForwardLimits.maxMessages) messages at once."
            return (0, 0)
        }
        guard pubs.count <= ForwardLimits.maxChats else {
            errorText = "Forward to at most \(ForwardLimits.maxChats) chats at once."
            return (0, 0)
        }
        // What can go at all.
        var ok: [(row: Message, data: Data?)] = []
        for m in ms {
            // A view-once message is never forwarded (mine or theirs, opened
            // or not): what was sent was shown once, and a copy would say the
            // same thing twice.
            if m.deleted || m.sys != nil || m.once != nil || m.loc != nil { continue }
            if m.text.isEmpty && m.media == nil && m.card == nil { continue }
            var data: Data?
            if let media = m.media {
                // A file that is not on this device can not be forwarded.
                guard media.have, let mediaStore else { continue }
                guard let bytes = try? mediaStore.load(media.id), !bytes.isEmpty else { continue }
                data = bytes
            }
            ok.append((m, data))
        }
        // An album id is only worth sending when at least two of its photos go.
        var albums: [String: Int] = [:]
        for (m, _) in ok {
            guard let al = albumId(for: m), m.media?.kind == .image else { continue }
            albums[al, default: 0] += 1
        }
        // Which chats share one upload of each file (only worth planning when
        // a file goes to more than one chat).
        var shareOf: [String: ForwardUpload] = [:]
        if pubs.count > 1, ok.contains(where: { $0.data != nil }) {
            let targets = pubs.map { ForwardTarget(pub: $0, readers: fileReaders($0)) }
            for up in ForwardPlanner.planUploads(targets) where up.chats.count > 1 {
                for pub in up.chats { shareOf[pub] = up }
            }
        }
        // One file key per message and upload.
        var refs: [String: [String: BlobRef]] = [:]
        for pub in pubs {
            // A new id per chat: the forwarded album is not the original one.
            var ids: [String: String] = [:]
            let up = shareOf[pub]
            let upKey = up.map { $0.chats.joined(separator: "|") }
            for (m, data) in ok {
                var al: String?
                if let original = albumId(for: m), (albums[original] ?? 0) > 1 {
                    al = ids[original] ?? Base64URL.encode(cha7RandomBytes(16))
                    ids[original] = al
                }
                var share: SharedForward?
                if let up, let upKey, let data {
                    if let existing = refs[upKey]?[m.id] {
                        share = SharedForward(ref: existing, readers: up.readers)
                    } else if let fresh = try? MediaFile.newRef(size: data.count) {
                        refs[upKey, default: [:]][m.id] = fresh
                        share = SharedForward(ref: fresh, readers: up.readers)
                    }
                }
                await forwardWith(m, to: pub, data: data, al: al, share: share)
                // Messages are ordered by time: never two forwards in the same
                // millisecond.
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        return (ok.count, ms.count - ok.count)
    }

    /// Who reads a file sent to this chat (the web's `fileReaders`).
    func fileReaders(_ peer: String) -> [String] {
        ForwardRules.readers(peer: peer, isNotes: isNotes(peer),
                             group: groupInfo(of: peer), me: myPub)
    }

    // ---------- the three kinds of message ----------

    /// Forwards one message to one chat (the web's `forwardWith`): the same
    /// text, or the same file from this device, marked "Forwarded".
    private func forwardWith(_ m: Message, to peer: String, data: Data?, al: String?,
                             share: SharedForward?) async {
        if let card = m.card {
            await forwardCard(to: peer, card: card)
            return
        }
        if m.media == nil {
            await forwardText(m, to: peer)
            return
        }
        await forwardFile(m, to: peer, data: data, al: al, share: share)
    }

    /// The text half of a forward: the same words, as a new message of its own
    /// with `fwd` set.
    private func forwardText(_ m: Message, to peer: String) async {
        let caption = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = caption.isEmpty ? messagePreview(m) : caption
        guard !body.isEmpty else { return }
        let row = Message(peer: peer, id: Base64URL.encode(cha7RandomBytes(16)), out: true,
                          ts: DeviceClock.now(), status: .sending,
                          type: "text", kind: .text, text: body, fwd: true)
        await sendForwarded(row, payload: .text(.init(text: body, name: myName, fwd: true)),
                            text: body, al: nil)
    }

    /// The file half of a forward: the file is on this device, so it is
    /// sealed and uploaded again — as a new blob, never as the original
    /// upload, unless several chats share it (then one upload serves them
    /// all, and every row keeps an id of its own).
    private func forwardFile(_ m: Message, to peer: String, data: Data?, al: String?,
                             share: SharedForward?) async {
        guard let media = m.media, let store, let data else { return }
        let body = LinkClean.cleanLinks(m.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard body.utf8.count <= Cha7Protocol.maxCaptionBytes else {
            errorText = "Caption is over 2 KB."
            return
        }
        // The reference of the copy: an id of its own, and the shared
        // upload's key and nonce when several chats share the file.
        let ref: BlobRef
        if let share {
            ref = BlobRef(id: Base64URL.encode(cha7RandomBytes(16)), key: share.ref.key,
                          nb: share.ref.nb, n: share.ref.n, size: share.ref.size,
                          at: myPub, src: share.ref.id)
        } else {
            guard let fresh = try? MediaFile.newRef(size: data.count) else {
                errorText = MediaSendError.noLocalCopy.message
                return
            }
            ref = fresh
        }
        // The file of the copy goes on disk under the copy's own blob id, the
        // same way the normal send writes it.
        if let mediaStore { try? mediaStore.store(data, for: ref.id) }
        let group = groupInfo(of: peer)
        let groupReaders = group.map { Groups.otherMembers($0, me: myPub) } ?? []
        // A file that lives in my own inbox is shared: a group's file, or one
        // that several chats share.
        let shared = share != nil || !groupReaders.isEmpty
        let meta = MediaMeta(id: ref.id, key: ref.key, nb: ref.nb, n: ref.n, size: ref.size,
                             at: shared ? myPub : nil, src: share?.ref.id,
                             rd: share?.readers,
                             kind: media.kind, mime: media.mime, w: media.w, h: media.h,
                             dur: media.dur, thumb: media.thumb, fname: media.fname,
                             wave: media.wave, have: true, uploaded: false)
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = DeviceClock.now()
        let ttl = timer(of: peer)
        let exp = ttl > 0 ? Cha7Expire.expiry(sent: ts, ttl: ttl, now: ts) : nil
        // The album id is remembered before the row goes anywhere: the replay
        // path rebuilds its payload from the columns, and the row has no al.
        rememberAlbumId(al, peer: peer, id: id)
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: media.kind.rawValue,
                          kind: MessageKind(rawValue: media.kind.rawValue),
                          text: body, media: meta, fwd: true,
                          ttl: ttl > 0 ? ttl : nil, exp: exp)
        _ = try? store.save(row)
        if openPeer == peer { loadMessages() }
        // The bytes go up before the message that announces them — unless the
        // chat is my own notes: nothing leaves this device there.
        if !isNotes(peer) {
            if let error = await uploadMedia(for: row, group: group) {
                errorText = error.message
                row.status = error.retry ? .sending : .failed
                _ = try? store.save(row)
                if openPeer == peer { loadMessages() }
                return
            }
        }
        guard let payload = payload(for: row) else {
            row.status = .failed
            _ = try? store.save(row)
            if openPeer == peer { loadMessages() }
            errorText = "This message is no longer on this device. Delete it and send it again."
            return
        }
        await sendForwarded(row, payload: payload, text: body, al: al)
    }

    /// A shared contact, forwarded: the same card, marked "Forwarded" (the
    /// web's `sendCard` with `fwd`).
    private func forwardCard(to peer: String, card: Payload.CardInfo) async {
        guard let store else { return }
        guard let key = Base64URL.canonical(card.pub, bytes: 32) else {
            errorText = "That contact does not have a cha7 key."
            return
        }
        let ttl = timer(of: peer)
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = DeviceClock.now()
        let name = Names.cleanName(card.name)
        let payload = Payload.contactCard(.init(pub: key, cname: name, name: myName,
                                                 fwd: true, ttl: ttl > 0 ? ttl : nil))
        let row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: "contact", kind: .text, text: "", fwd: true,
                          ttl: ttl > 0 ? ttl : nil,
                          exp: ttl > 0 ? Cha7Expire.expiry(sent: ts, ttl: ttl, now: ts) : nil,
                          card: Payload.CardInfo(pub: key, name: name))
        _ = try? store.save(row)
        if openPeer == peer { loadMessages() }
        await sendForwarded(row, payload: payload, text: "", al: nil)
    }

    // ---------- how a forwarded row goes out ----------

    /// Sends a row that is a copy of another one.
    ///
    /// My notes take it without the server (a note never leaves this
    /// device); a group gets one copy per member; everybody else gets one
    /// envelope, with the receipts waiting for that person riding along.
    private func sendForwarded(_ row: Message, payload: Payload, text: String, al: String?) async {
        guard let store else { return }
        if isNotes(row.peer) {
            var done = row
            done.status = .sent
            _ = try? store.save(done)
            if openPeer == row.peer { loadMessages() }
            await syncOutgoing(row: done, text: text, al: al)
            refreshLast(row.peer)
            return
        }
        if let group = groupInfo(of: row.peer) {
            await deliverToGroup(row, payload: payload, group: group, al: al)
            return
        }
        _ = try? store.save(row)
        if openPeer == row.peer { loadMessages() }
        let error = await sendWithReceipts(to: row.peer, id: row.id, ts: row.ts, payload: payload)
        var done = row
        done.status = error == nil ? .sent : (error?.retry == true ? .sending : .failed)
        _ = try? store.save(done)
        if openPeer == row.peer { loadMessages() }
        if let error {
            errorText = error.message
            if error.retry { armOutboxRetry() }
        } else {
            dropOnceContent(peer: row.peer, id: row.id)
            await syncOutgoing(row: done, text: text, al: al)
        }
        refreshLast(row.peer)
    }
}