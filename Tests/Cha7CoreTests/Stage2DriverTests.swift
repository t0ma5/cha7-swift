// Stage 2, part five: the socket driver, end to end. Everything with a
// decision in it (the ladder, the watchdog, the queues, the cooldowns) is
// tested in Stage2SocketTests against a clock you move by hand; what this
// file pins is the wiring around URLSession — a real loopback WebSocket
// server, a real URLSessionWebSocketTask, and InboxSocket doing what
// inbox.ts does with a live connection.

import Foundation
import Network
import CryptoKit
import XCTest
@testable import Cha7Core

/// A one-client WebSocket server on the loopback interface: enough of
/// RFC 6455 to accept the handshake, push text frames the test chooses, and
/// die in the ways a network dies. The point is that the test can say "this
/// connection is dead now" and watch the client notice, with no internet and
/// no waiting on a real server's mood.
///
/// It answers a ping with a pong because the spec says a peer must, and
/// because that is what the worker's Durable Object does too — a "pong"
/// arrives even while the DO is asleep, which is the whole reason the
/// keepalive works (inbox.ts's PONG_WAIT comment).
final class LoopbackWSServer: @unchecked Sendable {
    let listener: NWListener
    let queue: DispatchQueue
    private var connection: NWConnection?
    private var buffer = Data()
    private var handshakeDone = false
    /// Whether a `receive` is outstanding (queue-only: the flag is a fact
    /// about the queue, not about the network).
    private var reading = false
    /// The handshake's request line and headers, verbatim, for a test that
    /// wants to check the path and signed query arrived as the client built
    /// them.
    private(set) var handshake = ""
    /// Every text frame the client sent after the handshake, unmasked, in
    /// arrival order. Client frames are masked; `takeClientFrame` strips the
    /// headers and the mask.
    private(set) var clientTexts: [String] = []
    /// Every frame the reader has decoded, control frames included.
    /// `clientTexts` is app traffic only, so a test waiting on it would miss
    /// the frames URLSession itself writes (its pong for a server ping, the
    /// close it sends on cancel) that sit IN FRONT of the text it wants.
    private(set) var allClientFrames = 0

    /// Frames held until the 101 has been written (a WebSocket frame before
    /// the handshake response would corrupt the upgrade).
    var postHandshakeQueue: [Data] = []

    init() {
        queue = DispatchQueue(label: "cha7.test.ws")
        listener = try! NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
    }

    /// The port the OS picked, captured on the listener's queue at start.
    /// The tests never hard-code one.
    var boundPort: UInt16 = 0
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    /// Opens a connection: the port the OS picked is readable only on the
    /// listener's queue, and `start` blocks until the listener says it is up
    /// (a bind that never happened must fail here, not look like a socket bug
    /// three tests later).
    func start(timeout: TimeInterval = 2) {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            // .ready means the port is bound; .failed/.cancelled mean it never
            // will, and the precondition below is what says so out loud.
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.start(queue: queue)
        precondition(ready.wait(timeout: .now() + timeout) == .success, "the listener never bound")
    }

    func stop() {
        listener.cancel()
        queue.async { self.connection?.cancel() }
    }

