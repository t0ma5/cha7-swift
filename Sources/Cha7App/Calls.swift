// The voice calls: the state machine of one call (the web's
// `web/src/lib/call.svelte.ts`), and what the screen shows.

// A call is a WebRTC audio connection straight between the two devices, set
// up like a P2P chat: two sealed envelopes carry the whole SDP (`call`,
// `callanswer`; no trickle ICE). The DTLS fingerprint is inside those
// envelopes, so the audio (DTLS-SRTP) is authenticated and encrypted end to
// end and needs no layer of its own. STUN finds a direct path; where there
// is none, a TURN relay carries the encrypted audio. "Relay only" applies
// here too. Nothing is stored: how a call ended is a line on screen.

// One call at a time (a group call counts, see `GroupCalls.swift`). A P2P
// chat can be open next to it (its own connection).

import Foundation
import SwiftUI
import WebRTC
import Cha7Core

/// The state of a call, as the app sees it.
public enum CallState: String, Sendable, Equatable {
    /// My call is out, nobody answered yet.
    case calling
    /// They are calling me.
    case ringing
    /// Answered, finding a path.
    case connecting
    /// The audio is through.
    case connected
    /// The path dropped; it is being looked for.
    case reconnecting
}

/// Why the last call with someone ended (shown once in the chat, never
/// stored).
public enum CallNoteKind: String, Sendable, Equatable {
    /// It rang and nobody took it.
    case missed
    /// They said no.
    case declined
    /// Nobody answered.
    case noanswer
    /// It ended normally.
    case ended
    /// It could not be set up.
    case failed
    /// The path was lost for good.
    case lost
    /// It could not be sent.
    case nosend
    /// Only a relay was allowed and there was none.
    case norelay
    /// There is no microphone.
    case nomic
}

/// The line the chat shows after a call.
public struct CallNote: Sendable, Equatable {
    public var kind: CallNoteKind
    /// Seconds talked (0 if it never connected).
    public var secs: Double
    public init(kind: CallNoteKind, secs: Double) {
        self.kind = kind; self.secs = secs
    }

    /// The line the chat shows about the last call with this person (the
    /// web's callNote).
    public var line: String {
        switch kind {
        case .missed: return "Missed call"
        case .declined: return "Call declined"
        case .noanswer: return "No answer"
        case .ended: return "Call ended · \(callDuration(secs: secs))"
        case .lost: return "Call lost · \(callDuration(secs: secs))"
        case .failed: return "Couldn't connect the call. Try again."
        case .nosend: return "Couldn't start the call. Check your connection."
        case .norelay: return "Relay only is on, but the relay isn't available right now, so the call didn't start."
        case .nomic: return "No microphone, or it is blocked. Allow it for cha7 in the system settings."
        }
    }
}

/// The call on screen.
public struct CallInfo: Sendable, Equatable {
    /// Who is on the other side.
    public var peer: String
    /// The session: it names this call and nothing else.
    public var sid: String
    /// I am the caller.
    public var out: Bool
    /// Where the call stands.
    public var state: CallState
    /// When the audio first connected (0: never).
    public var since: Double
    /// Whether my microphone is muted.
    public var muted: Bool
}

/// The calls of this device: one at a time.
@MainActor
public final class Calls: ObservableObject {

    /// The one call (ringing, being set up or running), or nil.
    @Published public var call: CallInfo?
    /// Why the last call with each contact ended.
    @Published public var notes: [String: CallNote] = [:]
    /// A problem to show on the call screen (microphone blocked, already in
    /// a call).
    @Published public var error = ""
    /// The call screen is folded to a bar, so the chats can be used during a
    /// call.
    @Published public var small = false
    /// The camera can be turned on: the call is connected and its channel is
    /// open.
    @Published public var canVideo = false
    /// My camera is on: the light of the call has a face to light.
    @Published public var camOn = false
    /// They said their camera is on.
    @Published public var peerCam = false
    /// What they send is their screen, not a camera.
    @Published public var peerScreen = false
    /// A line about the video (camera blocked, relay allowance used up).
    @Published public var camNote = ""
    /// The path goes through a relay (nil: not known).
    @Published public var relayed: Bool?
    /// What the system says about my microphone while the call is on.
    @Published public var micNote = ""
    /// The connection of the call that is on: the call screen reads the
    /// tracks of the cameras out of it (the web's `calls.video`).
    @Published public var conn: RTCPeer?
    /// My screen is being shared.
    @Published public var sharing = false
    /// The watcher of the microphone's permission.
    private let mic = MicWatcher()
    /// The light is on: a frame of one plain colour around the screen (the
    /// web's light). It starts off in every call.
    @Published public var lightOn = false
    /// How wide the frame is, and how warm it is.
    @Published public var lightPx = LightPrefs().px
    @Published public var lightK = LightPrefs().k
    /// The light's settings are open.
    @Published public var lightPanel = false

