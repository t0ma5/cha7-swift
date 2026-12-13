// Stage 2, part eight (b): the keyring — this device's rotating keys.
// Mirrors web/src/lib/keys.ts.
//
// The keyring is the piece that lets the app open what arrives: the chain
// all my devices share, what the server holds of it, and the rotating keys
// of the people I write to. Nothing here talks to the network — `sync`
// says what to send, and the driver sends it.
//
// The clock is an argument everywhere (the web client passes `Date.now()`),
// so these tests pin the epochs instead of racing the wall clock.

import Foundation
import XCTest
@testable import Cha7Core

final class Stage2KeyRingTests: XCTestCase {
    private let seedA = Data(hex: "1111111111111111111111111111111111111111111111111111111111111111")!
    private let seedB = Data(hex: "2222222222222222222222222222222222222222222222222222222222222222")!
    /// A fixed instant: 2023-11-14T22:13:20Z, in milliseconds.
    private let now: Double = 1_700_000_000_000

    private func identity(_ seed: Data) throws -> Identity { try Identity(seed: seed) }

    // ---------- the chain of this device ----------

    /// A device with no chain and nothing published: it MAKES one and
    /// publishes it with `first`. The publish carries a window of epochs
    /// (RKEY_AHEAD), and the chain stays a TRIAL until the server confirms
    /// it — a chain nobody took is not the account's.
    func testAFreshDeviceMakesAChainAndPublishesIt() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        let readyAtStart = await ring.ready
        XCTAssertFalse(readyAtStart)

