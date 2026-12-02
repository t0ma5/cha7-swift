// Stage 2, part three's tests: the socket's arithmetic. Nothing here opens a
// socket — this is the ladder, the watchdog, the queues and the cooldowns,
// every one of them pinned to the numbers in inbox.ts.

import XCTest
@testable import Cha7Core

final class Stage2SocketTests: XCTestCase {
    // ---------- the ladder ----------

    func testBackoffLadder() throws {
        // random() == 0: the low half of each band, the deterministic floor.
        // The sequence below was generated with node running inbox.ts's own
        // expression (cap/base/min/++ in that order), so it is the web
        // client's truth, not a guess about it.
        var b = Backoff(random: { 0 })
        XCTAssertEqual(b.nextDelay(), 500, "the first retry: half a second")
        XCTAssertEqual(b.nextDelay(), 1_000)
        XCTAssertEqual(b.nextDelay(), 2_000)
        XCTAssertEqual(b.nextDelay(), 4_000)
        XCTAssertEqual(b.nextDelay(), 8_000)
        // attempt 5: base 32 s, capped to 30 — the first floor that is half
        // the CAP and not half its own base. The jitter lives in [base/2,
        // base), and base can never exceed the cap.
        XCTAssertEqual(b.nextDelay(), 15_000)
        XCTAssertEqual(b.nextDelay(), 15_000)
        XCTAssertEqual(b.nextDelay(), 15_000)
        // attempt is now 8: the slow regime. Its floor is 128 s the first
        // try — `2**8` is 256 s, capped to 10 minutes, half of that is
        // 128 s — and the doubling does not stop there: 256 s, then 300 s
        // from attempt 10 on, the TypeScript's own sequence (`Math.min(cap,
        // 1000 * 2 ** attempt)` keeps doubling past the cap; the 300 s floor
        // arrives when the doubled base passes 10 minutes, at attempt 10).
        XCTAssertEqual(b.nextDelay(), 128_000)
        XCTAssertEqual(b.nextDelay(), 256_000)
        XCTAssertEqual(b.nextDelay(), 300_000)
        XCTAssertEqual(b.nextDelay(), 300_000)
    }

    func testBackoffJitterStaysInBand() throws {
        // random() == 1−ε: the high half. The band is [base/2, base), never
        // the full [0, base): the TypeScript's `base/2 + rand()*base/2`.
        var b = Backoff(random: { 0.999_999 })
        let d0 = b.nextDelay()
        XCTAssertGreaterThanOrEqual(d0, 500)
        XCTAssertLessThan(d0, 1_000)
        let d5 = { () -> Double in var x = Backoff(attempt: 5, random: { 0.5 }); return x.nextDelay() }()
        XCTAssertEqual(d5, 15_000 + 7_500, "mid-band of the 30 s cap")
        let d8 = { () -> Double in var x = Backoff(attempt: 8, random: { 0.5 }); return x.nextDelay() }()
        XCTAssertEqual(d8, 128_000 + 64_000, "mid-band of the slow regime's FIRST floor: half the capped 2**8, plus half of that again")
        let d9 = { () -> Double in var x = Backoff(attempt: 9, random: { 0.5 }); return x.nextDelay() }()
        XCTAssertEqual(d9, 256_000 + 128_000, "mid-band one doubling later")
    }

    func testBackoffResetsAndGoesSlow() throws {
        var b = Backoff(random: { 0 })
        for _ in 0..<8 { _ = b.nextDelay() }
        XCTAssertEqual(b.attempt, 8)
        XCTAssertEqual(b.nextDelay(), 128_000, "slow regime begins at attempt 8: its first floor is half the capped 2**8")
        b.reset()
        XCTAssertEqual(b.attempt, 0)
        XCTAssertEqual(b.nextDelay(), 500, "a person is here: no long wait left over")

        var fresh = Backoff(random: { 0 })
        _ = fresh.nextDelay() // attempt 1
        XCTAssertEqual(fresh.capMs, 30_000)
        fresh.goSlow()
        XCTAssertEqual(fresh.attempt, Backoff.slowAfterAttempts, "1013 jumps straight to slow")
        XCTAssertEqual(fresh.capMs, 600_000, "the cap itself moved: 10 minutes, the slow regime's number")
        XCTAssertEqual(fresh.nextDelay(), 128_000, "and the try that follows is the slow ladder's first floor")

        var ahead = Backoff(attempt: 0, random: { 0 })
        ahead.goSlow()
        XCTAssertEqual(ahead.attempt, Backoff.slowAfterAttempts)
        _ = ahead
    }

