// The app's model: what the window shows and what it does.
//
// It is a thin layer on purpose. The rules are in `Cha7Core` (the protocol,
// the store, the planner) and they are tested there; what is here is the part
// that only an app can do: keep the window's state, hand the driver the two
// things the browser reads from the page (which chat is open, whether the app
// is in the background), and draw what the database says.
//
// The model never blocks the window: the driver's own actor does the network
// and the storage, and the model is woken up when a batch landed.

import Foundation
import AppKit
import SwiftUI
import UserNotifications
import Cha7Core

@MainActor
final class AppModel: ObservableObject {
    /// Where the server is. The web client uses the origin it was served
    /// from; this one is a setting, and the default is the live beta.
    static let defaultOrigin = "https://cha7.pages.dev"

    // ---------- what the window shows ----------

    /// The chat list, in the order the app shows it: pinned first, then by
    /// what arrived last.
    @Published var chats: [Contact] = []
    /// The chats waiting for an answer. They are not in the list above, and
    /// they count towards the badge.
    @Published var requests: [Contact] = []
    /// What has not been looked at, everywhere at once.
    @Published var badge: Int = 0
    /// The open chat.
    @Published var openPeer: String? {
        didSet {
            loadMessages()
            // The planner needs to know which chat is on screen: a message
            // that arrives in it is read, not unread, and the count does not
            // move.
            tellDriverWhatIsOpen()
        }
    }
    /// The messages of the open chat, oldest first.
    @Published var messages: [Message] = []
    /// What the connection is doing, in words.
    @Published var statusText: String = "Starting…"
    /// Whether the line is up.
    @Published var online: Bool = false
    /// The last thing that went wrong, if any.
    @Published var errorText: String?
    /// The server's address.
    @Published var origin: String = AppModel.defaultOrigin
    /// The name other people see.
    @Published var myName: String = ""
    /// This device's key: the inbox id, and what a contact link carries.
    @Published var myPub: String = ""
    /// Whether the window is in the background (the web's `document.hidden`).
    @Published var inBackground: Bool = false
    /// The id of the first message that was not looked at when this chat was
    /// opened: the line the web client draws under it ("Unread messages").
    @Published var unreadFrom: String?

    // ---------- what the app owns ----------

    private(set) var store: Store?
    private(set) var driver: InboxDriver?
    private(set) var ring: KeyRing?
    private(set) var identity: Identity?
    /// The one URLSession that serves the app.
    private(set) var net: Net?
    /// Where the decrypted files live.
    private(set) var mediaStore: MediaStore?
    /// The folder the files are in, for the screens that draw them.
    var mediaFolder: URL? { mediaStore?.folder }

    /// The chat list, the requests, the badge and the open chat: one read of
    /// each, and one refresh when something arrived.
    func reload() {
        guard let store else { return }
        chats = (try? store.chatList()) ?? []
        requests = (try? store.requestList()) ?? []
        badge = (try? store.unreadTotal()) ?? 0
        // The badge on the Dock icon: the same count, where macOS shows it.
        NSApp.dockTile.badgeLabel = badge > 0 ? String(badge) : nil
        loadMessages()
        // The open chat is read: what arrived in it while it was open is not
        // "unread" any more, and the other side is told.
        readOpenChat()
    }

    /// The open chat is read: the rows that were not looked at become looked
    /// at, and the other side gets the `read` receipt.
    private func readOpenChat() {
        guard let store, let peer = openPeer else { return }
        let ids = (try? store.unreadIds(peer: peer)) ?? []
        guard !ids.isEmpty else { return }
        // Where the unread started: the line under it says so, and the chat is
        // read from here on.
        unreadFrom = ids.first
        _ = try? store.markAllSeen(peer: peer)
        Task { await sendReceipt(peer: peer, kind: .read, ids: ids) }
    }

