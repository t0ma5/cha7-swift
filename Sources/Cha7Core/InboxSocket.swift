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
    /// The server's statement that this very device was forgotten. Checked
    /// here, like inbox.ts does on the raw text, and NEVER queued as a frame:
    /// the answer (proof or not) is what the close verdict rests on.
    case unlinked(proofOK: Bool)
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
    /// When the first hello of the CURRENT connection arrived (monotonic):
    /// the ladder resets 10 s after it, and only the app's event consumer
    /// ever sees the hello, so this is where the driver's reset clock starts.
    ///
    /// The stamps live behind a lock because the OPEN arrives on URLSession's
    /// own delegate queue — a different world than the one the driver runs
    /// in — and the open is what stamps them.
    var helloAt: Double? {
        get { stampLock.lock(); defer { stampLock.unlock() }; return _helloAt }
        set { stampLock.lock(); _helloAt = newValue; stampLock.unlock() }
    }
    private var _helloAt: Double?
    private let stampLock = NSLock()
    /// The reason of the last close, when the server sent one (the close
    /// 1013 "wait N"). It arrives on URLSession's own delegate queue, so it
    /// lives behind the same lock.
    var closeReasonText: String {
        get { stampLock.lock(); defer { stampLock.unlock() }; return _closeReasonText }
        set { stampLock.lock(); _closeReasonText = newValue; stampLock.unlock() }
    }
    private var _closeReasonText = ""
    /// The close code the delegate heard (0: it has not heard one yet). The
    /// reader may give up a beat before the task is told the code, and the
    /// code is the server's verdict.
    var closeCodeSeen: Int {
        get { stampLock.lock(); defer { stampLock.unlock() }; return _closeCodeSeen }
        set { stampLock.lock(); _closeCodeSeen = newValue; stampLock.unlock() }
    }
    private var _closeCodeSeen = 0
    /// The delay drawer (Backoff's jitter), injectable: the tests pin the
    /// ladder's floors by drawing zero.
    let random: @Sendable () -> Double
    /// The watchdog deadline the driver must fire (nil: none). Set by
    /// `sendPing`; the driver calls `noteProbeDue()` from its timer.
    private(set) var probeUntil: Double?

    /// The task URLSession gives us; nil once the connection has died. The
    /// delegate callbacks all come back here.
    var task: URLSessionWebSocketTask?
    /// The frames waiting to go out, and the flag that says a writer is
    /// already putting them on the wire (one writer, in order).
    private let writeLock = NSLock()
    private var writeQueue: [(URLSessionWebSocketTask, String)] = []
    private var writing = false
    /// Bumped by `end()`; every `run` remembers the value it started with and
    /// hangs up when the world moved on without it.
    var generation = 0
    /// When the CURRENT connection opened (monotonic). Stamped by the
    /// delegate's "the handshake completed" — the browser's `onopen`.
    var openedAt: Double? {
        get { stampLock.lock(); defer { stampLock.unlock() }; return _openedAt }
        set { stampLock.lock(); _openedAt = newValue; stampLock.unlock() }
    }
    private var _openedAt: Double?

    public init(me: Identity, origin: String, deviceId: String, clock: InkClock = SystemClock(), random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }) {
        self.me = me
        self.origin = origin
        self.deviceId = deviceId
        self.clock = clock
        self.random = random
        (events, continuation) = AsyncStream.makeStream(of: InboxEvent.self, bufferingPolicy: .unbounded)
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
    ///
    /// A second `run` on the same socket is the web client's `replace()`:
    /// this reader takes over (its stream keeps its consumers) and the old
    /// task is cancelled, so the previous call returns 1006 — "abnormal
    /// closure" for the socket WE hung up on, which is exactly what the
    /// browser's close() of a live socket reports.
    ///
    /// A generation that dies WHILE its task is still opening must not stay
    /// parked on `opened`: nobody opens a task the driver already hung up
    /// on, and a parked reader means the driver's redial never happens
    /// either. `openedOrDead` answers "opened, or this generation died" and
    /// the death path falls into the receive/catch below, so the code — our
    /// own hang-up's 1000 — reaches the ladder the way any other death's
    /// does. The web client's `connectTimer` handler (`this.replace(ws,
    /// false)`) is the same move: nulls `onopen`, closes the socket, and the
    /// reconnect does not wait for the open that will never fire.
    public func run(onOpen: @escaping @Sendable (InboxSocket) -> Void) async -> (code: Int, reason: String) {
        setOnOpenHook(onOpen)
        let session = self.session
        let url = URL(string: connectURL(nowMs: clock.wallNowMs))!
        // The browser sends the page's origin with the upgrade, and the server
        // checks it (`ALLOWED_ORIGINS`) — and the signature is OVER that same
        // string, so the two have to be the same one. URLSession sends no
        // Origin header of its own, so the request has to carry it: without
        // it the server answers 403, the handshake never completes, and the
        // connect waits for the timeout that says nothing about why.
        var request = URLRequest(url: url)
        request.setValue(origin, forHTTPHeaderField: "Origin")
        let task = session.webSocketTask(with: request)
        // The generation counter: `end()` (stop, or a final close) bumps it,
        // so a connection that was already opening when the account ended
        // closes itself instead of living past the verdict.
        let started = generation
        runGeneration = started
        // The connect's own clock starts here (`this.connectWall` in the
        // TypeScript): a poke asks how long it has been trying.
        connectStartedAt = clock.monotonicNowMs
        let stale = self.task
        self.task = task
        // A replace (a newer run while this reader lived): close OUR OWN
        // old task; the one the newer generation installed is not ours to
        // hang up on.
        if stale !== task { stale?.cancel(with: .goingAway, reason: nil) }
        openSignal.reset()
        // The delegate that tells us WHEN the handshake completed: that is
        // the browser's `onopen`, and it is the only honest answer (see
        // `installOpenDelegate`). Without it the socket would have to
        // GUESS when it is open, and every guess breaks one of the two
        // rules: opening too early cancels the connect timeout before it
        // can fire (a connect that hangs forever is never given up), and
        // opening too late makes a live connection look dead.
        // A connection being REPLACED (run called again): the old task goes
        // away the way the browser's close() sends a 1000 before the RST —
        // URLSession's .goingAway is the only way to write one. A hang-up
        // from `kill()` (stop/end) is the bare cancel above, whose code
        // belongs to the generation check below.
        task.resume()
        var closeCode = 0
        // The reason of the close, when the server sent one: a 1013 with
        // "wait N" says for how long to leave this inbox alone.
        var closeReason = ""
        // The reader starts NOW, not when the socket opens. The browser
        // delivers `onmessage` and `onclose` from the first moment the
        // socket exists — the close of a connection that never opened is
        // still a close — and the reader is what NOTICES the death: a
        // socket whose handshake never completes has no frames, so waiting
        // for the open before reading means waiting forever for a death
        // nobody is listening for (measured: the run hung with the peer
        // already gone). The open is a separate event (the delegate's),
        // and only the DRIVER waits for it.
        //
        // `openSignal.reset()` above armed the gate for the next
        // generation: the driver parks on it until the delegate says the
        // handshake completed, and a hang-up abandons it.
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
                if generation != started {
                    // Stopped (or ended) while this connection lived: hang up
                    // with the courtesy close, like `stop()`'s ws.close(1000).
                    // The .goingAway code URLSession then stamps on the task
                    // is what the catch clause below reports — 1000 verbatim,
                    // so the loop re-reads it from the task (the one place
                    // the truth lives after a cancel we issued ourselves).
                    task.cancel(with: .goingAway, reason: nil)
                    break read
                }
            } catch {
                // The hang-up that broke the receive came from us (stop/end
                // bumped the generation and cancelled bare): the web client's
                // stop() closes with 1000, so that is the code to report —
                // but ONLY if this generation is still the current one. When
                // a replace() (a newer `run`) is already in flight, the newer
                // generation owns the socket and this task's death is the
                // replacement's: URLSession wrote .goingAway's 1000 itself,
                // and reporting anything else would let a code from OUR
                // hang-up be read as the server's verdict.
                if generation != started {
                    closeCode = task.closeCode.rawValue == 0 ? 1000 : task.closeCode.rawValue
                    break read
                }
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
                var raw = task.closeCode.rawValue
                if raw == 1005 || raw == 0 {
                    // The close frame's verdict reaches the task a beat after
                    // the reader gave up: the delegate is told of it. Give it
                    // a moment, because the code is the server's verdict (and
                    // a 1013 carries the wait).
                    for _ in 0..<40 {
                        if closeCodeSeen != 0 { raw = closeCodeSeen; break }
                        try? await Task.sleep(nanoseconds: 5_000_000)
                    }
                }
                closeCode = (raw == 1005 || raw == 0) ? 1006 : raw
                // The reason the server sent with the close ("wait N"), from
                // the task or from the delegate that heard the close frame.
                closeReason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? closeReasonText
                break read
            }
        }
        // A generation that ended while we were between receives hung the
        // line up OURSELVES (stop/end bumped the counter and cancelled): the
        // web client's stop() closes with 1000, so that is what we report —
        // the task's own stamp after a cancel we issued (goingAway's 1000,
        // or 0 if URLSession had nothing to stamp, which is still our
        // hang-up). A NEWER run (replace) is NOT ours: `started` still
        // matches in that case — only end() bumps the socket's counter — so
        // this reader's death goes through the mapping in the catch clause
        // like any other loss of the line, which is what the browser's
        // close() of a live socket reports too.
        if generation != started {
            closeCode = max(task.closeCode.rawValue, 1000)
        }
        closeLocal(was: task)
        return (closeCode, closeReason)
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
        // The statement that this device was forgotten: a proof checked over
        // raw text (inbox.ts's onmessage, before the frame queue), because
        // the close verdict rests on it.
        if text.hasPrefix("{\"t\":\"unlinked\"") {
            let ok = Self.provenUnlinked(text, me: me, deviceId: deviceId,
                                         now: Int64(clock.wallNowMs))
            continuation.yield(.unlinked(proofOK: ok))
            return
        }
        guard let frame = ServerFrame.parse(text, droppingJunk: true) else { return }
        continuation.yield(.frame(frame))
    }

    /// Does this raw unlinked statement check out? The web's unlinkProven:
    /// parse strictly, then the account key's statement over this very device.
    private static func provenUnlinked(_ text: String, me: Identity, deviceId: String, now: Int64) -> Bool {
        guard let raw = try? JSONValue.parse(text) else { return false }
        return Unlink.proofOk(raw, inbox: me.publicKeyB64, device: deviceId, now: now) { inbox, sig, data in
            guard let sigBytes = Base64URL.decode(sig),
                  let pub = Base64URL.decode(inbox), pub.count == 32 else { return false }
            return Identity.verify(signature: sigBytes, message: data, publicKey: pub)
        }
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
        guard let task else { return false }
        let now = clock.monotonicNowMs
        // A tick on a connection with a probe in flight: the tick does
        // nothing, a resume shortens the armed wait when its deadline would
        // be sooner. Either way there is no NEW ping, so there is nothing new
        // to watch — the already-armed watchdog answers for both.
        if liveness.probeAlreadyRunning(waitMs: waitMs, nowMs: now) {
            probeUntil = liveness.probeUntil
            return false
        }
        let text = liveness.sendPing(nowMs: now, queueCount: unconfirmed.queue.count)
        probeUntil = liveness.probeUntil
        armedWaitMs = waitMs
        // Fire-and-forget: a failed send is exactly the dead line the probe
        // will find; inbox.ts catches the same exception and replaces.
        Task { try? await task.send(.string(text)) }
        return true
    }

    /// The deadline of the probe in flight (nil: none in flight). The driver's
    /// watchdog sleeps TO this instant rather than counting `waitMs` from a
    /// possibly-late wake-up, so a resume's shortened probe cannot be
    /// re-armed at 10 s by a timer that woke up early.
    var probeDueMs: Double? { liveness.probeUntil }

    /// Resolves when the socket has opened (the task is set: URLSession has
    /// finished the HTTP upgrade and is about to read). The test join uses it
    /// to fire its first send AFTER the line is up, because URLSession drops
    /// a send issued while the task is still connecting.
    ///
    /// It answers DEAD too, and the caller must then check whether it ever
    /// opened: `run` marks this gate with `openedOrDead` because a
    /// generation the driver hung up on (the connect timeout, a stop) has NO
    /// open coming, and a driver parked here would never see its own
    /// timeout's verdict — never redial, never run the ladder. A caller that
    /// only knows this property reads a death-before-open as "open", which
    /// is why `didOpen` exists: after `opened` returns, `didOpen` says
    /// whether there is a connection to talk into.
    var opened: Void {
        get async {
            let token = openSignal.token()
            await openSignal.waitOrDead(token, dead: { self.taskIsDead })
        }
    }

    /// The generation the CURRENT `run` call started under, set the instant
    /// it installs its task (nil before the first run). The `opened` gate
    /// uses it: the wait is dead once the generation `run` owns is no longer
    /// the socket's generation.
    private(set) var runGeneration: Int?

    /// The gate this socket's `run` owns, for the `opened` property: true
    /// once `run` installed its task and its generation can no longer open
    /// (a `kill`/`end` bumped the generation). Before the first `run` there
    /// is no generation to be dead, so a test waiting on a socket it has not
    /// started still waits for the real open.
    private var taskIsDead: Bool {
        runGeneration.map { $0 != generation } ?? false
    }

    /// Whether the gate is open right now (the caller of `opened` deciding
    /// "opened, or died while opening").
    var didOpen: Bool { openSignal.isOpenNow }

    /// How long the CURRENT connect has been going (milliseconds): the
    /// TypeScript's `Date.now() - this.connectWall`, which is how a poke
    /// tells "a connect that is still trying" from "a connect that has
    /// hung" (`STALE_CONNECT_MS`).
    var connectAgeMs: Double {
        guard let startedAt = connectStartedAt else { return 0 }
        return clock.monotonicNowMs - startedAt
    }
    /// When the current connect started (monotonic).
    private var connectStartedAt: Double?

    /// THE OPEN, as URLSession reports it: the handshake HTTP completed.
    /// This is the browser's `onopen`, and it is the only moment the socket
    /// is really open — the moment the connect timeout stops counting and
    /// the clock the watchdog measures from starts.
    ///
    /// The task identity is checked: an open that belongs to a REPLACED
    /// connection says nothing about the current one (the web client's
    /// `this.ws === ws`).
    public func noteOpened(_ task: URLSessionWebSocketTask) {
        guard task === self.task else { return }
        // onopen's clock is stamped HERE, not before the callback: the
        // opening move (contacts, deferred flush) goes out INSIDE the
        // callback, so a stamp taken before it says "the line opened before
        // those frames were even built". It must also precede `open()`: the
        // driver wakes on the gate and reads this clock, and "the socket
        // opened at-or-before the driver noticed" is the bound its watchdog
        // arithmetic relies on. And it is the CURRENT connection's stamp: a
        // new run always re-stamps (and drops the hello clock, which belongs
        // to the hello the event consumer sees, not to open).
        openedAt = clock.monotonicNowMs
        helloAt = nil
        openSignal.open()
        hookLock.lock()
        let hook = onOpenHook
        hookLock.unlock()
        hook?(self)
    }

    /// THE session of the inbox: created WITH the delegate that knows when
    /// the handshake completed.
    ///
    /// `URLSession.delegate` is read-only once the session exists (the
    /// delegate must be there BEFORE the first task), so the delegate cannot
    /// be installed later — the session has to be born with it. This is the
    /// one way to get a session that can report its own open.
    public func makeSession(configuration: URLSessionConfiguration = .default) -> URLSession {
        if let ownedSession { return ownedSession }
        let delegate = InboxOpenDelegate(
            onOpen: { [weak self] task in
                self?.noteOpened(task)
            },
            onClose: { [weak self] code, reason in
                self?.closeCodeSeen = code
                guard let reason, let text = String(data: reason, encoding: .utf8), !text.isEmpty else { return }
                self?.closeReasonText = text
            },
            previous: nil
        )
        let made = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        ownedSession = made
        return made
    }

    /// The session this socket talks over — the one `makeSession` made, with
    /// the delegate that reports the open.
    public var session: URLSession { makeSession() }

    /// The session the socket owns (nil until `makeSession`).
    private var ownedSession: URLSession?

    /// The one-shot gate `run` opens at the same moment the handshake
    /// completes (the delegate's word, not a guess).
    private let openSignal = OpenSignal()
    /// The app's `onopen`: what the web client runs when the socket opens
    /// (the status, the opening move). It is fired by the DELEGATE, at the
    /// instant the handshake really completed.
    private var onOpenHook: (@Sendable (InboxSocket) -> Void)?
    /// The hook's own lock (it is written by `run` and read by the
    /// delegate's queue). A lock cannot be taken in an async context, so
    /// the write goes through this sync method.
    private let hookLock = NSLock()

    private func setOnOpenHook(_ hook: @escaping @Sendable (InboxSocket) -> Void) {
        hookLock.lock()
        onOpenHook = hook
        hookLock.unlock()
    }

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
    /// Hangs up. A plain `cancel()`, NOT `cancel(with: .goingAway)`: the
    /// latter makes URLSession stamp closeCode 1001 itself, and then a
    /// replacement the DRIVER chose would look like the server's verdict.
    /// Left at 0, the code belongs to `run`'s generation check — "we ended
    /// this one" is 1000, the web client's `stop()` close, and only a code
    /// the server actually put in a close frame survives.
    public func kill() {
        task?.cancel()
        // The generation that owned any `opened` waiter just lost its
        // connection: wake it, and let the waiter's own checks (the driver's
        // generation comparison, `didOpen`) decide what a death means. A
        // bare cancel can leave the task's completion hanging (the goingAway
        // rule below is why stop/end use it instead), so this wake cannot
        // ride the task's lifecycle — it rides the generation bump.
        openSignal.abandonAll()
    }

    /// The frame goes out if the socket is up. Worth-keeping frames join the
    /// unconfirmed ledger; everything else is fire-and-forget, and frames
    /// worth keeping that cannot go out are deferred by the caller (the app
    /// layer, which knows whether it is away or connecting).
    public func send(_ frame: ClientFrame) {
        guard let task else { return }
        unconfirmed.sent(frame)
        enqueueWrite(task, frame.jsonString)
    }

    /// The frame goes on the wire, behind the ones already queued.
    ///
    /// One writer, so the frames go out in the order they were sent: a task
    /// per frame would let two of them overtake each other, and the order
    /// matters (the opening move is the contacts frame and then the deferred
    /// ones, so a removal made while offline beats the stale full list).
    /// The browser's `WebSocket.send` is ordered too.
    private func enqueueWrite(_ task: URLSessionWebSocketTask, _ text: String) {
        let start: Bool = writeLock.withLock {
            writeQueue.append((task, text))
            let wasWriting = writing
            writing = true
            return !wasWriting
        }
        guard start else { return }
        Task { await drainWrites() }
    }

    /// The queue goes out, in order, one frame at a time.
    ///
    /// A write that hangs does not hold the rest forever: the watchdog
    /// hangs the line up, and the write that was stuck fails with it.
    private func drainWrites() async {
        while true {
            let next: (URLSessionWebSocketTask, String)? = writeLock.withLock {
                guard !writeQueue.isEmpty else {
                    writing = false
                    return nil
                }
                return writeQueue.removeFirst()
            }
            guard let next else { return }
            try? await next.0.send(.string(next.1))
        }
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

    /// The read loop ended: only THIS generation's bookkeeping. A reader
    /// superseded by `replace()` (the driver started a new task and cancelled
    /// this one) must not nil the task the new connection owns, and the
    /// stream stays open for the app: the driver's life is longer than one
    /// connection's, and `finish` belongs to `end()`.
    func closeLocal(was: URLSessionWebSocketTask) {
        if task === was { task = nil }
    }

    /// The driver is done for good (final fate, or stopped): the stream ends,
    /// and every consumer of `events` sees its last event. A connection that
    /// is still opening notices the next frame it reads (or throws on the
    /// one it is in) and closes itself with 1000.
    /// The driver is done for good (final fate, or stopped): the stream ends,
    /// and every consumer of `events` sees its last event. A connection that
    /// is still being HUNG UP ON keeps its task: `end()` bumps the
    /// generation, and the reader notices between receives (or its receive
    /// errors under the cancel the driver already issued) — cancelling the
    /// task HERE too would be a second hang-up racing the first, and the
    /// stream finish is what frees the consumer.
    public func end() {
        generation += 1
        openSignal.abandonAll()
        continuation.finish()
    }
}

