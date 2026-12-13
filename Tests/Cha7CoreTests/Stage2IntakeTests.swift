// Stage 2, part eight (c): the decrypt/store/ack pipeline — what happens
// to a `msgs` frame. Mirrors the TypeScript's `onFrame` (web/src/lib/inbox.ts).
//
// The frame arrives with its envelopes RAW, and the app decides about each
// one: is it mine, is the signature good, does it open? What opens is
// stored (one batch, one transaction), and what was stored is acked — one
// `ack` frame for the whole batch.
//
// The wire is real: the server sends a frame with an envelope this app
// sealed to itself, and the test reads what went back.

import Foundation
import XCTest
@testable import Cha7Core

final class Stage2IntakeTests: XCTestCase {
    private let seedA = Data(hex: "1111111111111111111111111111111111111111111111111111111111111111")!
    private let seedB = Data(hex: "2222222222222222222222222222222222222222222222222222222222222222")!
    /// A fixed instant: 2023-11-14T22:13:20Z, in milliseconds.
    private let now: Double = 1_700_000_000_000

    /// The driver under test, with a keyring that has a chain and a store
    /// that keeps what it is given.
    private func makeDriver(_ server: LoopbackWSServer,
                            confirmed: Bool = true) async throws -> (InboxDriver, KeyRing, MemoryIncomingStore, URLSession) {
        let me = try Identity(seed: seedA)
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: devA, random: { 0 })
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        let session = sock.makeSession(configuration: cfg)
        let driver = InboxDriver(socket: sock, configuration: cfg)
        let store = MemoryIncomingStore()
        let ring = KeyRing(me: me, store: MemoryKeyStore())
        // The chain: made here and confirmed by the server, so the device is
        // ready to open what arrives. Without the confirmation the device
        // stays a trial, which is what a device that has not spoken to the
        // server yet looks like.
        if confirmed {
            let published = await ring.sync(raw: nil, alone: false, now: now)
            guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else {
                throw TestError.noChain
            }
            _ = await ring.sync(raw: RkeyState(key: first, to: first.epoch).json, alone: false, now: now)
        }
        await driver.setKeyRing(ring)
        await driver.setIncomingStore(store)
        return (driver, ring, store, session)
    }

    private enum TestError: Error { case noChain }

    /// The keys' states the app was told about.
    private final class KeyStateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var states: [KeyState] = []
        func append(_ s: KeyState) { lock.lock(); states.append(s); lock.unlock() }
        func snapshot() -> [KeyState] { lock.lock(); defer { lock.unlock() }; return states }
    }

    /// A message this device sealed to itself: the frame that comes back is
    /// the one the server would deliver.
    /// A message from somebody else, sealed to me.
    ///
    /// It has to be from another key: a message of my own account that
    /// arrives as an envelope is NOT a message — the web client drops it (the
    /// planner's rule), because what I send to myself travels as a `self`
    /// frame, not as an envelope.
    private func sealedFrom(_ ring: KeyRing, _ me: Identity, _ other: Identity, text: String) async throws -> Envelope {
        guard let mine = await ring.mine(now: now) else { throw TestError.noChain }
        let payload = Payload.text(.init(text: text, name: "Ann"))
        guard let env = Envelope.seal(payload: Data(payload.jsonString().utf8),
                                      sender: other,
                                      to: me.publicKeyB64,
                                      id: Base64URL.encode(Data(repeating: 22, count: 16)),
                                      ts: Int(now),
                                      epoch: mine.e,
                                      toKeys: PubKeys(x: mine.x, m: mine.m),
                                      senderEpoch: mine.e,
                                      senderRotating: mine.x,
                                      oneTimeSecret: Data(repeating: 33, count: 32))
        else { throw TestError.noChain }
        return env
    }

    private func sealedToMyself(_ ring: KeyRing, _ me: Identity, text: String, idByte: UInt8 = 21) async throws -> Envelope {
        guard let mine = await ring.mine(now: now) else { throw TestError.noChain }
        let payload = Payload.text(.init(text: text, name: "yo"))
        guard let env = Envelope.seal(payload: Data(payload.jsonString().utf8),
                                      sender: me,
                                      to: me.publicKeyB64,
                                      id: Base64URL.encode(Data(repeating: idByte, count: 16)),
                                      ts: Int(now),
                                      epoch: mine.e,
                                      toKeys: PubKeys(x: mine.x, m: mine.m),
                                      senderEpoch: mine.e,
                                      senderRotating: mine.x,
                                      oneTimeSecret: Data(repeating: 31, count: 32))
        else { throw TestError.noChain }
        return env
    }

    /// The message arrives: it is opened, stored, and acked.
    func testAMessageIsOpenedStoredAndAcked() async throws {
        let server = startServer()
        let (driver, ring, store, session) = try await makeDriver(server)
        let me = try Identity(seed: seedA)
        let env = try await sealedToMyself(ring, me, text: "hola")

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online, "the driver never came online")

        // The server delivers the message.
        let frame = ServerFrame.messages(envs: [env.jsonValue], keys: [1700000000000])
        server.push(text: frame.jsonString)

        // The store got it...
        var stored: [Incoming] = []
        for _ in 0..<200 {
            stored = await store.messages
            if !stored.isEmpty { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(stored.count, 1, "the message was not stored")
        XCTAssertEqual(stored.first?.id, env.id)
        XCTAssertEqual(stored.first?.from, me.publicKeyB64)
        // ...with its payload opened.
        guard case .text(let p)? = stored.first?.payload else {
            XCTFail("the payload was not opened: \(String(describing: stored.first?.payload))")
            return
        }
        XCTAssertEqual(p.text, "hola")
        // The server's stamp is the time (its seq, in seconds).
        XCTAssertEqual(stored.first?.at, 1_700_000_000)

        // ...and the driver acked it: one `ack` frame with the key.
        let acked = await waitAck(server)
        guard let ack = acked else {
            XCTFail("the message was never acked")
            return
        }
        XCTAssertTrue(ack.contains("\"from\":\"\(me.publicKeyB64)\""))
        XCTAssertTrue(ack.contains("\"id\":\"\(env.id)\""))
        XCTAssertTrue(ack.contains("\"k\":1700000000000"), "the seq comes back with the ack: \(ack)")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// A message this app cannot open (it was sealed to somebody else): it
    /// is acked anyway, so the server stops offering it — but nothing is
    /// stored.
    func testAMessageForSomebodyElseIsAckedButNotStored() async throws {
        let server = startServer()
        let (driver, ring, store, session) = try await makeDriver(server)
        let me = try Identity(seed: seedA)
        let other = try Identity(seed: seedB)

        // Sealed to the OTHER device: this one cannot open it.
        guard let mine = await ring.mine(now: now) else { return }
        let payload = Payload.text(.init(text: "not for me", name: "otro"))
        guard let env = Envelope.seal(payload: Data(payload.jsonString().utf8),
                                      sender: other,
                                      to: other.publicKeyB64,
                                      id: Base64URL.encode(Data(repeating: 22, count: 16)),
                                      ts: Int(now),
                                      epoch: mine.e,
                                      toKeys: PubKeys(x: mine.x, m: mine.m),
                                      senderEpoch: mine.e,
                                      senderRotating: mine.x,
                                      oneTimeSecret: Data(repeating: 32, count: 32))
        else { return }

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online)

        let frame = ServerFrame.messages(envs: [env.jsonValue], keys: nil)
        server.push(text: frame.jsonString)

        let acked = await waitAck(server)
        guard let ack = acked else {
            XCTFail("the message was never acked")
            return
        }
        XCTAssertTrue(ack.contains("\"id\":\"\(env.id)\""))
        let stored = await store.messages
        XCTAssertTrue(stored.isEmpty, "a message for somebody else is not stored")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// A message the store could not keep: no ack. It comes again on the
    /// next connection instead of being lost.
    func testAMessageThatCouldNotBeStoredIsNotAcked() async throws {
        let server = startServer()
        let (driver, ring, _, session) = try await makeDriver(server)
        let me = try Identity(seed: seedA)
        let env = try await sealedToMyself(ring, me, text: "no room")

        // The store refuses everything.
        let store = MemoryIncomingStore(answers: [.failed])
        await driver.setIncomingStore(store)

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online)

        let frame = ServerFrame.messages(envs: [env.jsonValue], keys: nil)
        server.push(text: frame.jsonString)

        // The store was asked...
        var asked = 0
        for _ in 0..<200 {
            asked = await store.batches
            if asked > 0 { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(asked, 1, "the store was never asked")
        // ...and nothing was acked.
        let acked = await waitAck(server)
        XCTAssertNil(acked, "a message that was not stored must not be acked: \(String(describing: acked))")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// The hello brings the keys in line: a device that has no chain yet
    /// makes one and publishes it (`first`), and the app hears that the
    /// keys are still starting.
    func testTheHelloMakesTheDevicePublishItsKeys() async throws {
        let server = startServer()
        let (driver, _, _, session) = try await makeDriver(server, confirmed: false)
        let states = KeyStateBox()
        await driver.setOnKeysForTests { states.append($0) }

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online, "the driver never came online")

        // The server greets: no keys of its own.
        let hello = ServerFrame.hello(Hello(device: Base64URL.encode(Data(repeating: 41, count: 16)),
                                            devices: [], vapid: "", rk: nil))
        server.push(text: hello.jsonString)

        // The device published its chain: a `rkeys` frame with 'first'.
        var published: String?
        for _ in 0..<400 {
            published = server.sentTexts().first(where: { $0.contains("\"t\":\"rkeys\"") })
            if published != nil { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        guard let published else {
            XCTFail("the device never published its keys")
            return
        }
        XCTAssertTrue(published.contains("\"mode\":\"first\""), "a device with no chain publishes 'first': \(published)")

        // The app hears that the keys are not ready yet.
        var seen: [KeyState] = []
        for _ in 0..<400 {
            seen = states.snapshot()
            if seen.contains(.starting) { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(seen.contains(.starting), "the app never heard the keys starting: \(seen)")
        let ready = await driver.keyState
        XCTAssertNotEqual(ready, .ready, "the keys are not ready: the chain was never confirmed")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// The server answers the publish: the chain this device made becomes
    /// the account's, and the app hears that the keys are ready.
    func testTheServersAnswerMakesTheChainTheAccounts() async throws {
        let server = startServer()
        let (driver, _, _, session) = try await makeDriver(server, confirmed: false)
        let states = KeyStateBox()
        await driver.setOnKeysForTests { states.append($0) }

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online)

        // The hello: the server holds no keys of its own.
        let hello = ServerFrame.hello(Hello(device: Base64URL.encode(Data(repeating: 41, count: 16)),
                                            devices: [], vapid: "", rk: nil))
        server.push(text: hello.jsonString)

        // The device published its chain: a `rkeys` frame with 'first'.
        var published: String?
        for _ in 0..<400 {
            published = server.sentTexts().first(where: { $0.contains("\"t\":\"rkeys\"") })
            if published != nil { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        guard let published else {
            XCTFail("the device never published its keys")
            return
        }

        // The server took it and says so: the `rkeys` frame with the
        // record it holds.
        guard let first = firstPublishedKey(published) else {
            XCTFail("the publish is not an rkeys frame: \(published)")
            return
        }
        let answer = ServerFrame.rkeys(s: 200, rk: RkeyState(key: first, to: first.epoch).json)
        server.push(text: answer.jsonString)

        // The keys are ready now.
        var ready = false
        for _ in 0..<400 {
            if await driver.keyState == .ready { ready = true; break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(ready, "the chain was never confirmed: the app heard \(states.snapshot())")
        XCTAssertTrue(states.snapshot().contains(.ready))

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// A message to myself goes over the socket (`self` frame), and the
    /// server's answer is the send's answer.
    func testAMessageToMyselfGoesOverTheSocket() async throws {
        let server = startServer()
        let (driver, _, _, session) = try await makeDriver(server)
        let me = try Identity(seed: seedA)

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online, "the driver never came online")

        let id = Base64URL.encode(Data(repeating: 51, count: 16))
        let to = me.publicKeyB64
        let at = now
        let payload = Payload.text(.init(text: "hola", name: "yo"))
        let sending = Task { @Sendable in
            await driver.send(to: to, id: id, ts: at, payload: payload)
        }
        // The `self` frame went out with the envelope inside.
        var sawSelf = false
        for _ in 0..<400 {
            if server.sentTexts().contains(where: { $0.contains("\"t\":\"self\"") }) {
                sawSelf = true
                break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(sawSelf, "the self frame never went out: \(server.sentTexts())")
        // The server answers: 202 (held for my other devices).
        server.push(text: ServerFrame.sent(id: id, s: 202).jsonString)
        let result = await sending.value
        XCTAssertNil(result, "the send failed: \(String(describing: result))")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// An empty message never leaves the device (the TypeScript's check on
    /// the text's length).
    func testAnEmptyMessageNeverLeavesTheDevice() async throws {
        let server = startServer()
        let (driver, _, _, session) = try await makeDriver(server)
        let me = try Identity(seed: seedA)
        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online)

        let err = await driver.send(to: me.publicKeyB64, id: Base64URL.encode(Data(repeating: 52, count: 16)),
                                    ts: now, payload: .text(.init(text: "", name: "yo")))
        XCTAssertEqual(err?.message, "Message is empty.")
        XCTAssertEqual(err?.retry, false)
        // Nothing went out.
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(server.sentTexts().contains { $0.contains("\"t\":\"self\"") })

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    /// The app's real wiring: ONE database for the keys and for the messages,
    /// plugged into the driver on the live wire. This is the shape the native
    /// app uses, so it is worth being a test and not an intention.
    func testTheAppsDatabaseIsWhatTheDriverWritesTo() async throws {
        let server = startServer()
        let store = try Store(path: ":memory:")
        let me = try Identity(seed: seedA)
        let origin = "http://127.0.0.1:\(server.boundPort)"
        // The clock of the fixture: the driver decides what a batch may keep
        // with it (the retention rule), and a message of 2023 would be too old
        // for a device whose clock says 2026.
        let sock = InboxSocket(me: me, origin: origin, deviceId: devA,
                               clock: FakeClock(monotonic: 1_000, wall: now), random: { 0 })
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        let session = sock.makeSession(configuration: cfg)
        let driver = InboxDriver(socket: sock, configuration: cfg)
        let ring = KeyRing(me: me, store: store)
        let published = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else {
            throw TestError.noChain
        }
        _ = await ring.sync(raw: RkeyState(key: first, to: first.epoch).json, alone: false, now: now)
        await driver.setKeyRing(ring)
        await driver.setIncomingStore(store)

        let other = try Identity(seed: Data(repeating: 44, count: 32))
        let env = try await sealedFrom(ring, me, other, text: "a SQLite")
        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online, "the driver never came online")
        server.push(text: ServerFrame.messages(envs: [env.jsonValue], keys: [1_700_000_000_000]).jsonString)

        // The message is in the database as a row of ITS chat: the chat of
        // whoever sent it, not of me (a message of my own account is not a
        // message — the planner's rule, the web client's too).
        var rows: [Message] = []
        for _ in 0..<200 {
            rows = try store.listMessages(peer: other.publicKeyB64, limit: 5)
            if !rows.isEmpty { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(rows.count, 1, "the message never reached the database")
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.id, env.id)
        XCTAssertEqual(row.type, "text")
        XCTAssertEqual(row.kind, .text)
        XCTAssertEqual(row.text, "a SQLite")
        // The chat's order is the server's stamp, and the sender's claim is kept
        // beside it: both clocks survive the trip from the wire to the row.
        XCTAssertEqual(row.ts, 1_700_000_000)
        XCTAssertGreaterThan(row.rcv ?? 0, row.ts, "this device's clock is past the server's stamp, and that is why ts is the stamp")

        // The payload, opened, is what the row keeps next to its columns.
        guard case .text(let p)? = try store.payload(peer: other.publicKeyB64, id: env.id) else {
            XCTFail("the payload was not kept with the row")
            return
        }
        XCTAssertEqual(p.text, "a SQLite")

        // And the chain is in the same file: one database, two uses.
        let slot = await store.get("fs")
        XCTAssertNotNil(slot, "the keyring's chain is not in the kv")

        // Acked like any other message, so it never comes back.
        let acked = await waitAck(server)
        XCTAssertNotNil(acked, "the message was never acked")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    // ---------- the helpers ----------

    /// The first record of an `rkeys` frame the device wrote.
    private func firstPublishedKey(_ text: String) -> Rkey? {
        guard let json = JSONValue.tryParse(text), case .array(let keys)? = json["keys"], let first = keys.first,
              case .object = first,
              let e = first["e"]?.intValue, let x = first["x"]?.stringValue,
              let m = first["m"]?.stringValue, let sig = first["sig"]?.stringValue
        else { return nil }
        return Rkey(epoch: Int(e), x: x, m: m, sig: sig)
    }

    private func startServer(file: StaticString = #filePath, line: UInt = #line) -> LoopbackWSServer {
        let server = LoopbackWSServer()
        server.start()
        let picked = server.queue.sync { server.port }
        XCTAssertGreaterThan(picked, 0, "an ephemeral port was picked", file: file, line: line)
        server.boundPort = picked
        return server
    }

    /// The driver is online: the status it paints.
    private func waitOnline(_ driver: InboxDriver) async -> Bool {
        for _ in 0..<400 {
            if await driver.isOnline { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return false
    }

    /// The `ack` frame the driver wrote, if it wrote one.
    /// A whole batch is acked with ONE frame, right after it is stored.
    ///
    /// The server waits 1.5 s for the confirmation of a message it delivered
    /// live (0.5 s while the app is away); a device that does not confirm in
    /// that time makes the server write the message down (a row). So the
    /// batch is confirmed in a single frame, and it goes out as soon as the
    /// batch is stored — not one frame per message, and not later.
    func testAWholeBatchIsAckedWithOneFrame() async throws {
        let server = startServer()
        let (driver, ring, store, session) = try await makeDriver(server)
        let me = try Identity(seed: seedA)
        let envs = try await [sealedToMyself(ring, me, text: "one", idByte: 21),
                              sealedToMyself(ring, me, text: "two", idByte: 22),
                              sealedToMyself(ring, me, text: "three", idByte: 23)]

        let runTask = Task { await driver.run() }
        let online = await waitOnline(driver)
        XCTAssertTrue(online, "the driver never came online")

        // The server delivers the three messages in one frame.
        let frame = ServerFrame.messages(envs: envs.map { $0.jsonValue }, keys: [1700000000000, 1700000000001, 1700000000002])
        server.push(text: frame.jsonString)

        // The store got all three...
        var stored: [Incoming] = []
        for _ in 0..<200 {
            stored = await store.messages
            if stored.count == 3 { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(stored.count, 3, "the batch was not stored")

        // ...and one `ack` frame carries all three keys.
        var acks: [String] = []
        for _ in 0..<200 {
            acks = server.sentTexts().filter { $0.contains("\"t\":\"ack\"") }
            if !acks.isEmpty { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        guard let ack = acks.first else {
            XCTFail("the batch was never acked")
            return
        }
        for env in envs {
            XCTAssertTrue(ack.contains("\"id\":\"\(env.id)\""), "the ack misses \(env.id): \(ack)")
        }
        // And no second frame comes for the same batch.
        try? await Task.sleep(nanoseconds: 200_000_000)
        acks = server.sentTexts().filter { $0.contains("\"t\":\"ack\"") }
        XCTAssertEqual(acks.count, 1, "the batch was acked with \(acks.count) frames, not one")

        await driver.stop()
        _ = await runTask.value
        server.stop()
        session.finishTasksAndInvalidate()
    }

    private func waitAck(_ server: LoopbackWSServer) async -> String? {
        for _ in 0..<400 {
            if let ack = server.sentTexts().first(where: { $0.contains("\"t\":\"ack\"") }) { return ack }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return nil
    }
}
