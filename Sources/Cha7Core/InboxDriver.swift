// Stage 2, part six: the driver — the thing that owns the real timers on top
// of InboxSocket. Socket.swift is the rules with the clock as an argument,
// InboxSocket.swift is one connection's reader, and this file is inbox.ts's
// shell: connect, watch, die, back off, connect again. Every timer is a Task
// and every Task checks a generation counter the way inbox.ts checks
// `this.ws === ws` inside its setTimeout bodies — a stale timer that wakes
// after its connection was replaced says nothing and does nothing. There is
// exactly one `events` consumer (the task `run` starts), so decoded frames
// have one home. The key ring and the decrypt/store/ack pipeline are the next
// parts; what lives here is scheduling and wiring.
//
// The web client is a single-threaded message loop, and the actor IS that
// shape: each method runs to completion without interleaving, which is what
// lets `generation` and the ladder be plain `var`s instead of locks. The two
// places the TypeScript CANCELS a timer (`clearTimeout`: the reconnect wait
// on a poke, the watchdog when its pong arrives) are Task cancellations
// here, and both are marked where they are.

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Owns the socket the way `Inbox` does: one connection at a time, the 50 s
/// ping, the probe's watchdog (with its one busy extension), the connect
/// timeout, the backoff ladder between deaths, and the two final fates.
///
/// Everything with a decision in it already lives in Socket.swift (tested
/// against a FakeClock). What is here is scheduling. The app's three
/// callbacks (`onStatus`, `onHello`, `contactsFrame`) are the same three
/// inbox.ts's constructor takes; the tests set them through the `…ForTests`
/// setters.
public actor InboxDriver {
    /// Where a connection's death sends the ladder. `stopped`: the driver
    /// True when the server showed a valid signed statement that THIS
    /// device was forgotten (inbox.ts's `unlinked`): only then is a 4003 a
    /// final wipe, not merely the server's word. It does not reset on a
    /// reconnect either — once proven, it is proven.
    private var unlinkedProof = false

    /// stopped or the fate was final — no next connect.
    enum Outcome: Equatable { case stopped, weather, overLimit }

    let socket: InboxSocket
    let session: URLSession
    let clock: InkClock
    /// Every status change the web client would paint: connecting, online,
    /// and the two fates that end the account (the app's own `onStatus`).
    public var onStatus: (@Sendable (SocketStatus) -> Void)?
    /// The first frame after connecting: my devices, the push key, retention
    /// (the keys pipeline the next part plugs in listens here too).
    public var onHello: (@Sendable (ServerFrame) -> Void)?
    /// Another device of the account just connected (the web client's
    /// `onDevSeen`): its id, and when it was seen. Nothing is read or
    /// written for it here: the app decides what to do with it.
    public var onDevSeen: (@Sendable (String, Int) -> Void)?
    /// The full contact list to open a connection with (nil: nothing to
    /// say). Awaited, so it can come off a database; the answer is dropped
    /// if the connection died while it was being built.
    public var contactsFrame: (@Sendable () async -> ClientFrame?)?
    /// This device's rotating keys: what opens what arrives. Without them
    /// the messages that come stay on the server (the TypeScript's
    /// `awaitHandoff`).
    public var keyRing: KeyRing?
    /// Where received messages go (the TypeScript's `onBatch`). Without it
    /// nothing is stored and nothing is acked: a message that is not
    /// stored comes again.
    public var incomingStore: IncomingStore?
    /// The state of the keys (the TypeScript's `KeyState`): `ready` (this
    /// device can open what arrives), `waiting` (it asked another device of
    /// the account for the chain) or `starting` (neither yet).
    public var onKeys: (@Sendable (KeyState) -> Void)?
    /// The HTTP client: the sends that do not go over the socket.
    public var net: Net?
    /// The certificate the API calls carry (this device's).
    public var cert: String = ""

    /// Bumped by every death, poke-replace, `stop` and `end`; a timer
    /// compares the world to it before it speaks. It is the TypeScript's
    /// `this.ws` identity: WHO the current connection is. A connection that
    /// was replaced is not the current one any more, so the timers that
    /// belonged to it say nothing (the TS's `this.ws === ws`).
    private var generation = 0
    /// `closed` in the TypeScript: the driver was stopped. The loop ends;
    /// a later `run()` starts again (the TS's `start()` clears it).
    private var stopped = false
    /// `replace(ws, true)`: connect again AT ONCE, without the ladder.
    private var reconnectNow = false
    /// The reconnect sleep's own Task, so a poke can cut it short (the
    /// TS's `clearTimeout(this.timer)`).
    private var napTask: Task<Void, Never>?
    /// The TS's `selfWait`: the `self` frames waiting for the server's
    /// answer, keyed by the envelope's id. Each one resolves with the
    /// server's status (`sent`), or with 0 — the TS's "no answer, fall back
    /// to HTTP" — when the connection dies or the wait runs out.
    private var selfWait: [String: CheckedContinuation<Int, Never>] = [:]
    /// `SELF_WAIT_MS` in the TypeScript: how long a `self` frame waits for
    /// its answer before falling back to HTTP.
    public static let selfWaitMs: Double = 5_000
    /// The envelopes this session has already tried to send, as
    /// "inbox id". A second try tells the inbox to look whether it already
    /// holds a copy (the TS's `tried`).
    private var tried: Set<String> = []
    /// When this driver started: an envelope older than this may have gone
    /// out in an earlier session, so it is a retry too (the TS's `since`).
    private let since: Double
    /// The one `events` consumer runs under this; `stop` bumps it so the
    /// consumer leaves its stream instead of feeding a stopped driver.
    private var loopGeneration = 0
    /// The ladder, the driver's own (the jitter drawn at the moment the wait
    /// is scheduled, the way scheduleReconnect draws it).
    private var backoff: Backoff
    /// A final fate (4001/4003): no more connects, no more sends. `ended`.
    private var ended = false

    /// What the ladder has slept, in order, recorded the instant each wait
    /// was drawn — the test's proof that the driver SLEEPS the ladder's
    /// numbers (the real ones, not FakeClock's arithmetic).
    public private(set) var scheduledDelays = [Double]()
    /// The test's status hook, run in the actor's executor beside `onStatus`
    /// (settable so a test can watch a driver it did not build).
    private var onStatusHook: (@Sendable (SocketStatus) -> Void)?
    /// Whether the line is up: the status the app painted last. The app can
    /// read it instead of keeping its own copy of the state.
    public private(set) var isOnline = false
    /// The keys' state as last told to the app (the TypeScript's
    /// `keyState`).
    private var keyStateValue: KeyState?
    /// Messages came on this connection while there was no chain to open
    /// them with (they were left on the server).
    private var leftWaiting = false
    /// The account has no other device (the last hello said so).
    private var alone = false
    /// The open chat, or nil: what the app is showing.
    private var activeChat: String?
    /// The app is in the background (the web's `document.hidden`).
    private var appHidden = false
    /// Whether the server has been told that this app is away (the web's
    /// `this.away`): it is the app's own state, so it outlives the
    /// connection, and a new socket says it again when it opens.
    private var away = false
    /// May this photo/audio download without a tap?
    private var autoDownload: (@Sendable (MediaMeta) -> Bool)?
    /// What the planner decided outside the database.
    private var onEffects: (@Sendable ([BatchEffect]) -> Void)?
    /// A batch landed in the database: the app redraws what changed.
    private var onStored: (@Sendable () -> Void)?

    /// The driver owns the inbox's session: the socket makes it (with the
    /// delegate that reports the open — a session without it could never say
    /// when it opened, and the connect timeout would be meaningless).
    public init(socket: InboxSocket, configuration: URLSessionConfiguration = .default) {
        self.socket = socket
        self.session = socket.makeSession(configuration: configuration)
        self.clock = socket.clock
        self.backoff = Backoff(random: socket.random)
        self.since = socket.clock.wallNowMs
    }

    /// The test's hooks. An app passes its callbacks at init when the app
    /// layer arrives; these exist so a driver the test built can be watched
    /// and fed without one.
    public func setOnStatusForTests(_ hook: @escaping @Sendable (SocketStatus) -> Void) { onStatusHook = hook }
    /// Every status change the app paints (the web client's `onStatus`).
    public func setOnStatus(_ hook: @escaping @Sendable (SocketStatus) -> Void) { onStatus = hook }
    /// The keyring that opens what arrives, and where the messages go.
    public func setKeyRing(_ ring: KeyRing) { keyRing = ring }
    public func setOnKeysForTests(_ hook: @escaping @Sendable (KeyState) -> Void) { onKeys = hook }
    /// The keys' state as last told to the app.
    public var keyState: KeyState? { keyStateValue }
    public func setIncomingStore(_ store: IncomingStore) { incomingStore = store }
    /// The membership certificate the API calls carry (the web client's
    /// `me.cert`): without it the server refuses the send, the key lookup and
    /// the file upload with a 403.
    public func setCert(_ cert: String) { self.cert = cert }
    /// The network the API calls go over. Without it there is no connection:
    /// every send answers "No connection." and the outbox retries it forever.
    public func setNet(_ net: Net) { self.net = net }
    public func setContactsFrameForTests(_ f: @escaping @Sendable () async -> ClientFrame?) { contactsFrame = f }

    /// What the planner needs that only the app knows: which chat is on
    /// screen, whether the app is in the background, and whether a file may
    /// download without a tap.
    ///
    /// These are the two browser inputs the web client reads from the page
    /// (`document.hidden` and the open chat). Here they are what the app says:
    /// `scenePhase` and the window that is on top.
    public func setBatchInputs(active: String?, hidden: Bool,
                              autoOk: @escaping @Sendable (MediaMeta) -> Bool = { _ in false }) {
        activeChat = active
        appHidden = hidden
        autoDownload = autoOk
        // The app went to the background, or came back. The server counts a
        // hidden app as offline, so it is told with a frame (the web's
        // `setAway`): it waits half a second for the ack of a hidden app and
        // the full one and a half for an app in front, and a hidden app that
        // does not ack is not waited for again.
        if away != hidden {
            away = hidden
            socket.setAway(hidden)
        }
    }

    /// What the planner decided outside the database: a receipt to send, a
    /// file to fetch, a pop-up to show. The app says what to do with each.
    public func setOnEffects(_ hook: @escaping @Sendable ([BatchEffect]) -> Void) { onEffects = hook }

    /// The per-contact "they have no usable rotating key" cooldown
    /// (inbox.ts's `noKey`): someone who has not opened the updated app must
    /// not cost one key lookup per outbox retry.
    private var noKey = NoKeyWait()
    /// Rotating-key lookups under way, one per person (inbox.ts's `lookups`):
    /// two messages to someone new cost one request, not two.
    private var lookups: [String: Task<EpochKeys, Error>] = [:]
    /// The app is told when a batch landed, so it can redraw the list and the
    /// open chat. Without it the window would only change when something else
    /// happened to poke it.
    public func setOnStored(_ hook: @escaping @Sendable () -> Void) { onStored = hook }
    /// The hello frame (the web client's `onHello`): the server's own limits.
    public func setOnHello(_ hook: @escaping @Sendable (ServerFrame) -> Void) { onHello = hook }
    /// The `devseen` frame (the web client's `onDevSeen`).
    public func setOnDevSeen(_ hook: @escaping @Sendable (String, Int) -> Void) { onDevSeen = hook }

    // ---------- the public life of the driver ----------

    /// The driver's life: connects, dies, backs off, and connects again
    /// until `stop`/`end` or a final close. Awaiting this is how the app
    /// keeps its inbox alive.
    public func run() async {
        loopGeneration += 1
        let loopGen = loopGeneration
        let stream = socket.events
        let consumer = Task {
            for await event in stream {
                // The hop that joins this call's consumer: a stop or a new
                // run moved on, and this consumer is nobody's frame handler
                // anymore.
                if self.notCurrent(loopGen) { break }
                await self.handleEvent(event)
            }
        }
        // `start()` in the TypeScript: a stopped driver starts again (a
        // final fate does not: `ended`).
        guard !ended else { return }
        stopped = false
        while !Task.isCancelled && !ended && !stopped {
            // The server said to leave this inbox alone: no connect before
            // then (the web's `waitHeld`). The wait ends on its own.
            let until = ownHoldUntil()
            if until > Date().millisSinceEpoch {
                let ms = max(1000, until - Date().millisSinceEpoch)
                scheduledDelays.append(ms)
                await nap(ms)
                continue
            }
            let outcome = await oneConnect()
            if outcome == .stopped || Task.isCancelled || ended || stopped { break }
            // `replace(ws, true)`: the TS connects again AT ONCE, with the
            // ladder's attempt already reset. The ladder's wait is skipped
            // entirely.
            if reconnectNow { reconnectNow = false; continue }
            // The server asked to wait: the ladder's delay does not apply,
            // the wait says for how long.
            let heldUntil = ownHoldUntil()
            if heldUntil > Date().millisSinceEpoch {
                let ms = max(1000, heldUntil - Date().millisSinceEpoch)
                scheduledDelays.append(ms)
                await nap(ms)
                continue
            }
            // scheduleReconnect's arithmetic: the attempt's base, the jitter
            // drawn NOW (an injected drawer that says 0 is how the tests pin
            // the band's floor), and the timer armed.
            let ms = backoff.nextDelay()
            scheduledDelays.append(ms)
            await nap(ms)
        }
        consumer.cancel()
    }

    /// Stops the driver: the web client's `stop()`. Unconfirmed frames go
    /// back to the deferred queue for a later `run()`; the account is NOT
    /// ended, so a resume reconnects. The event stream closes (the consumer
    /// leaves when it sees the loop generation moved), so a parked reader
    /// cannot wedge on a full buffer.
    public func stop() {
        stopped = true
        generation += 1
        loopGeneration += 1
        socket.connectionDied()
        // The hang-up is `cancel(with: .goingAway)`, NOT `kill()`'s bare
        // `cancel()`, and the reason is URLSession's task lifecycle, which
        // the whole test suite lives on: a task stopped by a bare cancel
        // NEVER completes (measured: its state stays `.running` forever and
        // `finishTasksAndInvalidate()` never calls its completion), so the
        // session leaks a zombie that makes the next test's first WebSocket
        // hang unopened. A goingAway cancel completes the task — and it is
        // also the 1:1 hang-up, what the browser's `ws.close()` writes.
        // The code it stamps (1001) cannot lie to the fate table either:
        // this generation is dead, so its close code is never read.
        socket.task?.cancel(with: .goingAway, reason: nil)
        socket.end()
    }

    /// Ends the account for this device (4001/4003, or the app deleting
    /// itself): no more connects, no more sends, the ledger dropped, and the
    /// event stream closed.
    public func end() {
        stopped = true
        generation += 1
        loopGeneration += 1
        ended = true
        socket.accountEnded()
        // GoingAway for the same session-hygiene reason stop() documents:
        // a bare-cancelled task never completes, and an app that ends its
        // account keeps the URLSession alive (Net/API traffic) with a
        // zombie in it. The generation is already bumped, so the 1001 this
        // stamps is never read by the fate table.
        socket.task?.cancel(with: .goingAway, reason: nil)
        socket.end()
    }

    /// The app came back to the foreground, or the network came back: try at
    /// once (a night of failed tries does not get to charge a person who is
    /// HERE), and with a connection that looks open, PROVE it first — the
    /// short probe, whose watchdog may replace the socket.
    public func poke() {
        // `if (this.closed) return;` — a stopped driver stays stopped
        // until a `run()` starts it again.
        guard !ended, !stopped else { return }
        // attempt = 0: "a person is here: no long wait left over from a
        // night of failed tries."
        backoff.reset()
        if socket.didOpen {
            // The socket looks open: PROVE it (the TS's short probe, whose
            // watchdog may replace the socket).
            socket.probe(waitMs: Liveness.pongWaitResumeMs)
            return
        }
        if socket.task != nil {
            // It is still CONNECTING. The TS replaces it only when the
            // connect has gone stale (`STALE_CONNECT_MS`); a fresh connect
            // is left alone.
            if socket.connectAgeMs >= Liveness.staleConnectMs {
                replace(now: true)
            }
            return
        }
        // No connection: the TS clears the reconnect timer and connects at
        // once (`clearTimeout(this.timer); this.attempt = 0; this.connect()`).
        // Cutting the sleep is the same move: the loop's next step is the
        // connect, and the ladder's wait never happened.
        napTask?.cancel()
    }

    /// A `self` frame: one envelope to my own inbox, answered by the
    /// server with a `sent` frame carrying the status (202: stored, 410:
    /// the key is too old to seal to, 4xx: refused).
    ///
    /// The TypeScript's `sendSelf`: no socket means no answer (0), a
    /// connection that dies means no answer (0), and no answer at all
    /// within `SELF_WAIT_MS` means no answer (0). The three are the SAME
    /// answer, because the caller falls back to HTTP on all three.
    public func sendSelf(_ env: Envelope, retry: Bool = false) async -> Int {
        // `if (!ws || ws.readyState !== WebSocket.OPEN) return 0`
        guard socket.didOpen, socket.task != nil else { return 0 }
        let id = env.id
        return await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
            selfWait[id] = cont
            // The wait's own timer (the TS's `setTimeout(..., SELF_WAIT_MS)`):
            // an unanswered `self` frame falls back to HTTP instead of
            // waiting forever.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.selfWaitMs * 1_000_000))
                await self?.selfTimedOut(id)
            }
            socket.send(.selfEnvelope(env, retry: retry))
        }
    }

    /// Is this envelope a retry (the TypeScript's `retried`)?
    ///
    /// An envelope with this id may have reached that inbox before: this
    /// session tried it, or it was written before the session began (so an
    /// earlier one may have sent it). The inbox is told, and only then does
    /// it look for a copy it already holds. Guessing "yes" too often only
    /// costs the inbox a lookup; a missed "yes" at worst leaves a second
    /// copy, which the receiving app drops.
    private func retried(to: String, env: Envelope) -> Bool {
        let key = "\(to) \(env.id)"
        let again = Double(env.ts) < since || tried.contains(key)
        if tried.count > 5000 { tried.removeAll() }
        tried.insert(key)
        return again
    }

    /// The `sent` frame arrived: this envelope's status.
    private func resolveSelfWait(_ id: String, _ status: Int) {
        guard let cont = selfWait.removeValue(forKey: id) else { return }
        cont.resume(returning: status)
    }

    /// The wait ran out (or the answer came first): whoever answers FIRST
    /// wins, and the second one finds nothing to resume.
    private func selfTimedOut(_ id: String) {
        resolveSelfWait(id, 0)
    }

    /// The connection died: every pending `self` frame falls back to HTTP
    /// (the TS's `for (const done of this.selfWait.values()) done(0)`).
    private func failAllSelfWaits() {
        let pending = selfWait
        selfWait.removeAll()
        for (_, cont) in pending { cont.resume(returning: 0) }
    }

    /// The frame goes out if the socket is up; a frame worth keeping that
    /// finds no socket joins the deferred queue (`sendFrame`'s two branches,
    /// one rule each).
    public func send(_ frame: ClientFrame) {
        if socket.task != nil { socket.send(frame) }
        else { socket.unconfirmed.deferIfNeeded(frame) }
    }

    /// Dropped a dead (or hanging) connection — the TypeScript's
    /// `replace(ws, now)`.
    ///
    /// `now: false` is the connect timeout: the TS reconnects with the
    /// usual backoff (a connect that timed out should not be hammered).
    /// `now: true` is a poke or a probe that died: the TS reconnects AT
    /// ONCE, with the ladder's attempt reset to zero.
    ///
    /// Either way the loop CONTINUES: only `stop()` and a final fate end
    /// it. (The generation moves because the dead connection is not the
    /// current one any more — the TS's `this.ws = null` — so the timers
    /// that belonged to it say nothing.)
    public func replace(now: Bool = true) {
        generation += 1
        socket.connectionDied()
        socket.kill()
        // The TS's `replace` answers every pending `self` frame with 0:
        // the socket it was waiting on is gone.
        failAllSelfWaits()
        if now {
            reconnectNow = true
            backoff.reset()
        }
    }

    // ---------- one connection's life ----------

    /// Connects, supervises until this generation dies, and says what its
    /// death means for the ladder.
    private func oneConnect() async -> Outcome {
        guard !ended, !stopped else { return .stopped }
        // A NEW connection: a new identity, the way the TS's `this.ws = ws`
        // gives every connect a fresh object. Every timer of the previous
        // connection compares itself with this counter and says nothing.
        generation += 1
        let gen = generation
        report(.connecting)
        let runTask = Task { await self.socket.run(onOpen: { _ in }) }
        // CONNECT_TIMEOUT_MS: a connect that hasn't opened by then is given
        // up (a waking device's first try can hang).
        let timeout = Task { [weak self] in
            guard let self else { return }
            // The sleep IS the timer, and a CANCELLED sleep is a CLEARED
            // timer. That distinction is the whole difference between
            // Swift's `Task.cancel()` and the TypeScript's
            // `clearTimeout(this.connectTimer)`: the TS's clear means the
            // callback NEVER RUNS, while a cancelled `Task.sleep` merely
            // RETURNS EARLY and the body would keep going — and this body
            // hangs up on the connection that just opened. Measured: the
            // driver killed its own fresh socket the instant it opened
            // (the task's receive threw NSURLErrorCancelled right after
            // the open), and the connect never reached the wire.
            // `catch` IS the clearTimeout: a cancelled timer says nothing.
            do { try await self.sleepMs(Liveness.connectTimeoutMs) }
            catch { return }
            // The actor hop IS the generation check: a timer that wakes
            // after its generation was replaced says nothing, like the
            // TypeScript's `if (this.ws === ws)` inside setTimeout.
            // `replace(ws, false)`: a connect that timed out is dropped and
            // the loop reconnects with the usual backoff (the TS does NOT
            // hammer it).
            if await self.isLive(gen) { await self.replace(now: false) }
        }
        await socket.opened
        timeout.cancel()
        // onopen's clock starts here: `run` opens its signal BEFORE the
        // socket stamps `openedAt`, so reading the clock first makes "the
        // connection opened at-or-before the driver noticed" true at every
        // timing.
        let openedAt = clock.monotonicNowMs
        // The timeout may have fired between the sleep ending and this hop;
        // its replace() already hung up on the task. Same early return a
        // stop() landing here gets.
        if gen != generation {
            // stop()/poke() while we were opening: the hang-up already
            // killed this task. The status is still the close's (the TS's
            // `onclose` paints 'offline' whatever killed the socket).
            let (code, reason) = await runTask.value
            reportClose(code, reason: reason)
            // A REPLACED connection does not end the loop: the TS's
            // `replace(ws, false)` (the connect timeout) reconnects with
            // the usual backoff, and `replace(ws, true)` (a poke) at once.
            // Only a stop or a final fate ends it.
            if stopped || ended { return .stopped }
            return Self.outcome(for: code, gen: gen, current: generation)
        }
        report(.online)
        // A new socket starts as "here" on the server: a hidden app says
        // so, and the server waits half a second for its ack instead of the
        // full one and a half (the web's `if (this.away) ws.send(away)`).
        if away { socket.setAway(true) }
        // onopen's opening move, in inbox.ts's order: the contact list, then
        // the deferred frames, so a removal made offline wins over the stale
        // full list. A frame the connection died before it was built is
        // dropped (the deferred queue still holds what mattered).
        if let contacts = await contactsFrame?(), gen == generation {
            socket.send(contacts)
            socket.flushDeferred()
        }
        // The 50 s ping and its watchdog, until the read loop inside runTask
        // dies. The watchdog runs off the socket's own deadlines, so the
        // driver sleeps exactly the time the rules asked for.
        let heartbeat = Task { await self.heartbeat(gen: gen, openedAt: openedAt) }
        let (code, reason) = await runTask.value
        heartbeat.cancel()
        reportClose(code, reason: reason)
        if gen != generation {
            // Some other path (stop/end/poke) already ruled on this
            // generation's ledger; the loop ends or reconnects on its own.
            return .stopped
        }
        return Self.outcome(for: code, gen: gen, current: generation)
    }

    /// The close, and what the app hears about it: the TypeScript's
    /// `ws.onclose`. 'offline' for a lost line, 'removed'/'forgotten' for
    /// the two final verdicts — and a final verdict ENDS the account (the
    /// TS sets `closed` and `ended` and returns: no reconnect).
    ///
    /// It is called from ONE place per connection, so the status is painted
    /// once, whatever killed the socket (the server, our own hang-up, or
    /// the connect timeout).
    private func reportClose(_ code: Int, reason: String) {
        // The TS's `onclose`: every pending `self` frame falls back to HTTP.
        failAllSelfWaits()
        noteClose(code: code, reason: reason)
        switch SocketFate.fromCloseCode(code) {
        case .removed:
            ended = true
            stopped = true
            report(.removed)
            socket.accountEnded()
            // A final fate closes the channel for good (the TS's `closed`):
            // the socket's event stream ends, so the app's consumer sees
            // the last event and leaves instead of waiting for one that
            // will never come.
            socket.end()
        case .forgotten:
            // The server turned this device away as forgotten. The signed
            // statement (the unlinked frame, checked in the socket) is what
            // separates "forgotten" from "unproven": only it wipes this
            // device — inbox.ts's onclose.
            let forgotten = unlinkedProof
            ended = true
            stopped = true
            report(forgotten ? .forgotten : .unproven)
            socket.accountEnded()
            socket.end()
        default:
            report(.offline)
            // onclose's ledger: what may have been lost goes out again on
            // the next connect, unless the verdict is final.
            socket.connectionDied()
        }
    }

    /// What a close means for the waits: a close 1013 with "wait N" says
    /// for how long to leave this inbox alone (it is over its daily limit, or
    /// this was one connect too many this minute). The wait is kept even if
    /// the app is stopped now (the web's `holdFor`).
    func noteClose(code: Int, reason: String) {
        guard let wait = Cha7Wait.closeWait(code: code, reason: reason) else { return }
        holdOwn(seconds: Double(wait))
    }

    /// My own inbox, as the waits are kept (the web's `own`): the server
    /// may ask to leave it alone for a while.
    private var ownScope: String { "/inbox/\(socket.me.publicKeyB64)" }

    /// Until when the server asked this device to leave its own inbox alone
    /// (0: it didn't).
    private func ownHoldUntil() -> Double {
        guard let net else { return 0 }
        return net.holds.until(scope: ownScope, now: Date().millisSinceEpoch)
    }

    /// The server said to wait: this inbox is left alone until then.
    private func holdOwn(seconds: Double) {
        guard let net else { return }
        net.holds.hold(scope: ownScope, seconds: seconds, now: Date().millisSinceEpoch)
    }

    private func report(_ status: SocketStatus) {
        isOnline = (status == .online)
        onStatus?(status)
        onStatusHook?(status)
    }

    /// The ping, the watchdog, and the ladder's 10-second "this connection
    /// really worked" reset — while the reader lives.
    private func heartbeat(gen: Int, openedAt: Double) async {
        var watchdog: Task<Void, Never>?
        defer { watchdog?.cancel() }
        var reset: Task<Void, Never>?
        defer { reset?.cancel() }
        while gen == generation {
            // The heartbeat's own tick: a cancelled heartbeat is a cleared
            // one (the TS's clearInterval), so it stops here instead of
            // pinging a connection the driver already hung up on.
            do { try await sleepMs(Liveness.pingMs) } catch { break }
            if gen != generation { break }
            // No double-ping: a tick that finds a probe in flight does
            // nothing (the armed watchdog answers for it).
            if socket.probe() {
                watchdog?.cancel()
                watchdog = Task { [socket, clock, weak self] in
                    // The deadline Liveness just set; sleeping exactly to it
                    // (not "waitMs from a possibly-late wake-up") is what
                    // keeps a resume's shortened 4 s probe from being
                    // re-armed at 10 s by an old timer.
                    guard let self, let due = socket.probeDueMs else { return }
                    // A cancelled watchdog is a CLEARED watchdog (the TS's
                    // clearTimeout): it says nothing about the line. Without
                    // this, a cancelled sleep returns early and the
                    // watchdog fires on a connection that just answered.
                    do { try await self.sleepMs(max(0, due - clock.monotonicNowMs)) }
                    catch { return }
                    if await self.isLive(gen) { await self.watchdogFired(gen: gen) }
                }
            }
            // The ladder resets 10 s after the hello, and the TypeScript
            // checks it the same way on every tick: `helloReceived && now >=
            // openedAt + 10000`. The hello does NOT start its own 10 s — a
            // connection that opened, said hello, and lived 12 s resets; one
            // whose hello came at minute 5 does not. The FakeClock tests
            // (Stage2SocketTests) pin the arithmetic; the loop tests prove
            // the ping and the watchdog are ALIVE here.
            if reset == nil, socket.helloAt != nil,
               clock.monotonicNowMs >= openedAt + Backoff.resetAfterUpMs {
                reset = Task { [weak self] in
                    guard let self else { return }
                    if await self.isLive(gen) { await self.backoffReset() }
                }
            }
        }
    }

    private func backoffReset() { backoff.reset() }

    /// The watchdog fired: dead, or one more wait because frames were still
    /// arriving (a backlog on a slow link — one extension per probe).
    /// Re-arms with the SAME wait the socket was armed with: `armProbe(ws,
    /// waitMs)` reuses its own argument, so a resume's 4 s probe gets 4 more
    /// seconds, not 10.
    private func watchdogFired(gen: Int) {
        switch socket.probeDue() {
        case .alive:
            return
        case .extend:
            Task { [socket, clock, weak self] in
                guard let self, let due = socket.probeDueMs else { return }
                // The re-arm is a timer too: a cancelled one is a cleared
                // one and must not fire (the TS's clearTimeout).
                do { try await self.sleepMs(max(0, due - clock.monotonicNowMs)) }
                catch { return }
                if await self.isLive(gen) { await self.watchdogFired(gen: gen) }
            }
        case .dead:
            // `replace(ws, true)`: the line is dead, connect again at once.
            replace(now: true)
        }
    }

    /// The one consumer of decoded events. The pong is the watchdog's answer
    /// (splice the ledger of everything its ping preceded; the watchdog
    /// Task's own deadline check reads the cleared deadline — the TypeScript's
    /// `pongs >= pings` early return); the hello starts the ladder's reset
    /// clock and feeds the app. `sent` is the self-frame ledger (Stage 2
    /// part eight); the decrypt/store/ack pipeline arrives with it.
    private func handleEvent(_ event: InboxEvent) async {
        switch event {
        case .pong(let confirmed):
            socket.pongConfirmed(confirmed)
        case .unlinked(let proofOK):
            unlinkedProof = proofOK
        case .frame(let frame):
            if case let .hello(h) = frame {
                socket.helloAt = clock.monotonicNowMs
                onHello?(frame)
                // The hello brings the keys in line (the TypeScript's
                // `keysHello`).
                await keysHello(h)
            }
            // The messages of a `msgs` frame: opened, stored, acked.
            if case .messages(let envs, let keys) = frame {
                await handleMessages(envs: envs, keys: keys)
            }
            // The `sent` frame: the server's answer to a `self` frame, with
            // the status it gave (202 stored, 410 the key is too old, ...).
            if case .sent(let id, let status) = frame {
                resolveSelfWait(id, status)
            }
            // The `rkeys` frame: the server's answer to a publish. This is
            // where a chain made here becomes the account's (the TypeScript's
            // `onFrame` for 'rkeys').
            if case .rkeys(_, let rk) = frame {
                await keysAnswered(rk)
            }
            // The `devseen` frame: another device of the account just connected,
            // so the list this device holds is out of date.
            if case .devseen(let id, let seen) = frame {
                onDevSeen?(id, seen)
            }
        }
    }

    // ---------- the keys ----------

    /// The hello arrived: the keys are brought in line (the TypeScript's
    /// `keysHello`).
    ///
    /// The clock is right — the inbox just accepted a connect signed with
    /// it — so a wrong one must never delete keys.
    private func keysHello(_ h: Hello) async {
        guard let keyRing else { return }
        let now = clock.wallNowMs
        // The account has no other device (the last hello says so).
        alone = h.devices.count <= 1
        let isAlone = alone
        // How long undelivered things wait on the server: the server says,
        // the app caps it.
        let keep = (h.keep ?? 0) > 0 ? min(Double(Cha7Protocol.retentionMs), Double(h.keep!)) : Double(Cha7Protocol.retentionMs)
        await keyRing.prune(now: now, keepMs: keep)
        let next = await keyRing.sync(raw: h.rk, alone: isAlone, now: now)
        await keysNext(next)
    }

    /// What to do after looking at the server's state: publish, ask, and
    /// tell the app (the TypeScript's `keysNext`).
    private func keysNext(_ next: KeyNext) async {
        let was = keyStateValue
        if let publish = next.publish { socket.send(publish) }
        if let ask = next.ask { await askForChain(once: ask) }
        await tellKeys()
        if keyState != .ready || was == .ready { return }
        // The messages that arrived before the chain was confirmed were left
        // on the server: a new connection brings them again.
        if leftWaiting {
            replace(now: true)
            return
        }
        if socket.didOpen { report(.online) }
    }

    /// The server answered a publish: its copy of the chain is compared
    /// with this device's (the TypeScript's `onFrame` for 'rkeys').
    ///
    /// It is an ANSWER, so nothing is published again on it (`reply: true`).
    private func keysAnswered(_ rk: JSONValue?) async {
        guard let keyRing else { return }
        let now = clock.wallNowMs
        let next = await keyRing.sync(raw: rk, alone: alone, now: now, reply: true)
        await keysNext(next)
    }

    /// The app hears the keys' state (the TypeScript's `tellKeys`).
    private func tellKeys() async {
        guard let keyRing else { return }
        let ready = await keyRing.ready
        let waiting = await keyRing.waiting
        let state: KeyState = ready ? .ready : (waiting ? .waiting : .starting)
        if state == keyStateValue { return }
        keyStateValue = state
        onKeys?(state)
    }

    /// An envelope from me to me that is not one of the app's messages (a key
    /// handoff): the socket first, HTTP when there is no answer on it (the
    /// TypeScript's `sendOwn`). Both tries are counted, as there.
    private func sendOwn(_ env: Envelope) async -> Bool {
        let me = socket.me.publicKeyB64
        let s = await sendSelf(env, retry: retried(to: me, env: env))
        if s != 0 { return s == 202 }
        return await post(to: me, envs: [env], push: false, retry: retried(to: me, env: env))[0] == nil
    }

    /// Asks my other devices for the chain: an envelope to myself, sealed to
    /// my rotating keys of the current epoch (the device that HAS the chain is
    /// the one that can open it). `once` is the pair of one-time keys the
    /// answer will be sealed to.
    private func askForChain(once: PubKeys) async {
        guard let keyRing else { return }
        let now = clock.wallNowMs
        let mine = await keyRing.mine(now: now)
        let id = Base64URL.encode(cha7RandomBytes(16))
        let payload = Payload.keys(.ask(hx: once.x, hm: once.m))
        guard let mine,
              let env = Envelope.seal(payload: Data(payload.jsonString().utf8), sender: socket.me,
                                      to: socket.me.publicKeyB64, id: id, ts: Int(now),
                                      epoch: mine.e, toKeys: PubKeys(x: mine.x, m: mine.m),
                                      senderEpoch: mine.e, senderRotating: mine.x,
                                      oneTimeSecret: cha7RandomBytes(32))
        else {
            // Could not seal: counts as not sent.
            await keyRing.askFailed()
            return
        }
        let ok = await sendOwn(env)
        if !ok { await keyRing.askFailed() }
    }

    // ---------- sending ----------

    /// One message to send (the TypeScript's `Outgoing`).
    public struct Outgoing: Sendable {
        public var id: String
        /// The sender's clock, in milliseconds.
        public var ts: Double
        public var payload: Payload
        /// Ask the server to push it (a phone that is not connected).
        public var push: Bool

        public init(id: String, ts: Double, payload: Payload, push: Bool = false) {
            self.id = id
            self.ts = ts
            self.payload = payload
            self.push = push
        }
    }

    /// Sends one message to one inbox (the TypeScript's `send`).
    ///
    /// nil: it went out. Otherwise the error to show the person.
    public func send(to: String, id: String, ts: Double, payload: Payload, push: Bool = false, person: Bool = false) async -> SendError? {
        let results = await sendMany(to: to, items: [Outgoing(id: id, ts: ts, payload: payload, push: push)], person: person)
        return results.first ?? nil
    }

    /// Several envelopes to one inbox, in order (the TypeScript's `sendMany`).
    /// One result per item: nil is sent, else the error.
    public func sendMany(to: String, items: [Outgoing], person: Bool = false) async -> [SendError?] {
        var out: [SendError?] = items.map { _ in nil }
        var envs: [(i: Int, env: Envelope, push: Bool)] = []
        // Sealed now, to the newest key known for them: nothing sealed
        // earlier waits in the outbox.
        let keys: (their: EpochKeys, mine: EpochKeys)
        do {
            keys = try await sealKeys(to: to)
        } catch {
            let err = (error as? SendError) ?? SendError("Could not send.", retry: true)
            return items.map { _ in err }
        }
        // My ML-KEM key of this epoch goes with the first envelope, if they
        // haven't had it from this device yet.
        let tell = await keyRing?.untold(to: to, e: keys.mine.e) ?? false
        for (i, o) in items.enumerated() {
            do {
                envs.append((i, try seal(to: to, o: o, keys: keys, tell: tell && envs.isEmpty), o.push))
            } catch {
                out[i] = (error as? SendError) ?? SendError("Could not send.", retry: false)
            }
        }
        var rest = envs
        // To myself with the socket open: `self` frames instead of HTTP.
        if to == socket.me.publicKeyB64, socket.didOpen {
            var unanswered: [Int] = []
            for e in envs {
                let status = await sendSelf(e.env, retry: retried(to: to, env: e.env))
                if status == 0 {
                    unanswered.append(e.i)   // no answer: try HTTP
                } else {
                    out[e.i] = SendError.outcome(status)   // 202 = held for my other devices
                }
            }
            rest = envs.filter { unanswered.contains($0.i) }
        }
        // The rest goes by HTTP.
        if !rest.isEmpty {
            // Every one is counted as tried (no short cut), and one retry
            // marks the request.
            let retry = rest.map { retried(to: to, env: $0.env) }.contains(true)
            let res = await post(to: to, envs: rest.map { $0.env }, push: rest.contains { $0.push }, retry: retry, person: person)
            for (k, e) in rest.enumerated() { out[e.i] = res[k] }
        }
        // Their inbox took the envelope with my ML-KEM key: the next ones go
        // without it.
        if tell, let first = envs.first, out[first.i] == nil {
            await keyRing?.told(to: to, e: keys.mine.e)
        }
        // 410: their inbox says that key is too old to seal to. Ask for the
        // current one next time.
        if out.contains(where: { $0?.status == 410 }) {
            await keyRing?.forgetPeer(to)
        }
        return out
    }

    /// The keys an envelope is sealed to: theirs (the newest known) and
    /// mine (what the envelope announces).
    private func sealKeys(to: String) async throws -> (their: EpochKeys, mine: EpochKeys) {
        guard FieldPattern.isPubkey(to) else {
            throw SendError("That is not a valid contact key.", retry: false)
        }
        let now = clock.wallNowMs
        guard let keyRing else {
            throw SendError("Setting up encryption. It goes out by itself in a moment.", retry: true)
        }
        let ready = await keyRing.ready
        let mine = ready ? await keyRing.mine(now: now) : nil
        guard let mine else {
            let waiting = await keyRing.waiting
            throw SendError(waiting ? "This device is waiting for its keys. Open cha7 on your other device."
                                   : "Setting up encryption. It goes out by itself in a moment.", retry: true)
        }
        if to == socket.me.publicKeyB64 { return (mine, mine) }
        if let peer = await keyRing.peer(to, now: now) { return (peer, mine) }
        return (try await lookup(to: to, now: now), mine)
    }

    /// One envelope, sealed (the TypeScript's `seal`). `tell`: it carries my
    /// ML-KEM key too (`rm`) — once per contact and epoch, not every time.
    private func seal(to: String, o: Outgoing, keys: (their: EpochKeys, mine: EpochKeys), tell: Bool = false) throws -> Envelope {
        if case let .text(p) = o.payload {
            let n = p.text.utf8.count
            if n == 0 { throw SendError("Message is empty.", retry: false) }
            if n > Cha7Protocol.maxTextBytes { throw SendError("Message is over 10 KB.", retry: false) }
        }
        guard let env = Envelope.seal(payload: Data(o.payload.jsonString().utf8), sender: socket.me, to: to,
                                      id: o.id, ts: Int(o.ts), epoch: keys.their.e,
                                      toKeys: PubKeys(x: keys.their.x, m: keys.their.m),
                                      senderEpoch: keys.mine.e, senderRotating: keys.mine.x,
                                      senderRotatingKem: tell ? keys.mine.m : nil,
                                      oneTimeSecret: cha7RandomBytes(32))
        else { throw SendError("Could not send.", retry: false) }
        return env
    }

    /// Asks `to`'s inbox for their current rotating key (the TypeScript's
    /// `lookup`): one request at a time per person, and someone who has none
    /// is asked again on a doubling cooldown, not on every outbox retry.
    private func lookup(to: String, now: Double) async throws -> EpochKeys {
        if let cooling = noKey.pendingError(to, nowMs: now) { throw cooling }
        if let flying = lookups[to] { return try await flying.value }
        let task = Task { try await self.fetchKey(to: to, now: now) }
        lookups[to] = task
        do {
            let k = try await task.value
            lookups[to] = nil
            return k
        } catch {
            lookups[to] = nil
            throw error
        }
    }

    /// One lookup: the record they published, taken only if they signed it
    /// (both keys are under the signature) and it is usable now — or the error
    /// the cooldown now holds for them.
    private func fetchKey(to: String, now: Double) async throws -> EpochKeys {
        guard let net, let keyRing else { throw SendError("No connection.", retry: true) }
        switch await net.keyLookup(to: to, me: socket.me, cert: cert) {
        case .answer(let raw):
            if await keyRing.learnRecord(pub: to, raw: raw, now: now) == true,
               let k = await keyRing.peer(to, now: now) {
                noKey.resolve(to)
                return k
            }
            // Keys from before hybrid sealing (no ML-KEM key): nothing is ever
            // sealed to X25519 alone, and the sender is told why it waits.
            throw noKey.noteMiss(to, nowMs: now, old: Rkey.withoutPq(raw))
        case .none:
            throw noKey.noteMiss(to, nowMs: now)
        case .error(let e):
            throw e
        }
    }

    /// The envelopes go out by HTTP (the TypeScript's `post`).
    private func post(to: String, envs: [Envelope], push: Bool, retry: Bool = false, person: Bool = false) async -> [SendError?] {
        guard let net else { return envs.map { _ in SendError("No connection.", retry: true) } }
        return await net.send(to: to, envs: envs, push: push, cert: cert, retry: retry, person: person)
    }

    // ---------- the messages that arrive ----------

    /// A `msgs` frame: the TypeScript's `onFrame`.
    ///
    /// First verify and decrypt the whole frame (nothing is stored yet),
    /// then hand it over as ONE batch (one database transaction for all of
    /// it), and ack what was stored: one `ack` frame for the whole batch.
    private func handleMessages(envs: [JSONValue], keys: [Int]?) async {
        guard let keyRing, let store = incomingStore else { return }
        // No chain on this device yet: nothing can be opened, so everything
        // stays on the server (no ack) — except the handoff this device
        // asked for.
        guard await keyRing.ready else {
            await awaitHandoff(envs: envs, keys: keys)
            return
        }
        let now = clock.wallNowMs
        /// Per envelope of the frame: its ack, or null while it must stay on
        /// the server.
        var acks: [AckKey?] = []
        var items: [Incoming] = []
        /// Where each item's ack goes in `acks`.
        var slots: [(n: Int, key: AckKey)] = []
        for (n, raw) in envs.enumerated() {
            let k = (n < (keys?.count ?? 0)) ? keys![n] : nil
            let env = Envelope.parse(raw)
            let head: (id: String, from: String, ts: Int)?
            if let env { head = (env.id, env.from, env.ts) } else { head = nil }
            guard let head else {
                // Not an envelope of this protocol version (one that waited
                // on the server since before an update): nothing can read
                // it, so it goes — acked by the from/id it carried.
                if let junk = Self.junkKey(raw, k) { acks.append(junk) }
                continue
            }
            let key = Self.ackKey(from: head.from, id: head.id, k: k)
            var opened: (payload: Payload?, unknown: Bool)?
            if let env, env.to == socket.me.publicKeyB64, Self.verify(env) {
                // Signed by them: the rotating keys it announces are theirs
                // (`rm` rides along once per epoch; without it the keys held
                // stay in use). Replies need no lookup.
                await keyRing.learn(pub: env.from, e: env.re, x: env.rk, m: env.rm, at: Double(env.ts), now: now)
                opened = await openEnvelope(env, keyRing: keyRing, now: now)
            }
            if let opened {
                if let payload = opened.payload, case .keys(let p) = payload {
                    // A device of mine without the chain asks for it:
                    // answered here, never stored.
                    if let env, env.from == socket.me.publicKeyB64, case .ask(let hx, let hm) = p,
                       env.k != Cha7Protocol.handoffEpoch {
                        await giveChain(once: PubKeys(x: hx, m: hm))
                    }
                    acks.append(key)
                    continue
                }
                if opened.payload != nil || opened.unknown {
                    items.append(Incoming(id: head.id, from: head.from, ts: Double(head.ts),
                                          at: (k != nil && k! > 0) ? Double(k! / 1000) : now,
                                          payload: opened.payload))
                    slots.append((n: acks.count, key: key))
                    acks.append(nil)
                    continue
                }
            }
            // Junk (a bad signature, a message I cannot decrypt): acked too,
            // so it does not sit in the inbox forever.
            acks.append(key)
        }
        // One transaction for the whole batch.
        if !items.isEmpty {
            let ctx = BatchCtx(me: socket.me.publicKeyB64, now: now,
                                active: activeChat, hidden: appHidden,
                                autoOk: autoDownload ?? { _ in false })
            let answer = await store.store(items, ctx: ctx)
            for (i, slot) in slots.enumerated() where i < answer.taken.count && answer.taken[i] == .done {
                acks[slot.n] = slot.key
            }
            // What the planner decided outside the database: a receipt to send,
            // a file to fetch, a pop-up. The app does them.
            if !answer.effects.isEmpty { onEffects?(answer.effects) }
            onStored?()
        }
        // Only what is stored (or junk) is acked: one frame for the whole
        // batch.
        let toAck = acks.compactMap { $0 }
        if !toAck.isEmpty { socket.send(.ack(keys: toAck)) }
    }

    /// The envelope opened: the payload, and whether it is a type this app
    /// does not know (it decrypted fine, but it is from a newer app).
    private func openEnvelope(_ env: Envelope, keyRing: KeyRing, now: Double) async -> (payload: Payload?, unknown: Bool) {
        // My keys of the epoch the envelope names: the keyring holds them, or
        // the chain has moved past it and the message is unreadable (by
        // design). NEVER what the envelope says they are (`rk`/`rm`): a
        // swapped key breaks the decryption.
        guard let pair = await keyRing.secretFor(env.k, now: now) else { return (nil, false) }
        switch env.open(recipient: socket.me, recipientPub: socket.me.publicKeyB64, keysFor: { _ in pair }) {
        case .failure: return (nil, false)
        case .success(let plain):
            let decoded = Payload.decode(bytes: [UInt8](plain))
            return (decoded.payload, decoded.unknownType)
        }
    }

    /// The envelope's signature: signed by the sender it claims.
    private static func verify(_ env: Envelope) -> Bool {
        guard let sig = Base64URL.decode(env.sig), let pub = Base64URL.decode(env.from), pub.count == 32 else { return false }
        return Identity.verify(signature: sig, message: env.signingBytes, publicKey: pub)
    }

    /// The ack for something in a `msgs` frame that is not an envelope this
    /// app reads, if it at least says whose and which.
    private static func junkKey(_ raw: JSONValue, _ k: Int?) -> AckKey? {
        guard case .object = raw,
              let from = raw["from"]?.stringValue, let id = raw["id"]?.stringValue,
              FieldPattern.isPubkey(from), FieldPattern.isMsgId(id)
        else { return nil }
        return ackKey(from: from, id: id, k: k)
    }

    /// The ack of one message: its sender, its id, and the seq the inbox
    /// gave it (the server deletes by key, no lookup).
    private static func ackKey(from: String, id: String, k: Int?) -> AckKey {
        (k != nil && k! > 0) ? AckKey(from: from, id: id, k: k!) : AckKey(from: from, id: id)
    }

    /// A frame of messages while this device has no chain: only the handoff
    /// it asked for can be opened. Once the chain is in, the connection is
    /// replaced so everything that was left on the server comes again.
    private func awaitHandoff(envs: [JSONValue], keys: [Int]?) async {
        guard let keyRing else { return }
        let now = clock.wallNowMs
        for (n, raw) in envs.enumerated() {
            guard let env = Envelope.parse(raw),
                  env.k == Cha7Protocol.handoffEpoch,
                  env.from == socket.me.publicKeyB64,
                  env.to == socket.me.publicKeyB64,
                  Self.verify(env)
            else { continue }
            let opened = await openEnvelope(env, keyRing: keyRing, now: now)
            guard let payload = opened.payload, case .keys(let p) = payload, case .give = p else { continue }
            guard await keyRing.install(p) else { continue }
            let k = (n < (keys?.count ?? 0)) ? keys![n] : nil
            socket.send(.ack(keys: [Self.ackKey(from: env.from, id: env.id, k: k)]))
            await tellKeys()
            // The messages that were left on the server come again on the
            // next connection.
            replace(now: true)
            return
        }
        // Nothing in the frame was the handoff: the messages stay on the
        // server until the chain is in.
        if !envs.isEmpty { leftWaiting = true }
    }

    /// Another device of mine asked for the chain: answer it, sealed to the
    /// pair of one-time keys it brought (epoch 0), so only it can open this.
    private func giveChain(once: PubKeys) async {
        guard let keyRing else { return }
        let now = clock.wallNowMs
        let mine = await keyRing.mine(now: now)
        let payload = await keyRing.give(once.x)
        guard let mine, let payload else { return }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let bytes = Data(Payload.keys(payload).jsonString().utf8)
        guard let env = Envelope.seal(payload: bytes, sender: socket.me, to: socket.me.publicKeyB64,
                                      id: id, ts: Int(now), epoch: Cha7Protocol.handoffEpoch,
                                      toKeys: PubKeys(x: once.x, m: once.m),
                                      senderEpoch: mine.e, senderRotating: mine.x,
                                      oneTimeSecret: cha7RandomBytes(32))
        else { return }
        // The answer goes over the socket when there is one, else by HTTP; the
        // status is what tells the asking device it worked.
        _ = await sendOwn(env)
    }

    // ---------- the timers ----------

    /// The reconnect sleep: a plain `Task.sleep`, cancellable by `stop`,
    /// `end`, or a poke's `wakeGen` (the generation check in the loop's next
    /// step is what lets a cancelled sleep's generation hand over to the
    /// fresh connect). `scheduledDelays` records the wait the driver DREW —
    /// the number the TypeScript's `diag('next try in ...')` prints — and
    /// the next connect is what proves it was slept.
    private func nap(_ ms: Double) async {
        guard ms > 0 else { return }
        let task = Task<Void, Never> { try? await Task.sleep(nanoseconds: UInt64(ms * 1_000_000)) }
        napTask = task
        await task.value
        napTask = nil
    }

    /// poke() with nothing to probe: the immediate connect. Bump the
    /// generation (the run loop's current step is no longer current: if it
    /// is parked between connects, its next step sees a moved counter and
    /// starts THIS connect; if it is inside one, the old task's death is
    /// reported to the generation that owns it now) and hang up on anything
    /// still dying.
    private func wakeGen() {
        generation += 1
        socket.kill()
    }

    /// A cancellable sleep that PROPAGATES the cancellation: a timer that
    /// was cleared must not continue into its body (see the connect
    /// timeout). `Task.sleep` throws `CancellationError` when the task is
    /// cancelled, and swallowing it here is what let a cleared timer act.
    private func sleepMs(_ ms: Double) async throws {
        guard ms > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(ms * 1_000_000))
    }

    // ---------- the arithmetic, one place ----------

    /// The consumer's own test: still my loop, or did stop()/a new run move
    /// on without me? The hop is the whole point: the check and the event
    /// handling must not interleave with `stop`'s mutations.
    private func notCurrent(_ loopGen: Int) -> Bool { loopGeneration != loopGen }

    /// A timer's test: still my generation, or did a death/stop/poke move
    /// on without me? This one HOPS for the same reason: acting on a
    /// connection must be ordered against the actor's other mutations.
    private func isLive(_ gen: Int) -> Bool { generation == gen && !ended }

    /// What a close code means for the ladder: the fate table, plus the
    /// bookkeeping rule that a code from a generation someone else already
    /// ruled on is `stopped` — the ledger was handled by the path that
    /// bumped the counter, and the loop must not double-count the death.
    /// What a close code means for the ladder. The identity check is NOT
    /// here: a replaced connection's code says nothing about the ladder
    /// (the TS's `onclose` ignores an old connection: `if (this.ws !== ws
    /// && this.ws) return`), and the flags (`stopped`/`ended`) are what
    /// end the loop.
    static func outcome(for code: Int, gen: Int, current: Int) -> Outcome {
        switch SocketFate.fromCloseCode(code) {
        case .removed, .forgotten: return .stopped
        case .overLimit: return .overLimit
        case .retryLater: return .weather
        }
    }
}
