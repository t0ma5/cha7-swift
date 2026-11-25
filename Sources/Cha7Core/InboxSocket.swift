// Stage 2, part five: the socket driver. URLSession's task is thin here on
// purpose — everything with a decision in it is already tested in Socket.swift
/// (the ladder, the watchdog, the queues). What is left is the loop: open,
// read frames until it dies, and let the ladder say when to do it again. The
// events it emits are the app's whole inbox feed: hello, batches, and the
// answers to its own frames.

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A frame decoded from the socket, or the keepalive answer.
public enum InboxEvent: Sendable {
    /// A decoded server frame (never the keepalive: `"pong"` is checked first,
    /// exactly like inbox.ts, and never reaches the JSON decoder).
    case frame(ServerFrame)
    /// The pong for the ping in flight, and how many sent frames its pong
    /// confirmed (the caller splices them out of its Unconfirmed).
    case pong(confirmed: Int)
}

/// One connection's reader: the URL is signed at init (the web client builds
/// the same URL per connect), and every frame that arrives is handed over in
/// order, one at a time, until the connection dies.
public final class InboxSocket: @unchecked Sendable {
    /// What the app sees, in arrival order. A continuation: the reader task
    /// produces as fast as the server writes, and the consumer (the app's
    /// frame queue) decides the pace — like inbox.ts's `this.queue`.
    public let events: AsyncStream<InboxEvent>
    private let continuation: AsyncStream<InboxEvent>.Continuation

    let me: Identity
    let origin: String
    let deviceId: String
    let clock: InkClock
    var liveness = Liveness()
    var unconfirmed = Unconfirmed()
    /// When the last frame of any kind arrived (monotonic): a busy line is
    /// not a dead line.
    var lastFrameAt: Double?
    /// The watchdog deadline the driver must fire (nil: none). Set by
    /// `sendPing`; the driver calls `noteProbeDue()` from its timer.
    private(set) var probeUntil: Double?

    /// The task URLSession gives us; nil once the connection has died. The
    /// delegate callbacks all come back here.
    var task: URLSessionWebSocketTask?

    public init(me: Identity, origin: String, deviceId: String, clock: InkClock = SystemClock()) {
        self.me = me
        self.origin = origin
        self.deviceId = deviceId
        self.clock = clock
        (events, continuation) = AsyncStream.makeStream(of: InboxEvent.self)
    }

    /// The connect URL, signed now: `authSigningBytes(pub, origin, ts, nonce)`.
    /// The web client's origin is its page's; the worker compares the Origin
    /// header, so a native client signs the SERVER's origin — that is the
    /// value the header will carry.
    public func connectURL(nowMs: Double) -> String {
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let ts = Int64(nowMs)
        let sig = me.signature(for: Signing.authBytes(inbox: me.publicKeyB64, origin: origin, ts: ts, nonce: nonce)).base64URL
        return ApiRequest.wsURL(server: origin, pub: me.publicKeyB64, ts: ts, nonce: nonce, sig: sig, device: deviceId)
    }

