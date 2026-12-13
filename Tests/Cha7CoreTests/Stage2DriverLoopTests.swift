// Stage 2, part six: the driver against a live wire. Stage2DriverTests
// proves one InboxSocket against a loopback server; this file proves the
// thing that OWNS the real timers — connect, die, back off, connect again,
// and the opening move's order. The ladder's arithmetic is pinned by a
// FakeClock in Stage2SocketTests; what is pinned here is that the driver
// SLEEPS those numbers (with the jitter drawn to a known value), and every
// "the driver did X" below is a counter a Task bumped — never a nap.
//
// What a real clock CAN prove, and what it cannot: a death that follows a
// timer is causal (it cannot happen before the timer expired), and a
// redial that follows a sleep is causal the same way. "The sleep was NOT
// longer than what was scheduled" cannot be proven by waiting, so the
// driver's own log — recorded the instant the wait was drawn, from
// `Backoff.nextDelay()`'s own arithmetic — is what pins the numbers.

import Foundation
import XCTest
@testable import Cha7Core

final class Stage2DriverLoopTests: XCTestCase {
    /// The same seed Stage2DriverTests uses: it only signs.
    private let seed = Data(hex: "1111111111111111111111111111111111111111111111111111111111111111")!

    /// A server on the loopback with its port readable (the same one
    /// Stage2DriverTests builds; `start` returns once the port exists).
    private func startServer(file: StaticString = #filePath, line: UInt = #line) -> LoopbackWSServer {
        let server = LoopbackWSServer()
        server.start()
        let picked = server.queue.sync { server.port }
        XCTAssertGreaterThan(picked, 0, "an ephemeral port was picked", file: file, line: line)
        server.boundPort = picked
        return server
    }