    /// Where the light's settings are kept (the web's LIGHT_KEY).
    static let lightKey = "cha7-ring-light"

    /// The call being set up or running.
    private var cur: Live?
    /// Session ids closed lately: a late answer to one gets an `end`, so the
    /// other side stops waiting.
    private var closed: Set<String> = []
    /// Session ids already handled: a replayed call does not ring again.
    private var seen: Set<String> = []
    /// Calls noted as missed because their offer came late, by session id.
    private var lateMissed: [String: String] = [:]

    /// My own public key: it decides who wins when both call at once.
    /// It is known when the account is, and the model may be made before it.
    public var myPub: String
    /// Sends one signalling payload now, as a normal sealed envelope. No
    /// outbox: a late call is useless.
    private let signal: @Sendable (String, Payload.P2pPayload) async -> Void
    /// TURN servers (short-lived credentials from the server), or [] for STUN
    /// only.
    private let relays: @Sendable (Bool) async -> [RTCIceServer]
    /// The "relay only" setting: my IP addresses never reach the contact.
    private let relayOnly: () -> Bool
    /// The server's relay allowance for the month is used up (it says so with
    /// the TURN credentials).
    private let relayFull: () -> Bool
    /// A group call is on (or ringing) on this device: one call at a time.
    private let busy: () -> Bool

    public init(myPub: String,
                signal: @escaping @Sendable (String, Payload.P2pPayload) async -> Void,
                relays: @escaping @Sendable (Bool) async -> [RTCIceServer],
                relayOnly: @escaping () -> Bool,
                relayFull: @escaping () -> Bool = { false },
                busy: @escaping () -> Bool = { false }) {
        self.myPub = myPub
        self.signal = signal
        self.relays = relays
        self.relayOnly = relayOnly
        self.relayFull = relayFull
        self.busy = busy
        // The brightness and the warmth of the light are this device's own,
        // like the web keeps them in localStorage.
        let saved = LightPrefs.parse(UserDefaults.standard.string(forKey: Calls.lightKey))
        self.lightPx = saved.px
        self.lightK = saved.k
    }

    /// Keeps the light's settings on this device.
    public func saveLight() {
        let prefs = LightPrefs(px: lightPx, k: lightK)
        lightPx = prefs.px
        lightK = prefs.k
        UserDefaults.standard.set(prefs.serialized(), forKey: Calls.lightKey)
    }

    /// Whether a call is on (or ringing) on this device.
    public var busyNow: Bool { cur != nil }

    // ---------- calling and answering ----------

    /// Calls `peer`. Asks for the microphone first; nothing is sent without
    /// it.
    public func start(peer: String) async {
        error = ""
        if let cur {
            small = false
            if cur.peer != peer {
                error = "You're already in a call. End it first."
            } else if !cur.out && !cur.accepted {
                await accept()
            }
            return
        }
        if busy() { return }
        let s = begin(peer: peer, sid: newSid(), out: true, state: .calling)
        // The microphone first: nothing goes out without it.
        guard await RTCPeer.requestMicrophone() else {
            finish(s, .nomic)
            return
        }
        if gone(s) { return }
        let only = relayOnly()
        let ice = await waitRelays(relays, relayOnly: only)
        // Ended, blocked or logged out meanwhile: do not send my addresses.
        if gone(s) { return }
        if only && ice.isEmpty {
            finish(s, .norelay)
            return
        }
        let peer = connect(s, ice: ice, only: only)
        do {
            let offer = try await peer.makeOffer()
            if gone(s) { return }
            if offer.count > Cha7Protocol.maxSdpChars { throw RTCError.noSdp }
            s.timer = schedule(s, after: answerMs) { this in self.giveUp(this) }
            await signal(s.peer, .call(sid: s.sid, sdp: offer))
            if !gone(s), call?.state == .calling { CallRing.shared.start(.outgoing) }
        } catch {
            finish(s, .nosend)
        }
    }

