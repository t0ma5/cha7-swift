// Stage 2, part three: the timers and state the socket lives by, kept apart
// from URLSession so each rule is testable on its own. Every number and every
// branch here is inbox.ts's: the backoff ladder, the slow regime after a night
// of failures, the ping that proves a connection that only LOOKS open, the
// frames that must survive a death, the per-contact wait for someone with no
// published key.

import Foundation

/// The clock the socket's timing runs on. Injectable so the tests move time by
/// hand; `monotonicNowMs` is `performance.now`'s job (immune to clock jumps)
/// and `wallNowMs` is `Date.now`'s (the one the no-key waits are measured in).
public protocol InkClock: Sendable {
    var monotonicNowMs: Double { get }
    var wallNowMs: Double { get }
}

/// The real clock: `CLOCK_MONOTONIC` (what URLSession itself uses for
/// timeouts, immune to the user changing their calendar) and the wall clock.
public struct SystemClock: InkClock {
    public init() {}
    public var monotonicNowMs: Double {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
    }
    /// The wall clock, corrected by what the server says: the time this
    /// device signs with (the web's clockNow()).
    public var wallNowMs: Double { DeviceClock.now() }
}

/// A clock you move by hand (the tests, and any caller that wants the
/// socket's timers driven by its own clock).
public final class FakeClock: InkClock, @unchecked Sendable {
    public var monotonic: Double
    public var wall: Double
    public init(monotonic: Double = 0, wall: Double = 0) {
        self.monotonic = monotonic
        self.wall = wall
    }
    public var monotonicNowMs: Double { monotonic }
    public var wallNowMs: Double { wall }
}

/// The reconnect ladder of inbox.ts, in full:
///
///   delay = min(cap, 1000 · 2^attempt), then half of it plus half again at
///   random — so the first retry lands within 1 s, the second within 2, and
///   so on. The floor of each band is half its cap: 500 ms, 1 s, 2, 4, 8,
///   then 15 s (the 30 s cap) for attempts 5–7, and half of 10 minutes once
///   the attempt count reaches 8 (the slow regime: a night of failures costs
///   one try per 5–10 minutes, not one per 15). Inside the slow regime the
///   doubling does not stop — `2**attempt` outruns the 10-minute cap, so
///   floors of 128 s, 256 s and then 300 s follow. Those numbers are the
///   TypeScript's, pinned by the tests: a ladder that "looks cleaner" is a
///   ladder that disagrees with every other client about when to try again.
///
/// A connect whose close was 1013 ("try again later") jumps straight to the
/// slow regime. A hello resets the ladder, but only once the connection has
/// stayed up 10 seconds — a socket that opens and dies keeps backing off.
public struct Backoff: Sendable {
    public static let maxBackoffMs: Double = 30_000
    public static let slowAfterAttempts = 8
    public static let slowBackoffMs: Double = 10 * 60_000
    /// A hello counts as "this connect worked" only after the socket stayed up this long.
    public static let resetAfterUpMs: Double = 10_000

    public private(set) var attempt = 0
    /// The random source, injectable: the tests use one that says 0.
    var random: @Sendable () -> Double

    public init(attempt: Int = 0, random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }) {
        self.attempt = attempt
        self.random = random
    }

    /// The next delay, and the attempt count for the one after it
    /// (`scheduleReconnect`'s whole arithmetic). The doubling is a shift, not
    /// `pow`: the TypeScript's `1000 * 2 ** attempt` is exact integer
    /// arithmetic, and a floating pow that came back one ulp low would floor
    /// into the wrong band forever on a machine that rounds sideways.
    /// The `attempt` read is the one BEFORE the bump — same in the
    /// TypeScript: the cap is chosen, the base doubled, and only then
    /// `this.attempt++`.
    public mutating func nextDelay() -> Double {
        // The shift is Int64 and capped at 62: an Int on 32 bits would wrap
        // silently, and past 62 doublings the "base" is past any real clock —
        // the cap has owned the number since attempt 5.
        let base = min(capMs, Double(Int64(1_000) << min(attempt, 62)))
        attempt += 1
        return base / 2 + random() * (base / 2)
    }

    /// The cap the ladder hits at the attempt in flight. It reads the LIVE
    /// attempt (the TypeScript's `this.attempt`), so a 1013 that jumped the
    /// ladder to 8 caps the very next try at 10 minutes: a stale cap would
    /// keep hammering a rate-limited server every 30 seconds.
    public var capMs: Double {
        attempt >= Self.slowAfterAttempts ? Self.slowBackoffMs : Self.maxBackoffMs
    }

    /// 1013: over the daily limit. Go slow at once.
    public mutating func goSlow() {
        attempt = max(attempt, Self.slowAfterAttempts)
    }

    /// A person is here (poke) or a hello aged 10 s: no long wait left over.
    public mutating func reset() { attempt = 0 }
}