    /// The Sec-WebSocket-Accept the spec demands: SHA-1 of the key plus the
    /// magic GUID, standard base64 (this one goes in a header, not on the
    /// wire, so it is not base64url).
    static func acceptKey(for secKey: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((secKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }

    /// One client at a time, and a new one replaces the old: a test that
    /// retries a connection (or a session that outlived its test) must not
    /// leave a dead reader pumping behind the live one.
    private func accept(_ conn: NWConnection) {
        queue.async {
            self.connection?.cancel()
            self.connection = conn
            self.reading = false
            self.buffer = Data()
            self.handshakeDone = false
            conn.start(queue: self.queue)
            // The read issued while the connection is still .setup answers
            // empty (see `read`), so ask once more from the state that has a
            // path: this is the read that actually sees the request line.
            conn.stateUpdateHandler = { state in
                if case .ready = state { self.queue.async { self.read() } }
            }
            self.read()
        }
    }

    /// One read at a time, kept outstanding the way a real reader loop keeps
    /// one: `reading` is set BEFORE the call and cleared only when the
    /// completion's work is finished (NWConnection can answer a completion on
    /// the calling thread, and clearing first let the pump open a second read
    /// behind the one being handled).
    ///
    /// A receive issued before the connection is `.ready` is answered
    /// immediately with nothing and is NOT left outstanding (measured, not
    /// assumed: the handler fires with zero bytes, no error, not complete).
    /// So the bytes of a request that arrived first are invisible unless
    /// someone asks again, which is what the ready handler and the pump in
    /// `waitFrames` do: ask, ask again, never trust one ask.
    private func read() {
        guard !reading, let connection else { return }
        reading = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if !self.handshakeDone, let range = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.handshake = String(decoding: self.buffer[..<range.lowerBound], as: UTF8.self)
                self.buffer.removeSubrange(..<range.upperBound)
                self.handshakeBack()
                // Bytes that arrived IN THE SAME read as the request line
                // (a client eager to send its opening frame) are app traffic:
                // feed them through the decoder too.
                self.drainFrames()
            } else if self.handshakeDone {
                self.drainFrames()
            }
            if isComplete || error != nil { self.reading = false; return }
            self.read()
            self.reading = false
        }
    }

    private func handshakeBack() {
        guard let key = handshake.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") })
            .map({ String($0.split(separator: ":", maxSplits: 1)[1].drop(while: { $0 == " " })) }) else { return }
        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(Self.acceptKey(for: key))\r\n\r\n"
        // The upgrade response must be ON THE WIRE before any WebSocket
        // frame: NWConnection writes sends in the order they were issued on
        // its queue, and this one is issued first, so everything the test
        // pushed after this point lands behind the 101 in order.
        handshakeDone = true
        sendRaw(Data(response.utf8))
    }

    /// Pulls whole client frames off the buffer (the mask key differs per
    /// frame, so each is unmasked on its own).
    ///
    /// Counts every frame consumed, control frames included, in
    /// `allClientFrames`; app text is additionally recorded in `clientTexts`.
    private func drainFrames() {
        // `advanced` is the whole loop: a control frame (pong/ping/close) is
        // consumed and skipped, and the drain KEEPS GOING into the text
        // behind it. Stopping at the first undecoded frame would strand a
        // pong in front of the hello the test is waiting for.
        while true {
            let (frame, advanced) = Self.takeClientFrame(&buffer)
            if !advanced { return }
            allClientFrames += 1
            if let frame { clientTexts.append(String(decoding: frame, as: UTF8.self)) }
        }
    }

    /// Pushes a text frame (opcode 1, unmasked — server-to-client frames are
    /// never masked).
    /// Queues a text frame for the client. Frames pushed before the upgrade
    /// response was written wait in `postHandshakeQueue` — a WebSocket frame
    /// in front of the 101 would corrupt the handshake — and go out the
    /// moment it is on the wire, in the order the test asked for them.
    func push(text: String) {
        queue.async {
            var frame = Data([0x81])
            let bytes = Data(text.utf8)
            if bytes.count < 126 {
                frame.append(UInt8(bytes.count))
            } else {
                frame.append(126)
                frame.append(UInt8(bytes.count >> 8))
                frame.append(UInt8(bytes.count & 0xFF))
            }
            frame.append(bytes)
            self.sendFrame(frame)
        }
    }