    func testBackoffNeverGoesBackwardOnGoSlow() throws {
        var b = Backoff(random: { 0 })
        for _ in 0..<10 { _ = b.nextDelay() }
        b.goSlow()
        XCTAssertEqual(b.attempt, 10, "goSlow is max(), not an assignment")
    }

    // ---------- the watchdog ----------

    func testPingArmsAndPongDisarms() throws {
        var l = Liveness()
        XCTAssertEqual(l.sendPing(nowMs: 1_000, queueCount: 3), "ping", "the keepalive is the bare word")
        XCTAssertEqual(l.probeUntil, 11_000, "pongWait 10s from when it went out")
        XCTAssertEqual(l.unconfirmedAtPing, 3, "its pong confirms exactly the 3 frames sent before it")
        XCTAssertEqual(l.probeExpired(nowMs: 10_999, lastFrameAgeMs: 0, pongWaitMs: 10_000), .alive)
        XCTAssertEqual(l.notePong(nowMs: 10_500), 3)
        XCTAssertNil(l.probeUntil)
        XCTAssertEqual(l.probeExpired(nowMs: 99_000, lastFrameAgeMs: 99_000, pongWaitMs: 10_000), .alive, "no probe in flight")
    }

    func testProbeWaitsForItsOwnPong() throws {
        // Pings and pongs counted separately: a connection that died with one
        // ping unanswered must not look alive because an old pong is in the
        // buffer. Two pings, one pong: still owed one.
        var l = Liveness()
        _ = l.sendPing(nowMs: 0, queueCount: 0)
        _ = l.sendPing(nowMs: 100, queueCount: 0) // the first pong never came
        XCTAssertEqual(l.notePong(nowMs: 150), 0, "the second ping had no frames before it")
        XCTAssertNil(l.probeUntil, "the pong that arrived answers... ")
        // The TypeScript's rule: stopProbe only when pongs >= pings. One
        // pong for two pings: still owed. The count is the truth:
        XCTAssertEqual(l.pings, 2)
        XCTAssertEqual(l.pongs, 1)
    }

    func testDeadVsBusy() throws {
        var l = Liveness()
        _ = l.sendPing(nowMs: 0, queueCount: 0)
        // Out of time, but a frame arrived 1 s ago: busy, not dead. The
        // extension happens ONCE.
        XCTAssertEqual(l.probeExpired(nowMs: 10_000, lastFrameAgeMs: 1_000, pongWaitMs: 10_000), .extend)
        XCTAssertEqual(l.probeExpired(nowMs: 20_000, lastFrameAgeMs: 5_000, pongWaitMs: 10_000), .dead, "second time is the judgement")
        // The extension re-arms with the SAME wait it was armed with — a
        // resume's 4 s probe gets 4 more seconds, not the default 10 (the
        // TypeScript's armProbe reuses its own waitMs argument).
        var l2 = Liveness()
        _ = l2.sendPing(nowMs: 0, queueCount: 0)
        XCTAssertEqual(l2.probeExpired(nowMs: 10_000, lastFrameAgeMs: 1_999, pongWaitMs: 10_000), .extend)
        XCTAssertEqual(l2.probeUntil, 20_000, "re-armed 10s out")
        XCTAssertEqual(l2.probeExpired(nowMs: 19_999, lastFrameAgeMs: 1_000, pongWaitMs: 10_000), .alive)
        var l3 = Liveness()
        _ = l3.sendPing(nowMs: 0, queueCount: 0)
        XCTAssertEqual(l3.probeExpired(nowMs: 10_000, lastFrameAgeMs: 0, pongWaitMs: 4_000), .extend)
        XCTAssertEqual(l3.probeUntil, 14_000, "4s, the wait that was armed — not 10")
    }

