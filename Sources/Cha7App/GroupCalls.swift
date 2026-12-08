// Group voice calls: the mesh of connections between the members of a group.
//
// The web client has this in `web/src/lib/groupcall.svelte.ts`, and the pure
// rules in `web/src/lib/groupcall.ts` (they are the core's, in
// `Cha7Core/CallRules.swift`, and they are used here, not rewritten). This is
// the same state machine with the app's own pieces: the peer connection of
// `RTC.swift` and the frames of `Cha7Core/CallVideo.swift`.
//
// There is no media server: every two people in the call have one connection
// of their own (a mesh: 6 connections for 4 people), each set up like a 1:1
// call: one offer and one answer, sealed envelopes through the inboxes, the
// whole SDP, no trickle ICE. The DTLS fingerprint is in those envelopes, so
// every connection is encrypted and authenticated end to end. STUN, TURN and
// "relay only" as for 1:1 calls.
//
// Signalling (payload `gcall`, one envelope per member, like a group message):
//   ring    I start a call: every member's devices ring (push as for 1:1)
//   join    I am in the call (I answered, or came later)
//   offer   whoever is in the call answers a ring or join with an offer
//   answer  ... and the one who came in answers each offer
//   leave   I am out, to someone the connection's own channel can't reach
//   end     I was the last one: the call is over (ringing stops)
// So the one who comes in never offers, and two people only offer to each
// other when they came in at the same moment: then the lower key's offer
// stands (`takeTheirOffer`). Hanging up goes over each connection's data
// channel ("end"), as does "my microphone is muted"; neither needs the server.
//
// Starting and joining are one button. A device that knows of a call in the
// group joins it; one that doesn't start one, and if a call was on after all,
// the people in it take the ring as a join. A call ends for me when nobody is
// connected to me any more; whoever is left last tells the group.
//
// One call at a time on a device, 1:1 or group. Nothing is stored: how a call
// ended is a line in the group's chat (the notes).

import Foundation
import SwiftUI
import WebRTC
import Cha7Core

/// One member of the call, as this device sees it.
public struct GroupCallMember: Identifiable, Sendable, Equatable {
    public var id: String { pub }
    public var pub: String
    public var name: String
    /// Whether the connection with this member is up.
    public var connected: Bool
    /// Whether this member's microphone is muted (they say so over the channel).
    public var muted: Bool
    /// Whether this member is speaking right now.
    public var speaking: Bool

    public init(pub: String, name: String, connected: Bool, muted: Bool, speaking: Bool) {
        self.pub = pub; self.name = name
        self.connected = connected; self.muted = muted; self.speaking = speaking
    }
}

/// The call of a group, as this device sees it.
public struct GroupCallInfo: Identifiable, Sendable, Equatable {
    public var id: String { group }
    public var group: String
    /// The name of the group, for the title.
    public var title: String
    /// I started it.
    public var out: Bool
    /// The state: calling (my call is out), ringing (they call me), connecting, connected, reconnecting.
    public var state: GroupCallState
    /// When the audio first connected (0: never).
    public var since: Double
    /// Whether my microphone is muted.
    public var muted: Bool
    /// The members, mine included.
    public var members: [GroupCallMember]

    public init(group: String, title: String, out: Bool, state: GroupCallState,
                since: Double, muted: Bool, members: [GroupCallMember]) {
        self.group = group; self.title = title; self.out = out; self.state = state
        self.since = since; self.muted = muted; self.members = members
    }
}

/// The state of a group call.
public enum GroupCallState: String, Sendable, Equatable {
    /// My call is out; the members' devices ring.
    case calling
    /// They call me.
    case ringing
    /// I am in the call; nobody is connected to me yet.
    case connecting
    /// At least one member was reached.
    case connected
    /// The path dropped; it is being looked for.
    case reconnecting
}

