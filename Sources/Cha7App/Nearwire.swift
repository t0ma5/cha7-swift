// Nearby: the app side of a chat with no server at all.
//
// The web client own part is `web/src/lib/p2p.svelte.ts` (the flow) and
// `web/src/lib/nearwire.ts` (the codes); the pure part of the codes is
// in the core (`Cha7Core/Nearwire.swift`) and the frames of the channel
// in `Cha7Core/P2PWire.swift`. This is the part the app owns: the peer
// connection, the codes as they are shown and scanned, and the chat that
// goes over the channel.
//
// The flow is the web one, word for word where the web has words: one
// side shows a code, the other scans it and shows a code of its own, the
// first scans that, and the chat opens on both.
//
// Everything goes over the local network: the connection asks for no
// server at all (not even a STUN one), the code carries only the local
// addresses, and nothing is sent to the cha7 server at any point.

import SwiftUI
import Cha7Core
import WebRTC

// MARK: - What the screen shows

/// Where a nearby chat is.
public enum NearState: String, Sendable {
    /// Nothing has been made yet.
    case idle
    /// My code is on the screen, waiting to be scanned.
    case offering
    /// Their code was taken: my answer is on the screen.
    case answering
    /// The two are finding each other.
    case connecting
    /// The chat is open.
    case open
    /// It ended.
    case closed
}

/// One message of a nearby chat.
public struct NearMessage: Sendable, Identifiable, Equatable {
    /// The id of the message (the other side own id, echoed back).
    public let id: String
    /// The words.
    public let text: String
    /// Whether I sent it.
    public let mine: Bool
    /// When it was sent.
    public let at: Date
    /// The reaction to it (one of the six of the protocol, or none).
    public var reaction: String?
    /// Whether the other side said it arrived.
    public var delivered: Bool
    /// The file of the message, when it carries one (the web's P2pMessage.file).
    public var file: NearFile?

    public init(id: String, text: String, mine: Bool, at: Date, reaction: String? = nil,
                delivered: Bool = false, file: NearFile? = nil) {
        self.id = id
        self.text = text
        self.mine = mine
        self.at = at
        self.reaction = reaction
        self.delivered = delivered
        self.file = file
    }
}

/// Why a nearby chat could not go on. The words are the web ones.
public enum NearError: Error, Equatable {
    /// Not a nearby code at all.
    case notACode
    /// A nearby code, but not one this contact made for me.
    case refused
    /// An answer to another code.
    case stale
    /// No local address to be found at.
    case noNetwork
    /// The code could not be made.
    case noCode
}

public extension NearError {
    /// The words of the web, with the name in them.
    func message(for name: String) -> String {
        switch self {
        case .notACode:
            return "That isn't a cha7 nearby code. Scan the code on \(name)'s screen."
        case .stale:
            return "That code answers another code, not the one on this device. Tap Start over on both devices."
        case .refused:
            return "Refused: that code wasn't made by \(name) for you. Nearby only works between two contacts, each in the chat with the other."
        case .noNetwork:
            return "No local network found. Join the same wifi or hotspot as the other device, then try again."
        case .noCode:
            return "This device couldn't make a code for a nearby chat."
        }
    }
}

// MARK: - The chat

/// A chat with one contact over the local network, with no server.
///
/// The class is the app half of the web p2p.svelte.ts: what it does with
/// the codes, what it sends over the channel, and what it tells the
/// screen.
@MainActor
public final class NearChat: ObservableObject {
    /// The contact public key.
    public let peer: String
    /// The name the screen calls them by.
    public let peerName: String

    /// Where the chat is.
    @Published public var state: NearState = .idle
    /// The messages of the chat.
    @Published public var messages: [NearMessage] = []
    /// Whether the other side is typing.
    @Published public var typing = false
    /// What went wrong, in the words of the web.
    @Published public var error = ""
    /// Whether the two failed to find each other: the screen says why.
    @Published public var failed = false
    /// The code on the screen now: my offer, or my answer.
    @Published public var code: String?

