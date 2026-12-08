// The calls: what goes out, what comes in, and the relays they need.

// The signalling of a call is a normal sealed envelope (the `p2p` payload),
// sent now and not queued: a late call is useless, and the web sends it the
// same way. The relays (TURN) are asked of the server with a signed
// request, and kept for as long as their credentials last.

import Foundation
import SwiftUI
import WebRTC
import Cha7Core

extension AppModel {

    /// Calls a contact: the microphone is asked for, and the offer goes out.
    func call(_ peer: String) async {
        await calls.start(peer: peer)
    }

    /// One signalling payload to one contact, now, as a sealed envelope.
    ///
    /// No outbox: a late call is useless. The push goes with it: the other
    /// side's closed devices have to know that a call is coming (the web's
    /// `push` on the call payloads).
    func sendSignal(_ peer: String, _ payload: Payload.P2pPayload) async {
        guard let driver, !myPub.isEmpty else { return }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let push = payload.kind == "call" || payload.kind == "callanswer"
        _ = await driver.send(to: peer, id: id, ts: DeviceClock.now(),
                              payload: .p2p(payload), push: push)
    }

    /// The relays of the server, for the calls that cannot go direct.
    ///
    /// They are reused while at least two hours of the four they last are
    /// left (a relayed call cannot outlive its credentials), and an empty
    /// answer is remembered for a quarter of an hour, so each call does not
    /// ask again.
    func turnRelays(fresh: Bool) async -> [IceServer] {
        let now = DeviceClock.now()
        if let hit = TurnCache.shared.get(fresh: fresh, now: now) { return hit }
        guard let net, let identity else { return [] }
        let request = ApiRequest.admin(.turn, fields: [], me: identity, ts: Int64(now))
        switch await net.turn(request) {
        case .success(let answer):
            TurnCache.shared.put(answer.iceServers, exp: answer.exp, now: now)
            relayAllowanceGone = answer.relayFull
            return answer.iceServers
        case .failure:
            // No connection, the limit reached, TURN broken: STUN only for
            // a while.
            TurnCache.shared.put([], exp: 0, now: now)
            return []
        }
    }

    /// One signalling payload of a group call, to one member of it.
    ///
    /// `push`: their closed apps show "Incoming call".
    func sendGroupSignal(_ peer: String, _ payload: Payload.GroupCallPayload, push: Bool) async -> Bool {
        guard let driver, !myPub.isEmpty else { return false }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let error = await driver.send(to: peer, id: id, ts: DeviceClock.now(),
                                      payload: .groupCall(payload), push: push)
        return error == nil
    }

    /// The members of a group, without me: the ones a call goes to (the ones
    /// who said yes, and nobody I blocked).
    func groupMembers(_ gid: String) -> [String] {
        guard let chat = chats.first(where: { $0.pub == gid }), let group = chat.group else { return [] }
        return group.members.filter { member in
            member != myPub && !(chats.first { $0.pub == member }?.status == .blocked)
        }
    }

    /// The relays, as the peer connection wants them.
    nonisolated static func iceServers(_ servers: [IceServer]) -> [RTCIceServer] {
        servers.map { server in
            RTCIceServer(urlStrings: server.urls,
                        username: server.username,
                        credential: server.credential)
        }
    }
}

/// The relays of the server, and how long they are good for.
final class TurnCache: @unchecked Sendable {
    /// The one cache of the app.
    static let shared = TurnCache()

    /// How much of the credentials' life has to be left to reuse them: two
    /// of their four hours.
    static let reuseLeftMs: Double = 2 * 3600_000
    /// An empty answer is remembered for this long.
    static let emptyForMs: Double = 15 * 60_000

    private let lock = NSLock()
    private var servers: [IceServer] = []
    private var until: Double = 0

    /// The relays to use now, or nil when they have to be asked for.
    ///
    /// - Parameter fresh: do not trust a cached empty answer.
    func get(fresh: Bool, now: Double) -> [IceServer]? {
        lock.withLock {
            guard until > now else { return nil }
            if servers.isEmpty && fresh { return nil }
            return servers
        }
    }

    /// The answer of the server is kept.
    func put(_ servers: [IceServer], exp: Int, now: Double) {
        lock.withLock {
            self.servers = servers
            self.until = servers.isEmpty
                ? now + TurnCache.emptyForMs
                : Double(exp) - TurnCache.reuseLeftMs
        }
    }
}