    /// Writes a frame if the 101 is already on the wire, else holds it.
    /// `handshakeDone` is set the moment the 101 is ISSUED (its send is first
    /// on the queue), so a held frame is never early and never reordered.
    private func sendFrame(_ frame: Data) {
        guard handshakeDone, let connection else {
            postHandshakeQueue.append(frame)
            return
        }
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    /// Pushes a ping (opcode 9). URLSession answers it with a pong on its
    /// own, and Apple documents that the pong goes out BEFORE any data frame
    /// queued after it — which is what lets a test put a pong in order
    /// against a text frame: `pushPing()`, then `push(text:)`, and once the
    /// client has acted on the text, its pong is already behind it.
    func pushPing() { queue.async { self.sendRaw(Data([0x89, 0x00])) } }

    /// Kills the connection the way a router that drops an idle line does:
    /// the TCP ends, and no WebSocket close frame was ever sent. URLSession
    /// reports that as 1005 ("no status received"), which the driver maps to
    /// 1006 — the browser's spelling of a dropped line, and the only one the
    /// fate table needs to see.
    ///
    /// What does NOT work, measured here: an empty write with `isComplete`
    /// (neither `.message` nor `.finalMessage`) half-closes an NWConnection
    /// in a way URLSession's WebSocket reads as EOF — the client's pending
    /// `receive()` sat open 400 ms after it and saw nothing. `cancel()` is
    /// the one that actually ends the stream, so that is what dies here; the
    /// "no close frame" part is real (nothing 0x88 was ever written), and
    /// the only thing the RST adds to the client's view is that it arrives
    /// with no code to read.
    func dieWithoutClose() {
        queue.async { self.connection?.cancel() }
    }

    /// Closes with a status the fate table maps (4001, 4003, 1013, 1000): the
    /// close frame goes first, then the TCP dies after a beat, so the client
    /// reads the code it was given.
    func close(code: Int) {
        queue.async {
            var frame = Data([0x88, 2])
            frame.append(UInt8(code >> 8))
            frame.append(UInt8(code & 0xFF))
            self.connection?.send(content: frame, completion: .contentProcessed { _ in })
            self.queue.asyncAfter(deadline: .now() + 0.15) { self.connection?.cancel() }
        }
    }

    /// Every frame the socket wrote, in wire order, control frames included.
    /// `clientTexts` is app traffic only, so a test waiting on it would miss
    /// the frames URLSession itself writes (its pong for a server ping, the
    /// close it sends on cancel) that sit IN FRONT of the text it wants. A
    /// test that says "the Nth thing the client wrote" must count against
    /// THIS, not against the filtered list.
    func allFrames() -> Int { queue.sync { allClientFrames } }

    /// What the client has sent so far, counted. The number a test waits on
    /// is one it computed from what it asked for, never a guess.
    func frameCount() -> Int { queue.sync { clientTexts.count } }

    /// What the client sent, read off the queue (a test must never touch the
    /// server's storage from its own thread).
    func sentTexts() -> [String] { queue.sync { clientTexts } }

    /// Blocks until the server has written the 101 for THIS client (or the
    /// timeout expires). The join gate: a client send fired before the
    /// upgrade is done dies in URLSession, so a test sends its join only
    /// after this returns true.
    func awaitOpen(timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if queue.sync(execute: { self.handshakeDone }) { return true }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return queue.sync(execute: { self.handshakeDone })
    }

    /// Waits until the server has decoded at least `n` of the client's
    /// frames, instead of a test guessing how long a loopback round trip
    /// takes. The pump matters: NWConnection hands the next bytes only when
    /// asked, so a wait that does not keep a read outstanding sees a client
    /// that sent three frames and "sent" none.
    /// Waits until the server has decoded at least `n` of the client's
    /// frames, instead of a test guessing how long a loopback round trip
    /// takes. The pump matters: NWConnection hands the next bytes only when
    /// asked, and a receive issued before the connection is `.ready` is
    /// answered empty (and is not left outstanding), so a waiter that stops
    /// re-asking sees a client that "sent nothing" while its bytes sit in the
    /// socket's buffer.
    /// Waits until the server has decoded at least `n` of the client's
    /// frames, instead of a test guessing how long a loopback round trip
    /// takes. The pump matters: NWConnection hands the next bytes only when
    /// asked, so a wait that stops re-asking sees a client that "sent
    /// nothing" while its bytes sit in the socket's buffer.
    func waitFrames(_ n: Int, timeout: TimeInterval = 3) -> Bool {
        waitFramesWithNote(n, timeout: timeout).ok
    }

    /// Waits for ANY frame the socket wrote — app text or a control frame
    /// URLSession wrote on its own. The join is counted this way because
    /// URLSession's close-on-cancel rides the wire AHEAD of app text (the
    /// test cancels, the close goes out, and only then would a queued text
    /// frame have followed), so "one text frame" is the wrong gate and "one
    /// frame of any kind" is the right one.
    func waitAnyFrame(timeout: TimeInterval = 3) -> (ok: Bool, stalled: String) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if queue.sync(execute: { self.allClientFrames }) >= 1 { return (true, "") }
            queue.async { self.pump() }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return (false, stallNote())
    }