/// A one-shot gate: `wait` returns once `open` has been called, and anyone
/// who arrives late goes straight through. Foundation has no such thing, and
/// a test that joins on a socket needs exactly this (a nap is what makes
/// driver tests flaky).
///
/// Every waiter gets its OWN token. That is not a detail: two waits on the
/// SAME socket are normal (the reader waits for the open, and the driver
/// waits for the same open), and keying the waiters by their owner — the
/// socket — made the second registration overwrite the first, so one of the
/// two was never woken (measured: the driver's wait never returned, and the
/// connect timeout's verdict never reached the ladder).
final class OpenSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var nextToken: UInt64 = 0

    /// A fresh identity for one wait. The caller keeps it and hands it back
    /// to `abandon(token:)` when it gives up on that wait.
    func token() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        nextToken += 1
        return nextToken
    }

    /// A new connection starts closed: the join of the next generation waits
    /// for the NEXT open, not for the one that already happened. The pending
    /// waiters are NOT resumed — a resumed-by-reset waiter would send into a
    /// socket that is not open yet, and the generation that parked a waiter
    /// here owns its answer (`open()`, or `abandon` when the generation
    /// itself dies). Resetting the flag is the whole move; releasing stale
    /// waiters is what made a replaced connect hang forever: the array
    /// version resumed continuations that belonged to a generation nobody
    /// had given up on.
    func reset() {
        lock.lock()
        isOpen = false
        lock.unlock()
    }

    /// The open happened: everyone parked is released, and the gate stays
    /// open for whoever comes later.
    func open() {
        lock.lock()
        isOpen = true
        let pending = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()
        for k in pending { k.resume() }
    }

    /// The generation died with no open coming: everyone parked is released
    /// WITHOUT opening the gate, and each caller decides what a
    /// death-before-open means by reading `isOpenNow`.
    func abandonAll() {
        lock.lock()
        let pending = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()
        for k in pending { k.resume() }
    }

    func wait(_ token: UInt64) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen {
                lock.unlock()
                k.resume()
            } else {
                waiters[token] = k
                lock.unlock()
            }
        }
    }

    /// Whether the gate is open right now (the driver's read-loop check: a
    /// generation that died while its task was still opening must not treat
    /// "we were never open" as "we opened and died").
    var isOpenNow: Bool { lock.lock(); defer { lock.unlock() }; return isOpen }

    /// The gate the reader waits on: open, OR `dead` says so — whichever
    /// first, and the caller decides what a death-before-open means by
    /// reading the flag and `isOpenNow`. `dead` is polled under the SAME
    /// lock the continuations are registered under, so there is no window
    /// where the caller checked, found nothing, parked, and nobody ever
    /// wakes it: registration is where the last check happens.
    func waitOrDead(_ token: UInt64, dead: @Sendable () -> Bool) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen || dead() {
                lock.unlock()
                k.resume()
            } else {
                waiters[token] = k
                lock.unlock()
            }
        }
    }
}