/// Why the last call of a group ended (the line the chat shows).
public struct GroupCallNote: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// It rang and nobody took it.
        case missed
        /// They said no.
        case declined
        /// Nobody joined my ring.
        case noanswer
        /// It ended normally.
        case ended
        /// It could not be set up.
        case failed
        /// The path was lost for good.
        case lost
        /// I came to a call that had ended.
        case over
        /// It could not be sent.
        case nosend
        /// Only a relay was allowed and there was none.
        case norelay
        /// There is no microphone.
        case nomic
    }
    public var kind: Kind
    /// Seconds talked (0 if it never connected).
    public var secs: Double

    public init(kind: Kind, secs: Double) {
        self.kind = kind; self.secs = secs
    }

    /// The line the group's chat shows about this call (the web's
    /// `groupCallLine`).
    public var line: String {
        switch kind {
        case .ended: return "Group call, \(callLength(secs: secs))"
        case .lost: return "Group call lost, \(callLength(secs: secs))"
        case .missed: return "Missed group call"
        case .noanswer: return "Nobody joined the group call."
        case .over: return "The group call is over."
        case .failed: return "Couldn't connect to the group call. Try again."
        case .declined: return "Call declined"
        case .nosend: return "Couldn't start the group call. Check your connection."
        case .norelay: return "Relay only is on, but the relay isn't available right now, so the group call didn't start."
        case .nomic: return "No microphone, or it is blocked. Allow it for cha7 in the system settings."
        }
    }
}

/// The group calls of this device: one at a time.
@MainActor
public final class GroupCalls: ObservableObject {
    /// The call on this device (ringing, being set up or running), or nil.
    @Published public var call: GroupCallInfo?
    /// Why the last call of each group ended (shown once, never stored).
    @Published public var notes: [String: GroupCallNote] = [:]
    /// A problem to show on the call screen.
    @Published public var error: String = ""
    /// Who rang (a call that is ringing here): their key. The app knows
    /// their name.
    @Published public var ringingBy: String?
    /// The members of the group that are not in the call: the call screen
    /// shows them too.
    @Published public var away: [GroupCallMember] = []
    /// "Relay only" is on: my IP addresses never reach the others.
    @Published public var relayOnlyOn: Bool = false
    /// What the system says about my microphone while the call is on.
    @Published public var micNote = ""
    /// The watcher of the microphone's permission.
    private let mic = MicWatcher()

    /// My own public key: it decides who wins when both offer at once.
    /// It is known when the account is, and the model may be made before it.
    public var myPub: String
    /// Sends one signalling envelope now, to one member.
    private let signal: (String, Payload.GroupCallPayload, Bool) async -> Bool
    /// TURN relays (short-lived credentials from the server), or [] for STUN only.
    private let relays: (Bool) async -> [RTCIceServer]
    /// "Relay only": my IP addresses never reach the contact.
    private let relayOnly: () -> Bool
    /// The members a call in this group goes to (and may come from), without me.
    private let membersOf: (String) -> [String]

    /// The call being set up or running.
    private var cur: GroupCallLive?
    /// Session ids already handled: a replayed one does not ring again.
    private var seen: Set<String> = []
    /// Groups with a call on, as far as this device heard: group id -> when
    /// it heard. Not stored.
    private var live: [String: Double] = [:]

    public init(myPub: String,
                /// Sends one signalling envelope now, to one member. No outbox: a late one is useless. `ring`: their closed apps show "Incoming call".
                signal: @escaping (String, Payload.GroupCallPayload, Bool) async -> Bool,
                /// TURN relays (short-lived credentials from the server), or [] for STUN only. `fresh`: do not trust a cached empty answer.
                relays: @escaping (Bool) async -> [RTCIceServer],
                /// "Relay only": my IP addresses never reach the contact.
                relayOnly: @escaping () -> Bool,
                /// The members a call in this group goes to (and may come from), without me. [] : not a group of mine, or nobody else.
                members: @escaping (String) -> [String]) {
        self.myPub = myPub
        self.signal = signal
        self.relays = relays
        self.relayOnly = relayOnly
        self.membersOf = members
    }

    /// Whether a call in this group is on (or ringing) on this device.
    public var busy: Bool { call != nil }

    /// Takes the note of the last call of this group away: the chat's
    /// banner has a cross that puts it away.
    public func clearNote(_ group: String) {
        notes.removeValue(forKey: group)
    }