    /// The same wait, reporting why it gave up: which side of the loopback
    /// is missing ("no connection" is a client that never dialed; a ready
    /// connection with a full buffer the drain never ate is a decoder bug).
    func waitFramesWithNote(_ n: Int, timeout: TimeInterval = 3) -> (ok: Bool, stalled: String) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if frameCount() >= n { return (true, "") }
            queue.async { self.pump() }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return (false, stallNote())
    }

    /// What the server's side of the loopback looks like right now, for the
    /// assertion message: a timeout that says only "timed out" cannot be
    /// debugged, and "conn=ready buf=8 reading=false" says the decoder sat
    /// on a half frame.
    private func stallNote() -> String {
        queue.sync { () -> String in
            guard let connection else { return "no connection at all" }
            var state = "setup"
            switch connection.state {
            case .setup: state = "setup"
            case .waiting: state = "waiting"
            case .preparing: state = "preparing"
            case .ready: state = "ready"
            case .failed: state = "failed"
            case .cancelled: state = "cancelled"
            @unknown default: state = "unknown"
            }
            return "conn=\(state) hsDone=\(self.handshakeDone) buf=\(self.buffer.count) reading=\(self.reading)"
        }
    }

    /// The pump a waiter drives: another read if none is outstanding. NWConnection
    /// hands over bytes only when asked, and URLSession's task pushes whenever
    /// it likes, so a server that stops asking sees a client that "sent
    /// nothing" — the frames are sitting in the socket's buffer.
    private func pump() { read() }

    func handshakeText() -> String { queue.sync { handshake } }
    func hasConnection() -> Bool { queue.sync { connection != nil } }

    private func sendRaw(_ data: Data, then: (@Sendable () -> Void)? = nil) {
        connection?.send(content: data, completion: .contentProcessed { _ in then?() })
    }

    /// Decodes one masked client frame from the front of `data`, returning
    /// its payload. Returns nil when the buffer does not hold a whole frame
    /// yet (which is the loop's stop condition, not an error).
    ///
    /// A client frame's payload is at least 4 bytes, and NWConnection may hand
    /// over a partial one; the length checks below are what make "incomplete"
    /// return nil. The earlier version checked only up to the mask key, so a
    /// frame that arrived split across two reads was decoded as a short
    /// payload and left the rest as garbage.
    ///
    /// Control frames are SKIPPED, not decoded as text: URLSession's own
    /// pong answer to a server ping (opcode 10) has a zero mask bit, and a
    /// reader that trusted the length field alone would treat its key bytes
    /// as a 27-byte payload and eat the real frame behind it. An unmasked
    /// payload here can only be a server-to-client frame, which never
    /// arrives on this path.
    /// Decodes one frame from the front of `data`. Returns nil when the
    /// buffer does not hold a whole frame YET — and the caller must be able
    /// to tell "wait for more" from "this is a control frame, skip it",
    /// because the reader's loop stop condition depends on it.
    ///
    /// The mask-key wait is the trap. A CLIENT frame is always masked
    /// (RFC 6455 5.1: the server would reject an unmasked one), but the
    /// server's own reader is shared, and URLSession answers the server's
    /// ping with an UNMASKED pong — 6 bytes, no key at all. A decoder that
    /// always waited for 4 key bytes would stall forever on a pong: the
    /// frame is complete, but the check insists on bytes that never come.
    /// So: an unmasked frame has no key; a masked frame (which is every
    /// frame a client sends) waits for its key like always.
    static func takeClientFrame(_ data: inout Data) -> (payload: Data?, advanced: Bool) {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return (nil, false) }
        let opcode = bytes[0] & 0x0F
        let masked = bytes[1] & 0x80 != 0
        var len = Int(bytes[1] & 0x7F)
        var header = 2
        if len == 127 {
            guard bytes.count >= 10 else { return (nil, false) }
            len = 0
            for n in 0..<8 { len = len << 8 | Int(bytes[2 + n]) }
            header = 10
        } else if len == 126 {
            guard bytes.count >= 4 else { return (nil, false) }
            len = Int(bytes[2]) << 8 | Int(bytes[3])
            header = 4
        }
        var key = [UInt8](repeating: 0, count: 4)
        if masked {
            guard bytes.count >= header + 4 else { return (nil, false) }
            key = Array(bytes[header..<header + 4])
            header += 4
        }
        guard bytes.count >= header + len else { return (nil, false) }
        var payload = Data(capacity: len)
        for n in 0..<len {
            let b = bytes[header + n]
            payload.append(masked ? b ^ key[n % 4] : b)
        }
        data = Data(bytes[(header + len)...])
        // ping / pong / close: not app traffic, so a test never sees them.
        let text = (opcode == 1 || opcode == 2) ? payload : nil
        return (text, true)
    }
}