    /// The driver under test: the jitter drawn to a constant so the ladder's
    /// floors are exact, and the status log the assertions read.
    ///
    /// URLSession's connection pool (and its "task never finishes while
    /// suspended" rule) is per SESSION, and a WebSocket task that is killed
    /// by `cancel()` instead of `cancel(with: .goingAway)` leaves URLSession
    /// holding a task that never completes (measured: `session
    /// .finishTasksAndInvalidate()` then never calls its completion handler,
    /// and a fresh session's task to the same port hangs in exactly the
    /// tests that follow a timeout test). The driver therefore gets a session
    /// IT owns, and every test hands it back through `endDriver`: the driver
    /// `end()`s (the socket's close is the goingAway one URLSession lets
    /// complete) and the session is invalidated after that. One session per
    /// test, none of them reused while a task is still dying inside it.
    private func driverFor(_ server: LoopbackWSServer, jitter: Double = 0) -> (InboxSocket, InboxDriver, StatusBox, URLSession) {
        let me = try! Identity(seed: seed)
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: devA, random: { jitter })
        // The driver under test dials through a session config built here,
        // and the config is the only dial shape a TEST can change that the
        // live tests never hit: URLSession's default waits for connectivity,
        // and its 6-connections-per-host cap is per HOST:PORT — every dial
        // in these tests is 127.0.0.1, so one socket left half-open (the
        // silent mode's whole point) blocks the next task to the same port
        // before it is even born. The probe that died here (state 0, zero
        // bytes on the wire) had waited exactly timeoutIntervalForRequest.
        // No waiting, no keep-alive reuse, nothing shared: each test's
        // socket is its own road.
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        // The session is the SOCKET's: it is born with the delegate that
        // reports the open (a session without it could never say when the
        // handshake completed, and the connect timeout would be dead).
        let session = sock.makeSession(configuration: cfg)
        let driver = InboxDriver(socket: sock, configuration: cfg)
        return (sock, driver, StatusBox(), session)
    }

    /// The teardown every test does before its last assertion: the driver is
    /// ended (our own hang-up, a close URLSession completes), and only then
    /// the session goes away. The 10 s-timeout tests need this the most:
    /// their task died on a half-open upgrade, and it is the one thing that
    /// must not leak into the next test's session.
    private func endDriver(_ driver: InboxDriver, _ session: URLSession) async {
        await driver.end()
        session.finishTasksAndInvalidate()
    }

    // ---------- the schedule between deaths ----------

    /// A connect that never opens (the server accepts the TCP and never
    /// answers the upgrade — nothing on the wire ever says "dead") dies on
    /// the driver's OWN connect timeout, and the first ladder wait is
    /// attempt 0's floor, jitter drawn to 0. Causal in both directions it
    /// can be: the dial reached the wire (the server counted it), the death
    /// came no sooner than CONNECT_TIMEOUT_MS after it (the timeout the
    /// driver armed can fire no earlier), and the driver's log says what it
    /// asked to sleep next.
    func testConnectTimeoutThenTheLaddersFirstFloor() async throws {
        let server = startServer()
        server.answerHandshake = false
        let (sock, driver, box, session) = driverFor(server, jitter: 0)
        await driver.setOnStatusForTests { box.append($0) }

        // Same clock the server's accept stamp uses: boot-referenced
        // seconds, one ordering across the test and the server — see
        // `accept` and `awaitDial`.
        let began = LoopbackWSServer.monotonic64()
        // The dial gate cannot run BEFORE the driver's Task: the test
        // thread busy-polls the server's queue (5 ms naps, and NWListener
        // delivers its accept onto that SAME queue), and measured here, a
        // gate started beside `Task { run() }` starved the accept handler
        // for the whole 30 s — `saw` stayed nil through 5 600 polls while
        // the handshake completed on the wire. Start the driver, give its
        // Task one scheduler turn to get `resume()` in, then watch.
        let runTask = Task { await driver.run() }
        await Task.yield()
        let gate_21781 = await server.awaitDial(after: began)
        XCTAssertTrue(gate_21781, "the driver never dialed the server")
        // The connect timeout hangs up on the task. In SILENT mode there is
        // no WebSocket to close (the 101 was never written), so no close
        // FRAME can exist: what the server can see is the TCP going away.
        // That is the proof the timeout fired, and it comes BEFORE the
        // bound on the next dial.
        let firstConn = server.currentConnection()
        let gate1 = await server.awaitDialClosed(after: firstConn, timeout: 20)
        XCTAssertTrue(gate1, "the connect timeout never hung up on the opening task")
        let dialed = server.dialStamp()
        // 3) The timeout's replace() redialed: the new dial cannot exist
        //    before the 10 s the driver armed have passed since the first
        //    one (the ladder's floor, 500 ms, is inside the bound: the
        //    bound is the timeout, the earliest a redial can START).
        let gate2 = await server.awaitDial(after: dialed, atLeast: Liveness.connectTimeoutMs / 1000)
        XCTAssertTrue(gate2, "the driver never redialed after its own connect timeout")
        // 4) The second connect dies the same way, and the driver's ladder
        //    has run by now: attempt 0's wait was drawn (jitter 0 -> the
        //    500 ms floor) at the instant it was scheduled.
        let sawDelay = await waitDelays(driver, 1, timeout: 15)
        let sawTwoConnects = await waitStatuses(box, 2, timeout: 10)

        await driver.stop()
        _ = await runTask.value
        // The stop's hang-up must be ON THE WIRE before the server is
        // taken away, and `wire()` is read after the connection is
        // confirmed dead: a close frame still in the kernel when you read
        // it is a frame the test "never saw".
        let hanging = server.currentConnection()
        let gate3 = await server.awaitDialClosed(after: hanging)
        XCTAssertTrue(gate3, "the stop() hang-up never landed on the server")
        let wire = server.wire()
        server.stop()
        await endDriver(driver, session)

        XCTAssertTrue(sawTwoConnects, "the driver never reported two connecting attempts")
        XCTAssertTrue(sawDelay, "the driver never ran the ladder between deaths")
        let slept = await driver.scheduledDelays
        XCTAssertEqual(slept.first, 500, "attempt 0, jitter 0: sleep half the base")
        // The close FRAME is a live-mode thing: a WebSocket writes one when
        // it goes away, and a silent connection never became a WebSocket.
        // What this mode CAN prove is that the hang-up reached the server
        // (the gate above) and that the driver said so (the status).
        XCTAssertTrue(wire.isEmpty || !wire.contains { $0.hasPrefix("text:") },
                      "the silent connection wrote app traffic: \(wire)")
        let codes = box.snapshot()
        XCTAssertEqual(codes.first, .connecting)
        XCTAssertTrue(codes.filter { $0 == .connecting }.count >= 2,
                      "the second connect never happened: \(codes)")
        XCTAssertEqual(codes.last, .offline, "stop() must end on offline: \(codes)")
    }

    /// The ladder keeps climbing while the wire stays dead: the SECOND wait
    /// belongs to attempt 1 — its floor, 1000 ms with the jitter drawn to
    /// zero. Same causal shape: each death is gated on the connect timeout
    /// that had to precede it, and each wait is the driver's own log.
    func testTheLadderKeepsClimbingAcrossRealDeaths() async throws {
        let server = startServer()
        server.answerHandshake = false
        let (_, driver, _, session) = driverFor(server, jitter: 0)

        // Same clock the server's accept stamp uses: boot-referenced
        // seconds, one ordering across the test and the server — see
        // `accept` and `awaitDial`.
        let began = LoopbackWSServer.monotonic64()
        let runTask = Task { await driver.run() }
        let gate_21781 = await server.awaitDial(after: began)
        XCTAssertTrue(gate_21781, "the driver never dialed the server")
        // The first timeout's hang-up must be ON THE WIRE before the test
        // bounds the next dial: the server seeing the TCP go away is what
        // proves the timeout fired, and a redial whose predecessor is still
        // open would be a second live connection, not a replacement — the
        // server's one-slot stamp would be measuring the wrong generation.
        //
        // (In silent mode there is no WebSocket to write a close FRAME —
        // the 101 was never written — so the death the server sees is the
        // TCP's.)
        let firstConn = server.currentConnection()
        let gate4 = await server.awaitDialClosed(after: firstConn, timeout: 20)
        XCTAssertTrue(gate4, "the first connect timeout never hung up on its task")
        let first = server.dialStamp()
        let gate5 = await server.awaitDial(after: first, atLeast: Liveness.connectTimeoutMs / 1000)
        XCTAssertTrue(gate5, "the first timeout never produced a redial")
        let secondConn = server.currentConnection()
        let gate6 = await server.awaitDialClosed(after: secondConn, timeout: 20)
        XCTAssertTrue(gate6, "the second connect never died (a third dial would be bounded "
                      + "against a connection that is still live)")
        let second = server.dialStamp()
        let gate7 = await server.awaitDial(after: second, atLeast: Liveness.connectTimeoutMs / 1000)
        XCTAssertTrue(gate7, "the second timeout never produced a redial")
        let sawTwoDelays = await waitDelays(driver, 2, timeout: 10)

        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)

        XCTAssertTrue(sawTwoDelays, "the driver never scheduled attempt 1's wait")
        let slept = await driver.scheduledDelays
        XCTAssertEqual(Array(slept.prefix(2)), [500, 1000], "attempt 0, then attempt 1, jitter 0")
    }

    /// A 4001 on the wire ends the account: the fate table's verdict reaches
    /// the app, and `run` returns instead of backing off into infinity — a
    /// verdict is not weather. The join is the server's own count of the
    /// driver's opening frame, plus the status the driver emits exactly when
    /// the line is live; the verdict only goes out after both.
    func testRemovedClosesEndsTheDriver() async throws {
        let server = startServer()
        let (sock, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        await driver.setContactsFrameForTests { .contacts(accepted: ["p1"], blocked: [], group: []) }

        let runTask = Task { await driver.run() }
        // Causal join: the 101 is on the wire, the opening contacts frame
        // reached the server, and the driver said online. THEN the verdict.
        let gate_94647 = await server.awaitOpen()
        XCTAssertTrue(gate_94647, "the client never finished the HTTP upgrade")
        let gate_90216 = await server.waitFrames(1)
        XCTAssertTrue(gate_90216, "the driver's opening contacts frame never reached the server")
        let online = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(online, "the driver never said connecting+online: \(box.snapshot())")
        server.close(code: 4001)
        _ = await runTask.value
        server.stop()

        let statuses = box.snapshot()
        XCTAssertEqual(statuses.first, .connecting)
        XCTAssertEqual(statuses.last, .removed, "the fate table's verdict must reach the app: \(statuses)")
        XCTAssertTrue(statuses.contains(.online))
        XCTAssertEqual(sock.unconfirmed.queue.count, 0, "a final close drops the ledger: nothing is re-sent")
    }

    /// The app is stopped (not ended): the driver hangs up — OUR close, not
    /// the server's — and `run` returns. A later run would reconnect; the
    /// account is not over. (The fate of our own 1000 is weather, and the
    /// ledger moving the unconfirmed frames to deferred is pinned in
    /// Stage2SocketTests; here it is the RETURN: the loop ended and no
    /// reconnect burned a request.)
    func testStopIsOurOwnHangUp() async throws {
        let server = startServer()
        let (sock, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        await driver.setContactsFrameForTests { .here }

        let runTask = Task { await driver.run() }
        // Join the live connection causally: the 101, then the driver's own
        // opening frame counted by the server, then the status.
        let gate_94647 = await server.awaitOpen()
        XCTAssertTrue(gate_94647, "the client never finished the HTTP upgrade")
        let gate_90216 = await server.waitFrames(1)
        XCTAssertTrue(gate_90216, "the driver's opening frame never reached the server")
        let online = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(online, "the driver never supervised a live connection: \(box.snapshot())")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)

        // The return IS the assertion: run() finished and no reconnect
        // followed it (the driver was stopped, not ended; `here` is not a
        // worth-keeping frame, so the ledger stays empty either way).
        XCTAssertEqual(sock.unconfirmed.queue.count, 0)
    }

    /// Two frames sent one after the other go out in that order.
    ///
    /// The socket used to give every frame its own task, and two of them
    /// could overtake each other: the opening move (the contacts list and
    /// then the deferred frames) could come out backwards. The browser's
    /// `WebSocket.send` is ordered, and so is this one now.
    func testFramesGoOutInOrder() async throws {
        let server = startServer()
        let (_, driver, _, session) = driverFor(server)
        let runTask = Task { await driver.run() }
        let gate_open = await server.awaitOpen()
        XCTAssertTrue(gate_open, "the client never finished the HTTP upgrade")
        let first = String(repeating: "a", count: 43)
        let second = String(repeating: "b", count: 43)
        await driver.send(.contact(pub: first, state: .blocked))
        await driver.send(.contact(pub: second, state: .accepted))
        let gate_frames = await server.waitFrames(2)
        XCTAssertTrue(gate_frames, "the two frames never reached the server")
        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)

        let sent = server.sentTexts()
        let a = sent.firstIndex { $0.contains(first) }
        let b = sent.firstIndex { $0.contains(second) }
        XCTAssertNotNil(a, "the first frame never went out: \(sent)")
        XCTAssertNotNil(b, "the second frame never went out: \(sent)")
        XCTAssertLessThan(a ?? 0, b ?? 0, "the frames went out in the wrong order: \(sent)")
    }

    /// onopen's opening move: the contacts frame goes out, and the frames
    /// deferred while the socket was down follow it — a removal made offline
    /// must not lose to the stale full list. The driver owns this order now
    /// (it is the one with the connection), and the wire is the proof.
    func testOpeningMoveIsContactsThenDeferred() async throws {
        let server = startServer()
        let (sock, driver, _, session) = driverFor(server)
        await driver.setContactsFrameForTests { .contacts(accepted: ["p1"], blocked: ["p2"], group: []) }
        // Something worth keeping, deferred while there was no socket.
        await driver.send(.contact(pub: String(repeating: "a", count: 43), state: .blocked))

        let runTask = Task { await driver.run() }
        let gate_94647 = await server.awaitOpen()
        XCTAssertTrue(gate_94647, "the client never finished the HTTP upgrade")
        let gate_50617 = await server.waitFrames(2)
        XCTAssertTrue(gate_50617, "the contacts frame and the deferred removal never reached the server")
        // The ledger is read BEFORE the stop: `stop()` hands the unconfirmed
        // frames back to the deferred queue (the TS's `this.later = [...this
        // .unconfirmed, ...this.later]`), so after a stop the ledger is
        // empty BY DESIGN.
        let onLedger = sock.unconfirmed.queue.count
        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)

        let sent = server.sentTexts()
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent[0].hasPrefix(#"{"t":"contacts","#), "the full list goes first: \(sent[0])")
        XCTAssertTrue(sent[1].hasPrefix(#"{"t":"contact","#), "and the removal is after it: \(sent[1])")
        XCTAssertEqual(onLedger, 1, "the removal is on the ledger until a pong confirms it")
    }

    /// The app goes to the background: the server is told with an `away`
    /// frame.
    ///
    /// The server waits half a second for the ack of a hidden app and the
    /// full one and a half for an app in front, and a hidden app that does
    /// not ack is not waited for again (the web's `setAway`). The frame is a
    /// bare send: it is not worth re-sending after a death, because the next
    /// of them supersedes it.
    func testTheAppGoingAwayIsSaidOnTheWire() async throws {
        let server = startServer()
        let (_, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        let runTask = Task { await driver.run() }
        let online = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(online, "the driver never came online: \(box.snapshot())")
        // The app goes to the background: the window is not in front.
        await driver.setBatchInputs(active: nil, hidden: true)
        let frames = await server.waitFrames(1)
        XCTAssertTrue(frames, "the away frame never reached the server")
        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)

        let sent = server.sentTexts()
        XCTAssertTrue(sent.contains { $0.contains("\"t\":\"away\"") },
                      "the server was not told that the app is away: \(sent)")
    }

    /// A poke while the driver is asleep between tries (a person just
    /// arrived): the long wait left over from a night of failures is cut
    /// short. The TypeScript's `poke()` with no connection clears the
    /// reconnect timer (`clearTimeout(this.timer)`) and connects AT ONCE —
    /// not "a shorter wait", but NO wait: the ladder's number is never
    /// drawn again. The proof is the ladder's own log: after the poke there
    /// is no second number, and the next dial comes.
    func testPokeCutsTheWaitShort() async throws {
        let server = startServer()
        server.answerHandshake = false
        let (_, driver, _, session) = driverFor(server, jitter: 0)

        // Same clock the server's accept stamp uses: boot-referenced
        // seconds, one ordering across the test and the server — see
        // `accept` and `awaitDial`.
        let began = LoopbackWSServer.monotonic64()
        let runTask = Task { await driver.run() }
        // First death: the connect timeout (causal, as above).
        let gate_21781 = await server.awaitDial(after: began)
        XCTAssertTrue(gate_21781, "the driver never dialed the server")
        let firstConn = server.currentConnection()
        let gate8 = await server.awaitDialClosed(after: firstConn, timeout: 20)
        XCTAssertTrue(gate8, "the first connect timeout never hung up on its task")
        let first = server.dialStamp()
        let gate9 = await server.awaitDial(after: first, atLeast: Liveness.connectTimeoutMs / 1000)
        XCTAssertTrue(gate9, "the first timeout never produced a redial")
        // The driver is inside attempt 0's 500 ms wait (the ladder drew it
        // the moment the connection died). The poke arrives while that wait
        // is still running.
        let sawDelay = await waitDelays(driver, 1, timeout: 15)
        XCTAssertTrue(sawDelay, "the driver never reached its first wait")
        await driver.poke()
        // The cut: the next dial comes (the wait is gone), and the ladder
        // draws NO second number — a cut wait is not a shorter wait.
        let gate10 = await server.awaitDial(after: first, atLeast: 0.02)
        XCTAssertTrue(gate10, "the poke did not connect at once")
        let sawSecond = await waitDelays(driver, 2, timeout: 2)
        XCTAssertFalse(sawSecond, "the poked wait was not cut: the ladder drew a second wait")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)

        // The ladder drew ONE number, and it was attempt 0's floor: the
        // poke cut the wait the driver was IN (the TS's `clearTimeout`),
        // so no second number was ever drawn.
        let slept = await driver.scheduledDelays
        XCTAssertEqual(slept.count, 1, "the ladder drew a second wait: \(slept)")
        XCTAssertEqual(slept.first, 500, "the first wait is the whole floor")
    }

    /// The `self` frame: an envelope to my own inbox, and the server's
    /// answer to it. The TypeScript's `sendSelf` resolves with the status
    /// the `sent` frame carries — and with 0 when there is no answer at all
    /// (no socket, a dead connection, or the 5 s wait running out), because
    /// the caller falls back to HTTP on all three.
    func testSelfFrameWaitsForTheServersStatus() async throws {
        let server = startServer()
        let (sock, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        let runTask = Task { await driver.run() }

        // The join is the line being up: the driver says 'online' when the
        // handshake completed (the delegate's word), and a `self` frame on
        // a socket that is not open is dropped by the client.
        let online = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(online, "the driver never came online: \(box.snapshot())")

        let env = selfEnvelope(id: Base64URL.encode(Data(repeating: 3, count: 16)))
        let answer = Task { await driver.sendSelf(env) }
        // The frame went out: the server saw a `self` frame with this id.
        var sawSelf = false
        for _ in 0..<200 {
            if server.sentTexts().contains(where: { $0.contains("\"t\":\"self\"") && $0.contains(env.id) }) {
                sawSelf = true
                break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(sawSelf, "the self frame never reached the server: \(server.sentTexts())")
        // The server answers: 202 (stored).
        server.push(text: #"{"t":"sent","id":"\#(env.id)","s":202}"#)
        let status = await answer.value
        XCTAssertEqual(status, 202, "the self frame's answer was not the server's status")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)
        _ = sock
    }

    /// The same frame with NO answer: the wait runs out and the answer is
    /// 0 — the TypeScript's "fall back to HTTP" answer, not a hang.
    func testSelfFrameWithoutAnAnswerFallsBackToZero() async throws {
        let server = startServer()
        let (sock, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        let runTask = Task { await driver.run() }
        let online = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(online, "the driver never came online")

        let env = selfEnvelope(id: Base64URL.encode(Data(repeating: 4, count: 16)))
        let answer = Task { await driver.sendSelf(env) }
        let status = await answer.value
        XCTAssertEqual(status, 0, "an unanswered self frame must fall back to 0")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        await endDriver(driver, session)
        _ = sock
    }

    /// An envelope to myself: enough of one to be sent (the server never
    /// opens it — this is about the `self` frame's own answer). The id is a
    /// real message id (16 random bytes, base64url): the decoder checks
    /// the shape of a message id, and the answer carries the same one back.
    private func selfEnvelope(id: String) -> Envelope {
        Envelope(
            v: Cha7Protocol.protocolVersion,
            id: id,
            from: devA,
            to: devA,
            ts: 1_700_000_000_000,
            k: 0,
            ek: Base64URL.encode(Data(repeating: 7, count: 32)),
            kc: Base64URL.encode(Data(repeating: 8, count: MLKEM.ciphertextBytes)),
            re: 1,
            rk: Base64URL.encode(Data(repeating: 9, count: 32)),
            ct: Base64URL.encode(Data(repeating: 11, count: 512 + Cha7Protocol.aeadTagBytes)),
            sig: Base64URL.encode(Data(repeating: 13, count: 64))
        )
    }

    // ---------- the waits (gates on counters, never naps) ----------

    private func waitStatuses(_ box: StatusBox, _ n: Int, timeout: TimeInterval = 25) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if box.count >= n { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return box.count >= n
    }

    private func waitDelays(_ driver: InboxDriver, _ n: Int, timeout: TimeInterval = 25) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await driver.scheduledDelays.count >= n { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return await driver.scheduledDelays.count >= n
    }
    /// A 4003 with the signed statement seen on this socket: the driver
    /// reports .forgotten, and the account ends (no reconnect). This is the
    /// web's `onclose` with `unlinked` set — only this wipes the device.
    func testForgottenRequiresTheSignedProof() async throws {
        let server = startServer()
        let (_, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        await driver.setContactsFrameForTests { .here }
        let me = try! Identity(seed: seed)
        let now = Int64(Date().millisSinceEpoch)
        let sig = me.signature(for: Unlink.signingBytes(inbox: me.publicKeyB64, device: devA, ts: now)).base64URL
        let statement = "{\"t\":\"unlinked\",\"id\":\"\(devA)\",\"ts\":\(now),\"sig\":\"\(sig)\"}"

        let runTask = Task { await driver.run() }
        let gate = await server.awaitOpen()
        XCTAssertTrue(gate, "the client never finished the HTTP upgrade")
        let gate2 = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(gate2, "the driver never said connecting+online")
        server.push(text: statement)
        server.close(code: 4003)
        _ = await runTask.value
        server.stop()

        let statuses = box.snapshot()
        XCTAssertEqual(statuses.last, .forgotten, "an account-key statement forgotten this device must reach the app as forgotten: \(statuses)")
        await endDriver(driver, session)
    }

    /// A 4003 with no statement seen (or an unverifiable one): the server's
    /// word is not enough. The driver reports the unproven verdict, and the
    /// device is NOT wiped — the app shows the unproven status only.
    func testUnprovenRequiresTheMissingProof() async throws {
        let server = startServer()
        let (_, driver, box, session) = driverFor(server)
        await driver.setOnStatusForTests { box.append($0) }
        await driver.setContactsFrameForTests { .here }

        let runTask = Task { await driver.run() }
        let gate = await server.awaitOpen()
        XCTAssertTrue(gate, "the client never finished the HTTP upgrade")
        let gate2 = await waitStatuses(box, 2, timeout: 10)
        XCTAssertTrue(gate2, "the driver never said connecting+online")
        server.close(code: 4003)
        _ = await runTask.value
        server.stop()

        let statuses = box.snapshot()
        XCTAssertEqual(statuses.last, .unproven, "a bare 4003 is weather, not a verdict: \(statuses)")
        await endDriver(driver, session)
    }
}

/// Thread-safe status log for the callbacks the driver calls from its own
/// tasks (the assertions read it after the driver stopped).
final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [SocketStatus] = []
    func append(_ s: SocketStatus) { lock.lock(); statuses.append(s); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return statuses.count }
    func snapshot() -> [SocketStatus] { lock.lock(); defer { lock.unlock() }; return statuses }
}