    /// Is a call on in this group, as far as this device heard? (The call
    /// button then says "Join".)
    public func isLive(_ group: String) -> Bool {
        stillLive(since: live[group], now: Date().millisSinceEpoch)
    }

    /// I am out of this group, or it is gone: its call ends here and is
    /// forgotten.
    public func forget(_ group: String) {
        if cur?.g == group { end(group: group) }
        live[group] = nil
    }

    // ---------- starting, joining, answering ----------

    /// Starts a call in a group. Returns false when the group cannot be
    /// called (the reason is in `error`).
    @discardableResult
    public func start(group: String, title: String) async -> Bool {
        error = ""
        if let cur {
            if cur.g != group {
                error = "You're already in a call. End it first."
                return false
            }
            // A call of this group is ringing here: this button answers it.
            if call?.state == .ringing && !cur.accepted {
                await accept(group: group)
            }
            return true
        }
        // Who may be called: nobody else yet, or the group is too big.
        let others = membersOf(group)
        let block = groupCallBlock(listed: others.count + 1, others: others.count)
        if !block.isEmpty {
            error = block
            return false
        }
        // A call that is on there (as far as this device heard) is joined;
        // one that is not is started, and everybody's devices ring.
        let ring = !isLive(group)
        let s = begin(group: group, title: title, sid: newSid(),
                     state: ring ? .calling : .connecting, out: ring, by: myPub)
        await enter(s)
        return true
    }

    /// Answers the call of a group that is ringing.
    public func accept(group: String) async {
        guard let s = cur, s.g == group, call?.state == .ringing, !s.accepted else { return }
        error = ""
        s.accepted = true
        quiet(s)
        s.state = .connecting
        publish(s)
        await enter(s)
    }

    /// Declines the call of a group that is ringing.
    public func decline(group: String) {
        guard let s = cur, s.g == group, call?.state == .ringing, !s.accepted else { return }
        tell(myPub, s, .leave)  // my other devices stop ringing too
        finish(s, nil)
    }

    /// Ends the call (for everybody).
    public func end(group: String) {
        guard let s = cur, s.g == group else { return }
        if call?.state == .ringing && !s.accepted {
            decline(group: group)
            return
        }
        // Over each connection's channel if it is there, else by signalling.
        for l in s.links where !l.conn.sendFrame(.end) {
            tell(l.peer, s, .leave)
        }
        // I rang and nobody came: their devices stop ringing.
        if s.ring && s.ready && s.links.isEmpty && s.connectedAt == 0 {
            tellEnd(s)
        } else if s.links.count <= 1 && s.ready {
            // With one other person in it, the call ends with me.
            live[s.g] = nil
        }
        finish(s, s.connectedAt > 0 ? .ended : nil)
    }

    /// Mutes or unmutes my microphone.
    public func toggleMute(group: String) {
        guard let s = cur, s.g == group else { return }
        let on = !s.muted
        s.muted = on
        for l in s.links {
            l.conn.setMuted(on)
            l.conn.sendFrame(.mute(on: on))
        }
        if on { s.speaking = false }
        publish(s)
    }

    /// Microphone, relay servers, then the group is told: from there the
    /// people in the call send their offers.
    private func enter(_ s: GroupCallLive) async {
        // The microphone first: nothing goes out without it.
        guard await RTCPeer.requestMicrophone() else {
            if gone(s) || call == nil { return }
            if !s.accepted {
                finish(s, .nomic)
                return
            }
            // Back to the ringing screen (silent now) with the reason:
            // Accept can be tried again.
            s.accepted = false
            s.state = .ringing
            publish(s)
            error = "No microphone."
            return
        }
        if gone(s) { return }
        quiet(s)
        let only = relayOnly()
        let ice = await relaysNow(only)
        if gone(s) { return }
        if only && ice.isEmpty {
            finish(s, .norelay)
            return
        }
        let to = membersOf(s.g)
        if to.isEmpty {
            finish(s, nil)  // the group changed meanwhile
            return
        }
        s.ice = ice
        s.only = only
        s.ready = true
        relayOnlyOn = only
        s.timer = schedule(s, after: s.ring ? ringAnswerMs : joinMs) { this in self.waited(this) }
        let payload = s.ring
            ? Payload.GroupCallPayload(g: s.g, kind: .ring, sid: s.sid)
            : Payload.GroupCallPayload(g: s.g, kind: .join, sid: newSid())
        var sent = 0
        for m in to {
            if await signal(m, payload, s.ring) { sent += 1 }
        }
        if gone(s) { return }
        if sent == 0 {
            // Nobody was told: the call could not be started.
            finish(s, .nosend)
            return
        }
        live[s.g] = live[s.g] ?? Date().millisSinceEpoch
        if s.ring {
            // My call is out: the quiet tone that says it is ringing there.
            CallRing.shared.start(.outgoing)
        } else {
            tell(myPub, s, .join)  // answered here: my other devices stop ringing
        }
    }