    /// Answers the call that is ringing. Asks for the microphone; if it is
    /// refused the call keeps ringing.
    public func accept() async {
        guard let s = cur, !s.out, !s.accepted else { return }
        error = ""
        s.accepted = true
        quiet(s)
        call?.state = .connecting
        guard await RTCPeer.requestMicrophone() else {
            // Back to the ringing screen (silent now) with the reason:
            // Accept can be tried again.
            if gone(s) || call == nil { return }
            s.accepted = false
            call?.state = .ringing
            error = "No microphone."
            return
        }
        if gone(s) { return }
        let only = relayOnly()
        let ice = await waitRelays(relays, relayOnly: only)
        if gone(s) { return }
        if only && ice.isEmpty {
            await tell(s.peer, .decline(sid: s.sid))
            finish(s, .norelay)
            return
        }
        let peer = connect(s, ice: ice, only: only)
        do {
            let answer = try await peer.takeOffer(s.offer)
            if gone(s) { return }
            if answer.count > Cha7Protocol.maxSdpChars { throw RTCError.noSdp }
            await signal(s.peer, .callAnswer(sid: s.sid, sdp: answer))
            // Both sides have the SDP now (unless the audio is already
            // through: a fast caller).
            if gone(s) || s.connectedAt > 0 { return }
            s.timer = schedule(s, after: Double(connectMs)) { this in self.finish(this, .failed) }
        } catch {
            finish(s, .failed)
        }
    }

    /// Declines the call that is ringing.
    public func decline() {
        guard let s = cur, !s.out, s.conn == nil else { return }
        Task { await tell(s.peer, .decline(sid: s.sid)) }
        finish(s, nil)
    }

    /// Ends the call for both sides (or declines one that is ringing).
    public func end() {
        guard let s = cur else { return }
        if !s.out && s.conn == nil && !s.accepted {
            decline()
            return
        }
        // Over the channel if it is there, else by signalling.
        if !(s.conn?.sendFrame(.end) ?? false) {
            Task { await tell(s.peer, .end(sid: s.sid)) }
        }
        finish(s, s.connectedAt > 0 ? .ended : nil)
    }

    /// Takes the note of the last call away: the chat's banner has a cross
    /// that puts it away (the web's delete of the note).
    public func clearNote(_ peer: String) {
        notes.removeValue(forKey: peer)
    }

    /// Mutes or unmutes my microphone.
    public func toggleMute() {
        guard let s = cur, var info = call else { return }
        info.muted.toggle()
        call = info
        s.conn?.setMuted(info.muted)
        s.conn?.sendFrame(.mute(on: info.muted))
    }
    // ---------- the signalling from the other side ----------