/// The bridge to URLSession's own news about the WebSocket: the only
/// honest answer to "is the socket open yet?".
///
/// `URLSessionWebSocketDelegate.urlSession(_:webSocketTask:didOpenWithProtocol:)`
/// fires when the HTTP upgrade COMPLETED — the browser's `onopen`. Nothing
/// else in Foundation reports it: a WebSocket task has no "ready state", and
/// `receive()` only speaks when a frame arrives (which never happens on a
/// connection that hangs in the upgrade — exactly the case the connect
/// timeout exists for).
///
/// The delegate the session already had is CHAINED, not replaced: the inbox
/// may share its session with the API client, and that client's delegate
/// must keep hearing about its own tasks.
final class InboxOpenDelegate: NSObject, URLSessionWebSocketDelegate {
    private let onOpen: @Sendable (URLSessionWebSocketTask) -> Void
    /// The close and its reason: the server's "wait N" comes with the close.
    private let onClose: @Sendable (Int, Data?) -> Void
    private let previous: URLSessionDelegate?

    init(onOpen: @escaping @Sendable (URLSessionWebSocketTask) -> Void,
         onClose: @escaping @Sendable (Int, Data?) -> Void = { _, _ in },
         previous: URLSessionDelegate?) {
        self.onOpen = onOpen
        self.onClose = onClose
        self.previous = previous
    }

    // The internal name is NOT `protocol` (a keyword): the external name is
    // the one the protocol demands, and that is what the call sites use.
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol proto: String?) {
        onOpen(webSocketTask)
        (previous as? URLSessionWebSocketDelegate)?
            .urlSession?(session, webSocketTask: webSocketTask, didOpenWithProtocol: proto)
    }

    /// The task failed: the upgrade was refused (an HTTP status the worker
    /// answered with) or the line died. Foundation reports it here and NOWHERE
    /// else — the reader's `receive()` only throws later, when the connection
    /// is already gone — so this is where the reason for a refused connect is
    /// to be found.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            NSLog("cha7: inbox task ended: %@", String(describing: error))
        }
        (previous as? URLSessionTaskDelegate)?
            .urlSession?(session, task: task, didCompleteWithError: error)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        onClose(closeCode.rawValue, reason)
        (previous as? URLSessionWebSocketDelegate)?
            .urlSession?(session, webSocketTask: webSocketTask, didCloseWith: closeCode, reason: reason)
    }

}
