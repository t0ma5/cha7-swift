// The account's devices, and the link that brings another one.
//
// The server sends the list of the account's devices in the `hello` frame,
// the first frame of every connection: the web client keeps it in
// `chats.devices` (chats.svelte.ts:412). This port had nowhere to put it —
// `AppModel.applyHello` only reads the file-size limit — so this file is
// that place: a box with a lock (the hello arrives on the driver's own
// actor) and the screen that shows it.
//
// "Forget" is the `unlink` frame: the statement, signed with the account
// key, that says a device of this account is forgotten. The forgotten device
// wipes itself only if the statement is by its own account key and names
// its own device id (Cha7Core/Unlink.swift).
//
// The link for another device is the web's `createLink` (web/src/lib/link.ts):
// the account, the contacts and the text history are packed, sealed under a
// key made from the link's secret and the eight-character code, and dropped
// on the server in parts of a megabyte. The secret never leaves this
// screen: it is in the URL fragment, and the code is shown apart from it.

import Foundation
import AppKit
import SwiftUI
import Cha7Core
import zlib

// MARK: - The devices of the account

/// The devices of the account, as the last hello said, and the id of this one.
///
/// A box with a lock: the hello arrives on the driver's own actor, and the
/// screen reads it from the main thread.
final class Cha7DeviceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [Hello.Device] = []
    private var thisDevice = ""
    /// The server forgets a device not seen for this many days (the admin's
    /// setting, in the hello frame). 0: the rule is not told.
    private var forgetDays = 0
    /// The names of the devices, as they are kept on this device.
    private var names: [String: DeviceNameEntry] = [:]
    /// Told when the list changes (the callback hops to the main actor).
    private var onChange: (@Sendable () -> Void)?
    /// The driver the hello hook is on (a new driver needs a new hook).
    private var hooked: ObjectIdentifier?

    /// The list, this device's id, the server's rule and the names.
    func snapshot() -> (devices: [Hello.Device], thisDevice: String, forgetDays: Int, names: [String: DeviceNameEntry]) {
        lock.lock()
        defer { lock.unlock() }
        return (devices, thisDevice, forgetDays, names)
    }

    /// A new list, from the server.
    func set(_ devices: [Hello.Device], thisDevice: String, forgetDays: Int = 0) {
        lock.lock()
        self.devices = devices
        self.thisDevice = thisDevice
        self.forgetDays = forgetDays
        let cb = onChange
        lock.unlock()
        cb?()
    }

    /// A device is gone: it was forgotten, and the server has not said so yet.
    func remove(_ id: String) {
        lock.lock()
        devices = devices.filter { $0.id != id }
        let cb = onChange
        lock.unlock()
        cb?()
    }

    /// Another device of the account just connected (the `devseen` frame).
    ///
    /// The list this device holds is out of date: that device is here now,
    /// and its "last seen" is newer. A device the list does not know yet (a
    /// new one) is added: it is connected, so it holds nothing.
    func seen(id: String, seen: Int) {
        lock.lock()
        if let i = devices.firstIndex(where: { $0.id == id }) {
            var device = devices[i]
            device.seen = max(device.seen, seen)
            device.on = true
            devices[i] = device
        } else {
            devices.append(Hello.Device(id: id, added: seen, seen: seen, push: false, on: true))
        }
        let cb = onChange
        lock.unlock()
        cb?()
    }

    /// The names of the devices, as they are kept on this device.
    func setNames(_ names: [String: DeviceNameEntry]) {
        lock.lock()
        self.names = names
        let cb = onChange
        lock.unlock()
        cb?()
    }

    /// Told when the list changes.
    func setOnChange(_ cb: @escaping @Sendable () -> Void) {
        lock.lock()
        onChange = cb
        lock.unlock()
    }

    /// Whether the hello hook still has to be put on this driver.
    func needsHook(_ driver: InboxDriver) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hooked != ObjectIdentifier(driver)
    }

    /// The hook is on this driver.
    func markHooked(_ driver: InboxDriver) {
        lock.lock()
        hooked = ObjectIdentifier(driver)
        lock.unlock()
    }
}

/// The one box of the devices.
let cha7Devices = Cha7DeviceBox()

/// The list, for the screen: the box's, published for SwiftUI.
@MainActor
final class DevicesState: ObservableObject {
    /// The one list of the app.
    static let shared = DevicesState()