/// How the socket is treating its own liveness, and what proves it.
public enum ProbeOutcome: Equatable, Sendable {
    /// The pong for the ping in flight arrived (or none is in flight).
    case alive
    /// The pong is out of time, but frames were still arriving under
    /// BUSY_GRACE_MS ago and the probe has not used its one extension:
    /// a slow link with a backlog, not a dead line. Wait once more.
    case extend
    /// The pong is out of time and the line is silent: replace the connection.
    case dead
}

/// The ping/pong watchdog of inbox.ts. A connection can die silently (a phone
/// slept, a router dropped the idle socket) and still look open; a ping that
/// is not answered within its wait means the connection is a corpse. The
/// probe waits for ITS pong (counting pings and pongs), because any old frame
/// buffered before the death would make a dead connection look alive.
public struct Liveness: Sendable {
    /// Ping every 50 s: under Cloudflare's ~100 s idle cutoff, fewer pings,
    /// fewer billed frames.
    public static let pingMs: Double = 50_000
    /// The pong must come within this, or the connection is replaced.
    public static let pongWaitMs: Double = 10_000
    /// A resume's probe waits less: coming back to the app should feel instant.
    public static let pongWaitResumeMs: Double = 4_000
    /// A connect that hasn't opened by then is given up (a waking phone's
    /// first try can hang).
    public static let connectTimeoutMs: Double = 10_000
    /// A resume finding a connect pending longer than this starts a fresh one.
    public static let staleConnectMs: Double = 5_000
    /// A probe ran out but frames arrived this recently: busy, not dead.
    public static let busyGraceMs: Double = 2_000

    /// A probe already got its one extension for a busy connection.
    public private(set) var extended = false
    /// The deadline of the probe in flight, on the monotonic clock (nil: none).
    public private(set) var probeUntil: Double?
    /// Pings sent and pongs received on this connection: a probe waits for
    /// its own pong, not just any.
    public private(set) var pings = 0
    public private(set) var pongs = 0
    /// Frames sent before the ping now in flight; its pong confirms exactly
    /// those (the caller splices that many out of its `Unconfirmed`).
    public private(set) var unconfirmedAtPing = 0

    public init() {}

    /// A ping goes out at `nowMs` on a connection whose unconfirmed queue
    /// then holds `queueCount` frames: the ping counter, the busy-extension
    /// reset, the confirmation watermark, and the watchdog deadline, all in
    /// the order `probe()` sets them. Returns the text to write — the
    /// keepalive is the bare word, not JSON.
    public mutating func sendPing(nowMs: Double, queueCount: Int) -> String {
        pings += 1
        extended = false
        unconfirmedAtPing = queueCount
        probeUntil = nowMs + Liveness.pongWaitMs
        return "ping"
    }

    /// A ping on a connection that already has a probe in flight: the
    /// interval tick does nothing (the armed watchdog will answer for it), and
    /// a resume shortens the wait only when its deadline is SOONER than the
    /// armed one — `probe()`'s `if (now + waitMs < this.probeUntil)`, and the
    /// reason a resume cannot turn a running probe into a new ping: a ping
    /// per tick would double the frames on a connection that is answering
    /// just fine.
    public mutating func probeAlreadyRunning(waitMs: Double, nowMs: Double) -> Bool {
        guard probeUntil != nil else { return false }
        if let until = probeUntil, nowMs + waitMs < until { probeUntil = nowMs + waitMs }
        return true
    }

    /// A pong came in: the probe is over, and `pongConfirmed` frames — those
    /// sent before the ping in flight — are through.
    public mutating func notePong(nowMs: Double) -> Int {
        pongs += 1
        probeUntil = nil
        let n = unconfirmedAtPing
        unconfirmedAtPing = 0
        return n
    }