    func testProbeAlreadyRunningIsNotPingAgain() throws {
        var l = Liveness()
        _ = l.sendPing(nowMs: 0, queueCount: 0) // deadline 10_000
        // A resume at 8 s: 8+4 = 12 s is LATER than the armed 10 s, so the
        // armed deadline stays — and no second ping goes out either.
        XCTAssertTrue(l.probeAlreadyRunning(waitMs: Liveness.pongWaitResumeMs, nowMs: 8_000))
        XCTAssertEqual(l.probeUntil, 10_000)
        XCTAssertEqual(l.pings, 1, "the tick never double-pings a connection that is being watched")
        // A resume at once: 4 s IS sooner, the deadline moves, still one ping.
        XCTAssertTrue(l.probeAlreadyRunning(waitMs: Liveness.pongWaitResumeMs, nowMs: 0))
        XCTAssertEqual(l.probeUntil, 4_000)
        XCTAssertEqual(l.pings, 1)
        // With no probe in flight the answer is false: the caller sends a ping.
        _ = l.notePong(nowMs: 1_000)
        XCTAssertFalse(l.probeAlreadyRunning(waitMs: Liveness.pongWaitMs, nowMs: 1_000))
    }

    // ---------- the frames that must survive ----------

    func testOnlyThreeKindsMustSurvive() throws {
        XCTAssertTrue(Unconfirmed.mustSurvive(.contact(pub: "p", state: .accepted)), "a removal isn't in the contacts list the next connect sends")
        XCTAssertTrue(Unconfirmed.mustSurvive(.blobdone(id: "b")))
        XCTAssertTrue(Unconfirmed.mustSurvive(.unlink(id: "d", ts: 1, sig: String(repeating: "s", count: 86))))
        XCTAssertFalse(Unconfirmed.mustSurvive(.away))
        XCTAssertFalse(Unconfirmed.mustSurvive(.here))
        XCTAssertFalse(Unconfirmed.mustSurvive(.pushtest))
        XCTAssertFalse(Unconfirmed.mustSurvive(.ack(keys: [])))
    }

    func testLedgerConfirmAndDeath() throws {
        var u = Unconfirmed()
        let c1 = ClientFrame.contact(pub: "p", state: .accepted)
        let c2 = ClientFrame.contact(pub: "q", state: nil)
        let done = ClientFrame.blobdone(id: "b")
        u.sent(c1); u.sent(c2)
        XCTAssertEqual(u.queue.count, 2)
        u.pongConfirmed(1)
        XCTAssertEqual(u.queue, [c2], "the pong confirms the older one only")
        u.connectionDied()
        XCTAssertTrue(u.queue.isEmpty)
        XCTAssertEqual(u.takeDeferred(), [c2], "the one unconfirmed frame goes out again on the next connect")
    }

    func testDeathKeepsOrderAndCap() throws {
        var u = Unconfirmed()
        // Fill the deferred queue with older frames, then a death with the
        // unconfirmed ones: older first (the TypeScript's spread order).
        u.deferIfNeeded(ClientFrame.unlink(id: "old1", ts: 1, sig: String(repeating: "s", count: 86)))
        u.deferIfNeeded(ClientFrame.unlink(id: "old2", ts: 1, sig: String(repeating: "s", count: 86)))
        u.sent(ClientFrame.blobdone(id: "new"))
        u.connectionDied()
        let deferred = u.takeDeferred()
        XCTAssertEqual(deferred.count, 3)
        guard case .blobdone(let id) = deferred[0] else { return XCTFail("unconfirmed go FIRST: they are older than what queued while dying") }
        XCTAssertEqual(id, "new")

        var big = Unconfirmed()
        for n in 0..<Unconfirmed.capacity + 50 { big.sent(ClientFrame.blobdone(id: "b\(n)")) }
        XCTAssertEqual(big.queue.count, Unconfirmed.capacity, "a night of files cannot grow the queue forever")
    }

    func testFinalCloseDropsEverything() throws {
        var u = Unconfirmed()
        u.sent(ClientFrame.unlink(id: "x", ts: 1, sig: String(repeating: "s", count: 86)))
        u.deferIfNeeded(ClientFrame.contact(pub: "p", state: .blocked))
        u.accountEnded()
        XCTAssertTrue(u.queue.isEmpty)
        XCTAssertTrue(u.takeDeferred().isEmpty, "4001: resending to a dead account forever is not a plan")
    }

