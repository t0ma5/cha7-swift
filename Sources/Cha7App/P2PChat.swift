// The P2P chat with one contact: a second chat that runs straight between
// the two devices over a WebRTC data channel (the web's
// `web/src/lib/p2p.svelte.ts`).
//
// The set up takes two sealed, signed envelopes over the normal send path
// (offer, answer; the whole SDP at once, no trickle ICE). The DTLS
// fingerprint is inside those envelopes, so the channel is authenticated end
// to end and needs no encryption layer of its own. STUN finds a direct path;
// where there is none, a TURN relay carries the (DTLS-encrypted) traffic.
// Nothing falls back to the cha7 server.
//
// Nothing here touches the disk: the session, its messages and its files
// live in memory and go when the chat ends.

import Foundation
import WebRTC
import Cha7Core

/// The messages of a P2P chat (the web's `P2pMessage`).
public struct P2PMessage: Sendable, Equatable, Identifiable {
    /// The id of the message.
    public var id: String
    /// I wrote it.
    public var out: Bool
    /// The text ('' for a file).
    public var text: String
    /// When it was written (my own clock).
    public var ts: Double
    /// The file of the message, when it is one.
    public var file: P2PFile?
    /// The message it answers.
    public var reply: P2pQuote?
    /// The other side said it arrived.
    public var acked: Bool
    /// My reaction to it.
    public var reactMe: String?
    /// Their reaction to it.
    public var reactThem: String?

    public init(id: String, out: Bool, text: String, ts: Double, file: P2PFile? = nil,
                reply: P2pQuote? = nil, acked: Bool = false, reactMe: String? = nil,
                reactThem: String? = nil) {
        self.id = id
        self.out = out
        self.text = text
        self.ts = ts
        self.file = file
        self.reply = reply
        self.acked = acked
        self.reactMe = reactMe
        self.reactThem = reactThem
    }
}

/// The P2P chat of this device: one at a time (the web's `P2p`).
@MainActor
public final class P2PChat: ObservableObject {

    /// The chat that is open (or being set up).
    public struct Session: Sendable, Equatable {
        /// Who is on the other side.
        public var peer: String
        /// The session: it names this chat and nothing else.
        public var sid: String
        /// Where it stands.
        public var state: P2pState

        public init(peer: String, sid: String, state: P2pState) {
            self.peer = peer
            self.sid = sid
            self.state = state
        }
    }

    /// The chat on screen (nil: none).
    @Published public var session: Session?
    /// The messages of the chat.
    @Published public var messages: [P2PMessage] = []
    /// Who is asking me for a P2P chat right now: peer -> session id.
    @Published public var invites: [String: String] = [:]
    /// Why the last P2P chat with each contact ended.
    @Published public var notes: [String: P2pNote] = [:]
    /// The other side is typing.
    @Published public var typing = false
    /// What went wrong, in the words of the web.
    @Published public var error = ""

    /// My own public key: it decides who wins when both start at once.
    private let myPub: String
    /// Sends one signalling payload now, as a normal sealed envelope. No
    /// outbox: a late offer is useless.
    private let signal: @Sendable (String, Payload.P2pPayload) async -> Void
    /// TURN servers (short-lived credentials from the server), or [] for STUN
    /// only.
    private let relays: @Sendable (Bool) async -> [RTCIceServer]
    /// The "relay only" setting: my IP addresses never reach the contact.
    private let relayOnly: () -> Bool

    /// The connection.
    private var pc: RTCPeer?
    /// The channel of the data, with what a file transfer needs of it.
    private var channel: NearChannel?
    /// Who is on the other side of the chat that is open.
    private var peer = ""
    /// The session of the chat that is open.
    private var sid = ""
    /// I made the offer of the chat that is open.
    private var offerer = false
    /// The ids of the messages already shown (a repeated frame is ignored).
    private var ids: Set<String> = []
    /// The session ids already handled: a replayed offer does not bring a
    /// banner back.
    private var seen: Set<String> = []
    /// The session ids closed lately: a late answer to one gets an `end`, so
    /// the other side stops waiting.
    private var closed: Set<String> = []
    /// The offers waiting for a Join (the web's `offers`).
    private var offers: [String: (sid: String, sdp: String)] = [:]
    /// The timer that forgets an offer that was not taken.
    private var offerTimers: [String: Task<Void, Never>] = [:]
    /// The file that is coming in, and the message it is in.
    private var incoming: (asm: P2pFileAssembler, id: String)?
    /// The files going out: one at a time per side.
    private var sending: Task<Void, Never>?
    /// The timer that ends the chat if the other side does not answer.
    private var timer: Task<Void, Never>?
    /// Bumped by every start, join and end: a start that awaited the relays
    /// checks it is still wanted.
    private var gen = 0