    /// Every device of the account (the server's list).
    @Published private(set) var devices: [Hello.Device] = []
    /// The id of this device, as the server knows it.
    @Published private(set) var thisDeviceId: String = ""
    /// The server forgets a device not seen for this many days (0: the rule
    /// is not told).
    @Published private(set) var forgetDays: Int = 0
    /// The names of the devices, as they are kept on this device.
    @Published private(set) var names: [String: DeviceNameEntry] = [:]
    /// Whether the server has said anything yet.
    @Published private(set) var loaded = false
    /// Whether the screen is open (the settings sheet brings it up).
    @Published var shown = false
    /// The device whose name the picture harness opens for typing (the app
    /// itself never sets it: the field opens when the pencil is pressed).
    @Published var snapshotRename: String? = nil

    private init() {
        cha7Devices.setOnChange { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    /// Reads the box and publishes it.
    func refresh() {
        let snap = cha7Devices.snapshot()
        devices = snap.devices
        thisDeviceId = snap.thisDevice
        forgetDays = snap.forgetDays
        names = snap.names
        loaded = !snap.devices.isEmpty
    }
}

// MARK: - The model

@MainActor
extension AppModel {
    /// The devices of the account, for the screen.
    static var devicesState: DevicesState { DevicesState.shared }

    /// Where the "not now" of the idle-device question is kept (the kv row).
    static let idleSnoozeKey = "idleSnooze"

    /// The "not now" record, as it is kept.
    private func idleSnoozeJSON() -> JSONValue {
        .object(idleSnooze.keys.sorted().map { ($0, .number(idleSnooze[$0] ?? 0)) })
    }

    /// At the start: the "not now" record of the idle-device question.
    func loadIdleSnooze() async {
        guard let store, let row = await store.get(Self.idleSnoozeKey) else {
            idleSnooze = [:]
            return
        }
        var out: [String: Double] = [:]
        for pair in row.object ?? [] {
            if let until = pair.value.numberValue { out[pair.key] = until }
        }
        idleSnooze = out
    }

    /// The device of the account that has been away for days: the one the
    /// owner is asked about ("forget it?"), or nil.
    ///
    /// Every message to the account waits on the server while one of its
    /// devices lacks it, until the server forgets that device (the admin's
    /// `forgetDays`). The rule is the web's `idleDevice`: the one away
    /// longest, not this one, not one that is connected now, not one that was
    /// put off, and not one the server is about to forget by itself.
    func idleDevice() -> (id: String, seen: Int, days: Int)? {
        let snap = cha7Devices.snapshot()
        return Cha7Devices.idleDevice(snap.devices, selfId: snap.thisDevice,
                                       now: DeviceClock.now(), snooze: idleSnooze,
                                       forgetDays: snap.forgetDays)
    }

    /// "Not now": the question about that device is hidden for a few days.
    func snoozeIdleDevice(_ id: String) async {
        guard let store else { return }
        let snap = cha7Devices.snapshot()
        idleSnooze = Cha7Devices.idleSnoozed(idleSnooze, devices: snap.devices,
                                              id: id, now: DeviceClock.now())
        await store.set(Self.idleSnoozeKey, idleSnoozeJSON())
    }

    /// Starts watching the server's list of devices.
    ///
    /// The list only comes with the `hello` frame — the first frame of every
    /// connection — so the hook is put on the driver's own hook. The app's
    /// own hook is kept: it is the one that reads the file-size limit.
    ///
    /// The `devseen` frame says that another device of the account just
    /// connected: the list this device holds is out of date, so it is put
    /// right (the web's `onDevSeen`).
    func watchDevices() async {
        guard let driver else { return }
        guard cha7Devices.needsHook(driver) else { return }
        let previous = await driver.onHello
        await driver.setOnHello { [weak self] frame in
            previous?(frame)
            if case .hello(let hello) = frame {
                cha7Devices.set(hello.devices, thisDevice: hello.device,
                                forgetDays: hello.forgetDays ?? 0)
                cha7Diag.record("connected")
                // The names of the devices: with the list, the names that go
                // with it are told (the web's `devicesListed`).
                Task { @MainActor in await self?.devicesListed() }
            }
        }
        await driver.setOnDevSeen { id, seen in
            cha7Devices.seen(id: id, seen: seen)
        }
        cha7Devices.markHooked(driver)
    }

    /// The list of the account's devices.
    ///
    /// The server sends the list when the socket opens, so a connection that
    /// is already open has nothing to give: when there is no list yet, the
    /// socket is replaced (a new connection, a new hello) and the screen
    /// waits for it, the way the web waits for its own list.
    func refreshDevices() async {
        await watchDevices()
        guard cha7Devices.snapshot().devices.isEmpty else { return }
        await driver?.replace(now: true)
    }

    /// Forgets another device of this account.
    ///
    /// The `unlink` frame, signed with the account key: the statement the
    /// forgotten device checks before it wipes itself (the web's
    /// `unlinkDevice`). The server's word alone would prove nothing.
    func forgetDevice(id: String) async {
        guard let driver, let identity, !myPub.isEmpty else { return }
        let ts = Int64(DeviceClock.now())
        let sig = Base64URL.encode(identity.signature(
            for: Unlink.signingBytes(inbox: myPub, device: id, ts: ts)))
        await driver.send(.unlink(id: id, ts: ts, sig: sig))
        cha7Devices.remove(id)
    }
}

// MARK: - The link for another device

/// The link's own numbers (shared/src/devices.ts).
enum Cha7Link {
    /// A part of the drop: a megabyte.
    static let partBytes = 1024 * 1024
    /// How many parts a drop has at most.
    static let maxParts = 8
    /// How long the drop lives: ten minutes.
    static let ttlMs = 10 * 60 * 1000
    /// The room the bundle has: every part, minus the nonce, the tag and a
    /// little slack.
    static let budget = maxParts * partBytes - 24 - 16 - 4096
    /// The alphabet of the code: Crockford base32 (no I, L, O or U).
    static let codeAlphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// The work factor of the bundle's key: the web's link KDF (N = 2^17,
    /// about 128 MiB and a second or so).
    ///
    /// The same parameters the core's `DeviceLink.key` uses, so a link made
    /// here opens in the web client and in this port's own reader.
    static let kdfN = 1 << 17
}

/// A link that is ready to be shown.
struct DeviceLinkOffer: Sendable, Equatable {
    /// The link to open on the new device.
    var link: String
    /// The eight-character code, as it is typed.
    var code: String
    /// When the link dies (ms since the epoch).
    var expiresAt: Double
    /// How many old messages did not fit and stayed on this device.
    var left: Int

    /// The code as the web shows it: four characters, a dash, four more.
    var shownCode: String {
        let c = DeviceLink.normalizeCode(code)
        guard c.count == 8 else { return c }
        return String(c.prefix(4)) + "-" + String(c.suffix(4))
    }

    /// How many seconds are left.
    func secondsLeft(now: Double = Date().millisSinceEpoch) -> Int {
        max(0, Int(((expiresAt - now) / 1000).rounded()))
    }
}

/// What a link carries, before it is packed.
struct LinkPayload: Sendable {
    var seed: Data
    var name: String
    var cert: String
    var admin: Bool
    var created: Double
    var backedUpAt: Double?
    var epoch: Int
    var chainKey: Data
    var contacts: [Contact]
    var messages: [Message]
}

/// Why a link could not be made.
struct LinkFailure: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

/// The bundle, packed and sealed: the bytes that go on the server.
///
/// This is the pure half of the link, and it is slow (the scrypt asks for
/// 128 MiB), so it runs off the window's thread.
enum Cha7LinkPacker {
    /// The bundle, sealed under a key made from the secret and the code.
    ///
    /// - Returns: the bytes to upload, and how many messages did not fit.
    static func seal(_ payload: LinkPayload, id: String, secret: String, code: String) throws -> (data: Data, dropped: Int) {
        let rows = payload.messages.map { (json: messageJSON($0), ts: $0.ts) }
        let sizes = rows.map { row -> Int in
            (try? JSONSerialization.data(withJSONObject: row.json, options: [.withoutEscapingSlashes]))?.count ?? 0
        }
        let base: [String: Any] = [
            "v": 2,
            "identity": identityJSON(payload),
            "fs": ["e": payload.epoch, "ck": Base64URL.encode(payload.chainKey)],
            "contacts": payload.contacts.map { BackupCodec.contactJSON($0) },
            "groups": [Any](),
        ]
        let baseLen = (try? JSONSerialization.data(withJSONObject: base, options: [.withoutEscapingSlashes]))?.count ?? 0
        var kept = Array(rows.indices)
        for round in 0..<7 {
            var obj = base
            obj["messages"] = kept.map { rows[$0].json }
            guard let json = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
                throw LinkFailure("Could not make the link.")
            }
            // The web gzips the bundle when the browser can; the reader takes
            // both, so plain JSON is a link too.
            let zipped = Cha7Gzip.gzip(json) ?? json
            if zipped.count <= Cha7Link.budget {
                return (try sealData(zipped, id: id, secret: secret, code: code), rows.count - kept.count)
            }
            if kept.isEmpty {
                throw LinkFailure("Your contact list is too big to copy with a link. Use a backup instead.")
            }
            // The room the newest messages get, estimated with the ratio the
            // compression just showed (the web's own rounds).
            let ratio = Double(json.count) / Double(max(1, zipped.count))
            let room = round < 6 ? Int(Double(Cha7Link.budget) * ratio * (0.95 - Double(round) * 0.1)) - baseLen : 0
            let next = room > 0 ? newestThatFit(rows, sizes, kept, room) : []
            kept = next.count < kept.count ? next : []
        }
        throw LinkFailure("Your contact list is too big to copy with a link. Use a backup instead.")
    }

    /// The newest messages that fit in `room`: the ones that stay, oldest first.
    private static func newestThatFit(_ rows: [(json: [String: Any], ts: Double)],
                                      _ sizes: [Int],
                                      _ kept: [Int],
                                      _ room: Int) -> [Int] {
        let byAge = kept.sorted { rows[$0].ts > rows[$1].ts }
        var out: [Int] = []
        var used = 0
        for i in byAge {
            used += sizes[i] + 1
            if used > room { break }
            out.append(i)
        }
        return out.sorted { rows[$0].ts < rows[$1].ts }
    }

    /// The identity, as the bundle carries it: the web's own row, with the
    /// seed in it (the seed IS the account).
    private static func identityJSON(_ payload: LinkPayload) -> [String: Any] {
        var out: [String: Any] = [
            "v": 1,
            "name": payload.name,
            "cert": payload.cert,
            "admin": payload.admin,
            "created": Int(payload.created),
            "seed": Base64URL.encode(payload.seed),
        ]
        if let b = payload.backedUpAt { out["backedUpAt"] = b } else { out["backedUpAt"] = NSNull() }
        return out
    }

    /// One message, as the link carries it: the text, but no file (the new
    /// device asks this one for it) and no view-once content.
    private static func messageJSON(_ m: Message) -> [String: Any] {
        var d = BackupCodec.messageJSON(m)
        if let media = m.media {
            var md = BackupCodec.mediaJSON(media)
            md["have"] = false
            md["uploaded"] = true
            md["error"] = "Not on this device"
            d["media"] = md
        }
        if let once = m.once {
            d["text"] = ""
            d.removeValue(forKey: "media")
            d["once"] = BackupCodec.onceJSON(OnceInfo(st: once.st == .closed ? .noOnce : once.st,
                                                       k: once.k, at: once.at))
        }
        return d
    }

    /// The sealed bundle: the nonce, then the ciphertext and the tag.
    private static func sealData(_ plain: Data, id: String, secret: String, code: String) throws -> Data {
        guard let key = Scrypt.derive(password: Data((secret + ":" + DeviceLink.normalizeCode(code)).utf8),
                                      salt: Data(("cha7-link:" + id).utf8),
                                      N: Cha7Link.kdfN, r: 8, p: 1, dkLen: 32) else {
            throw LinkFailure("Could not make the link.")
        }
        let nonce = cha7RandomBytes(24)
        let ad = Signing.linkAD(code: id)
        guard let sealed = try? XChaCha20Poly1305.seal(plain, key: key, nonce: nonce, ad: ad) else {
            throw LinkFailure("Could not make the link.")
        }
        var out = nonce
        out.append(sealed)
        return out
    }
}

/// gzip: the compression the bundle travels in.
///
/// The core can unzip (Gzip.inflate) but not zip, and the web's bundle is
/// gzipped. The system's zlib makes the stream, and the core's own
/// unzipper is what says the bytes are a gzip stream: a bundle that is not
/// right does not open on the other device, and the message there would be
/// about a wrong code.
enum Cha7Gzip {
    /// The gzipped bytes, or nil when the system could not do it.
    static func gzip(_ data: Data) -> Data? {
        var stream = z_stream()
        // 15 + 16: the deflate window, plus the gzip wrapper (16).
        let started = ZLIB_VERSION.withCString { version in
            deflateInit2_(&stream, Z_BEST_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                          version, Int32(MemoryLayout<z_stream>.size))
        }
        guard started == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var out = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        let ok: Bool = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(raw.count)
            while true {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { bp -> Int32 in
                    stream.next_out = bp.baseAddress
                    stream.avail_out = uInt(chunk)
                    let s = deflate(&stream, Z_FINISH)
                    if s == Z_OK || s == Z_STREAM_END {
                        out.append(contentsOf: bp[0..<(chunk - Int(stream.avail_out))])
                    }
                    return s
                }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return false }
            }
        }
        guard ok else { return nil }
        // The core's own unzipper says whether this is a gzip stream.
        return Gzip.inflate(out) == data ? out : nil
    }
}