    /// A call payload from an accepted contact (the caller checked that).
    /// `decline` / `end` of a P2P chat come here too: the session id tells.
    /// `age`: how long ago the server took it. `late`: too old to act on.
    public func onSignal(from: String, payload: Payload.P2pPayload, age: Double = 0, late: Bool = false) {
        let s = cur
        let mine = s?.peer == from && s?.sid == payload.sid
        if late {
            // This device was away while it rang: a missed call, unless
            // another device of mine took it (`taken` comes after the offer).
            if payload.kind == "call", !seen.contains(payload.sid) {
                seen.insert(payload.sid)
                if s?.peer == from { return }
                notes[from] = CallNote(kind: .missed, secs: 0)
                lateMissed[payload.sid] = from
            } else if payload.kind == "taken", lateMissed[payload.sid] == from {
                lateMissed.removeValue(forKey: payload.sid)
                if notes[from]?.kind == .missed { notes.removeValue(forKey: from) }
            }
            if lateMissed.count > 50 { lateMissed.removeAll() }
            return
        }
        if payload.kind == "call" {
            if seen.contains(payload.sid) { return }
            seen.insert(payload.sid)
            // What is left of the ringing time (the offer may have waited for
            // this app to open).
            let left = ringLeft(age: age)
            let offer = payload.sdp ?? ""
            if let s, s.peer == from, s.out, call?.state == .calling {
                // Both called at once. The lower key's call stands; the other
                // side answers it.
                if myPub < from { return }
                Task { await tell(from, .end(sid: s.sid)) }
                finish(s, nil)
                ring(from: from, sid: payload.sid, sdp: offer, loud: false, ms: left)
                Task { await accept() }
                return
            }
            if s != nil || busy() {
                // Already in a call (or one is ringing): this one is missed.
                Task { await tell(from, .decline(sid: payload.sid)) }
                if s?.peer != from { notes[from] = CallNote(kind: .missed, secs: 0) }
                return
            }
            ring(from: from, sid: payload.sid, sdp: offer, loud: true, ms: left)
            return
        }
        if payload.kind == "callanswer" {
            if let s, mine, s.out, s.conn != nil, call?.state == .calling {
                // The first answer wins; another device of theirs answering
                // later is ignored.
                quiet(s)
                s.timer = schedule(s, after: Double(connectMs)) { this in self.finish(this, .failed) }
                call?.state = .connecting
                let answer = payload.sdp ?? ""
                Task {
                    do {
                        try await s.conn?.takeAnswer(answer)
                        // Their other devices stop ringing.
                        await tell(from, .taken(sid: s.sid))
                    } catch {
                        self.finish(s, .failed)
                    }
                }
            } else if closed.remove(payload.sid) != nil {
                // They answered a call I already ended: tell them, so they
                // do not wait 20 s.
                Task { await tell(from, .end(sid: payload.sid)) }
            }
            return
        }
        guard let s, mine else { return }
        if payload.kind == "taken" {
            // Answered on another device of mine: stop ringing here. (Not if
            // I tapped Accept too: then the 20 s decide.)
            if !s.out && !s.accepted { finish(s, nil) }
        } else if payload.kind == "decline" {
            guard s.out, call?.state == .calling else { return }
            Task { await tell(from, .end(sid: s.sid)) }
            finish(s, .declined)
        } else if payload.kind == "end" {
            // They hung up. While it was still ringing here, that is a missed
            // call.
            let note: CallNoteKind? = (!s.out && s.conn == nil) ? .missed : (s.connectedAt > 0 ? .ended : nil)
            finish(s, note)
        }
    }

    /// Their call rings here for `ms` (until the offer is old enough).
    /// Nothing is set up, and the microphone is not asked for, before Accept.
    private func ring(from: String, sid: String, sdp: String, loud: Bool, ms: Double) {
        let s = begin(peer: from, sid: sid, out: false, state: .ringing)
        s.offer = sdp
        s.timer = schedule(s, after: ms) { this in self.finish(this, .missed) }
        if loud { CallRing.shared.start(.incoming) }
    }

    // ---------- the video ----------

    /// Turns my camera on or off.
    public func toggleCam() async {
        guard let s = cur, let conn = s.conn, canVideo, !s.camBusy else { return }
        camNote = ""
        if s.camOn {
            camOff(s)
            return
        }
        s.camBusy = true
        defer { s.camBusy = false }
        // The path first: no camera prompt for video that may not be sent.
        await checkPath(s)
        if gone(s) { return }
        guard videoAllowed(relayed: relayed, relayFull: relayFull()) else {
            camNote = "Video is off: this server's relay allowance for the month is used up."
            return
        }
        guard await RTCPeer.requestCamera() else {
            camNote = "Camera blocked. Allow it for this app in the system settings."
            return
        }
        conn.addLocalVideo()
        s.camOn = true
        camOn = true
        do {
            // The connection changes: the camera adds a video line, and the
            // offer goes over the call's own channel.
            s.makingOffer = true
            let offer = try await conn.makeChangeOffer()
            s.makingOffer = false
            if gone(s) { return }
            conn.sendFrame(.sdp(type: .offer, sdp: offer))
            conn.sendFrame(.cam(on: true, screen: false))
        } catch {
            camOff(s)
            camNote = "The camera could not be added to the call."
        }
    }