    /// - Parameters:
    ///   - myPub: my own account key (base64url).
    ///   - signal: sends one signalling payload to a contact.
    ///   - relays: the TURN servers of the server (`fresh`: do not trust a
    ///     cached empty answer).
    ///   - relayOnly: the "relay only" setting.
    public init(myPub: String,
                signal: @escaping @Sendable (String, Payload.P2pPayload) async -> Void,
                relays: @escaping @Sendable (Bool) async -> [RTCIceServer],
                relayOnly: @escaping () -> Bool) {
        self.myPub = myPub
        self.signal = signal
        self.relays = relays
        self.relayOnly = relayOnly
    }

    // MARK: - Starting and joining

    /// Opens a P2P chat with `peer`: sends the offer and waits for them to
    /// join.
    public func start(_ peer: String) async {
        error = ""
        // They asked first: just join their offer.
        if offers[peer] != nil { await join(peer); return }
        end()
        gen += 1
        let g = gen
        let only = relayOnly()
        let ice = await waitRelays(relays, relayOnly: only)
        // Ended, blocked or another start meanwhile: my addresses do not go.
        guard g == gen, session == nil else { return }
        if offers[peer] != nil { await join(peer); return }
        if only, ice.isEmpty { notes[peer] = .norelay; return }
        open(peer, sid: newSid(), offerer: true, ice: ice, only: only)
        guard let conn = pc else { return }
        do {
            let offer = try await conn.makeOffer()
            guard session?.sid == sid else { return }
            guard offer.count <= Cha7Protocol.maxSdpChars else { throw P2PError.tooBig }
            // Unanswered after a minute, the offer is dead on the other side
            // too.
            timer = schedule(after: Cha7Protocol.p2pSignalTtlMs) { [weak self] in
                guard let self else { return }
                self.finish(.noanswer)
            }
            await signal(peer, .offer(sid: sid, sdp: offer))
        } catch {
            finish(.nosend)
        }
    }

    /// Answers the waiting offer from `peer`.
    public func join(_ peer: String) async {
        error = ""
        guard let offer = offers[peer] else { return }
        gen += 1
        let g = gen
        let only = relayOnly()
        // The relays first: if only a relay is allowed and there is none, the
        // request stays (Join can be tried again) and no other chat is ended
        // for nothing.
        let ice = await waitRelays(relays, relayOnly: only)
        guard g == gen else { return }
        guard offers[peer]?.sid == offer.sid else { return }
        if only, ice.isEmpty { notes[peer] = .norelay; return }
        dropOffer(peer)
        end()
        notes.removeValue(forKey: peer)
        open(peer, sid: offer.sid, offerer: false, ice: ice, only: only)
        guard let conn = pc else { return }
        timer = schedule(after: Double(connectMs)) { [weak self] in
            guard let self else { return }
            self.finish(.failed)
        }
        do {
            let answer = try await conn.takeOffer(offer.sdp)
            guard session?.sid == sid else { return }
            guard answer.count <= Cha7Protocol.maxSdpChars else { throw P2PError.tooBig }
            await signal(peer, .answer(sid: sid, sdp: answer))
        } catch {
            finish(.failed)
        }
    }

    /// Says no to the offer of a contact.
    public func decline(_ peer: String) {
        guard let offer = offers[peer] else { return }
        dropOffer(peer)
        Task { await signal(peer, .decline(sid: offer.sid)) }
    }