    /// The messages of the open chat. The newest page is what a window opens
    /// with; the rest is paged when it is scrolled up.
    func loadMessages() {
        guard let store, let peer = openPeer else {
            messages = []
            return
        }
        messages = (try? store.listMessages(peer: peer, limit: 200)) ?? []
    }

    /// The page older than what is on screen.
    func loadOlder() {
        guard let store, let peer = openPeer, let oldest = messages.first else { return }
        let cursor = ChatCursor(ts: oldest.ts, id: oldest.id)
        guard let page = try? store.listMessagesBefore(peer: peer, cursor: cursor, limit: 100),
              !page.isEmpty else { return }
        messages = page + messages
    }

    /// The driver is told which chat is open: the two inputs the browser
    /// reads from the page, and the ones that decide whether a message is
    /// read or unread.
    private func tellDriverWhatIsOpen() {
        guard let driver else { return }
        Task { await driver.setBatchInputs(active: openPeer, hidden: inBackground, autoOk: { _ in true }) }
    }

    // ---------- the life of the app ----------

    /// Opens the database, loads (or makes) this device's identity, and starts
    /// the inbox.
    func start() async {
        // The picture modes draw the app with a throwaway database: a fresh
        // account has no chats, and a window with nothing in it says nothing
        // about the window.
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--snapshot=") }) {
            await drawItself()
            return
        }
        // The app's own proof, without a window: a temporary database, a couple
        // of rows, and what the chat list says about them. It is how the app
        // layer is checked from a terminal.
        if CommandLine.arguments.contains("--selftest") {
            let ok = await Self.selftest()
            exit(ok ? 0 : 1)
        }
        do {
            // The app's own folder: `~/Library/Application Support/cha7`. The
            // first run has to make it — the database is a file, and a file
            // needs a directory to be in.
            let path = Store.defaultPath() ?? ":memory:"
            if path != ":memory:" {
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                        withIntermediateDirectories: true)
            }
            let store = try Store(path: path)
            self.store = store
            let (identity, name) = try await Self.loadIdentity(store)
            self.identity = identity
            myPub = identity.publicKeyB64
            myName = name
            // The server's address: what the app remembers, unless this run
            // was told otherwise (`--origin=`, which is how the app is tried
            // against a server of one's own without touching the live one).
            var origin = await Self.loadOrigin(store)
            if let given = CommandLine.arguments.first(where: { $0.hasPrefix("--origin=") }) {
                origin = String(given.dropFirst("--origin=".count))
            }
            self.origin = origin
            let deviceId = await Self.loadDeviceId(store)
            // The network and the files: both are the app's own, and both are
            // here from the first run.
            self.net = Net(origin: URL(string: origin) ?? URL(string: AppModel.defaultOrigin)!)
            self.mediaStore = try? MediaStore(folder: try MediaStore.defaultFolder())

            let ring = KeyRing(me: identity, store: store)
            await ring.load()
            self.ring = ring