    /// Shares the screen of this Mac, or stops sharing it (the web's
    /// `toggleScreen`).
    ///
    /// The screen goes out in place of the camera: the other side sees it
    /// whole, marked "Screen".
    public func toggleScreen() async {
        guard let s = cur, let conn = s.conn, canVideo, !s.camBusy else { return }
        camNote = ""
        if s.sharing {
            screenOff(s)
            return
        }
        s.camBusy = true
        defer { s.camBusy = false }
        await checkPath(s)
        if gone(s) { return }
        guard videoAllowed(relayed: relayed, relayFull: relayFull()) else {
            camNote = "Video is off: this server's relay allowance for the month is used up."
            return
        }
        let share = ScreenShare()
        do {
            try await share.start()
        } catch {
            camNote = ScreenShareError.note(for: error)
            return
        }
        conn.startScreenShare(share)
        s.sharing = true
        sharing = true
        do {
            // The connection changes: the screen takes the place of the
            // camera, and the offer goes over the call's own channel.
            s.makingOffer = true
            let offer = try await conn.makeChangeOffer()
            s.makingOffer = false
            if gone(s) { return }
            conn.sendFrame(.sdp(type: .offer, sdp: offer))
            // The other side is told that what it is seeing is a screen.
            conn.sendFrame(.cam(on: true, screen: true))
        } catch {
            screenOff(s)
            camNote = "The screen could not be added to the call."
        }
    }

    /// The screen goes away: the camera takes its place again, if it was on.
    private func screenOff(_ s: Live) {
        guard s.sharing else { return }
        s.sharing = false
        sharing = false
        s.conn?.stopScreenShare()
        // What the other side sees now: the camera, if it was on, or
        // nothing.
        s.conn?.sendFrame(.cam(on: s.camOn, screen: false))
    }

    /// The camera goes out: its light goes out, and the other side shows the
    /// avatar again.
    private func camOff(_ s: Live) {
        guard s.camOn else { return }
        s.camOn = false
        camOn = false
        // The camera off: the light goes off and stays off.
        lightOn = false
        lightPanel = false
        s.conn?.removeLocalVideo()
        s.conn?.sendFrame(.cam(on: false, screen: false))
    }

    // ---------- what comes over the channel ----------

    /// A frame of the call that arrived over its own channel.
    private func onFrame(_ s: Live, _ frame: CallFrame) {
        if cur !== s { return }
        switch frame {
        case .end:
            finish(s, s.connectedAt > 0 ? .ended : nil)
        case .cam(let on, let screen):
            peerCam = on
            peerScreen = on && screen
        case .mute(let on):
            s.peerMuted = on
        case .sdp(let type, let sdp):
            Task { await self.onChange(s, type: type, sdp: sdp) }
        }
    }

    /// Their offer or answer for the running connection.
    ///
    /// Both can offer at the same moment (both tapped the camera): then the
    /// higher key's offer stands.
    private func onChange(_ s: Live, type: CallSdpKind, sdp: String) async {
        guard let conn = s.conn else { return }
        do {
            if type == .offer {
                if s.makingOffer, myPub > s.peer { return }
                guard let answer = try await conn.takeChange(type: .offer, sdp: sdp) else { return }
                conn.sendFrame(.sdp(type: .answer, sdp: answer))
            } else {
                _ = try await conn.takeChange(type: .answer, sdp: sdp)
            }
        } catch {
            // Their offer did not fit: the call goes on as it was.
        }
    }

    // ---------- the state of the connection ----------

    /// The state of the connection changed.
    private func onConnection(_ s: Live, _ state: RTCState) {
        if cur !== s || call == nil { return }
        switch state {
        case .connected:
            quiet(s)
            if s.connectedAt == 0 { s.connectedAt = Date().millisSinceEpoch }
            var info = call
            info?.since = s.connectedAt
            info?.state = .connected
            call = info
        case .reconnecting:
            var info = call
            info?.state = .reconnecting
            call = info
            if s.timer == nil {
                s.timer = schedule(s, after: 20_000) { this in self.finish(this, .lost) }
            }
        case .failed:
            finish(s, s.connectedAt > 0 ? .lost : .failed)
        default:
            break
        }
    }

    /// Direct or through a relay, from the connection's statistics.
    private func checkPath(_ s: Live) async {
        guard let conn = s.conn else { return }
        let stats = await conn.stats()
        if cur === s { relayed = pathRelayed(stats) }
    }

    // ---------- the pieces ----------