    /// The wait for the first person is over.
    private func waited(_ s: GroupCallLive) {
        if gone(s) { return }
        s.timer = nil
        if s.links.isEmpty { alone(s) }
    }

    /// Nobody is connected and nobody is on the way.
    private func alone(_ s: GroupCallLive) {
        if s.ring {
            // Nobody answered my ring: their devices stop ringing (and show a
            // missed call).
            tellEnd(s)
            finish(s, .noanswer)
            return
        }
        // Someone sent an offer but it did not connect: the call may well be
        // on. Nobody did: it is over.
        if !s.tried { live[s.g] = nil }
        finish(s, s.tried ? .failed : .over)
    }

    // ---------- the connections of the mesh ----------

    /// One connection of the mesh: me and one other person.
    private func link(_ s: GroupCallLive, peer: String, sid: String, out: Bool) -> GroupLink {
        if let old = s.link(peer) {
            close(s, old)  // they came in again: the old connection is of no use
        }
        let conn = RTCPeer(label: "call", relay: s.only ? .only : .direct, relays: s.ice, media: .voice)
        let l = GroupLink(peer: peer, sid: sid, out: out, conn: conn)
        conn.onState = { [weak self] state in
            Task { @MainActor in self?.onConnection(s, l, state) }
        }
        conn.onFrame = { [weak self] frame in
            Task { @MainActor in self?.onFrame(s, l, frame) }
        }
        s.links.append(l)
        s.tried = true
        publish(s)
        return l
    }

    /// Someone said ring or join while I am in the call: my offer goes to them.
    private func offerTo(_ s: GroupCallLive, peer: String) {
        let l = link(s, peer: peer, sid: newSid(), out: true)
        Task { @MainActor in
            do {
                let sdp = try await l.conn.makeOffer()
                if dead(s, l) { return }
                if sdp.count > Cha7Protocol.maxSdpChars { throw RTCError.noSdp }
                l.timer = schedule(s, after: linkAnswerMs) { this in self.drop(this, l, .lost) }
                await signal(peer, Payload.GroupCallPayload(g: s.g, kind: .offer, sid: l.sid, sdp: sdp), false)
            } catch {
                drop(s, l, .lost)
            }
        }
    }

    /// An offer from someone in the call I just came into (or who came in when I did).
    private func answerTo(_ s: GroupCallLive, peer: String, sid: String, offer: String) {
        if seen.contains(sid) { return }  // the same offer again
        seen.insert(sid)
        // We both offered: one gives way (the lower key's offer stands).
        let old = s.link(peer)
        if !takeTheirOffer(me: myPub, peer: peer, mine: old.map { (out: $0.out, step: $0.step) }) { return }
        let l = link(s, peer: peer, sid: sid, out: false)
        l.step = .answering
        Task { @MainActor in
            do {
                let answer = try await l.conn.takeOffer(offer)
                if dead(s, l) { return }
                if answer.count > Cha7Protocol.maxSdpChars { throw RTCError.noSdp }
                await signal(peer, Payload.GroupCallPayload(g: s.g, kind: .answer, sid: sid, sdp: answer), false)
                if dead(s, l) || l.connectedAt > 0 { return }
                l.step = .connecting
                l.timer = schedule(s, after: Double(connectMs)) { this in self.drop(this, l, .lost) }
            } catch {
                drop(s, l, .lost)
            }
        }
    }

