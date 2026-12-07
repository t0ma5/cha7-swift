// The disappearing-messages timer: what a chat's messages do after a while.
//
// A chat can have a timer (1 hour, 1 day, 1 week, or off). It is a fact
// about the chat, it travels to the other side inside an encrypted payload,
// and every message sent while it is on carries it — so each device works
// out on its own when the message goes and deletes the row and its file.
//
// The port of the web client's `lib/expire.ts` and of the two places that
// use it (`chats.svelte.ts`'s `putTimer` and `startTimer`).

import Foundation
import Cha7Core

@MainActor
extension AppModel {
    // ---------- the timer of a chat ----------

    /// The timer of one chat, in seconds (0: off) — the web's `c.ttl`.
    ///
    /// It is kept in the chat's own row of the kv table (`chat:<peer>`),
    /// the same place the timer of the other side lands when it arrives.
    func timer(of peer: String) -> Int {
        guard let store else { return 0 }
        let value = store.chatState(peer)["ttl"]?.numberValue ?? 0
        return Int(value)
    }

    /// The timer of a chat, in words (the web's `ttlLabel`): "1 day", or
    /// nothing when the timer is off.
    func timerLabel(of peer: String) -> String {
        Cha7Expire.label(timer(of: peer))
    }

    /// Changes the timer of a chat (the web's `setTimer`).
    ///
    /// Three things happen, in the web's order: the chat's row says the new
    /// timer, the other side is told (the `timer` payload), and my other
    /// devices are told (the sync). The messages already sent keep the
    /// timer they were sent under — a change is not a pardon.
    func setTimer(peer: String, ttl: Int) async {
        guard let store, Cha7Expire.isTimer(ttl) else { return }
        // The chat has to be one of mine: the timer of a stranger is not
        // mine to change.
        guard chats.contains(where: { $0.pub == peer }) || requests.contains(where: { $0.pub == peer }) else { return }
        // The same timer twice is not a change: it only moves the stamp,
        // and the web does the same.
        if timer(of: peer) == ttl { return }
        let at = Int(DeviceClock.now())
        try? store.setChatState(peer, [
            ("ttl", .number(Double(ttl))),
            ("ttlAt", .number(Double(at))),
        ])
        // The other side: the `timer` payload.
        await sendControl(to: peer, payload: .timer(.init(ttl: ttl, at: at)))
        // My other devices: the sync, so the timer is the same everywhere.
        await syncToSelf(.timer(peer: peer, ttl: ttl, at: at))
        reload()
    }

    // ---------- the default for new chats ----------

    /// The timer a chat that begins on this device starts with (the web's
    /// `defaultTtl`): 0 (off), or one of the timers.
    ///
    /// It is this device's own choice, so it is kept in UserDefaults, like
    /// the text size: it must be known before the window is drawn.
    static let defaultTimerKey = "cha7-default-timer"

    /// The default timer, read from this device's own settings.
    func loadDefaultTimer() {
        let raw = UserDefaults.standard.integer(forKey: AppModel.defaultTimerKey)
        defaultTimer = Cha7Expire.isTimer(raw) ? raw : 0
    }

    /// The default timer, changed. Chats that exist are not changed.
    func setDefaultTimer(_ ttl: Int) {
        guard Cha7Expire.isTimer(ttl) else { return }
        defaultTimer = ttl
        UserDefaults.standard.set(ttl, forKey: AppModel.defaultTimerKey)
    }

    /// A chat that begins on this device starts with the default timer
    /// (the web's `startTimer`).
    ///
    /// Only a chat whose timer was never set: one that already has one (by
    /// the other side, or on another device of mine) keeps it. The notice
    /// goes out like any other timer change, so the other side knows.
    func startTimer(peer: String) async {
        let ttl = defaultTimer
        guard ttl != 0 else { return }
        // A chat whose timer was ever set keeps it: this is only for the
        // ones that have none.
        guard timer(of: peer) == 0 else { return }
        guard let store else { return }
        let state = store.chatState(peer)
        guard (state["ttlAt"]?.numberValue ?? 0) == 0 else { return }
        await setTimer(peer: peer, ttl: ttl)
    }

    /// The timer of a group, told to every member (the web's `putTimer`
    /// with a group: the notice carries the group's id, so every member
    /// learns it).
    ///
    /// A group I made starts with my default timer; one that already has a
    /// timer keeps it.
    func startGroupTimer(gid: String) async {
        let ttl = defaultTimer
        guard ttl != 0 else { return }
        guard let store else { return }
        let state = store.chatState(gid)
        guard (state["ttl"]?.numberValue ?? 0) == 0, (state["ttlAt"]?.numberValue ?? 0) == 0 else { return }
        guard let group = groupInfo(of: gid), group.out == nil else { return }
        let at = Int(DeviceClock.now())
        try? store.setChatState(gid, [
            ("ttl", .number(Double(ttl))),
            ("ttlAt", .number(Double(at))),
        ])
        let payload = Payload.timer(.init(ttl: ttl, at: at, g: gid))
        for member in Groups.otherMembers(group, me: myPub) {
            await sendControl(to: member, payload: payload)
        }
        await syncToSelf(.timer(peer: gid, ttl: ttl, at: at))
        reload()
    }

    /// A member of one of my groups is in: it has to be told the group's timer
    /// (the web's `tellTimer`).
    ///
    /// The timer is not part of the group's signed state: the owner tells
    /// whoever comes in.
    func tellGroupTimer(gid: String, who: String) async {
        guard let store else { return }
        let state = store.chatState(gid)
        guard let at = state["ttlAt"]?.numberValue, at > 0 else { return }
        guard let group = groupInfo(of: gid), group.out == nil, group.owner == myPub else { return }
        guard Groups.activeMembers(group).contains(who) else { return }
        let payload = Payload.timer(.init(ttl: Int(state["ttl"]?.numberValue ?? 0),
                                          at: Int(at), g: gid))
        await sendControl(to: who, payload: payload)
    }

    // ---------- the sweep ----------

    /// The messages whose hour has come, gone from this device (the web's
    /// `takeExpired`).
    ///
    /// The row goes and so does its file: a row that claims a file that is
    /// not here is worse than one that claims none.
    func sweepExpired() {
        guard let store else { return }
        let gone = (try? store.takeExpired(now: DeviceClock.now())) ?? []
        guard !gone.isEmpty else { return }
        for m in gone {
            if let id = m.mediaId { mediaStore?.remove(id) }
        }
        // The chat list's preview and its counter are the rows' now: they
        // are read again, so a chat whose last message just went says so.
        for peer in Set(gone.map(\.peer)) { refreshLast(peer) }
        reload()
    }
    /// The sweep, every minute, while the app is open (the web rides it on
    /// its own clock).
    func startExpirySweep() {
        sweepTimer?.invalidate()
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sweepExpired() }
        }
    }
}