    /// Ends the chat that is open (the web's `end`).
    public func end() {
        guard session != nil else { return }
        // Over the channel if it is there, else by signalling.
        if let conn = pc, conn.isChannelOpen, let frame = p2pEncodeFrame(.end) {
            conn.send(frame)
        } else if !peer.isEmpty {
            let other = peer
            let session = sid
            Task { await signal(other, .end(sid: session)) }
        }
        finish(.ended)
    }

    /// The chat is over and its files go with it.
    public func close() {
        finish(nil)
    }

    /// Takes the note of the last chat away.
    public func clearNote(_ peer: String) {
        notes.removeValue(forKey: peer)
    }

    /// A fresh session id: 16 random bytes, base64url.
    private func newSid() -> String {
        Base64URL.encode(cha7RandomBytes(16))
    }

    /// Opens the chat: the connection is made and the screen shows it.
    private func open(_ peer: String, sid: String, offerer: Bool, ice: [RTCIceServer], only: Bool) {
        self.peer = peer
        self.sid = sid
        self.offerer = offerer
        let conn = RTCPeer(label: "cha7", relay: only ? .only : .direct, relays: ice, media: .data)
        conn.onMessage = { [weak self] data, binary in
            Task { @MainActor in self?.receive(data, binary: binary) }
        }
        conn.onChannel = { [weak self] open in
            Task { @MainActor in self?.onChannel(open) }
        }
        conn.onState = { [weak self] state in
            Task { @MainActor in self?.onState(state) }
        }
        pc = conn
        channel = NearChannel(peer: conn)
        seen.insert(sid)
        notes.removeValue(forKey: peer)
        clearMessages()
        session = Session(peer: peer, sid: sid, state: offerer ? .calling : .connecting)
    }

    /// The messages of the chat go, and the files with them: they were never
    /// on the disk, and they are not kept in the memory either (the web's
    /// `clearMessages`).
    private func clearMessages() {
        for at in messages.indices {
            guard var file = messages[at].file else { continue }
            file.bytes = nil
            file.gone = true
            messages[at].file = file
        }
        messages = []
        ids = []
        incoming = nil
    }

    // MARK: - The signalling from the other side

    /// A P2P payload from an accepted contact.
    public func onSignal(from: String, payload: Payload.P2pPayload, age: Double = 0, late: Bool = false) {
        // The voice calls have their own kinds (see `Calls.onSignal`).
        if payload.kind == "call" || payload.kind == "callanswer" || payload.kind == "taken" { return }
        switch payload.kind {
        case "offer":
            if late { return }
            if seen.contains(payload.sid) { return }
            seen.insert(payload.sid)
            if session?.peer == from, offerer, session?.state == .calling {
                // Both pressed Start at once. The lower key's offer stands;
                // the other side joins it.
                if myPub < from { return }
                finish(nil)
                keepOffer(from, sid: payload.sid, sdp: payload.sdp ?? "")
                Task { await join(from) }
                return
            }
            keepOffer(from, sid: payload.sid, sdp: payload.sdp ?? "")
        case "answer":
            if late { return }
            if session?.peer == from, session?.sid == payload.sid, offerer, session?.state == .calling {
                // The first answer wins; another device of theirs answering
                // later is ignored.
                timer?.cancel()
                timer = nil
                timer = schedule(after: Double(connectMs)) { [weak self] in
                    guard let self else { return }
                    self.finish(.failed)
                }
                session?.state = .connecting
                let answer = payload.sdp ?? ""
                Task { [weak self] in
                    guard let self, let conn = self.pc else { return }
                    do {
                        try await conn.takeAnswer(answer)
                    } catch {
                        self.finish(.failed)
                    }
                }
            } else if closed.remove(payload.sid) != nil {
                // They joined a chat I already closed: tell them, so they do
                // not wait.
                Task { await signal(from, .end(sid: payload.sid)) }
            }
        case "decline", "end":
            if offers[from]?.sid == payload.sid { dropOffer(from) }
            guard session?.peer == from, session?.sid == payload.sid else { return }
            if payload.kind == "end" { finish(.ended) }
            else if offerer, session?.state == .calling { finish(.declined) }
        default:
            break
        }
    }