    /// Opens the connection and feeds `events` until it dies. Returns the
    /// close code (0: the task itself never even opened). Callers own the
    /// ladder: after this returns, Backoff decides when to call it again.
    ///
    /// `onOpen` runs before the first read, like `ws.onopen`, and owes the
    /// connection the same opening move the web client makes: an `away` frame
    /// if the app is hidden, the contacts list, and then the deferred frames
    /// (`flushDeferred`) — that order, so a removal made while offline beats
    /// the stale full list.
    public func run(session: URLSession, onOpen: @escaping @Sendable (InboxSocket) -> Void) async -> Int {
        let url = URL(string: connectURL(nowMs: clock.wallNowMs))!
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        onOpen(self)
        openSignal.open()
        var closeCode = 0
        // The read loop: receiveMessage one at a time, forever, until death.
        read: while true {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    handle(text: text)
                case .data:
                    // The server only writes text; junk is ignored, not fatal.
                    continue
                @unknown default:
                    continue
                }
            } catch {
                // URLSession reports the end of the connection as an error
                // (here: POSIX 57 "Socket is not connected", the RST the
                // server's cancel sent) — and the code that says WHY is on
                // the task, where URLSession left it. `closeCode` is only
                // populated when a CLOSE FRAME arrived: it stays 0 when the
                // server said 1000 and the TCP died before the frame was
                // read, and it is 1005 when the close frame itself carried
                // no status. So the mapping is not a translation table, it
                // is a repair: "no code on a dead line" can only mean the
                // peer went away without saying anything, which is the
                // browser's 1006. A code the server CHOSE (1000, 4001)
                // survives verbatim, because the fate table reads those as
                // verdicts, not weather.
                let raw = task.closeCode.rawValue
                closeCode = (raw == 1005 || raw == 0) ? 1006 : raw
                break read
            }
        }
        closeLocal()
        return closeCode
    }

    /// A text frame arrived: the busy clock, the keepalive, then the decoder.
    public func handle(text: String) {
        lastFrameAt = clock.monotonicNowMs
        if text == "pong" {
            let n = liveness.notePong(nowMs: clock.monotonicNowMs)
            probeUntil = nil
            continuation.yield(.pong(confirmed: n))
            return
        }
        guard let frame = ServerFrame.parse(text, droppingJunk: true) else { return }
        continuation.yield(.frame(frame))
    }

    /// The interval tick, or a resume (`waitMs` shorter: 4 s). The rule is
    /// `probe()`'s: a connection with a probe in flight is NOT pinged again —
    /// the tick does nothing, a resume only shortens the armed wait when its
    /// deadline would be sooner. A ping whose send throws means the line is
    /// already dead, and the caller replaces it (the TypeScript's catch).
    /// Returns whether a ping went out, so the driver knows whether to arm
    /// its watchdog timer.
    @discardableResult
    public func probe(waitMs: Double = Liveness.pongWaitMs) -> Bool {
        guard task != nil else { return false }
        let now = clock.monotonicNowMs
        if liveness.probeAlreadyRunning(waitMs: waitMs, nowMs: now) {
            probeUntil = liveness.probeUntil
            return false
        }
        let text = liveness.sendPing(nowMs: now, queueCount: unconfirmed.queue.count)
        probeUntil = liveness.probeUntil
        armedWaitMs = waitMs
        guard let task else { return false }
        // Fire-and-forget: a failed send is exactly the dead line the probe
        // will find; inbox.ts catches the same exception and replaces.
        Task { try? await task.send(.string(text)) }
        return true
    }

    /// Resolves when the socket has opened (the task is set: URLSession has
    /// finished the HTTP upgrade and is about to read). The test join uses it
    /// to fire its first send AFTER the line is up, because URLSession drops
    /// a send issued while the task is still connecting.
    var opened: Void {
        get async { await openSignal.wait() }
    }

    /// The one-shot gate `run` opens at the same moment `onOpen` runs.
    private let openSignal = OpenSignal()

    /// The wait the current watchdog was armed with: the extension re-arms
    /// with the SAME wait (armProbe's argument), so a resume's 4 s probe gets
    /// 4 more seconds, not 10.
    var armedWaitMs: Double = Liveness.pongWaitMs

    /// The driver's probe timer fired: is the line still alive?
    public func probeDue() -> ProbeOutcome {
        let age = lastFrameAt == nil ? .greatestFiniteMagnitude : clock.monotonicNowMs - lastFrameAt!
        return liveness.probeExpired(nowMs: clock.monotonicNowMs, lastFrameAgeMs: age, pongWaitMs: armedWaitMs)
    }

    /// The driver called after `probeDue() == .dead`: kill the task so the
    /// read loop errors out and `run` returns.
    public func kill() {
        task?.cancel(with: .goingAway, reason: nil)
    }

    /// The frame goes out if the socket is up. Worth-keeping frames join the
    /// unconfirmed ledger; everything else is fire-and-forget, and frames
    /// worth keeping that cannot go out are deferred by the caller (the app
    /// layer, which knows whether it is away or connecting).
    public func send(_ frame: ClientFrame) {
        guard let task else { return }
        unconfirmed.sent(frame)
        let text = frame.jsonString
        Task { try? await task.send(.string(text)) }
    }

    /// The app is away (hidden, or the OS put it in the background): the
    /// server counts a hidden app as offline, so the edge is a frame, not a
    /// silence. Going away is NOT worth re-sending after a death (the next
    /// connect's contacts frame and a fresh here/away say everything), which
    /// is why this is a bare send of `away`/`here` and not `noteFrameSent`.
    public func setAway(_ away: Bool) {
        send(away ? .away : .here)
    }

    /// The deferred frames go on the wire (after the contacts frame, in
    /// order), re-entering the ledger as they are sent. The web client's
    /// onopen drains `later` exactly this way, and caps nothing here because
    /// `Unconfirmed` already capped the queue it came from.
    public func flushDeferred() {
        let queued = unconfirmed.takeDeferred()
        unconfirmed.clearDeferred()
        for frame in queued { send(frame) }
    }

    /// A pong confirmed `n` frames sent before its ping.
    public func pongConfirmed(_ n: Int) { unconfirmed.pongConfirmed(n) }

    /// The connection died (or the app stopped): the unconfirmed ones go back
    /// to the front of the deferred queue, the app's next connect sends them
    /// again. NOT called for a final close (4001/4003): `accountEnded` instead.
    public func connectionDied() { unconfirmed.connectionDied() }

    /// 4001/4003: the server said something final; nothing is worth resending.
    public func accountEnded() { unconfirmed.accountEnded() }

    func closeLocal() {
        task = nil
        continuation.finish()
    }
}

/// A one-shot gate: `wait` returns once `open` has been called, and anyone
/// who arrives late goes straight through. Foundation has no such thing, and
/// a test that joins on a socket needs exactly this (a nap is what makes
/// driver tests flaky).
final class OpenSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for k in pending { k.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen {
                lock.unlock()
                k.resume()
            } else {
                waiters.append(k)
                lock.unlock()
            }
        }
    }
}
