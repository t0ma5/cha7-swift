// The waits the server asks for, in the app: a held inbox is not asked at
// all, and a close 1013 "wait N" leaves the socket alone until then.
//
// The pure half (what a wait is, how long it lasts, how it is kept) is in
// WaitTests.swift. Here it is the wiring: the transport and the driver.

import Foundation
import XCTest
@testable import Cha7Core

final class WaitWiringTests: XCTestCase {
    private let pub = "iqfe_1cXrlbplbPKGt7Ib1mhE8ocdp9cNhCztgIm6TA"
    private let seed = Data(hex: "1111111111111111111111111111111111111111111111111111111111111111")!

    private func startServer(file: StaticString = #filePath, line: UInt = #line) -> LoopbackWSServer {
        let server = LoopbackWSServer()
        server.start()
        let picked = server.queue.sync { server.port }
        XCTAssertGreaterThan(picked, 0, "an ephemeral port was picked", file: file, line: line)
        server.boundPort = picked
        return server
    }

    /// An envelope to send: the shape matters, its contents do not.
    private func envelope(to: String) -> Envelope {
        Envelope(v: Cha7Protocol.protocolVersion, id: String(repeating: "z", count: 21) + "y",
                 from: pub, to: to, ts: 1_700_000_000_000, k: 20_001,
                 ek: String(repeating: "e", count: 43), kc: String(repeating: "k", count: 1451),
                 re: 20_000, rk: String(repeating: "r", count: 43),
                 ct: String(repeating: "A", count: Cha7Protocol.ctChars[0]),
                 sig: String(repeating: "s", count: 86))
    }

    // ---------- the transport ----------

    /// An inbox the server asked to leave alone is not asked at all: the
    /// request never goes out, and the person is told until when.
    func testAHeldInboxIsNotAsked() async throws {
        // Nothing is listening on this port: a request that went out would
        // come back as "No connection.", and that is NOT what happens.
        let net = Net(origin: URL(string: "http://127.0.0.1:1")!)
        let scope = "/inbox/\(pub)"
        net.holds.hold(scope: scope, seconds: 600, now: Date().millisSinceEpoch)

        let errors = await net.send(to: pub, envs: [envelope(to: pub)], push: false, cert: "cert")
        XCTAssertEqual(errors.count, 1)
        guard let error = errors[0] else { return XCTFail("a held send does not go out") }
        XCTAssertGreaterThan(error.until, Date().millisSinceEpoch)
        XCTAssertTrue(error.retry, "the message waits for the wait to be over")
        XCTAssertTrue(error.message.contains("wait until"), "the person is told: \(error.message)")
    }

    /// A person's try goes even when the inbox is held (once a minute).
    func testAPersonsTryGoes() async throws {
        let net = Net(origin: URL(string: "http://127.0.0.1:1")!)
        let scope = "/inbox/\(pub)"
        let now = Date().millisSinceEpoch
        // The last try was a minute ago, so a person's try may go (the web's
        // `resumeHeld`: one try a minute, never more).
        net.holds.hold(scope: scope, seconds: 600, now: now - 61_000)
        let errors = await net.send(to: pub, envs: [envelope(to: pub)], push: false, cert: "cert", person: true)
        guard let error = errors[0] else { return XCTFail("the request went out and was refused") }
        XCTAssertEqual(error.until, 0, "the wait was used up: it was not this request that was held")
    }

    /// Another inbox is not held by this one's wait.
    func testTheWaitIsOfOneInboxOnly() async throws {
        let net = Net(origin: URL(string: "http://127.0.0.1:1")!)
        net.holds.hold(scope: "/inbox/\(pub)", seconds: 600, now: Date().millisSinceEpoch)
        let other = "Zqfe_1cXrlbplbPKGt7Ib1mhE8ocdp9cNhCztgIm6TA"
        let errors = await net.send(to: other, envs: [envelope(to: other)], push: false, cert: "cert")
        guard let error = errors[0] else { return XCTFail("the request went out and was refused") }
        XCTAssertEqual(error.until, 0, "the other inbox is not held")
    }

    // ---------- the socket ----------

    /// The socket reads the reason of a close: the server's "wait N" comes
    /// with the close frame, and the app has it.
    ///
    /// The code used here is 1011, not 1013: Foundation does not deliver a
    /// 1013 close (the code and its reason both go missing — see the README),
    /// and this test is about the REASON travelling, not about the code.
    func testTheCloseReasonArrives() async throws {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: String(repeating: "z", count: 21) + "y")
        let session = URLSession(configuration: .default)
        let (code, reason) = await withTaskGroup(of: (code: Int, reason: String).self) { group in
            group.addTask { await sock.run(onOpen: { _ in }) }
            await sock.opened
            sock.send(.blobdone(id: "join"))
            let joined = await server.waitFramesWithNote(1)
            XCTAssertTrue(joined.ok, "the socket never delivered its opening frame: \(joined.stalled)")
            server.close(code: 1011, reason: "wait 42")
            let got = await group.next() ?? (0, "")
            group.cancelAll()
            return got
        }
        session.invalidateAndCancel()
        XCTAssertEqual(code, 1011, "the close code arrives")
        XCTAssertEqual(reason, "wait 42", "and so does the reason")
        server.stop()
    }

    /// A close 1013 "wait N": this inbox is left alone until then.
    func testACloseWithAWaitHoldsTheInbox() async throws {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: devA, random: { 0 })
        let net = Net(origin: URL(string: origin)!)
        let driver = InboxDriver(socket: sock)
        await driver.setNet(net)

        // The server turns the connection away with a wait.
        await driver.noteClose(code: 1013, reason: "wait 42")

        let scope = "/inbox/\(me.publicKeyB64)"
        let until = net.holds.until(scope: scope, now: Date().millisSinceEpoch)
        XCTAssertGreaterThan(until, Date().millisSinceEpoch + 30_000, "the wait is about 42 s")
        XCTAssertLessThanOrEqual(until, Date().millisSinceEpoch + 60_000)
        server.stop()
    }

    /// A close 1013 without a wait (Cloudflare's own): no wait, the ladder
    /// does the rest.
    func testACloseWithoutAWaitHoldsNothing() async throws {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: devA, random: { 0 })
        let net = Net(origin: URL(string: origin)!)
        let driver = InboxDriver(socket: sock)
        await driver.setNet(net)
        await driver.noteClose(code: 1013, reason: "")
        XCTAssertEqual(net.holds.until(scope: "/inbox/\(me.publicKeyB64)", now: Date().millisSinceEpoch), 0)
        server.stop()
    }

    /// The driver does not connect while the server has asked it to wait.
    func testTheDriverDoesNotConnectWhileTheInboxIsHeld() async throws {
        let me = try Identity(seed: seed)
        let server = startServer()
        let origin = "http://127.0.0.1:\(server.boundPort)"
        let sock = InboxSocket(me: me, origin: origin, deviceId: devA, random: { 0 })
        let net = Net(origin: URL(string: origin)!)
        let driver = InboxDriver(socket: sock)
        await driver.setNet(net)
        // The server asked for a wait before the app even started.
        net.holds.hold(scope: "/inbox/\(me.publicKeyB64)", seconds: 600, now: Date().millisSinceEpoch)

        let run = Task { await driver.run() }
        defer {
            run.cancel()
            server.stop()
        }
        // A beat: the driver had its chance to connect.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(server.frameCount(), 0, "the inbox is alone: no connect went out")
        let online = await driver.isOnline
        XCTAssertFalse(online)
        await driver.stop()
    }
}