    /// The key the two accounts share (32 bytes).
    private let key: Data
    /// My account key, 32 bytes: the tag of my codes names me.
    private let myKey: Data
    /// Their account key, 32 bytes: the tag of their codes names them.
    private let peerKey: Data
    /// The connection.
    private var pc: RTCPeer?
    /// The bytes of my own offer: the answer has to cover it, or it
    /// would answer any offer.
    private var myOffer: Data?
    /// The bytes of their offer: my answer names it.
    private var theirOffer: Data?
    /// The wait for the code to be scanned (the web five minutes).
    private var waitTask: Task<Void, Never>?
    /// The channel of the data, with what a file transfer needs of it.
    private var channel: NearChannel?
    /// The file that is coming in, and the message it is in.
    private var incoming: (asm: P2pFileAssembler, id: String)?
    /// The files going out: one at a time per side.
    private var sending: Task<Void, Never>?

    /// - Parameters:
    ///   - peer: the contact public key (base64url).
    ///   - peerName: the name the screen calls them by.
    ///   - key: the key the two accounts share (32 bytes).
    ///   - myPub: my own account key (base64url).
    public init(peer: String, peerName: String, key: Data, myPub: String) {
        self.peer = peer
        self.peerName = peerName
        self.key = key
        self.myKey = Base64URL.decode(myPub) ?? Data()
        self.peerKey = Base64URL.decode(peer) ?? Data()
    }

    // MARK: The codes

    /// My code: the offer, sealed, for the other side to scan.
    ///
    /// nil when it could not be made: the reason is in `error`.
    public func myOfferText() async -> String? {
        error = ""
        startOver()
        let peer = newPeer()
        pc = peer
        state = .offering
        do {
            let sdp = try await peer.makeOffer()
            guard let desc = nearDesc(from: sdp) else { throw NearError.noCode }
            // No address at all: the other side would have nothing to
            // connect to, and I nothing to connect from.
            guard !desc.cands.isEmpty else { throw NearError.noNetwork }
            guard let made = sealNear(desc, key: key, from: myKey, to: peerKey, offer: nil)
            else { throw NearError.noCode }
            myOffer = made.bytes
            code = made.text
            waitForTheScan()
            return made.text
        } catch let e as NearError {
            self.error = e.message(for: peerName)
            state = .closed
            return nil
        } catch {
            self.error = NearError.noCode.message(for: peerName)
            state = .closed
            return nil
        }
    }

    /// Their offer: the answer is made, and its code is returned for them
    /// to scan.
    ///
    /// - Parameter text: the code, as it was scanned or pasted.
    /// - Returns: my answer, sealed.
    public func takeOffer(_ text: String) async throws -> String {
        error = ""
        let desc: NearDesc
        let theirs: Data
        switch openNear(text, key: key, from: peerKey, to: myKey, offer: nil) {
        case .other: throw NearError.notACode
        case .forged: throw NearError.refused
        case .ok(let d, let bytes):
            desc = d
            theirs = bytes
        }
        let full = nearFullSdp(desc)
        // Theirs stands, mine goes (the web: both sides tapped Show).
        startOver()
        let peer = newPeer()
        pc = peer
        state = .answering
        let answer = try await peer.takeOffer(full)
        guard let mine = nearDesc(from: answer) else { throw NearError.noCode }
        guard !mine.cands.isEmpty else { throw NearError.noNetwork }
        // The answer names the offer it answers, so it cannot be used
        // with any other.
        guard let made = sealNear(mine, key: key, from: myKey, to: peerKey, offer: theirs)
        else { throw NearError.noCode }
        theirOffer = theirs
        code = made.text
        waitForTheScan()
        return made.text
    }