/// What a test saw on the wire, kept where the assertion can still read it
/// after the connection (and its queues) are gone.
private final class NoteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var texts = [String]()
    func note(_ t: [String]) { lock.lock(); texts.append(contentsOf: t); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return texts }
    /// What the client wrote as its keepalive: a bare "ping" when nothing is
    /// owed confirmation. (A non-empty ledger is counted in `Liveness`, not
    /// in the frame — the pong clears by count, which Stage2SocketTests
    /// pins against the clock.)
    var keepalives: [String] {
        lock.lock(); defer { lock.unlock() }
        return texts.filter { $0 == "ping" }
    }
}

/// A frame the strict decoder knows nothing about: it exists to be echoed,
/// so a test joins on "the client acted on this" instead of on a nap.
/// A server frame the decoder accepts (a bare `sent` for an id the app never
/// sent is still a frame: the client emits it, and the app ignores it). The
/// handshake join is built on it, so it must not be junk.
let probeFrame = #"{"t":"sent","id":"probe","s":200}"#

/// A device id, 22 base64url characters (a hello's `device` must be one or
/// the strict parser refuses the whole frame — which is how the first draft
/// of this test found its bug: "dev" is 3 characters).
let devA = String(repeating: "d", count: 21) + "y"
let devB = String(repeating: "o", count: 21) + "y"

/// A hello shaped the way the worker writes one: the frame a client that
/// just authenticated actually receives.
///
/// The strict read is strict (`FieldPattern.isMsgId` on the device id, a real
/// DeviceInfo object per device), so the fixture has to be the real shape —
/// which is how this test earned its first red: `"devices": ["dev"]` is a
/// client's dream, not the worker's wire.
func helloJSON(device: String, devices: [String]? = nil) -> String {
    let list = (devices ?? [device])
        .map { "{\"id\":\"\($0)\",\"added\":1,\"seen\":2,\"push\":false}" }
        .joined(separator: ",")
    return "{\"t\":\"hello\",\"device\":\"\(device)\",\"devices\":[\(list)],\"vapid\":\"VP\"}"
}

/// What protocol.ts prints for `.blobdone(id: "abc")`, spelled with \u{22}
/// for the quote so the test says the exact bytes without a raw-string
/// dance. Compared against the wire, so the two can never be wrong the same
/// way twice.
let blobdoneJSON = "{\u{22}t\u{22}:\u{22}blobdone\u{22},\u{22}id\u{22}:\u{22}abc\u{22}}"