    /// The state of one connection changed.
    private func onConnection(_ s: GroupCallLive, _ l: GroupLink, _ state: RTCState) {
        if dead(s, l) || call == nil { return }
        switch state {
        case .connected:
            l.timer?.cancel()
            l.timer = nil
            if l.connectedAt == 0 { l.connectedAt = Date().millisSinceEpoch }
            l.step = .connected
            if s.connectedAt == 0 {
                // The first person is there: the call is on.
                quiet(s)
                s.connectedAt = l.connectedAt
                s.state = .connected
                s.meter = Task { @MainActor in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(Int(meterMs)))
                        guard !Task.isCancelled else { return }
                        await self.measure(s)
                    }
                }
            }
            publish(s)
        case .reconnecting:
            // The path dropped (Wi-Fi to mobile data, a tunnel): it is looked
            // for a while before that person is taken to be gone.
            guard l.connectedAt > 0 else { break }
            l.step = .reconnecting
            if l.timer == nil {
                l.timer = schedule(s, after: reconnectMs) { this in self.drop(this, l, .lost) }
            }
            if !s.links.contains(where: { $0.step == .connected }) { s.state = .reconnecting }
            publish(s)
        default:
            break
        }
    }

    /// A frame that arrived over the connection's own channel.
    private func onFrame(_ s: GroupCallLive, _ l: GroupLink, _ frame: CallFrame) {
        if dead(s, l) { return }
        switch frame {
        case .end:
            drop(s, l, .left)
        case .mute(let on):
            l.muted = on
            if on { l.speaking = false }
            publish(s)
        default:
            break  // the group call is voice only: no camera, no screen
        }
    }

    /// Closes one connection. Nothing is decided here about the call.
    private func close(_ s: GroupCallLive, _ l: GroupLink) {
        l.timer?.cancel()
        l.timer = nil
        l.conn.close()
        if let at = s.links.firstIndex(where: { $0 === l }) { s.links.remove(at: at) }
    }

    /// One person is out of my call. `left`: they hung up. `lost`: the
    /// connection to them did not come up, or broke. With nobody left the
    /// call is over for me; if the last one hung up, I am the last and tell
    /// the group.
    private func drop(_ s: GroupCallLive, _ l: GroupLink, _ why: GroupDrop) {
        if dead(s, l) { return }
        close(s, l)
        publish(s)
        if !s.links.isEmpty { return }
        if s.connectedAt > 0 {
            if why == .left { tellEnd(s, except: l.peer) }
            finish(s, why == .left ? .ended : .lost)
            return
        }
        // Nobody was reached yet. While the wait for the first one runs,
        // someone else may still come.
        if s.timer == nil { alone(s) }
    }

    // ---------- who is speaking ----------

    /// The level of the voice that comes in on this connection (0..1), or nil
    /// when the system does not say.
    private func levelOf(_ l: GroupLink) async -> Double? {
        let stats = await l.conn.stats()
        return statsLevel(stats, "inbound-rtp")
    }

    /// Measures the voices: who is speaking.
    private func measure(_ s: GroupCallLive) async {
        if gone(s) { return }
        let now = Date().millisSinceEpoch
        var changed = false
        for l in s.links where l.step == .connected {
            l.loud = loudAt(was: l.loud, level: await levelOf(l), now: now)
            let on = !l.muted && isSpeaking(lastLoud: l.loud, now: now)
            if on != l.speaking {
                l.speaking = on
                changed = true
            }
        }
        if gone(s) { return }
        // My own voice, half as often: from any connection that sends it.
        s.ticks += 1
        if s.ticks % 2 == 1 {
            if changed { publish(s) }
            return
        }
        var mine = s.speaking
        if let l = s.links.first(where: { $0.step == .connected }) {
            let stats = await l.conn.stats()
            if gone(s) { return }
            s.loud = loudAt(was: s.loud, level: statsLevel(stats, "media-source"), now: now)
            mine = !s.muted && isSpeaking(lastLoud: s.loud, now: now)
        }
        if mine != s.speaking {
            s.speaking = mine
            changed = true
        }
        if changed { publish(s) }
    }

    /// The loudest audio level in what the statistics give: `inbound-rtp`
    /// for a voice that comes in, `media-source` for my own microphone.
    /// nil: the system does not say.
    private func statsLevel(_ stats: [JSONValue], _ type: String) -> Double? {
        var best: Double?
        for entry in stats {
            guard entry["type"]?.stringValue == type else { continue }
            if let kind = entry["kind"]?.stringValue, kind != "audio" { continue }
            guard let level = entry["audioLevel"]?.numberValue, level.isFinite else { continue }
            best = max(best ?? 0, level)
        }
        return best
    }

    // ---------- the signalling from the others ----------

    /// A signalling payload that arrived. `age`: how long ago the server
    /// took it, ms. `late`: too old to act on.
    public func onSignal(from: String, group: String, payload: Payload.GroupCallPayload, age: Double, late: Bool) {
        let s = cur?.g == group ? cur : nil
        let state = call?.state
        if from == myPub {
            // Another device of mine answered or declined: this one stops ringing.
            if !late, let s, state == .ringing, !s.accepted,
               payload.kind == .join || payload.kind == .leave {
                finish(s, nil)
            }
            return
        }
        if !membersOf(group).contains(from) { return }
        switch payload.kind {
        case .ring:
            if seen.contains(payload.sid) { return }
            seen.insert(payload.sid)
            if seen.count > 200 { seen.removeAll() }
            live[group] = live[group] ?? (Date().millisSinceEpoch - age)
            // I am in this group's call (we both started one, or they did not
            // know of it): they come into mine.
            if let s {
                if !late && s.ready { offerTo(s, peer: from) }
                return
            }
            // It rang while this device was away, or while another call was on
            // here: a missed call (it can still be joined).
            if late || cur != nil {
                notes[group] = GroupCallNote(kind: .missed, secs: 0)
                return
            }
            ring(group: group, sid: payload.sid, by: from, ms: ringLeft(age: age))
        case .end:
            guard let s else {
                live[group] = nil
                return
            }
            if late { return }
            if state == .ringing && !s.accepted {
                // The call ended while it was still ringing here.
                live[group] = nil
                finish(s, .missed)
                return
            }
            if let l = s.link(from) {
                drop(s, l, .left)
            } else if !s.ring && s.links.isEmpty {
                // I came to a call that was just ending. (Not if I rang: that
                // is a new call, theirs was an old one.)
                live[group] = nil
                finish(s, .over)
            }
        case .join:
            if late { return }
            live[group] = live[group] ?? Date().millisSinceEpoch
            if let s, s.ready { offerTo(s, peer: from) }
        case .offer:
            if late { return }
            if let s, s.ready { answerTo(s, peer: from, sid: payload.sid, offer: payload.sdp ?? "") }
        case .answer:
            if late { return }
            guard let s, let l = s.link(from), l.out, l.sid == payload.sid, l.step == .offering else { return }
            l.timer?.cancel()
            l.timer = schedule(s, after: Double(connectMs)) { this in self.drop(this, l, .lost) }
            l.step = .connecting
            let answer = payload.sdp ?? ""
            Task { @MainActor in
                do {
                    try await l.conn.takeAnswer(answer)
                } catch {
                    self.drop(s, l, .lost)
                }
            }
        case .leave:
            if late { return }
            if let s, let l = s.link(from) { drop(s, l, .left) }
        }
    }

    /// A group call rings here for `ms`. Nothing is set up, and the
    /// microphone is not asked for, before Accept.
    private func ring(group: String, sid: String, by: String, ms: Double) {
        let s = begin(group: group, title: "", sid: sid, state: .ringing, out: false, by: by)
        s.timer = schedule(s, after: ms) { this in self.finish(this, .missed) }
        CallRing.shared.start(.incoming)
    }

    // ---------- leaving ----------

    /// One signalling envelope, now, to one member.
    private func tell(_ to: String, _ s: GroupCallLive, _ kind: Payload.GroupCallPayload.Kind) {
        Task { @MainActor in
            _ = await signal(to, Payload.GroupCallPayload(g: s.g, kind: kind, sid: newSid()), false)
        }
    }

    /// `end` to every member (but `except`, who just hung up and knows):
    /// the call is over, the devices that still ring stop.
    private func tellEnd(_ s: GroupCallLive, except: String? = nil) {
        for p in membersOf(s.g) where p != except {
            tell(p, s, .end)
        }
        live[s.g] = nil
    }

    /// Tears the call down on this device: every connection closed. `note`:
    /// what the group's chat says about it.
    private func finish(_ s: GroupCallLive, _ note: GroupCallNote.Kind?) {
        if gone(s) { return }
        cur = nil
        quiet(s)
        s.meter?.cancel()
        s.meter = nil
        for l in s.links { close(s, l) }
        s.links = []
        call = nil
        away = []
        ringingBy = nil
        error = ""
        mic.stop()
        micNote = ""
        if let note {
            let secs = s.connectedAt > 0 ? (Date().millisSinceEpoch - s.connectedAt) / 1000 : 0
            notes[s.g] = GroupCallNote(kind: note, secs: secs)
        }
    }

    // ---------- the pieces ----------

    /// The call starts.
    private func begin(group: String, title: String, sid: String, state: GroupCallState,
                       out: Bool, by: String) -> GroupCallLive {
        let s = GroupCallLive(g: group, title: title, sid: sid, state: state, out: out, by: by)
        cur = s
        seen.insert(sid)
        notes.removeValue(forKey: group)
        ringingBy = by
        call = GroupCallInfo(group: group, title: title, out: out, state: state,
                             since: 0, muted: false, members: [])
        // The system can take the microphone away while the call is on.
        mic.onChange = { [weak self] text in self?.micNote = text }
        mic.start()
        publish(s)
        return s
    }

    /// Stops the ring and the wait that goes with the call.
    private func quiet(_ s: GroupCallLive) {
        s.timer?.cancel()
        s.timer = nil
        CallRing.shared.stop()
    }

    /// The list for the call screen, from the connections as they are.
    private func publish(_ s: GroupCallLive) {
        if gone(s) { return }
        var members: [GroupCallMember] = [
            GroupCallMember(pub: myPub, name: Groups.shortKey(myPub),
                            connected: true, muted: s.muted, speaking: s.speaking)
        ]
        for l in s.links {
            members.append(GroupCallMember(pub: l.peer, name: Groups.shortKey(l.peer),
                                           connected: l.step == .connected, muted: l.muted,
                                           speaking: l.speaking))
        }
        // The members of the group that are not in the call: the call
        // screen shows them too.
        let out = membersOf(s.g).filter { s.link($0) == nil }.map {
            GroupCallMember(pub: $0, name: Groups.shortKey($0),
                            connected: false, muted: false, speaking: false)
        }
        var info = call ?? GroupCallInfo(group: s.g, title: s.title, out: s.out, state: s.state,
                                         since: s.connectedAt, muted: s.muted, members: members)
        info.state = s.state
        info.since = s.connectedAt
        info.muted = s.muted
        info.members = members
        if call != info { call = info }
        if away != out { away = out }
    }

    /// This call is no longer the current one.
    private func gone(_ s: GroupCallLive) -> Bool { cur !== s }

    /// This connection was replaced or dropped (or the whole call is over).
    private func dead(_ s: GroupCallLive, _ l: GroupLink) -> Bool {
        guard cur === s else { return true }
        guard let found = s.link(l.peer) else { return true }
        return found !== l
    }

    /// A timer that gives up when the call is over before it fires.
    private func schedule(_ s: GroupCallLive, after ms: Double, _ action: @escaping (GroupCallLive) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(ms)))
            guard !Task.isCancelled else { return }
            action(s)
        }
    }

    /// The relay servers, or none after the wait: a slow credential fetch
    /// must not leave the call hanging with nothing on screen.
    private func relaysNow(_ only: Bool) async -> [RTCIceServer] {
        let box = RelayBox()
        let wait = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(only ? relayOnlyWaitMs : relayWaitMs)))
            guard !Task.isCancelled else { return }
            box.servers = []
        }
        let servers = await relays(only)
        wait.cancel()
        return box.servers ?? servers
    }

    /// A session id: 16 random bytes, base64url.
    private func newSid() -> String {
        Base64URL.encode(cha7RandomBytes(16))
    }
}