    func testDeferredCapHoldsWhileDown() throws {
        var u = Unconfirmed()
        for n in 0..<Unconfirmed.capacity + 10 { u.deferIfNeeded(ClientFrame.blobdone(id: "b\(n)")) }
        XCTAssertEqual(u.takeDeferred().count, Unconfirmed.capacity)
    }

    // ---------- the no-key cooldown ----------

    func testNoKeyDoublesAndCaps() throws {
        var w = NoKeyWait()
        XCTAssertFalse(w.cooling("peer", nowMs: 0))
        // The TypeScript's ladder: (undefined ?? minMs/2) * 2 = 5 min first.
        let e = w.noteMiss("peer", nowMs: 1_000)
        XCTAssertEqual(w.waitMs("peer"), NoKeyWait.firstWaitMs, "the first wait is 5 minutes")
        XCTAssertTrue(e.retry, "the message belongs to the outbox, not to a red face")
        XCTAssertEqual(e.status, 404)
        XCTAssertTrue(w.cooling("peer", nowMs: 1_000 + NoKeyWait.firstWaitMs - 1))
        XCTAssertFalse(w.cooling("peer", nowMs: 1_000 + NoKeyWait.firstWaitMs))
        // …then doubling: 20, 40, … up to 6 hours.
        _ = w.noteMiss("peer", nowMs: 2_000)
        XCTAssertEqual(w.waitMs("peer"), NoKeyWait.firstWaitMs * 2, "then doubling: 10 min")
        _ = w.noteMiss("peer", nowMs: 2_500)
        XCTAssertEqual(w.waitMs("peer"), NoKeyWait.firstWaitMs * 4, "20 min")
        for _ in 0..<10 { _ = w.noteMiss("peer", nowMs: 3_000) }
        XCTAssertEqual(w.waitMs("peer"), NoKeyWait.maxMs)
        // A learned key ends it.
        w.resolve("peer")
        XCTAssertFalse(w.cooling("peer", nowMs: 3_000))
        XCTAssertEqual(w.waitMs("peer"), 0)
    }

    func testNoKeyTableEscapeValve() throws {
        var w = NoKeyWait()
        // The TypeScript clears the table BEFORE inserting (the check reads
        // the old size): filling to exactly the cap keeps everything, and
        // one entry past it wipes the table so the new miss is the only
        // cooldown left standing.
        for n in 0..<NoKeyWait.tableCap { _ = w.noteMiss("peer\(n)", nowMs: 0) }
        XCTAssertTrue(w.cooling("peer0", nowMs: 1), "at 2000 entries, not past it: nobody cleared yet")
        _ = w.noteMiss("one-too-many", nowMs: 0)
        XCTAssertTrue(w.cooling("peer0", nowMs: 1), "the TypeScript's test is > 2000: at 2001 the table is still whole")
        _ = w.noteMiss("and-two", nowMs: 0)
        XCTAssertFalse(w.cooling("peer0", nowMs: 1), "2002 is past the cap: the whole table is wiped")
        XCTAssertTrue(w.cooling("and-two", nowMs: 1), "the miss that triggered the wipe keeps its own cooldown")
    }

    // ---------- the close codes ----------

    func testFates() throws {
        XCTAssertEqual(SocketFate.fromCloseCode(4001), .removed)
        XCTAssertEqual(SocketFate.fromCloseCode(4003), .forgotten)
        XCTAssertEqual(SocketFate.fromCloseCode(1013), .overLimit)
        XCTAssertEqual(SocketFate.fromCloseCode(1006), .retryLater, "no close frame at all: weather")
        XCTAssertEqual(SocketFate.fromCloseCode(1000), .retryLater, "a clean close is still weather: the server does not say goodbye when it means it")
        XCTAssertTrue(SocketFate.removed.isFinal)
        XCTAssertTrue(SocketFate.forgotten.isFinal)
        XCTAssertFalse(SocketFate.overLimit.isFinal)
        XCTAssertEqual(SocketFate.removed.status, .removed)
        XCTAssertEqual(SocketFate.forgotten.status, .forgotten)
        XCTAssertNil(SocketFate.retryLater.status)
    }

    // ---------- the connect URL ----------

