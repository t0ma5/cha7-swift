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
    /// The full contact list to open a connection with (nil: nothing to
    /// say). Awaited, so it can come off a database; the answer is dropped
    /// if the connection died while it was being built.
    public var contactsFrame: (@Sendable () async -> ClientFrame?)?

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

    /// The driver owns the inbox's session: the socket makes it (with the
    /// delegate that reports the open — a session without it could never say
    /// when it opened, and the connect timeout would be meaningless).
    public init(socket: InboxSocket, configuration: URLSessionConfiguration = .default) {
        self.socket = socket
        self.session = socket.makeSession(configuration: configuration)
        self.clock = socket.clock
        self.backoff = Backoff(random: socket.random)
    }

    /// The test's hooks. An app passes its callbacks at init when the app
    /// layer arrives; these exist so a driver the test built can be watched
    /// and fed without one.
    public func setOnStatusForTests(_ hook: @escaping @Sendable (SocketStatus) -> Void) { onStatusHook = hook }
    public func setContactsFrameForTests(_ f: @escaping @Sendable () async -> ClientFrame?) { contactsFrame = f }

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
                if await self.notCurrent(loopGen) { break }
                await self.handleEvent(event)
            }
        }
        // `start()` in the TypeScript: a stopped driver starts again (a
        // final fate does not: `ended`).
        guard !ended else { return }
        stopped = false
        while !Task.isCancelled && !ended && !stopped {
            let outcome = await oneConnect()
            if outcome == .stopped || Task.isCancelled || ended || stopped { break }
            // `replace(ws, true)`: the TS connects again AT ONCE, with the
            // ladder's attempt already reset. The ladder's wait is skipped
            // entirely.
            if reconnectNow { reconnectNow = false; continue }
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
    public func sendSelf(_ env: Envelope) async -> Int {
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
            socket.send(.selfEnvelope(env))
        }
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
            let code = await runTask.value
            reportClose(code)
            // A REPLACED connection does not end the loop: the TS's
            // `replace(ws, false)` (the connect timeout) reconnects with
            // the usual backoff, and `replace(ws, true)` (a poke) at once.
            // Only a stop or a final fate ends it.
            if stopped || ended { return .stopped }
            return Self.outcome(for: code, gen: gen, current: generation)
        }
        report(.online)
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
        let code = await runTask.value
        heartbeat.cancel()
        reportClose(code)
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
    private func reportClose(_ code: Int) {
        // The TS's `onclose`: every pending `self` frame falls back to HTTP.
        failAllSelfWaits()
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
            ended = true
            stopped = true
            report(.forgotten)
            socket.accountEnded()
            socket.end()
        default:
            report(.offline)
            // onclose's ledger: what may have been lost goes out again on
            // the next connect, unless the verdict is final.
            socket.connectionDied()
        }
    }

    private func report(_ status: SocketStatus) {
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
    private func handleEvent(_ event: InboxEvent) {
        switch event {
        case .pong(let confirmed):
            socket.pongConfirmed(confirmed)
        case .frame(let frame):
            if case .hello = frame {
                socket.helloAt = clock.monotonicNowMs
                onHello?(frame)
            }
            // The `sent` frame: the server's answer to a `self` frame, with
            // the status it gave (202 stored, 410 the key is too old, ...).
            if case .sent(let id, let status) = frame {
                resolveSelfWait(id, status)
            }
        }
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