    /// Did the probe in flight run out? `lastFrameAgeMs` is how long ago the
    /// last frame of any kind arrived (the busy-grace's measure). `pongWaitMs`
    /// is the wait the watchdog was armed with: the extension re-arms with
    /// THAT, not with the struct's default (a resume's 4-second probe gets 4
    /// more seconds, not 10 — `armProbe(ws, waitMs)` reuses its own argument).
    public mutating func probeExpired(nowMs: Double, lastFrameAgeMs: Double, pongWaitMs: Double) -> ProbeOutcome {
        guard let until = probeUntil, nowMs >= until else { return .alive }
        guard pongs < pings else { return .alive }
        if !extended && lastFrameAgeMs < Liveness.busyGraceMs {
            extended = true
            probeUntil = nowMs + pongWaitMs
            return .extend
        }
        return .dead
    }

    /// Any frame resets the busy clock; the caller keeps the timestamp, this
    /// only exists to say why the machine records it.
    public static func frameIsBusyEvidence(_ s: String) -> Bool { true }
}

/// The frames whose loss the server would never notice: a contact change,
/// "I have the whole file", "forget this device" (`unconfirmed` + `later` in
/// inbox.ts). They are sent again after any death — but not after a good-by:
/// a 4001 (the account is gone) or 4003 (another device forgot this one)
/// means reconnecting would only fail, and nothing is worth resending.
public struct Unconfirmed: Sendable {
    /// The cap inbox.ts keeps (`slice(0, 500)`), so a night offline with a
    /// chatty contact cannot grow the queue forever.
    public static let capacity = 500

    /// Sent, waiting for a pong to confirm them.
    public private(set) var queue: [ClientFrame] = []
    /// Not sent at all yet (the socket was down): they go out after the next
    /// connect's contacts frame, so a removal wins over the full list.
    public private(set) var deferred: [ClientFrame] = []

    public init() {}

    /// Is this a frame whose loss must be repaired? (away/here and pushtest
    /// are not: the next of them supersedes, and the contacts frame on
    /// connect re-sends the whole list anyway.)
    public static func mustSurvive(_ frame: ClientFrame) -> Bool {
        switch frame {
        case .contact, .blobdone, .unlink: return true
        default: return false
        }
    }

    /// The frame went out on an open socket and must be confirmed by a pong.
    public mutating func sent(_ frame: ClientFrame) {
        guard Self.mustSurvive(frame) else { return }
        if queue.count < Self.capacity { queue.append(frame) }
    }

    /// The pong for the ping that had `n` of them before it arrived: exactly
    /// those got through (the splice of inbox.ts's onmessage).
    public mutating func pongConfirmed(_ n: Int) {
        queue.removeFirst(min(n, queue.count))
    }

    /// The frames to put on the wire after the next connect's contacts
    /// frame, oldest first (what onopen drains from `later`).
    ///
    /// NOT marked mutating: onopen empties the list *before* sending each
    /// frame (inbox.ts: `const queued = this.later; this.later = []`), and a
    /// frame sent during the drain joins the ledger, not the list being
    /// drained. `clearDeferred` is the other half of that same line.
    public func takeDeferred() -> [ClientFrame] { deferred }

    /// Empties the deferred list (the `this.later = []` that happens BEFORE
    /// the drain sends anything, so a frame deferred mid-drain survives to
    /// the next connect instead of vanishing).
    public mutating func clearDeferred() { deferred = [] }

    /// The socket died: the unconfirmed ones go back at the FRONT of the
    /// deferred queue (older first, then `slice(0, 500)`), and the ledger
    /// starts empty.
    public mutating func connectionDied() {
        deferred = Array((queue + deferred).prefix(Self.capacity))
        queue = []
    }

    /// The account is removed (4001) or this device forgotten (4003): no
    /// resending will ever help.
    public mutating func accountEnded() {
        queue = []
        deferred = []
    }

    /// The socket is down and a frame worth keeping arrives: it waits for the
    /// next connect (`later.push`), never lost, never growing past the cap.
    public mutating func deferIfNeeded(_ frame: ClientFrame) {
        guard Self.mustSurvive(frame) else { return }
        if deferred.count < Self.capacity { deferred.append(frame) }
    }
}