/// The call being set up or running: the mesh of connections and what goes
/// with them.
@MainActor
private final class GroupCallLive {
    /// The group.
    let g: String
    /// The name of the group, when this device knows it.
    var title: String
    /// My ring's id, or (ringing here) theirs.
    let sid: String
    /// Where the call stands.
    var state: GroupCallState
    /// I started it.
    let out: Bool
    /// Who rang (ringing here).
    let by: String
    /// I started it: the members' devices ring, and I wait a minute for the first one.
    let ring: Bool
    /// Accept was tapped (the microphone prompt may still be open).
    var accepted = false
    /// The microphone is open, the relay servers are known, the group was told:
    /// connections can be made.
    var ready = false
    /// The relay servers to use.
    var ice: [RTCIceServer] = []
    /// Only a relay is allowed.
    var only = false
    /// The connections of the mesh, in the order they came.
    var links: [GroupLink] = []
    /// A connection was tried at least once.
    var tried = false
    /// The wait for the first person (or the ringing).
    var timer: Task<Void, Never>?
    /// When the first person was reached (0: never).
    var connectedAt: Double = 0
    /// The meter of the voices.
    var meter: Task<Void, Never>?
    /// When my own voice was last loud.
    var loud: Double = 0
    /// How many times the voices were measured.
    var ticks = 0
    /// I am speaking (not while muted).
    var speaking = false
    /// My microphone is muted.
    var muted = false