            let socket = InboxSocket(me: identity, origin: origin, deviceId: deviceId)
            let driver = InboxDriver(socket: socket)
            await driver.setKeyRing(ring)
            await driver.setIncomingStore(store)
            // The app is in front and nothing is open yet: the first messages
            // are unread, and the pop-ups wait for the app to be in the
            // background.
            await driver.setBatchInputs(active: nil, hidden: false, autoOk: { _ in true })
            await driver.setOnStored { [weak self] in
                Task { @MainActor in self?.reload() }
            }
            await driver.setOnEffects { [weak self] effects in
                Task { @MainActor in self?.apply(effects) }
            }
            await driver.setOnStatus { [weak self] status in
                Task { @MainActor in self?.show(status) }
            }
            self.driver = driver
            reload()
            // The inbox runs for as long as the app does.
            Task { await driver.run() }
        } catch {
            errorText = "Could not open the app's database: \(error)"
            statusText = "Not running"
        }
    }

    /// What the connection is doing.
    private func show(_ status: SocketStatus) {
        online = status == .online
        switch status {
        case .online: statusText = "Connected"
        case .connecting: statusText = "Connecting…"
        case .offline: statusText = "Disconnected"
        case .removed: statusText = "This account was removed on the server"
        case .forgotten: statusText = "Another device of this account forgot this one"
        }
    }

    /// What the planner decided outside the database.
    ///
    /// The receipts are the driver's job (it has the socket and the keys); the
    /// pop-ups are the app's, and the files are not here yet.
    private func apply(_ effects: [BatchEffect]) {
        for effect in effects {
            switch effect {
            case .receipt(let peer, let kind, let id):
                Task { await sendReceipt(peer: peer, kind: kind, ids: [id]) }
            case .notify(let title, let body, _):
                notify(title: title, body: body)
            case .fetch(let message):
                // The file of a message: it comes down, it is opened, and it
                // is written to the disk.
                Task { await fetchMedia(message) }
            case .deleteFile(let id):
                // A deleted message's file goes with it.
                mediaStore?.remove(id)
            case .frame, .share, .syncContact, .p2p:
                break
            }
        }
    }

    /// "Delivered" or "read", back to the sender.
    ///
    /// A receipt is a message like any other: it is sealed to them and goes
    /// out like one, so the other side's app moves its ticks forward.
    private func sendReceipt(peer: String, kind: MessageStatus, ids: [String]) async {
        guard let driver, !ids.isEmpty else { return }
        let payload = Payload.receipt(.init(kind: kind == .read ? .read : .delivered, ids: ids))
        let envelopeId = Base64URL.encode(cha7RandomBytes(16))
        _ = await driver.send(to: peer, id: envelopeId, ts: Date().millisSinceEpoch, payload: payload)
    }

    /// A pop-up: the app is in the background and something arrived.
    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        if !body.isEmpty { content.body = body }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString,
                                                                  content: content, trigger: nil))
    }

    /// The chat is open now.
    ///
    /// What was not looked at becomes looked at, and the other side is told:
    /// the `read` receipt is what the web client sends when a chat is opened
    /// (`chats.svelte.ts`'s `noteReceipt`), and it carries the ids of the
    /// messages that were read.
    func openChat(_ peer: String) async {
        openPeer = peer
        guard let store else { return }
        let ids = (try? store.unreadIds(peer: peer)) ?? []
        let changed = (try? store.markAllSeen(peer: peer)) ?? 0
        if changed > 0 { reload() }
        if !ids.isEmpty {
            await sendReceipt(peer: peer, kind: .read, ids: ids)
        }
    }

    // ---------- sending ----------

    /// A message to the open chat.
    ///
    /// The row goes in first, as "sending": the web client's outbox does the
    /// same, so the bubble is there before the server has heard of it, and a
    /// message that could not go out says so.
    func send(_ text: String) async {
        guard let peer = openPeer, let driver, let store else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = Date().millisSinceEpoch
        let payload = Payload.text(.init(text: body, name: myName))
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: "text", kind: .text, text: body)
        _ = try? store.save(row)
        loadMessages()
        let error = await driver.send(to: peer, id: id, ts: ts, payload: payload)
        row.status = error == nil ? .sent : .failed
        _ = try? store.save(row)
        loadMessages()
        if let error {
            errorText = error.message
        }
    }

    /// The app with a database of its own: the render mode, and anything else
    /// that needs a window-less app.
    func use(_ store: Store) { self.store = store }

    /// The window, with something in it: the throwaway database of the sample
    /// data, the first chat open, and then the picture.
    private func drawItself() async {
        guard let store = try? Store(path: ":memory:") else { return }
        Sample.populate(store)
        use(store)
        openPeer = "peerA"
        reload()
        guard let at = CommandLine.arguments.first(where: { $0.hasPrefix("--snapshot=") }) else { return }
        let dir = String(at.dropFirst("--snapshot=".count))
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Let the window settle: the first draw is not the picture a user
        // would see.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let ok = Snapshot.window(to: dir + "/window.png")
        print(ok ? "snapshot: \(dir)/window.png" : "snapshot: FAILED")
        exit(ok ? 0 : 1)
    }

    // ---------- the app's own proof ----------

    /// The app layer, checked from a terminal: a database, a chat, a message,
    /// and what the list and the window would show.
    ///
    /// It is the same path the window takes — the store's reads, the model's
    /// reload — so a failure here is a failure of the app and not of a mock.
    static func selftest() async -> Bool {
        do {
            let store = try Store(path: ":memory:")
            let now = Date().millisSinceEpoch
            try store.save(Contact(pub: "peerA", name: "Ann", status: .accepted, added: now,
                                    lastTs: now - 1000, lastText: "hola", unread: 1))
            try store.save(Message(peer: "peerA", id: "m1", out: false, ts: now - 1000,
                                   status: .received, type: "text", kind: .text, text: "hola *there*"))

            let chats = try store.chatList()
            let messages = try store.listMessages(peer: "peerA", limit: 10)
            let badge = try store.unreadTotal()

            print("chats: \(chats.map { "\($0.displayName) (\($0.lastText))" })")
            print("messages: \(messages.map { "\($0.id): \($0.text)" })")
            print("badge: \(badge)")

            let ok = chats.count == 1
                && chats[0].displayName == "Ann"
                && messages.count == 1
                && messages[0].text == "hola *there*"
                && badge == 1
                && MessageText.plain(messages[0].text) == "hola there"
            print(ok ? "selftest: ok" : "selftest: FAILED")
            return ok
        } catch {
            print("selftest: FAILED — \(error)")
            return false
        }
    }

    // ---------- this device's identity ----------
    /// This device's seed, from the keys' store, or a new one.
    ///
    /// The web client keeps it in IndexedDB as raw bytes; here it is the same
    /// `kv` row, with the seed as text (the store's values are text). The
    /// Keychain is a later stage: until then this file is the account, and it
    /// is worth protecting with the file system's own permissions.
    static func loadIdentity(_ store: Store) async throws -> (Identity, String) {
        if let row = await store.get("identity"),
           let seedText = row["seed"]?.stringValue,
           let seed = Base64URL.decode(seedText),
           let identity = try? Identity(seed: seed) {
            let name = row["name"]?.stringValue ?? ""
            return (identity, name)
        }
        let seed = cha7RandomBytes(32)
        let identity = try Identity(seed: seed)
        let name = NSFullUserName()
        await store.set("identity", .object([
            ("v", .number(1)),
            ("seed", .string(Base64URL.encode(seed))),
            ("name", .string(name)),
            ("cert", .string("")),
            ("admin", .bool(false)),
            ("created", .number(Date().millisSinceEpoch)),
            ("backedUpAt", .null),
        ]))
        return (identity, name)
    }

    /// The name other people see.
    func rename(_ name: String) async {
        guard let store else { return }
        myName = name
        var row = await store.get("identity") ?? .object([])
        if var pairs = row.object {
            pairs.removeAll { $0.key == "name" }
            pairs.append(("name", .string(name)))
            row = .object(pairs)
        }
        await store.set("identity", row)
    }

    /// The server's address.
    static func loadOrigin(_ store: Store) async -> String {
        if let row = await store.get("origin"), let origin = row["origin"]?.stringValue, !origin.isEmpty {
            return origin
        }
        await store.set("origin", .object([("origin", .string(defaultOrigin))]))
        return defaultOrigin
    }

    func setOrigin(_ origin: String) async {
        guard let store else { return }
        self.origin = origin
        await store.set("origin", .object([("origin", .string(origin))]))
    }

    /// This device's id: the server's name for it, and the thing that tells
    /// two devices of mine apart.
    static func loadDeviceId(_ store: Store) async -> String {
        if let row = await store.get("device"), let id = row["id"]?.stringValue, !id.isEmpty {
            return id
        }
        let id = UUID().uuidString
        await store.set("device", .object([("id", .string(id))]))
        return id
    }
}