// MARK: - Making the link

@MainActor
extension AppModel {
    /// Makes the link for another device (the web's `createLink`).
    ///
    /// The offer when it worked, the words of the failure when it did not.
    func createDeviceLink() async -> Result<DeviceLinkOffer, LinkFailure> {
        guard let store, let net, let identity, !myPub.isEmpty else {
            return .failure(LinkFailure("The app is not ready yet."))
        }
        // The chain of rotating keys: without it the new device cannot read
        // or rotate anything.
        let fs = await store.get("fs")
        guard let epoch = fs?["e"]?.intValue, epoch > 0,
              let ckText = fs?["ck"]?.stringValue,
              let chainKey = Base64URL.decode(ckText), chainKey.count == 32,
              fs?["ok"]?.boolValue == true else {
            return .failure(LinkFailure("This device has no keys yet. Open cha7 on your other device once, then try again."))
        }
        // The account: the seed IS the account.
        guard let seed = await Account.seed(store: store, seeds: AppModel.seeds), seed.count == 32 else {
            return .failure(LinkFailure("This device has no account yet."))
        }
        let row = await store.get("identity") ?? .object([])
        let chats = (try? store.chatList()) ?? []
        let requests = (try? store.requestList()) ?? []
        var messages: [Message] = []
        for c in chats + requests {
            messages.append(contentsOf: (try? store.allMessages(peer: c.pub)) ?? [])
        }
        let payload = LinkPayload(seed: seed,
                                  name: row["name"]?.stringValue ?? "",
                                  cert: row["cert"]?.stringValue ?? "",
                                  admin: row["admin"]?.boolValue ?? false,
                                  created: row["created"]?.numberValue ?? Date().millisSinceEpoch,
                                  backedUpAt: row["backedUpAt"]?.numberValue,
                                  epoch: Int(epoch),
                                  chainKey: chainKey,
                                  contacts: chats + requests,
                                  messages: messages)
        // The id names the drop on the server; the secret is in the URL
        // fragment and never leaves this screen.
        let id = Base64URL.encode(cha7RandomBytes(16))
        let secret = Base64URL.encode(cha7RandomBytes(32))
        let code = Self.newLinkCode()
        // The packing is slow (the scrypt asks for 128 MiB): off the window's thread.
        let sealed: (data: Data, dropped: Int)
        do {
            sealed = try await Task.detached(priority: .userInitiated) {
                try Cha7LinkPacker.seal(payload, id: id, secret: secret, code: code)
            }.value
        } catch let failure as LinkFailure {
            return .failure(failure)
        } catch {
            return .failure(LinkFailure("Could not make the link."))
        }
        // The parts: a megabyte each, eight at most.
        let parts = Cha7Link.partBytes
        let total = (sealed.data.count + parts - 1) / parts
        guard total <= Cha7Link.maxParts else {
            return .failure(LinkFailure("Too big to copy with a link. Use a backup instead."))
        }
        for i in 0..<total {
            let start = i * parts
            let end = min(sealed.data.count, start + parts)
            let body = sealed.data.subdata(in: start..<end)
            let hash = Base64URL.encode(Kdf.sha256(body))
            let ts = Int64(DeviceClock.now())
            let sig = Base64URL.encode(identity.signature(
                for: Signing.linkPutBytes(code: id, part: i, total: total, ts: ts, bodyHash: hash)))
            let request = ApiRequest.linkPut(id: id, part: i, total: total,
                                             from: myPub, ts: ts, sig: sig, body: body)
            let (_, status, held) = await net.perform(request)
            if held > 0 { return .failure(LinkFailure(Cha7Wait.text(held))) }
            guard (200...299).contains(status) else {
                return .failure(LinkFailure(status == 0 ? "No connection." : "Upload failed (\(status))."))
            }
        }
        return .success(DeviceLinkOffer(link: origin + "/#link=" + id + "." + secret,
                                         code: code,
                                         expiresAt: Date().millisSinceEpoch + Double(Cha7Link.ttlMs),
                                         left: sealed.dropped))
    }

    /// The eight-character code, in Crockford base32 (no I, L, O or U): the
    /// web's own alphabet, so a code typed on either client is read the same.
    static func newLinkCode() -> String {
        let bytes = cha7RandomBytes(8)
        return String(bytes.map { Cha7Link.codeAlphabet[Int($0 & 31)] })
    }
}