        let next = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(let mode, let keys)? = next.publish else {
            XCTFail("no publish: \(next)")
            return
        }
        XCTAssertEqual(mode, .first)
        // The window is `cur ... cur + RKEY_AHEAD`, both ends included: 36
        // records (the TypeScript's `for (let e = from; e <= to; e++)`).
        XCTAssertEqual(keys.count, Cha7Protocol.rkeyAhead + 1)
        // The trial is stored with `ok: false`: it is not the account's
        // chain until the server says so.
        let stored = await store.get("fs")
        XCTAssertEqual(stored?["ok"]?.boolValue, false)
        let readyAfterPublish = await ring.ready
        XCTAssertFalse(readyAfterPublish)
        // The published records are the account's own: signed by it.
        let epoch = Cha7Protocol.epochOf(now)
        XCTAssertEqual(keys.first?.epoch, epoch)
        XCTAssertTrue(RotatingKeys.verifyRkey(pub: me.publicKeyB64, e: keys[0].epoch, x: keys[0].x, m: keys[0].m, sig: keys[0].sig))
    }

    /// The server took the publish: the trial becomes the chain, and the
    /// device is ready to open what arrives.
    func testTheServersCopyOfTheChainConfirmsIt() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        let published = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else {
            XCTFail("no publish")
            return
        }
        // The server answers with what it holds: the record, and how far it
        // published.
        let serverState = RkeyState(key: first, to: first.epoch).json
        let next = await ring.sync(raw: serverState, alone: false, now: now)
        let ready = await ring.ready
        XCTAssertTrue(ready, "the chain was not confirmed")
        let stored = await store.get("fs")
        XCTAssertEqual(stored?["ok"]?.boolValue, true)
        // What is left to publish is the TOP-UP: the server holds a window
        // of epochs and the device publishes ahead of it (`topUp`: 'add',
        // from the epoch after the server's last one up to cur + RKEY_AHEAD).
        guard case .rkeys(let mode, let topUp)? = next.publish else {
            XCTFail("no top-up: \(next)")
            return
        }
        XCTAssertEqual(mode, .add)
        let epoch = Cha7Protocol.epochOf(now)
        XCTAssertEqual(topUp.first?.epoch, epoch + 1, "the top-up starts after the server's last epoch")
        XCTAssertEqual(topUp.last?.epoch, epoch + Cha7Protocol.rkeyAhead)
    }

    /// The chain is published with `first` ONCE per account.
    ///
    /// The next connect — the same device, or the same device after the app
    /// was closed and opened again — tops the server up with `add`, or
    /// publishes nothing at all. A `first` on every connect is a publish the
    /// server refuses (it takes one only while it holds none) and a row
    /// nobody asked for.
    func testTheChainIsPublishedWithFirstOnlyOnce() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        // The first connect: this device has no chain and the server holds
        // none, so it makes one and publishes it with `first`.
        let first = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(let mode, let keys)? = first.publish else {
            XCTFail("no publish: \(first)")
            return
        }
        XCTAssertEqual(mode, .first)
        let serverState = RkeyState(key: keys[0], to: keys[0].epoch).json
        // The server took it: the chain is the account's.
        _ = await ring.sync(raw: serverState, alone: false, now: now)

        // The next connect, same device: a top-up, never a `first`.
        let second = await ring.sync(raw: serverState, alone: false, now: now)
        if case .rkeys(let secondMode, _)? = second.publish {
            XCTAssertEqual(secondMode, .add, "the second connect must not publish with `first`")
        }

        // And after the app was closed and opened again: the chain is on
        // disk (with `ok: true`), so the same thing happens.
        let again = KeyRing(me: me, store: store)
        await again.load()
        let ready = await again.ready
        XCTAssertTrue(ready, "the chain was not kept on disk")
        let third = await again.sync(raw: serverState, alone: false, now: now)
        if case .rkeys(let thirdMode, _)? = third.publish {
            XCTAssertEqual(thirdMode, .add, "a restart must not publish with `first`")
        }
    }

    /// The server holds ANOTHER chain: two chains for one account must not
    /// happen, so this device drops its own and asks its other devices.
    func testAnotherChainOnTheServerMakesThisDeviceAskItsOthers() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        // This device has a chain of its own (it made one earlier).
        _ = await ring.sync(raw: nil, alone: false, now: now)

        // The server holds a record of a chain that is NOT this device's.
        // The record is still signed by this account (the server only holds
        // records the account signed — `verifyRkey(this.me.pub, ...)`), but
        // its key is not the one this device's chain produces: two chains
        // for one account, so this device asks its other devices.
        let otherChain = Chain.fresh(now: now)
        let epoch = Cha7Protocol.epochOf(now)
        guard let otherRkey = RotatingKeys.signRkey(me, chain: otherChain, epoch: epoch) else {
            XCTFail("no key")
            return
        }
        let serverState = RkeyState(key: otherRkey, to: epoch).json
        let next = await ring.sync(raw: serverState, alone: false, now: now)
        guard let ask = next.ask else {
            XCTFail("the device must ask its other devices: \(next)")
            return
        }
        XCTAssertNil(next.publish)
        let ready = await ring.ready
        XCTAssertFalse(ready, "the chain that did not match is not the account's")
        // The ask carries a pair of one-time public keys (the answer is
        // sealed to both).
        XCTAssertEqual(ask.x.count, 43, "an X25519 public key in base64url")
        XCTAssertEqual(ask.m.count, 1579, "an ML-KEM-768 public key in base64url")
    }

    /// Another device of mine asks for the chain: the answer is the chain
    /// itself, and the same ask never gets a second answer.
    func testGiveAnswersAnAskOnce() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        _ = await ring.sync(raw: nil, alone: false, now: now)
        // The chain is confirmed by the server, so it can be handed over.
        let published = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else { return }
        _ = await ring.sync(raw: RkeyState(key: first, to: first.epoch).json, alone: false, now: now)
        let ready = await ring.ready
        XCTAssertTrue(ready)

        let hx = Base64URL.encode(Data(repeating: 5, count: 32))
        let handed = await ring.give(hx)
        guard case let .give(e, ck)? = handed else {
            XCTFail("the chain was not handed over")
            return
        }
        XCTAssertEqual(e, Cha7Protocol.epochOf(now))
        XCTAssertEqual(ck.count, 43)
        // A replayed ask gets nothing new.
        let again = await ring.give(hx)
        XCTAssertNil(again)
    }

    /// The chain another device handed over: it becomes this device's (and
    /// the device is ready).
    func testInstallTakesTheChainAnotherDeviceGave() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        // This device asked for the chain (the server holds someone else's).
        let otherChain = Chain.fresh(now: now)
        let epoch = Cha7Protocol.epochOf(now)
        guard let otherRkey = RotatingKeys.signRkey(me, chain: otherChain, epoch: epoch) else { return }
        _ = await ring.sync(raw: RkeyState(key: otherRkey, to: epoch).json, alone: false, now: now)
        let waiting = await ring.waiting
        XCTAssertTrue(waiting, "the device is waiting for the chain")
        let readyBefore = await ring.ready
        XCTAssertFalse(readyBefore)

        let handed = Payload.KeysPayload.give(e: epoch, ck: Base64URL.encode(otherChain.chainKey))
        let installed = await ring.install(handed)
        XCTAssertTrue(installed)
        let ready = await ring.ready
        XCTAssertTrue(ready)
        // The chain is now the account's, stored as such.
        let stored = await store.get("fs")
        XCTAssertEqual(stored?["ok"]?.boolValue, true)
        XCTAssertEqual(stored?["e"]?.intValue, Int64(epoch))
    }

    // ---------- my own rotating key ----------

    /// With a chain, my rotating key of the current epoch is derived from it
    /// and does not change between two calls.
    func testMineIsTheChainKeyOfTheCurrentEpoch() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        let published = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else { return }
        _ = await ring.sync(raw: RkeyState(key: first, to: first.epoch).json, alone: false, now: now)

        let mine = await ring.mine(now: now)
        XCTAssertNotNil(mine)
        XCTAssertEqual(mine?.e, Cha7Protocol.epochOf(now))
        XCTAssertEqual(mine?.x, first.x, "my key of the current epoch is the one published")
        // The same answer the second time (the cache does not change it).
        let again = await ring.mine(now: now)
        XCTAssertEqual(mine?.x, again?.x)
    }

    /// The secret of an epoch: what an envelope is opened with. An epoch
    /// before the chain's is gone for good.
    func testSecretForTheEpochsTheChainStillHolds() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        let published = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else { return }
        _ = await ring.sync(raw: RkeyState(key: first, to: first.epoch).json, alone: false, now: now)

        let epoch = Cha7Protocol.epochOf(now)
        let secret = await ring.secretFor(epoch, now: now)
        XCTAssertNotNil(secret)
        XCTAssertEqual(secret?.x.count, 32, "the X25519 secret of the epoch")
        XCTAssertEqual(secret?.kem.seed.count, MLKEM.seedBytes, "and the seed its ML-KEM key is made from")
        // The key of that epoch is the published one.
        let pub = secret.flatMap { Montgomery.publicKey(secret: $0.x) }
        XCTAssertEqual(pub.map { Base64URL.encode($0) }, first.x)
        XCTAssertEqual(secret?.pub.m, first.m, "both keys are the published pair")
        // The epoch before the chain's is gone.
        let gone = await ring.secretFor(epoch - 1, now: now)
        XCTAssertNil(gone)
    }

    // ---------- pruning ----------

    /// Pruning moves the chain on to the oldest epoch still needed: the old
    /// chain key is overwritten, so nothing sealed to it can ever be
    /// opened again.
    func testPruneMovesTheChainOn() async throws {
        let me = try identity(seedA)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        let published = await ring.sync(raw: nil, alone: false, now: now)
        guard case .rkeys(_, let keys)? = published.publish, let first = keys.first else { return }
        _ = await ring.sync(raw: RkeyState(key: first, to: first.epoch).json, alone: false, now: now)
        let epoch = Cha7Protocol.epochOf(now)

        // Far in the future, the oldest epoch still needed is later than the
        // chain's.
        let muchLater = now + 30 * 24 * 3600_000
        await ring.prune(now: muchLater, keepMs: 24 * 3600_000)
        let stored = await store.get("fs")
        let moved = Int(stored?["e"]?.intValue ?? 0)
        XCTAssertGreaterThan(moved, epoch, "the chain did not move on")
        // The key of the old epoch is gone.
        let gone = await ring.secretFor(epoch, now: muchLater)
        XCTAssertNil(gone)
    }

    // ---------- other people's keys ----------

    /// A contact's rotating key, learned from an envelope they signed: kept,
    /// and usable to seal to them.
    func testLearnedPeerKeysAreKeptAndForgotten() async throws {
        let me = try identity(seedA)
        let other = try identity(seedB)
        let store = MemoryKeyStore()
        let ring = KeyRing(me: me, store: store)
        await ring.load()
        let otherChain = Chain.fresh(now: now)
        let epoch = Cha7Protocol.epochOf(now)
        guard let otherRkey = RotatingKeys.signRkey(other, chain: otherChain, epoch: epoch) else { return }

        // A record the contact signed: taken.
        let record = otherRkey.json
        let learned = await ring.learnRecord(pub: other.publicKeyB64, raw: record, now: now)
        XCTAssertTrue(learned)
        let peer = await ring.peer(other.publicKeyB64, now: now)
        XCTAssertEqual(peer?.e, epoch)
        XCTAssertEqual(peer?.x, otherRkey.x)

        // A record signed by somebody else: not taken.
        let notLearned = await ring.learnRecord(pub: me.publicKeyB64, raw: record, now: now)
        XCTAssertFalse(notLearned)

        // The server said the key is too old: look it up again next time.
        await ring.forgetPeer(other.publicKeyB64)
        let gone = await ring.peer(other.publicKeyB64, now: now)
        XCTAssertNil(gone)
    }
}