    /// Keeps an offer waiting for a Join (the web's `keepOffer`).
    private func keepOffer(_ peer: String, sid: String, sdp: String) {
        dropOffer(peer)
        offers[peer] = (sid: sid, sdp: sdp)
        invites[peer] = sid
        // The note about the last one is old news now.
        notes.removeValue(forKey: peer)
        offerTimers[peer]?.cancel()
        offerTimers[peer] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Cha7Protocol.p2pSignalTtlMs)))
            guard !Task.isCancelled else { return }
            guard let self, self.offers[peer]?.sid == sid else { return }
            self.dropOffer(peer)
        }
    }

    /// Forgets a waiting offer (answered, declined, expired, or the contact
    /// was blocked).
    private func dropOffer(_ peer: String) {
        guard offers[peer] != nil else { return }
        offers.removeValue(forKey: peer)
        invites.removeValue(forKey: peer)
        offerTimers[peer]?.cancel()
        offerTimers[peer] = nil
    }

    // MARK: - The chat

    /// Sends a message of the chat.
    ///
    /// false when the channel is not open or the text is too long: then the
    /// words stay in the field.
    @discardableResult
    public func send(_ text: String, re: String? = nil) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        guard let conn = pc, conn.isChannelOpen else {
            error = "Not connected."
            return false
        }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        let quote = quoteOf(re)
        guard let frame = p2pEncodeFrame(.message(id: id, text: body, ts: ts, re: quote?.id)) else {
            error = "Message is over 10 KB."
            return false
        }
        conn.send(frame)
        push(P2PMessage(id: id, out: true, text: body, ts: Date().millisSinceEpoch, reply: quote))
        typing = false
        return true
    }

    /// My reaction to a message, mine or theirs: one per message; the same
    /// one again takes it back.
    @discardableResult
    public func react(_ id: String, _ e: String) -> Bool {
        guard let conn = pc, conn.isChannelOpen else { return false }
        guard let at = messages.firstIndex(where: { $0.id == id }) else { return false }
        let next = messages[at].reactMe == e ? "" : e
        guard let frame = p2pEncodeFrame(.react(id: id, e: next)) else { return false }
        conn.send(frame)
        messages[at].reactMe = next.isEmpty ? nil : next
        return true
    }

    /// Tells the other side that I am typing (or that I stopped).
    ///
    /// This frame is the app own: the web has no typing frame, and ignores
    /// this one.
    public func sendTyping(_ on: Bool) {
        guard let conn = pc, conn.isChannelOpen, let frame = p2pEncodeFrame(.typing(on)) else { return }
        conn.send(frame)
    }

    /// Adds a message and hands back the one in the list.
    @discardableResult
    private func push(_ m: P2PMessage) -> P2PMessage? {
        guard p2pValidId(m.id) else { return nil }
        messages.append(m)
        ids.insert(m.id)
        if messages.count > 2000 {
            messages.removeFirst(messages.count - 2000)
        }
        return messages.last
    }

    /// The quote of a message of the chat, as a reply to it shows it (the
    /// web's `p2pQuote`).
    public func quote(_ message: P2PMessage) -> P2pQuote {
        let kind = message.file.map { MessageKind(rawValue: $0.kind.rawValue) ?? .text } ?? .text
        return P2pQuote(id: message.id, out: message.out, kind: kind,
                       snippet: p2pSnippet(text: message.text, kind: message.file?.kind, name: message.file?.name))
    }

    /// The quote of the message with this id, from my own copy of it.
    private func quoteOf(_ id: String?) -> P2pQuote? {
        guard let id, let m = messages.first(where: { $0.id == id }) else { return nil }
        let kind = m.file.map { MessageKind(rawValue: $0.kind.rawValue) ?? .text } ?? .text
        return P2pQuote(id: m.id, out: m.out, kind: kind,
                       snippet: p2pSnippet(text: m.text, kind: m.file?.kind, name: m.file?.name))
    }

    // MARK: - What comes over the channel

    /// What came over the channel.
    ///
    /// The frames are text and the bytes of a file are not: the channel says
    /// which one it is.
    private func receive(_ data: Data, binary: Bool) {
        if binary { onBytes(data); return }
        guard let text = String(data: data, encoding: .utf8), let frame = p2pParseFrame(text) else { return }
        handle(frame)
    }

    /// One frame that arrived.
    private func handle(_ frame: P2pFrame) {
        switch frame {
        case .message(let id, let text, let ts, let re):
            // My clock for the time shown: theirs is only a claim.
            let reply = quoteOf(re)
            if push(P2PMessage(id: id, out: false, text: text, ts: Date().millisSinceEpoch, reply: reply)) != nil {
                ack(id)
            }
        case .file(let head):
            onFileHead(head)
        case .ack(let id):
            // Only a message of mine can be acked.
            guard let at = messages.firstIndex(where: { $0.id == id }), messages[at].out else { return }
            messages[at].acked = true
        case .react(let id, let e):
            guard let at = messages.firstIndex(where: { $0.id == id }) else { return }
            messages[at].reactThem = e.isEmpty ? nil : e
        case .typing(let on):
            typing = on
        case .end:
            finish(.ended)
        }
    }

    /// Tells the other side that a message arrived (it shows one tick there).
    private func ack(_ id: String) {
        guard let conn = pc, conn.isChannelOpen, let frame = p2pEncodeFrame(.ack(id: id)) else { return }
        conn.send(frame)
    }

    /// What the connection says.
    private func onState(_ state: RTCState) {
        if state == .failed {
            if session?.state == .connected { finish(.ended) } else { finish(.failed) }
        }
    }

    /// The channel of the data opens: the chat is open.
    private func onChannel(_ open: Bool) {
        guard open else {
            if session?.state == .connected { finish(.ended) } else { finish(.failed) }
            return
        }
        timer?.cancel()
        timer = nil
        session?.state = .connected
    }

    // MARK: - The files

    /// Sends a photo, an audio file or any other file (the web's
    /// `sendFile`).
    ///
    /// It shows at once and goes out after the files already on their way.
    public func sendFile(_ url: URL) async {
        guard let conn = pc, conn.isChannelOpen else {
            error = "Not connected."
            return
        }
        let prepared: NearPreparedFile
        do {
            prepared = try await nearPrepareFile(at: url)
        } catch let e as NearFileError {
            error = e.message
            return
        } catch {
            self.error = NearFileError.unreadable.message
            return
        }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let head = P2pFileHead(id: id, kind: prepared.kind, mime: prepared.mime,
                               size: prepared.bytes.count, name: prepared.name,
                               w: prepared.w, h: prepared.h, dur: prepared.dur)
        guard let frame = p2pEncodeFrame(.file(head)) else {
            error = "That file can't be sent."
            return
        }
        makeRoom(head.size)
        let file = P2PFile(kind: head.kind, mime: head.mime, size: head.size, name: head.name,
                           w: head.w, h: head.h, dur: head.dur, done: 0, bytes: prepared.bytes)
        push(P2PMessage(id: id, out: true, text: "", ts: Date().millisSinceEpoch, file: file))
        if head.kind == .video { setThePoster(id, prepared.bytes) }
        // One file at a time per side: the next one waits for this one.
        let before = sending
        sending = Task { [weak self] in
            await before?.value
            await self?.pump(frame: frame, bytes: prepared.bytes, id: id)
        }
    }

    /// The header, then the bytes in 16 KB frames, never more than about 1 MB
    /// waiting in the channel (the web's `pump`).
    private func pump(frame: String, bytes: Data, id: String) async {
        guard let channel, channel.isOpen else {
            failFile(id)
            return
        }
        channel.send(text: frame)
        var at = 0
        while at < bytes.count {
            while channel.isOpen, channel.buffered > nearSendHighBytes {
                await waitForDrain(channel)
            }
            guard channel.isOpen else {
                failFile(id)
                return
            }
            let end = min(at + p2pChunkBytes, bytes.count)
            guard channel.send(binary: bytes[at..<end]) else {
                failFile(id)
                return
            }
            at = end
            setFileDone(id, at)
        }
    }

    /// Waits until the channel has sent most of what was waiting (the web's
    /// `drained`: the low mark, or a second, whichever comes first).
    private func waitForDrain(_ channel: NearChannel) async {
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            if channel.buffered <= nearSendLowBytes { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A file starts coming in. One that was still coming is broken off: its
    /// bytes can not be told apart any more (the web's `onFileHead`).
    private func onFileHead(_ head: P2pFileHead) {
        failIncoming()
        makeRoom(head.size)
        guard let asm = P2pFileAssembler(head: head) else { return }
        let file = P2PFile(kind: head.kind, mime: head.mime, size: head.size, name: head.name,
                           w: head.w, h: head.h, dur: head.dur, wave: head.wave, done: 0, bytes: nil)
        push(P2PMessage(id: head.id, out: false, text: "", ts: Date().millisSinceEpoch, file: file))
        incoming = (asm, head.id)
    }

    /// The bytes of the file that is coming in (the web's `onBytes`).
    private func onBytes(_ data: Data) {
        guard let incoming else { return }
        switch incoming.asm.add(data) {
        case .bad:
            failIncoming()
        case .more:
            setFileDone(incoming.id, incoming.asm.got)
        case .done:
            self.incoming = nil
            setFileBytes(incoming.id, incoming.asm.data)
            if incoming.asm.head.kind == .video { setThePoster(incoming.id, incoming.asm.data) }
            // The other side is told the whole file arrived.
            if let ack = p2pEncodeFrame(.ack(id: incoming.id)) { pc?.send(ack) }
        }
    }

    /// The file that was coming is dropped (the web's `failIncoming`).
    private func failIncoming() {
        if let incoming { failFile(incoming.id) }
        incoming = nil
    }

    /// Before another `size` bytes are held: the oldest files go until all
    /// fit under the limit (the web's `makeRoom`).
    private func makeRoom(_ size: Int) {
        var total = size
        for message in messages {
            if let file = message.file, !file.gone, !file.failed { total += file.size }
        }
        for at in messages.indices {
            if total <= nearMaxHeldBytes { return }
            guard var file = messages[at].file else { continue }
            // A file that is still on its way is not let go.
            if file.done < file.size { continue }
            total -= file.size
            file.bytes = nil
            file.gone = true
            messages[at].file = file
        }
    }

    /// How much of the file has gone (mine) or come (theirs).
    private func setFileDone(_ id: String, _ done: Int) {
        guard let at = messages.firstIndex(where: { $0.id == id }),
              var file = messages[at].file
        else { return }
        file.done = done
        messages[at].file = file
    }

    /// The whole file is here.
    private func setFileBytes(_ id: String, _ bytes: Data) {
        guard let at = messages.firstIndex(where: { $0.id == id }),
              var file = messages[at].file
        else { return }
        file.bytes = bytes
        file.done = file.size
        messages[at].file = file
    }

    /// The transfer broke off.
    private func failFile(_ id: String) {
        guard let at = messages.firstIndex(where: { $0.id == id }),
              var file = messages[at].file
        else { return }
        file.failed = true
        messages[at].file = file
    }

    /// The first frame of a video, so the screen can draw it.
    private func setThePoster(_ id: String, _ bytes: Data) {
        Task { [weak self] in
            let poster = await nearVideoPoster(bytes)
            guard let poster,
                  let at = self?.messages.firstIndex(where: { $0.id == id }),
                  var file = self?.messages[at].file
            else { return }
            file.poster = poster
            self?.messages[at].file = file
        }
    }

    // MARK: - The end

    /// Tears the chat down: the connection closed, the files go.
    ///
    /// `note`: what the normal chat says about it.
    private func finish(_ note: P2pNote?) {
        // There is no chat to finish: the channel closing says it again.
        guard session != nil else { return }
        timer?.cancel()
        timer = nil
        sending?.cancel()
        sending = nil
        incoming = nil
        pc?.close()
        pc = nil
        channel = nil
        typing = false
        if let note, !peer.isEmpty { notes[peer] = note }
        if !sid.isEmpty { closed.insert(sid); if closed.count > 20 { closed.remove(closed.first!) } }
        if seen.count > 200 { seen.removeAll() }
        peer = ""
        sid = ""
        offerer = false
        clearMessages()
        session = nil
    }

    /// A timer that gives up when the chat is over before it fires.
    private func schedule(after ms: Double, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(ms)))
            guard !Task.isCancelled else { return }
            action()
        }
    }
}

/// What can go wrong with a P2P chat.
public enum P2PError: Error {
    /// The SDP does not fit in an envelope.
    case tooBig
}