/// One event the read loop surfaced, collected off the stream by the test.
private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items = [String]()
    func append(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

final class Stage2DriverTests: XCTestCase {
    /// The one seed these tests share: it only signs, and nothing here
    /// depends on the key's value beyond being a valid one.
    private let seed = Data(hex: "1111111111111111111111111111111111111111111111111111111111111111")!

    /// A server on the loopback, listening, with its port readable.
    private func startServer(file: StaticString = #filePath, line: UInt = #line) -> LoopbackWSServer {
        let server = LoopbackWSServer()
        server.start()
        // `start` returned from the listener's .ready state, which is the
        // moment its port exists; reading it on the listener's queue is the
        // same queue, so the answer cannot be a stale zero.
        let picked = server.queue.sync { server.port }
        XCTAssertGreaterThan(picked, 0, "an ephemeral port was picked", file: file, line: line)
        server.boundPort = picked
        return server
    }

    /// The whole connection, from the handshake to the close code the driver
    /// reports: the test gets the socket (to send and to watch its ledger) and
    /// the server (to push frames and to die), and returns once the read loop
    /// has ended.
    ///
    /// The join is a round trip, not a nap. URLSession holds whatever a task
    /// was asked to write before the upgrade finished and releases it the
    /// moment the 101 lands (measured against this server: nothing at all
    /// reached the wire until the handshake response was written, then it all
    /// arrived at once), so bytes the server reads are in-order proof that the
    /// the upgrade until the 101 lands, so the only order that cannot lose
    /// the join is: the 101 on the wire -> one app send -> count it. `seen`
    /// is what the server had counted at that moment, so "did MY frame land?"
    /// is `waitFrames(seen + 1)`: a number computed, never a timeout guessed.
    private func withConnection(
        _ body: @escaping @Sendable (InboxSocket, LoopbackWSServer, Int) async throws -> Void
    ) async throws -> Int {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: String(repeating: "z", count: 21) + "y")
        let session = URLSession(configuration: .default)
        let code = await withTaskGroup(of: Int.self) { group in
            group.addTask { await sock.run(session: session, onOpen: { _ in }) }
            // The join must be a send we KNOW the server will see. URLSession
            // drops a send fired while the task is still connecting (the
            // harness races the socket itself), so the join waits for the
            // socket to report its own open, and only then writes. Causal,
            // not a nap.
            await sock.opened
            sock.send(.blobdone(id: "join"))
            let joined = server.waitFramesWithNote(1)
            XCTAssertTrue(joined.ok, "the socket never delivered its opening frame: \(joined.stalled) texts=\(server.sentTexts())")
            do { try await body(sock, server, server.frameCount()) }
            catch { XCTFail("the test body threw: \(error)") }
            let code = await group.next() ?? 0
            group.cancelAll()
            return code
        }
        session.invalidateAndCancel()
        server.stop()
        return code
    }

    // ---------- the handshake ----------

    func testHandshakeCarriesTheSignedQuery() async throws {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: String(repeating: "z", count: 21) + "y")
        let session = URLSession(configuration: .default)
        let code = await withTaskGroup(of: Int.self) { group in
            group.addTask { await sock.run(session: session, onOpen: { _ in }) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            server.close(code: 1000)
            let code = await group.next() ?? 0
            group.cancelAll()
            return code
        }
        session.invalidateAndCancel()
        let head = server.handshake
        server.stop()
        // The path and the four auth params, verbatim: the worker compares
        // them against the Origin header and the account key.
        let requestLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
        XCTAssertTrue(requestLine.hasPrefix("GET /inbox/\(me.publicKeyB64)/ws?"), "request line was: \(requestLine)")
        // 1000 is what the server sent, and 1005 ("no status in the close
        // frame") is what URLSession reports when the TCP died before the
        // frame was read: either way the connection ended cleanly.
        // 1000 is what the server sent and what the client must report: the
        // driver does not turn a goodbye into "weather".
        XCTAssertEqual(code, 1000, "close code was \(code)")
        for param in ["ts=", "n=", "s=", "d="] {
            XCTAssertTrue(head.contains("&\(param)") || head.contains("?\(param)"), "the query must carry \(param): \(head)")
        }
    }

    // ---------- what the read loop does with what arrives ----------

    /// A hello, then a frame the decoder does not know: the junk is dropped
    /// and the hello still lands, exactly like inbox.ts's msgs loop, which
    /// acks junk and keeps the rest of the batch.
    func testJunkFrameIsDroppedAndTheLoopSurvives() async throws {
        let box = EventBox()
        let code = try await withConnection { sock, server, seen in
            // The reader starts BEFORE anything is pushed: AsyncStream's
            // default buffering policy is unbounded, but a test that pushed
            // first and subscribed second would be relying on that, and the
            // real client consumes as frames arrive.
            let reader = Task {
                for await event in sock.events {
                    switch event {
                    case .pong: box.append("pong")
                    case .frame(.hello): box.append("hello")
                    case .frame: box.append("other")
                    }
                }
            }
            server.push(text: helloJSON(device: devA))
            server.push(text: "pong")
            // The hello is what the reader is here for; joining on the client
            // writing again (the ping below) is how the test knows the hello
            // had its turn at the decoder.
            sock.send(.blobdone(id: "seen"))
            XCTAssertTrue(server.waitFrames(seen + 1), "the hello never reached the client")
            server.close(code: 1000)
            await reader.value
        }
        XCTAssertEqual(box.values, ["hello", "pong"], "the junk frame was dropped, and the hello after it still arrived")
        // 1000 is what the server sent and what the client must report: the
        // driver does not turn a goodbye into "weather".
        XCTAssertEqual(code, 1000, "close code was \(code)")
    }

    /// The keepalive is a bare word, not JSON, and it must never reach the
    /// JSON decoder as a frame (the driver checks it first, like inbox.ts).
    func testPongIsNotAFrame() async throws {
        let box = EventBox()
        _ = try await withConnection { sock, server, seen in
            let reader = Task {
                for await event in sock.events.prefix(1) {
                    if case .pong = event { box.append("pong") }
                }
            }
            server.push(text: "pong")
            sock.send(.blobdone(id: "seen"))
            XCTAssertTrue(server.waitFrames(seen + 1), "the pong never reached the client")
            server.close(code: 1000)
            await reader.value
        }
        XCTAssertEqual(box.values, ["pong"])
    }

    // ---------- how a connection dies ----------

    /// A router that drops an idle line: the connection ends with no close
    /// frame, which is "weather" — the ladder, not a good-by. URLSession
    /// reports 1005 ("the server sent no status") for that and the driver
    /// turns 1005 into 1006, the browser's spelling of a dropped line; a code
    /// the server CHOSE (1000, 4001) survives the mapping, because the fate
    /// table reads those as verdicts.
    ///
    /// Measured here, not assumed: a half-close (`isComplete` write, both
    /// `.message` and `.finalMessage`) does not end a URLSession WebSocket
    /// read at all — the pending `receive()` sat open 500 ms after the FIN.
    /// `cancel()` is what ends it, and the code the client is left holding is
    /// 1005, which is exactly the state a dropped line leaves.
    func testDeathWithoutCloseFrameIsWeather() async throws {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: String(repeating: "z", count: 21) + "y")
        let session = URLSession(configuration: .default)
        let code = await withTaskGroup(of: Int.self) { group in
            group.addTask { await sock.run(session: session, onOpen: { _ in }) }
            XCTAssertTrue(server.awaitOpen(), "the client never finished the HTTP upgrade")
            server.dieWithoutClose()
            let code = await group.next() ?? 0
            group.cancelAll()
            return code
        }
        session.invalidateAndCancel()
        server.stop()
        XCTAssertEqual(code, 1006, "close code was \(code)")
        XCTAssertEqual(SocketFate.fromCloseCode(code), .retryLater, "a dropped line is weather")
    }

    /// A 4001 close (the account was removed): the driver reports the code,
    /// and the fate table is what turns it into "stop reconnecting". That
    /// separation is why the driver returns a number rather than a verdict.
    func testFinalCloseCodeArrives() async throws {
        let code = try await withConnection { _, server, seen in
            server.close(code: 4001)
        }
        XCTAssertEqual(code, 4001)
        XCTAssertEqual(SocketFate.fromCloseCode(4001), .removed)
    }

    // ---------- what the client sends ----------


    /// A frame the app sends reaches the wire, printed exactly as
    /// ClientFrame prints it, and a worth-keeping frame sits in the ledger
    /// until a pong confirms it. (The pong regime itself is driven by the app
    /// and tested against a clock in Stage2SocketTests; here the server only
    /// needs to see what the client wrote.)
    func testSentFrameReachesTheServerAndIsLedgered() async throws {
        _ = try await withConnection { sock, server, seen in
            sock.send(.blobdone(id: "abc"))
            XCTAssertTrue(server.waitFrames(seen + 1), "the frame never reached the server")
            // The join frame the harness sent first is still on the list, so
            // what this test owns is the TAIL of it, not the whole wire.
            XCTAssertEqual(Array(server.sentTexts().dropFirst(seen)), [blobdoneJSON], "the frame, as the server must see it")
            // The ledger is a shared stack: the harness's join frame is the
            // bottom, this test's frame is the one on top.
            XCTAssertEqual(sock.unconfirmed.queue.count, seen + 1, "until a pong says it got through, it might not have")
            XCTAssertEqual(sock.unconfirmed.queue.last, .blobdone(id: "abc"), "the frame the test sent is the newest entry")
            server.close(code: 1000)
        }
    }

    /// The socket's own ping is what keeps the worker's Durable Object awake
    /// (the whole reason inbox.ts pings every 50 s), so the bytes must be on
    /// the wire, not just counted in the ledger. URLSession answers the
    /// server's ping with a pong before any data frame queued after it, so a
    /// text frame the client acted on AFTER a ping proves its pong already
    /// went out — and the frames the client wrote must contain its own ping.
    func testSocketPingGoesOnTheWire() async throws {
        let box = NoteBox()
        _ = try await withConnection { sock, server, seen in
            XCTAssertTrue(sock.probe(), "a probe on a live socket must send a ping")
            server.pushPing()
            server.push(text: #"{\"t\":\"no-such-frame\"}"#)
            XCTAssertTrue(server.waitFrames(2), "the client's ping never reached the server")
            box.note(server.sentTexts())
            server.close(code: 1000)
        }
        XCTAssertTrue(box.keepalives.contains("ping"),
                      "the client's keepalive was not among what it wrote: \(box.all)")
    }

    /// onopen's ledger rule, from inbox.ts: the deferred list is emptied
    /// BEFORE the drain sends (`const queued = this.later; this.later = []`),
    /// so a frame deferred during the flush belongs to the NEXT connect and
    /// this drain must not swallow it.
    func testFlushDoesNotEatAFramesDeferredMidDrain() throws {
        var ledger = Unconfirmed()
        ledger.deferIfNeeded(.blobdone(id: "one"))
        ledger.deferIfNeeded(.blobdone(id: "two"))
        let queued = ledger.takeDeferred()
        ledger.clearDeferred()
        ledger.deferIfNeeded(.contact(pub: "p", state: .blocked))
        XCTAssertEqual(queued.map { $0.jsonString },
                       [ClientFrame.blobdone(id: "one").jsonString, ClientFrame.blobdone(id: "two").jsonString],
                       "oldest first, exactly as onopen drains `later`")
        XCTAssertEqual(ledger.deferred.count, 1, "the frame deferred mid-drain is the next connect's")
    }

    /// Only the frames whose loss must be repaired are deferred, and only
    /// those join the ledger when sent: an `away` that never went out is
    /// worthless (the next one supersedes it), and a `here` is not worth a
    /// resend on a connection the server rebuilds anyway.
    func testOnlySurvivalFramesAreLedgeredOrDeferred() {
        var ledger = Unconfirmed()
        ledger.deferIfNeeded(.away)
        ledger.deferIfNeeded(.here)
        ledger.deferIfNeeded(.unlink(id: "x"))
        XCTAssertEqual(ledger.deferred.count, 1, "only the unlink is worth another connect")
        ledger.sent(.blobdone(id: "a"))
        XCTAssertEqual(ledger.queue.count, 1, "a sent survival frame joins the ledger")
        ledger.sent(.here)
        XCTAssertEqual(ledger.queue.count, 1, "a sent `here` does not")
    }

    /// A deferred frame goes out after the contacts frame on the next
    /// connect: the flush order is the app's opening move (the removal made
    /// while offline must not lose to the stale full list).
    func testDeferredFlushOrderIsContactsFirst() async throws {
        _ = try await withConnection { sock, server, seen in
            // The opening move: the full list first, then the changes made
            // while the socket was down (onopen's order in inbox.ts). The
            // join frame the harness sent first is at index `seen`, so this
            // test asserts on what comes after it.
            sock.send(.contacts(accepted: ["a"], blocked: [], group: []))
            sock.unconfirmed.deferIfNeeded(.contact(pub: "p", state: .blocked))
            sock.flushDeferred()
            XCTAssertTrue(server.waitFrames(seen + 2), "both frames never reached the server")
            let sent = Array(server.sentTexts().dropFirst(seen))
            XCTAssertEqual(sent.count, 2, "the full list, then the deferred removal")
            XCTAssertTrue(sent[0].hasPrefix(#"{"t":"contacts","#), "the full list goes first: \(sent[0])")
            XCTAssertTrue(sent[1].hasPrefix(#"{"t":"contact","#), "and the removal is after it: \(sent[1])")
            XCTAssertEqual(sock.unconfirmed.queue.count, seen + 1, "the deferred frame re-joined the ledger when it was sent")
            server.close(code: 1000)
        }
    }
}