    /// The call starts.
    private func begin(peer: String, sid: String, out: Bool, state: CallState) -> Live {
        let s = Live(peer: peer, sid: sid, out: out)
        cur = s
        seen.insert(sid)
        notes.removeValue(forKey: peer)
        small = false
        call = CallInfo(peer: peer, sid: sid, out: out, state: state, since: 0, muted: false)
        // The system can take the microphone away while the call is on.
        mic.onChange = { [weak self] text in self?.micNote = text }
        mic.start()
        return s
    }

    /// The connection of the call, with its hooks.
    private func connect(_ s: Live, ice: [RTCIceServer], only: Bool) -> RTCPeer {
        let peer = RTCPeer(label: "call", relay: only ? .only : .direct, relays: ice, media: .voice)
        peer.onState = { [weak self] state in
            Task { @MainActor in self?.onConnection(s, state) }
        }
        peer.onFrame = { [weak self] frame in
            Task { @MainActor in self?.onFrame(s, frame) }
        }
        s.conn = peer
        conn = peer
        return peer
    }

    /// Nobody answered: their devices stop ringing (and show a missed call).
    private func giveUp(_ s: Live) {
        if gone(s) { return }
        Task { await tell(s.peer, .end(sid: s.sid)) }
        finish(s, .noanswer)
    }

    /// Tells the other side something about the call.
    private func tell(_ peer: String, _ payload: Payload.P2pPayload) async {
        await signal(peer, payload)
    }

    /// Tears the call down: the microphone off, the connection closed.
    /// `note`: what the normal chat says about it.
    private func finish(_ s: Live, _ note: CallNoteKind?) {
        if cur !== s { return }
        cur = nil
        quiet(s)
        closed.insert(s.sid)
        if closed.count > 20 { closed.remove(closed.first!) }
        if seen.count > 200 { seen.removeAll() }
        s.conn?.close()
        s.conn = nil
        conn = nil
        peerCam = false
        peerScreen = false
        sharing = false
        canVideo = false
        camOn = false
        camNote = ""
        relayed = nil
        call = nil
        small = false
        error = ""
        mic.stop()
        micNote = ""
        // The light starts off in every call.
        lightOn = false
        lightPanel = false
        if let note {
            let secs = s.connectedAt > 0 ? (Date().millisSinceEpoch - s.connectedAt) / 1000 : 0
            notes[s.peer] = CallNote(kind: note, secs: secs)
        }
    }

    /// Stops the ring tone and the timer that goes with it.
    private func quiet(_ s: Live) {
        s.timer?.cancel()
        s.timer = nil
        CallRing.shared.stop()
    }

    /// This call is no longer the current one.
    private func gone(_ s: Live) -> Bool { cur !== s }

    /// A timer that gives up when the call is over before it fires.
    private func schedule(_ s: Live, after ms: Double, _ action: @escaping (Live) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(ms)))
            guard !Task.isCancelled else { return }
            action(s)
        }
    }

    /// A session id: 16 random bytes, base64url.
    private func newSid() -> String {
        Base64URL.encode(cha7RandomBytes(16))
    }
}

/// The call being set up or running: the connection and what goes with it.
@MainActor
final class Live {
    /// Who is on the other side.
    var peer: String
    /// The session: it names this call and nothing else.
    var sid: String
    /// I am the caller.
    var out: Bool
    /// The connection (nil while their call rings here).
    var conn: RTCPeer?
    /// Their offer, kept until Accept.
    var offer: String = ""
    /// Accept was tapped (the microphone prompt may still be open).
    var accepted = false
    /// The timer that ends the call if nobody answers.
    var timer: Task<Void, Never>?
    /// When the audio first connected (0: never).
    var connectedAt: Double = 0
    /// My camera is on.
    var camOn = false
    /// My screen is being shared (the web's `calls.videoScreen`).
    var sharing = false
    /// The camera is being opened or switched.
    var camBusy = false
    /// Their microphone is muted.
    var peerMuted = false
    /// My offer is being made (the other side may offer at the same time).
    var makingOffer = false

    init(peer: String, sid: String, out: Bool) {
        self.peer = peer; self.sid = sid; self.out = out
    }
}

/// How long the caller waits for an answer: a little longer than the call can
/// ring on the other side, so an answer tapped at the last second still has
/// time to gather and arrive.
let answerMs: Double = Cha7Protocol.callRingMs + Cha7Protocol.callAnswerGraceMs