/// The per-contact "they have no usable rotating key" cooldown
/// (`noKey` in inbox.ts). Someone who has not opened the updated app must not
/// cost one key lookup per outbox retry: the first wait is 5 minutes and each
/// miss doubles it up to 6 hours. The size cap clearing the whole table is the
/// TypeScript's own escape valve (2000 contacts).
public struct NoKeyWait: Sendable {
    /// The TypeScript's NO_KEY_MIN_MS, named for what the code actually
    /// does with it: the ladder's first wait is HALF of it (5 minutes) and
    /// each miss doubles it up to maxMs. The constant that names the floor of
    /// the waits is minMs / 2 — pinning a constant by the value it produces
    /// is how it reads in inbox.ts, and how it must read here.
    public static let firstWaitMs: Double = 5 * 60_000
    public static let maxMs: Double = 6 * 3_600_000
    static let tableCap = 2000

    struct Entry { var untilMs: Double; var waitMs: Double; var old: Bool }
    var entries: [String: Entry] = [:]

    public init() {}

    /// Is the lookup for `to` answered by the table alone (still cooling)?
    public func cooling(_ to: String, nowMs: Double) -> Bool {
        guard let e = entries[to] else { return false }
        return e.untilMs > nowMs
    }

    /// The error to hand a caller whose lookup is still cooling, or nil when
    /// it is not (the lookup goes out). `old`: the record they published is
    /// from before hybrid sealing, so the sender is told to wait for their
    /// update and not merely for a key.
    public func pendingError(_ to: String, nowMs: Double) -> SendError? {
        guard let e = entries[to], e.untilMs > nowMs else { return nil }
        return e.old ? .needsUpdate : .noKey
    }

    /// A lookup just failed for `to` at wall-clock `nowMs`: start (or
    /// double) its cooldown, and return the error to hand the caller — which
    /// is always a retryable one (the message belongs to the outbox): no key
    /// yet, or `old` — keys from before hybrid sealing.
    @discardableResult
    public mutating func noteMiss(_ to: String, nowMs: Double, old: Bool = false) -> SendError {
        let wait = min(Self.maxMs, (entries[to]?.waitMs ?? Self.firstWaitMs / 2) * 2)
        if entries.count > Self.tableCap { entries.removeAll() }
        entries[to] = Entry(untilMs: nowMs + wait, waitMs: wait, old: old)
        return old ? .needsUpdate : .noKey
    }

    /// The current wait for `to` (0 when never missed): the doubling ladder,
    /// for the tests and for anyone who wants to show it.
    public func waitMs(_ to: String) -> Double { entries[to]?.waitMs ?? 0 }

    /// A key was learned for them (a hello, an announced `rk`, a lookup):
    /// the cooldown is over.
    public mutating func resolve(_ to: String) { entries[to] = nil }
}

/// What the app shows while the socket lives, and what ended it. The web
/// client's Status, plus the close codes' verdicts.
public enum SocketStatus: String, Sendable {
    case connecting
    case online
    case offline
    /// 4001: the account was removed on the server.
    case removed
    /// 4003: another device of this account forgot this one, and the server
    /// showed the statement signed by this account's own key.
    case forgotten
    /// 4003: the server turned this device away as forgotten without that
    /// statement. The server's word is not enough to wipe this device, so
    /// nothing is wiped — but the account is over all the same.
    case unproven
}

/// The socket's verdict about a close code, in the order inbox.ts checks
/// them. The unnumbered codes are weather; 4001/4003 are final, 1013 is the
/// server asking for the slow regime.
public enum SocketFate: Sendable, Equatable {
    case removed
    case forgotten
    /// Close 1013: over the daily limit; go slow at once.
    case overLimit
    /// Anything else: the connection died, reconnect with the ladder.
    case retryLater
}

extension SocketFate {
    public static func fromCloseCode(_ code: Int) -> SocketFate {
        switch code {
        case 4001: return .removed
        case 4003: return .forgotten
        case 1013: return .overLimit
        default: return .retryLater
        }
    }

    /// Final for this account: stop reconnecting, say why.
    public var isFinal: Bool { self == .removed || self == .forgotten }

    /// The status the user sees when this fate ends the socket.
    public var status: SocketStatus? {
        switch self {
        case .removed: return .removed
        case .forgotten: return .forgotten
        default: return nil
        }
    }
}