    /// Their answer to my offer: the two find each other.
    ///
    /// - Parameter text: the code, as it was scanned or pasted.
    public func takeAnswer(_ text: String) async throws {
        error = ""
        guard let offer = myOffer else { throw NearError.stale }
        let desc: NearDesc
        switch openNear(text, key: key, from: peerKey, to: myKey, offer: offer) {
        case .other: throw NearError.notACode
        case .forged: throw NearError.stale
        case .ok(let d, _):
            desc = d
        }
        let full = nearFullSdp(desc)
        guard let peer = pc else { throw NearError.noCode }
        state = .connecting
        try await peer.takeAnswer(full)
        waitForTheConnection()
    }

    /// Start over: the code is gone and the connection with it.
    public func startOver() {
        waitTask?.cancel()
        waitTask = nil
        pc?.close()
        pc = nil
        channel = nil
        myOffer = nil
        theirOffer = nil
        code = nil
        typing = false
        failed = false
        if state != .closed { state = .idle }
    }

    // MARK: The chat

    /// Sends a message of the chat.
    ///
    /// false when the channel is not open or the text is too long: then
    /// the words stay in the field.
    @discardableResult
    public func send(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        guard let frame = p2pEncodeFrame(.message(id: id, text: body, ts: ts, re: nil)) else { return false }
        guard let peer = pc, peer.isChannelOpen else { return false }
        peer.send(frame)
        messages.append(NearMessage(id: id, text: body, mine: true, at: Date()))
        typing = false
        return true
    }

    /// My reaction to a message of the chat (an empty one takes it back).
    @discardableResult
    public func react(_ id: String, _ e: String) -> Bool {
        guard let frame = p2pEncodeFrame(.react(id: id, e: e)) else { return false }
        guard let peer = pc, peer.isChannelOpen else { return false }
        peer.send(frame)
        setReaction(id, e)
        return true
    }

    /// Tells the other side that I am typing (or that I stopped).
    ///
    /// This frame is the app own: the web has no typing frame, and
    /// ignores this one.
    public func sendTyping(_ on: Bool) {
        guard let peer = pc, peer.isChannelOpen,
              let frame = p2pEncodeFrame(.typing(on))
        else { return }
        peer.send(frame)
    }

    // MARK: The files