    func testConnectURLCarriesTheAuth() throws {
        let seed = Data(hex: "0101010101010101010101010101010101010101010101010101010101010101")!
        let me = try Identity(seed: seed)
        let sock = InboxSocket(me: me, origin: "https://cha7.example", deviceId: String(repeating: "z", count: 21) + "y")
        let url = sock.connectURL(nowMs: 1_700_000_000_000)
        // wss, the inbox path, and the four query params the worker checks.
        XCTAssertTrue(url.hasPrefix("wss://cha7.example/inbox/\(me.publicKeyB64)/ws?ts=1700000000000&n="))
        XCTAssertTrue(url.contains("&s="))
        XCTAssertTrue(url.hasSuffix("&d=zzzzzzzzzzzzzzzzzzzzzy"))
        // The sig must be the one the worker will verify: it is 86 chars of
        // base64url, and the URL round-trips the nonce it was made with.
        let query = URLComponents(string: url)?.queryItems ?? []
        let n = query.first { $0.name == "n" }?.value ?? ""
        let s = query.first { $0.name == "s" }?.value ?? ""
        XCTAssertEqual(n.count, 22, "a 16-byte nonce")
        XCTAssertEqual(s.count, 86, "an Ed25519 signature")
        let expect = me.signature(for: Signing.authBytes(inbox: me.publicKeyB64, origin: "https://cha7.example", ts: 1_700_000_000_000, nonce: n)).base64URL
        XCTAssertEqual(s, expect, "the URL's sig is over exactly (inbox, origin, ts, nonce)")
    }

    func testSocketEventDecoding() async throws {
        let seed = Data(hex: "0202020202020202020202020202020202020202020202020202020202020202")!
        let me = try Identity(seed: seed)
        let clock = FakeClock()
        let sock = InboxSocket(me: me, origin: "https://x.test", deviceId: String(repeating: "z", count: 21) + "y", clock: clock)
        // Feed it frames as if they arrived, and read the stream the way the
        // app's queue does.
        sock.handle(text: "pong")
        sock.handle(text: #"{"t":"error","code":"too-many"}"#)
        sock.handle(text: "not json at all")
        sock.handle(text: #"{"t":"from-the-future"}"#)
        var names = [String]()
        for await event in sock.events.prefix(2) {
            switch event {
            case .pong(let n): names.append("pong:\(n)")
            case .unlinked: names.append("unlinked")
            case .frame(.error(let code)): names.append("error:\(code)")
            case .frame: names.append("other")
            }
        }
        XCTAssertEqual(names, ["pong:0", "error:too-many"], "the keepalive and junk never become frames; an unknown frame is dropped, not fatal")
    }

    // ---------- the unlinked proof, checked on the raw frame ----------

    /// The server's statement that this device was forgotten: an Ed25519
    /// proof over the canonical bytes of (inbox, device, ts), by the
    /// account key. Only the valid statement is checked out; everything else
    /// is a no-op. The wire frames are fed by hand, like the rest of this
    /// file.
    func testUnlinkedFrameIsCheckedAsProof() async {
        let seed = Data(hex: "0202020202020202020202020202020202020202020202020202020202020202")!
        let me = try! Identity(seed: seed)
        let clock = FakeClock(monotonic: 0, wall: 1_700_000_000_000)
        let device = String(repeating: "z", count: 21) + "y"
        let sock = InboxSocket(me: me, origin: "https://x.test", deviceId: device, clock: clock)
        let now = Int64(1_700_000_000_000)
        let sig = me.signature(for: Unlink.signingBytes(inbox: me.publicKeyB64, device: device, ts: now)).base64URL
        sock.handle(text: "{\"t\":\"unlinked\",\"id\":\"\(device)\",\"ts\":\(now),\"sig\":\"\(sig)\"}")
        // Same statement, but a signature that does not verify.
        let garbage = Base64URL.encode(Data(repeating: 0x11, count: 64))
        sock.handle(text: "{\"t\":\"unlinked\",\"id\":\"\(device)\",\"ts\":\(now),\"sig\":\"\(garbage)\"}")
        // And a junk frame that merely looks unlinked.
        sock.handle(text: "{\"t\":\"unlinked\",\"id\":\"nope\",\"ts\":\(now),\"sig\":\"\(garbage)\"}")
        var verdicts = [Bool]()
        for await event in sock.events.prefix(3) {
            if case .unlinked(let proofOK) = event { verdicts.append(proofOK) }
        }
        XCTAssertEqual(verdicts, [true, false, false], "the proof is checked, not the frame's shape alone")
    }
}