    init(g: String, title: String, sid: String, state: GroupCallState, out: Bool, by: String) {
        self.g = g; self.title = title; self.sid = sid; self.state = state
        self.out = out; self.by = by
        self.ring = out
    }

    /// The connection with that person, if there is one.
    func link(_ peer: String) -> GroupLink? {
        links.first { $0.peer == peer }
    }
}

/// One connection of the mesh: me and one other person.
@MainActor
private final class GroupLink {
    /// The other person.
    let peer: String
    /// Names this connection: an answer must carry it.
    let sid: String
    /// I made the offer.
    let out: Bool
    /// The connection itself.
    let conn: RTCPeer
    /// Where the connection stands.
    var step: LinkStep = .offering
    /// The timer that gives the connection up.
    var timer: Task<Void, Never>?
    /// When it connected (0: never).
    var connectedAt: Double = 0
    /// Their microphone is muted.
    var muted = false
    /// When their voice was last loud (0: never).
    var loud: Double = 0
    /// They are speaking.
    var speaking = false

    init(peer: String, sid: String, out: Bool, conn: RTCPeer) {
        self.peer = peer; self.sid = sid; self.out = out; self.conn = conn
    }
}

/// Why a connection of the mesh went away.
private enum GroupDrop {
    /// They hung up.
    case left
    /// The connection did not come up, or broke.
    case lost
}

/// The box of the relay race: the servers, or none when the wait is over.
@MainActor
private final class RelayBox {
    var servers: [RTCIceServer]?
}

/// I wait this long for the first one (as a 1:1 caller does).
private let ringAnswerMs: Double = Cha7Protocol.callRingMs + Cha7Protocol.callAnswerGraceMs
/// Joining a call this device heard of: someone in it must send an offer
/// within this long, or it is over.
private let joinMs: Double = 20_000
/// From my offer to their answer (they gather addresses first).
private let linkAnswerMs: Double = 30_000
/// A dropped connection gets this long to come back before that person is
/// taken to be gone.
private let reconnectMs: Double = 20_000
/// How often the voices are measured (who is speaking).
private let meterMs: Double = 250
/// The longest wait for the relay servers before going on with STUN only.
private let relayWaitMs: Double = 3_000
/// With "relay only" there is no going on without them: wait longer.
private let relayOnlyWaitMs: Double = 10_000