    /// Sends a file: it shows at once and goes out after the files already on
    /// their way (the web's sendFile).
    ///
    /// - Parameter url: the file that was picked.
    public func sendFile(_ url: URL) async {
        guard let peer = pc, peer.isChannelOpen else {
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
        // The memory of the files that are here has to fit before this one.
        makeRoom(head.size)
        let file = NearFile(kind: head.kind, mime: head.mime, size: head.size, name: head.name,
                            w: head.w, h: head.h, dur: head.dur, done: 0, bytes: prepared.bytes)
        messages.append(NearMessage(id: id, text: "", mine: true, at: Date(), file: file))
        if head.kind == .video { setThePoster(id, prepared.bytes) }
        // One file at a time per side: the next one waits for this one.
        let before = sending
        sending = Task { [weak self] in
            await before?.value
            await self?.pump(frame: frame, bytes: prepared.bytes, id: id)
        }
    }

    /// The header, then the bytes in 16 KB frames, never more than about 1 MB
    /// waiting in the channel (the web's pump).
    private func pump(frame: String, bytes: Data, id: String) async {
        guard let channel, channel.isOpen else {
            failFile(id)
            return
        }
        channel.send(text: frame)
        var at = 0
        while at < bytes.count {
            // Too much is waiting: the channel is given a moment to send it.
            while channel.isOpen && channel.buffered > nearSendHighBytes {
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
    /// bytes can not be told apart any more (the web's onFileHead).
    private func onFileHead(_ head: P2pFileHead) {
        failIncoming()
        makeRoom(head.size)
        guard let asm = P2pFileAssembler(head: head) else { return }
        let file = NearFile(kind: head.kind, mime: head.mime, size: head.size, name: head.name,
                            w: head.w, h: head.h, dur: head.dur, wave: head.wave, done: 0, bytes: nil)
        messages.append(NearMessage(id: head.id, text: "", mine: false, at: Date(), file: file))
        incoming = (asm, head.id)
    }

    /// The bytes of the file that is coming in (the web's onBytes).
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

    /// The file that was coming is dropped (the web's failIncoming).
    private func failIncoming() {
        if let incoming { failFile(incoming.id) }
        incoming = nil
    }

    /// Before another `size` bytes are held: the oldest files go until all
    /// fit under the limit (the web's makeRoom).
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

    /// The chat ends.
    public func close() {
        if let peer = pc, peer.isChannelOpen, let frame = p2pEncodeFrame(.end) {
            peer.send(frame)
        }
        waitTask?.cancel()
        waitTask = nil
        sending?.cancel()
        sending = nil
        incoming = nil
        // The files go with the chat: they were never on the disk, and they
        // are not kept in the memory either (the web's clearMessages).
        for at in messages.indices {
            guard var file = messages[at].file else { continue }
            file.bytes = nil
            file.gone = true
            messages[at].file = file
        }
        pc?.close()
        pc = nil
        channel = nil
        state = .closed
    }

    // MARK: The connection

    /// The connection, made once for this chat.
    ///
    /// No server is asked for: not even a STUN one, so the only addresses
    /// that go into the code are the ones of this network.
    private func newPeer() -> RTCPeer {
        let peer = RTCPeer(label: "cha7", relay: .direct, relays: [], media: .data, stun: false)
        peer.onMessage = { [weak self] data in
            Task { @MainActor in self?.receive(data) }
        }
        peer.onState = { [weak self] state in
            Task { @MainActor in self?.onState(state) }
        }
        channel = NearChannel(peer: peer)
        return peer
    }

    /// What came over the channel.
    ///
    /// The frames are text and the bytes of a file are not: a frame is read
    /// first, and what is left is the bytes of the file that is coming in.
    /// (The web tells the two apart with the binary flag of the channel; the
    /// app's channel hands over only the bytes.)
    private func receive(_ data: Data) {
        if let text = String(data: data, encoding: .utf8), text.first == "{",
           let frame = p2pParseFrame(text) {
            handle(frame)
            return
        }
        onBytes(data)
    }

    /// One frame that arrived.
    private func handle(_ frame: P2pFrame) {
        switch frame {
        case .message(let id, let body, let ts, _):
            let at = Date(timeIntervalSince1970: Double(ts) / 1000)
            messages.append(NearMessage(id: id, text: body, mine: false, at: at))
            // The other side is told it arrived.
            if let ack = p2pEncodeFrame(.ack(id: id)) { pc?.send(ack) }
        case .file(let head):
            onFileHead(head)
        case .ack(let id):
            markDelivered(id)
        case .react(let id, let e):
            setReaction(id, e)
        case .typing(let on):
            typing = on
        case .end:
            close()
        }
    }

    /// What the connection says.
    private func onState(_ state: RTCState) {
        switch state {
        case .connected:
            self.state = .open
            waitTask?.cancel()
            waitTask = nil
        case .connecting, .reconnecting:
            // The answer is still on the screen: that is what the screen
            // says, and the connection is not looking for it yet.
            if self.state == .offering || self.state == .idle { self.state = .connecting }
        case .failed:
            failed = true
            if self.state != .closed { self.state = .closed }
        case .closed:
            if self.state != .closed { self.state = .closed }
        default:
            break
        }
    }

    /// A message of mine is marked as arrived.
    private func markDelivered(_ id: String) {
        guard let at = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[at].delivered = true
    }

    /// The reaction to a message.
    private func setReaction(_ id: String, _ e: String) {
        guard let at = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[at].reaction = e.isEmpty ? nil : e
    }

    /// The code waits five minutes to be scanned (the web NEAR_WAIT_MS).
    private func waitForTheScan() {
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(5 * 60 * 1000))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    /// The two have twenty seconds to find each other (the web CONNECT_MS).
    private func waitForTheConnection() {
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(connectMs))
            guard !Task.isCancelled else { return }
            guard let self, self.state != .open else { return }
            self.failed = true
            self.state = .closed
        }
    }
}