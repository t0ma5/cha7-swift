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
import Combine
import Cha7Core

@MainActor
final class AppModel: ObservableObject {
    /// Where the server is. The web client uses the origin it was served
    /// from; this one is a setting, and the default is the live beta.
    static let defaultOrigin = "https://cha7.pages.dev"

    /// The model is made: the pop-up listener goes here.
    ///
    /// The system wants its delegate before the app has finished launching:
    /// a notice that is tapped while the app is not running has to open its
    /// chat as soon as the app is up. Outside a real app bundle nothing is
    /// asked of the system (the listener's own guard), so this is safe in
    /// the tests and in `swift run` too.
    init() {
        NoticeListener.install(model: self)
    }

    // ---------- what the window shows ----------

    /// How far this device's clock is off, in ms (0: it is right). The app
    /// signs with the corrected time; this is what the person is told about.
    @Published var clockOff: Double = 0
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
    /// The same, as the web's own status word (`chats.status`): the one the
    /// sidebar's status line shows.
    @Published var statusWord: String = "connecting"
    /// Whether the line is up.
    @Published var online: Bool = false
    /// Whether this Mac has a way to the network, watched on its own.
    ///
    /// The socket's own state says nothing about the network while the lock
    /// is on (the socket is stopped then), and the lock screen has to say
    /// whether the PIN can be checked at all (`Connectivity.swift`).
    ///
    /// nil until the monitor has answered: "not known yet" is not the same
    /// thing as "no route", and the lock screen must not say there is no
    /// connection before the monitor has spoken.
    @Published var networkReachable: Bool?
    /// The change of the lock that is being finished, if one is going on.
    ///
    /// The web shows it on the lock screen with a progress bar (`progress`
    /// in `LockScreen.svelte`) and in the settings panel (`LockSettings.svelte`).
    @Published var lockMigration: LockMigration?
    /// How far that work has gone, from 0 to 1.
    @Published var lockMigrationProgress: Double?
    /// What went wrong in it, if something did.
    @Published var lockMigrationError: String?
    private let connectivity = Connectivity()
    /// The last thing that went wrong, if any.
    @Published var errorText: String?
    /// The server's address.
    @Published var origin: String = AppModel.defaultOrigin
    /// The name other people see.
    @Published var myName: String = ""
    // ---------- the search in the open chat (see AppModel+Search.swift) ----------
    /// Whether the search bar is on screen.
    @Published var chatSearchVisible: Bool = false
    /// What was typed in it.
    @Published var chatSearchText: String = ""
    /// The ids of the rows that match, in the order they are in the chat.
    @Published var chatSearchHits: [String] = []
    /// Which of them is the current one (0 is the first; -1 is "none").
    @Published var chatSearchIndex: Int = -1
    /// The message the log has to scroll to (a quote, a search hit).
    @Published var scrollToMessageId: String?
    /// This device's key: the inbox id, and what a contact link carries.
    @Published var myPub: String = "" {
        didSet {
            guard myPub != oldValue else { return }
            // The calls need it: it decides who wins when both call at once.
            calls.myPub = myPub
            groupCalls.myPub = myPub
        }
    }
    /// This device's own id, as the server knows it: it names this device
    /// in the list of the account's devices, and it is what the names of the
    /// devices travel with.
    private(set) var deviceId: String = ""
    /// Until when the question about each idle device is hidden (the web's
    /// `idleSnooze`): device id -> until when (ms).
    @Published var idleSnooze: [String: Double] = [:]
    /// Whether the window is in the background (the web's `document.hidden`).
    @Published var inBackground: Bool = false
    /// Whether the app has to ask for an account before it can do anything: a
    /// device whose account was never joined to the server's registry cannot
    /// read a single message (the inbox refuses the upgrade with a 401).
    @Published var needsWelcome = false
    /// The finger was asked for and not given: the seed is still there, and
    /// the app waits for the person to try again. The account is NOT lost.
    @Published var needsFingerprint = false
    /// Whether the view-once hint was already shown. The web shows it the
    /// first time the toggle is switched on, and then never again.
    @Published var onceHintShown = false
    /// The content of a view-once message that was just opened, and is on
    /// screen. It is in memory and nowhere else: the file is deleted and the
    /// row is scrubbed the moment it is opened.
    @Published var onceContent: OnceContent?
    /// Whose chat the current `unreadFrom` belongs to: an opening places one
    /// line, and the reloads that follow it do not move it.
    private var unreadPeer: String?

    /// The id of the first message that was not looked at when this chat was
    /// opened: the line the web client draws under it ("Unread messages").
    @Published var unreadFrom: String?

    // ---------- the settings this device keeps ----------

    /// Whether a pop-up is shown while the app is in the background (the web's
    /// `notify.enabled`). Off by default: the web's default is
    /// `{ enabled: false, preview: false }`, and a message that arrives
    /// without being asked for is not worth a notification.
    @Published var notifyEnabled: Bool = false {
        didSet {
            guard notifyEnabled != oldValue, !loadingSettings else { return }
            Task { await saveNotifySettings() }
        }
    }
    /// The message whose menu is open (the `…` button's own panel). nil when
    /// no menu is open.
    @Published var menuFor: String?

    /// The photo that is open on the screen (the web's `viewer`). The chat
    /// draws it over itself, and the time and the ticks of the message it
    /// belongs to go under the picture (the web's `ImageViewer`).
    @Published var photoViewer: PhotoViewerState?
    /// Whether a pop-up says what the message says (the web's
    /// `notify.preview`). Off by default: the text would sit on the lock
    /// screen in plain sight.
    @Published var notifyPreview: Bool = false {
        didSet {
            guard notifyPreview != oldValue, !loadingSettings else { return }
            Task { await saveNotifySettings() }
        }
    }
    /// Whether read receipts go out — and theirs are shown (the web's
    /// `readReceipts`). OFF by default, like the web's; off, the other side
    /// sees "delivered" and never "read", and this side sees no "read"
    /// either.
    @Published var readReceipts: Bool = false {
        didSet {
            guard readReceipts != oldValue, !loadingSettings else { return }
            Task { await saveSetting("readReceipts", .bool(readReceipts)) }
        }
    }
    /// Whether read receipts go out in a group — and theirs are shown (the
    /// web's `groupReadReceipts`). Off by default: in a group every member
    /// answers the author for every message, so "read" after "delivered" is
    /// one more request per member.
    @Published var groupReadReceipts: Bool = false {
        didSet {
            guard groupReadReceipts != oldValue, !loadingSettings else { return }
            Task { await saveSetting("groupReadReceipts", .bool(groupReadReceipts)) }
        }
    }
    /// Whether the chat list hides what the last message said (the web's
    /// `hidePreviews`). Off by default.
    @Published var hidePreviews: Bool = false {
        didSet {
            guard hidePreviews != oldValue, !loadingSettings else { return }
            Task { await saveSetting("hidePreviews", .bool(hidePreviews)) }
        }
    }
    /// Whether photos stay blurred until they are tapped (the web's
    /// `blurPhotos`). Off by default. The model keeps the flag; the view
    /// draws it.
    @Published var blurPhotos: Bool = false {
        didSet {
            guard blurPhotos != oldValue, !loadingSettings else { return }
            Task { await saveSetting("blurPhotos", .bool(blurPhotos)) }
        }
    }
    /// The tab in use above the chat list (the web's `picked`): this
    /// device's own choice, and it is remembered (the kv row `chatTab`).
    @Published var chatTab: ChatTab = .all {
        didSet {
            guard chatTab != oldValue, !loadingSettings else { return }
            Task { await saveSetting("chatTab", .string(chatTab.rawValue)) }
        }
    }
    /// The size of the text in the whole app (the web's `textSize`). It is
    /// this device's own choice, kept outside the database, so it is known
    /// before the window is drawn — and with the lock on, before the unlock.
    /// Whether a received file downloads without a tap (the web's
    /// `autoDownload`): always, only the small ones, or never.
    @Published var autoDownload: AutoDownload = .always
    @Published var textSize: Cha7TextSize = .normal
    /// The timer a chat that begins on this device starts with (the web's
    /// `defaultTtl`): 0 (off), or one of the timers.
    @Published var defaultTimer: Int = 0
    /// How many people a group can have here (the web's `maxGroup`): the
    /// admin's "Max group size", which the server sends in the `hello` frame.
    ///
    /// Until that frame arrives it is the least a group can have (three: the
    /// one who makes it and two contacts), and it is never more than ten.
    @Published var maxGroup: Int = Cha7Protocol.minGroupCreate
    /// Whether my profile photo changed: the screen asks for it again.
    @Published var avatarChanged: Bool = false
    /// While the settings are being read, a change is not a change: the
    /// values that came from the store are not written back to it.
    var loadingSettings = false

    // ---------- the chat window's own state ----------

    /// Whether the window is in selection mode (the web's `selecting`).
    @Published var selecting: Bool = false
    /// The messages picked, by id (the web's `picked`).
    @Published var selected: Set<String> = []
    /// The ids of the batch the "Deleted for you" bar is about; nil when
    /// there is no bar. The bar reads "Deleted for you" for one and
    /// "{n} messages deleted" for more.
    @Published var deletedForYou: [String]?
    /// The rows the bar can bring back (the web's `undoMsgs`): the ones
    /// that were deleted here and can be put back.
    var deletedRows: [Message] = []
    /// The bar's own timer (the web's six seconds).
    var undoTimer: Task<Void, Never>?
    /// The message the open chat has pinned, if any (the web's `pinMsg`).
    @Published var pinnedMessageId: String?
    /// The drafts of the chats, by chat (the web's `draft:<pub>` rows).
    var drafts: [String: String] = [:]

    /// Whether the search is scanning the whole stored history (the web's
    /// `scanning`): the counter shows "…" while it runs.
    @Published var searchScanning: Bool = false
    /// How many hits the whole stored history holds (the counter's total).
    @Published var searchTotal: Int = 0

    // ---------- the calls (see AppModel+Calls.swift) ----------

    /// The subscriptions that keep the calls' changes reaching the views.
    private var callCancellables: Set<AnyCancellable> = []
    /// The subscriptions that keep the P2P chat's changes reaching the views.
    private var p2pCancellables: Set<AnyCancellable> = []

    /// The calls of this device: one at a time.
    ///
    /// It is made when it is first asked for: it needs the account's key and
    /// the way to send a signal, and both are known later.
    lazy var calls: Calls = {
        let calls = Calls(myPub: myPub,
                          signal: { [weak self] peer, payload in
                              await self?.sendSignal(peer, payload)
                          },
                          relays: { [weak self] fresh in
                              AppModel.iceServers(await self?.turnRelays(fresh: fresh) ?? [])
                          },
                          relayOnly: { [weak self] in self?.relayOnly ?? false },
                          relayFull: { [weak self] in self?.relayAllowanceGone ?? false },
                          busy: { false })
        // The screens of a call read the call's own object through the model,
        // so the model has to say that something changed: without this, a call
        // that rings would only show up when something else in the app moved.
        calls.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &callCancellables)
        return calls
    }()

    /// The P2P chat of this device: one at a time (the web's `chats.p2p`).
    ///
    /// It is made when it is first asked for: it needs the account's key and
    /// the way to send a signal, and both are known later.
    lazy var p2p: P2PChat = {
        let chat = P2PChat(myPub: myPub,
                           signal: { [weak self] peer, payload in
                               await self?.sendSignal(peer, payload)
                           },
                           relays: { [weak self] fresh in
                               AppModel.iceServers(await self?.turnRelays(fresh: fresh) ?? [])
                           },
                           relayOnly: { [weak self] in self?.relayOnly ?? false })
        // The screen of the chat reads the chat's own object through the
        // model, so the model has to say that something changed.
        chat.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &p2pCancellables)
        return chat
    }()

    /// The calls of a group: one at a time, like the 1:1 ones.
    lazy var groupCalls: GroupCalls = {
        let calls = GroupCalls(myPub: myPub,
                               signal: { [weak self] peer, payload, push in
                                   await self?.sendGroupSignal(peer, payload, push: push) ?? false
                               },
                               relays: { [weak self] fresh in
                                   AppModel.iceServers(await self?.turnRelays(fresh: fresh) ?? [])
                               },
                               relayOnly: { [weak self] in self?.relayOnly ?? false },
                               members: { [weak self] gid in
                                   self?.groupMembers(gid) ?? []
                               })
        // The same as the call of two people: the screen of a group call is
        // drawn from the model's window, and the model has to say that the
        // call changed.
        calls.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &callCancellables)
        return calls
    }()

    /// "Relay only": every call goes through the relay, so the contact never
    /// sees this machine's IP address (the web's `p2p.relayOnly`).
    @Published var relayOnly: Bool = false {
        didSet {
            guard relayOnly != oldValue, !loadingSettings else { return }
            Task { await saveSetting("relayOnly", .bool(relayOnly)) }
        }
    }
    /// The server's free relay allowance for the month is used up: no video
    /// over a relayed path.
    @Published var relayAllowanceGone: Bool = false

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
    /// The server's own limit for a file (bytes), from the hello frame; the
    /// protocol's cap when no hello has arrived yet.
    private(set) var maxFileBytes: Int = Blob.maxMediaBytes

    // ---------- the lock ----------

    /// The window is locked: the lock screen covers everything, the inbox is
    /// stopped, and nothing is read until the PIN is right.
    ///
    /// It starts locked, before `start()` reads the record: a device without a
    /// lock shows the app no earlier than the record is known, and a device
    /// with one shows the lock screen, not a half-loaded window behind it.
    @Published var locked = true
    /// This device's lock record (the kv "lock" row), or nil when the lock is off.
    @Published private(set) var lockRecord: LockRecord?
    /// The key the rows of this device are sealed with, while the lock is on.
    ///
    /// It lives in the memory of the process and nowhere else: the store
    /// holds it while the database is open, and this is what a store that is
    /// opened later (a new start of the app) is given.
    var sealedDbKey: Data?
    /// What the lock screen shows: the answer the last unlock try got.
    ///
    /// A stale answer is NOT a wrong PIN (the web's `PinResult`): the inbox
    /// no longer takes this copy's unlock token, so the PIN was not even
    /// looked at — the try was counted all the same.
    @Published var lockState: LockScreenState = .pin
    /// What the system says about the finger of this Mac (the lock screen's
    /// button, and the offer to turn it on).
    @Published var lockBiometry: LockBiometryAvailability = .unavailable
    /// Whether the lock's unlock secret is in the Keychain behind the finger.
    @Published var biometricUnlockOn = false
    /// The Keychain item with the lock's unlock secret. The tests put their
    /// own there instead of asking the Mac for a finger.
    var lockVault: any LockSecretVault = LockBiometricVault()
    /// The old-media choice, in days (0: never), persisted in the kv "autoClean".
    @Published var autoCleanDays = 0
    /// When the window went to the background, and the timer that locks it after
    /// the record's own limit.
    private var hiddenAt: TimeInterval?
    private var autoLockTimer: Timer?
    /// The clock of the sweep of the disappearing messages (every minute).
    var sweepTimer: Timer?

    /// The chat list, the requests, the badge and the open chat: one read of
    /// each, and one refresh when something arrived.
    func reload() {
        guard let store else { return }
        // The open chat is read FIRST, and the lists are read after it: the
        // unread count a row shows and the count that goes on the Dock come
        // from the same rows that marking seen rewrites, so reading them first
        // paints a list that is one reload behind — the chat stays at "2" on
        // screen while its messages are already read.
        readOpenChat()
        // The chats marked as unread: the dot in the list, and what the
        // tabs look at (the web's `marked`).
        reloadMarkedUnread()
        // A group that waits for my answer (someone added me, or added me
        // back) is in the requests, not in the chats: the web's `sorted` and
        // `requests` (chats.svelte.ts:430).
        let list = (try? store.chatList()) ?? []
        chats = list.filter { $0.group?.invite == nil }
        // The order the app shows: pinned first, my notes first among the
        // pinned, then by what arrived last (the web's `sorted`).
        chats.sort { chatListOrder($0, $1, myPub) }
        var waiting = (try? store.requestList()) ?? []
        waiting += list.filter { $0.group?.invite != nil }
        waiting.sort { ($0.group?.invite?.at ?? $0.lastTs) > ($1.group?.invite?.at ?? $1.lastTs) }
        requests = waiting
        badge = (try? store.unreadTotal()) ?? 0
        // The badge on the Dock icon: the same count, where macOS shows it.
        NSApp.dockTile.badgeLabel = badge > 0 ? String(badge) : nil
        loadMessages()
        // The pinned message of the open chat: the bar under the header reads
        // it, and it changes when a pin arrives or is taken away.
        if let peer = openPeer, let id = store.pinnedMessageId(peer: peer) {
            pinnedMessageId = id
        } else {
            pinnedMessageId = nil
        }
    }

    /// The hello frame: the server's own limit for a file, and the cap of the
    /// protocol when it is bigger (the web's `onHello`).
    private func applyHello(_ frame: ServerFrame) {
        guard case .hello(let hello) = frame else { return }
        if let maxFile = hello.maxFile, maxFile > 0 {
            maxFileBytes = min(maxFile, Blob.maxMediaBytes)
        }
        // The admin's "Max group size": how many people a group can have
        // here. The web keeps it in `chats.maxGroup` (chats.svelte.ts:631)
        // and reads it from the same frame.
        if let g = hello.maxGroup, g >= Cha7Protocol.minGroupCreate {
            maxGroup = min(Cha7Protocol.maxGroupMembers, g)
        }
    }

    /// The open chat is read, in the order the web client's `readAll` does it
    /// (`chats.svelte.ts:929`): the counter and my other devices first, then —
    /// only in a chat that is accepted — the rows and the sender's receipt.
    private func readOpenChat() {
        guard let store, let peer = openPeer else { return }
        // Nobody is looking: the app is behind another one. The web client has
        // the same guard (`document.hidden`), and it is not a detail — a
        // message that is marked read while I am in Mail is a message that
        // never gets to show its unread count, and the other side sees a
        // receipt for a chat nobody read. Coming back to the front calls this
        // again, and that is when it becomes read.
        guard !inBackground else { return }
        guard let contact = try? store.contact(pub: peer) else { return }
        // Where the unread starts, taken BEFORE anything is marked read: the web
        // client does the same (`chats.svelte.ts:1500` picks the id out of the
        // rows it has loaded, `readAll` clears them afterwards), and it is what
        // lets the line be drawn in a chat whose rows are already read by the
        // time the bubbles are — the normal case here, because one opening is
        // one pass: the rows are marked in the same breath they are listed.
        //
        // One line per opening, and it belongs to the chat that was opened:
        // `unreadPeer` is what tells a new opening from the next message of the
        // chat already on screen, whose line must not jump.
        let pending = (try? store.unreadIds(peer: peer)) ?? []
        if unreadPeer != peer {
            unreadPeer = peer
            unreadFrom = pending.first
        }
        if contact.unread > 0 || store.isMarkedUnread(peer: peer) {
            // This device read the chat: the other devices of this account are
            // told, so their badge goes as well. The dot of a chat marked as
            // unread goes with it (the web's `readAll`).
            if store.isMarkedUnread(peer: peer) {
                try? store.setChatState(peer, [("marked", .bool(false))])
            }
            Task { await sendReadSync(peer) }
        }
        // A chat that is not answered yet is not "read": its messages wait for
        // the answer, which is what Accept is for. The web client returns here
        // too, and it is the reason a request keeps its badge while it is open.
        guard contact.status == .accepted else { return }
        guard !pending.isEmpty else { return }
        // A group: each receipt goes to whoever wrote the message, and it
        // names the group (the web's `readAll`).
        if let group = contact.group {
            // Out of the group (or waiting for my answer): nobody is told.
            guard group.out == nil else { return }
            // Read receipts off: the other side already has "delivered", and
            // the web sends nothing more (receipts.ts's `readOn`).
            guard readOn(group: true) else { return }
            // The rows and who wrote them, taken BEFORE they are marked seen.
            let rows = (try? store.unreadRows(peer: peer)) ?? []
            let ids = (try? store.markRead(peer: peer)) ?? []
            guard !ids.isEmpty else { return }
            var byAuthor: [String: [String]] = [:]
            for row in rows {
                guard let author = row.sender, !author.isEmpty else { continue }
                byAuthor[author, default: []].append(row.id)
            }
            for (author, mine) in byAuthor {
                noteReceipt(peer: author, kind: .read, ids: mine, group: peer)
            }
            return
        }
        let ids = (try? store.markRead(peer: peer)) ?? []
        guard !ids.isEmpty else { return }
        // Read receipts off: the other side already has "delivered", and the
        // web sends nothing more (receipts.ts's `readOn`).
        guard readReceipts else { return }
        // The receipt waits for its moment and rides along with the next
        // message to that person (the web's `noteReceipt`).
        noteReceipt(peer: peer, kind: .read, ids: ids)
    }

    /// The chat is read on THIS device: my own inbox is told, which is the web
    /// client's `syncOut({ t: 'sync', op: 'read', peer })`. A sync always goes
    /// to myself — the other devices read it out of my inbox.
    private func sendReadSync(_ peer: String) async {
        guard let driver, !myPub.isEmpty else { return }
        let payload = Payload.sync(.read(peer: peer))
        let id = Base64URL.encode(cha7RandomBytes(16))
        _ = await driver.send(to: myPub, id: id, ts: Date().millisSinceEpoch, payload: payload)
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
        // The network's own watcher, first of all: the lock screen has to
        // say whether the PIN can be checked at all, and the socket is
        // stopped while the app is locked (the system's path monitor is not).
        connectivity.onChange = { [weak self] reachable in
            self?.networkReachable = reachable
        }
        connectivity.start()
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
        // A link from the command line: the same flow the first screen does,
        // for a machine with no screen.
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--link=") }) {
            let pasted = String(arg.dropFirst("--link=".count))
            let code = CommandLine.arguments.first(where: { $0.hasPrefix("--code=") })
                .map { String($0.dropFirst("--code=".count)) } ?? ""
            do {
                let path = Store.defaultPath() ?? ":memory:"
                let store = try Store(path: path)
                self.store = store
                self.net = Net(origin: URL(string: AppModel.defaultOrigin)!)
                let failure = await linkFromCommandLine(pasted: pasted, code: code)
                print(failure ?? "linked")
                exit(failure == nil ? 0 : 1)
            } catch {
                print("Could not open the app's database: \(error)")
                exit(1)
            }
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
            // The key the rows are sealed with, when the lock is on: a store
            // that is opened while the app is unlocked has to know it.
            if let dk = sealedDbKey { store.setDbKey(dk) }
            // The app's lock first: a device that has a record opens into the
            // lock screen, with nothing running behind it. The record is the
            // one kv row that stays in the clear, so it can be read while the
            // rest of the database is sealed (the web client reloads into the
            // lock screen for the same reason).
            let lockAtStart = await Self.loadLockRecord(store)
            lockRecord = lockAtStart
            if lockAtStart != nil {
                locked = true
                statusText = "Locked"
                NSLog("cha7: locked at start")
                return
            }
            // The timer a new chat starts with, and the clock that deletes the
            // messages whose hour has come.
            loadDefaultTimer()
            startExpirySweep()
            sweepExpired()
            let (identity, name): (Identity, String)
            do {
                (identity, name) = try await Self.loadIdentity(store)
            } catch is FingerprintNeeded {
                // The finger was not put on: the seed is still there, and the
                // screen asks for it again. The account is NOT lost.
                needsFingerprint = true
                statusText = "Waiting for the fingerprint"
                return
            } catch is SeedLost {
                // The key is gone: this device cannot talk to its account, and
                // it does NOT become a new one (that would be a different
                // account, and the old one's messages would stay unreadable).
                needsWelcome = true
                welcomeNote = "This device's key can no longer be read. Link this device again, or restore it from a backup file."
                statusText = "This device's key is gone"
                return
            }
            self.identity = identity
            myPub = identity.publicKeyB64
            myName = name
            // The chat with myself exists as soon as the account does (the
            // web's `ensureNotes`): it is pinned, so it is the first among the
            // pinned chats.
            ensureNotes()
            try await continueAfterIdentity(store, identity: identity, name: name)
        } catch {
            errorText = "Could not open the app's database: \(error)"
            statusText = "Not running"
        }
    }

    /// What this device does once its account is open.
    ///
    /// The account is the seed; everything else is the app's own life: the
    /// settings, the lock, the inbox. It is apart from `start` because the
    /// finger can be asked for again: the account is opened by the person,
    /// and the rest follows.
    private func continueAfterIdentity(_ store: Store, identity: Identity, name: String) async throws {
        await loadOnceHint()
        // This device's own settings (the web's kv rows).
        await loadSettings()
        // And the text size: this one is outside the database, so it is
        // known before the window is drawn.
        loadTextSize()
        // And the auto-download rule, which is this device's own too.
        loadAutoDownload()
        // And the clock's correction, remembered from last time: a device
        // whose clock was wrong signs right from the first request.
        await restoreClockCorrection()
        await restoreHolds()
        // The app's lock first: a device that has a record opens into the
        // lock screen, with nothing running behind it — the socket is
        // created only after the PIN is right (the web client reloads into
        // the lock screen for the same reason). Until this check the
        // window shows the lock screen, because `locked` starts true.
        let record = await Self.loadLockRecord(store)
        lockRecord = record
        autoCleanDays = await Self.loadAutoCleanDays(store)
        if record != nil {
            locked = true
            statusText = "Locked"
            NSLog("cha7: locked at start")
            return
        }
        locked = false
        // The membership certificate: the API calls carry it, and the
        // server refuses the ones without it (403). It comes with the
        // account — from the join, or from the bundle of another device's
        // link — and it is per account, not per device.
        //
        // An account that was never joined has no certificate: it is not a
        // member of the server's registry, and the app has to ask for one
        // (an invitation) or for the account of another device (a link).
        let identityRow = await store.get("identity")
        let cert = identityRow?["cert"]?.stringValue ?? ""
        needsWelcome = cert.isEmpty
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
        // This device's own id: it names this device in the list of the
        // account's devices, and it is what the names travel with.
        self.deviceId = deviceId
        // The network and the files: both are the app's own, and both are
        // here from the first run.
        let net = Net(origin: URL(string: origin) ?? URL(string: AppModel.defaultOrigin)!)
        self.net = net
        self.mediaStore = try? MediaStore(folder: try MediaStore.defaultFolder())
        // The files of the media are sealed with the same key as the rows:
        // the key is in the model already when the app opens into an
        // unlocked state, and the files that are still plain are sealed now.
        if let dk = sealedDbKey {
            mediaStore?.setDbKey(dk)
            try? mediaStore?.recryptAll(to: .sealed)
        }

        let ring = KeyRing(me: identity, store: store)
        await ring.load()
        // Rotating keys that did not come from a backup or a link: every
        // backup file made before cannot bring them back, so the row
        // forgets that a backup was made (the web's `keys.onNew`). An
        // automatic backup is then due.
        await ring.setOnNew { [weak self, weak store] in
            Task {
                // A passkey backup's data holds the old chain: it is uploaded
                // again at the next chance (the web's `passkeyStale`).
                await self?.passkeyStale()
                guard let store else { return }
                guard let row = await store.get("identity"), var pairs = row.object else { return }
                guard pairs.contains(where: { $0.key == "backedUpAt" }) else { return }
                pairs.removeAll { $0.key == "backedUpAt" }
                await store.set("identity", .object(pairs))
            }
        }
        self.ring = ring

        let socket = InboxSocket(me: identity, origin: origin, deviceId: deviceId)
        let driver = InboxDriver(socket: socket)
        // The certificate the API calls carry, and the network they go
        // over.
        await driver.setCert(cert)
        await driver.setNet(net)
        await driver.setKeyRing(ring)
        await driver.setIncomingStore(store)
        // The app is in front and nothing is open yet: the first messages
        // are unread, and the pop-ups wait for the app to be in the
        // background.
        await driver.setBatchInputs(active: nil, hidden: false, autoOk: { _ in true })
        await driver.setOnStored { [weak self] in
            Task { @MainActor in
                self?.reload()
                // A name of a device of the account may have come with it.
                await self?.refreshDeviceNames()
            }
        }
        await driver.setOnEffects { [weak self] effects in
            Task { @MainActor in self?.apply(effects) }
        }
        await driver.setOnStatus { [weak self] status in
            Task { @MainActor in self?.show(status) }
        }
        await driver.setOnHello { [weak self] frame in
            Task { @MainActor in self?.applyHello(frame) }
        }
        self.driver = driver
        reload()
        // The names of the devices: this device's own name, and the ones
        // that came from the other devices of the account.
        await loadDeviceNames()
        // The "not now" of the idle-device question.
        await loadIdleSnooze()
        // The receipts that were waiting when the app was closed: what
        // was due meanwhile goes at once, and the rest waits where it was
        // (the web's `restorePending`).
        await restorePendingReceipts()
        // The sweep: a view-once message nobody opened in fourteen days
        // expires. The web does it at most once a day; here it is one
        // query, and it runs at the start and then once a day (and again
        // when the app comes back to the front).
        await sweepOnce()
        Task { await self.sweepOnceEveryDay() }
        // The old-media clean-up runs at the start (the web does it the
        // same), for the persisted choice only.
        if autoCleanDays > 0 {
            Task { await self.cleanOldMedia(days: autoCleanDays) }
        }
        // The server's time, before anything is signed with it: a device
        // whose clock is off would be refused by everything it sends, and
        // the connect is the first thing signed (the web's syncClock).
        await net.syncClock()
        // The inbox runs for as long as the app does.
        Task { await driver.run() }
        // The rows that were already waiting when this run started get
        // another try — whether a chat is open or not: the web's queue is
        // global, and a message that waited overnight does not wait for
        // the person to open a chat.
        Task { await self.resumeOutbox() }
        // And the group states that did not go out: they are in the kv
        // table, and they go out now.
        Task { await self.flushGroupPayloads() }
        // The lock's deferred deletes: a `del` that failed offline is
        // retried on the next start (the web's dropOldLocks).
        Task { await self.retryLockDrops() }
        // The passkey backup's data, if there is one, goes up when it is due
        // (the web's `pkTick`: at most one upload a day, and only when
        // something in it changed).
        Task { await self.refreshPasskeyBackup() }
    }

    /// What the connection is doing.
    private func show(_ status: SocketStatus) {
        online = status == .online
        statusWord = webWord(for: status)
        // The connection's story, in the system log: what a Mac app is for,
        // and the only way to know what it is doing when there is no window
        // in front.
        NSLog("cha7: inbox %@", statusText(for: status))
        switch status {
        case .online:
            statusText = "Connected"
            // The line is up: the group states that did not go out go now.
            Task { await self.flushGroupPayloads() }
        case .connecting: statusText = "Connecting…"
        case .offline: statusText = "Disconnected"
        case .removed: statusText = "This account was removed on the server"
        case .forgotten: statusText = "Another device of this account forgot this one"
        case .unproven: statusText = "The server says this device was forgotten, without proof"
        }
        // A device that another device of the account forgot, with the
        // statement signed by this account's own key: this device wipes
        // itself (the web's `wipeForgotten`). The server's word alone is not
        // enough, and that case is `unproven`: nothing is deleted, the
        // connection is over all the same.
        if status == .forgotten {
            // The server has already forgotten this device (and proved it),
            // so the wipe is local only.
            Task { await forgetThisDevice(tellServer: false) }
        }
        // Something shared into cha7 from another app waits for a chat to be
        // picked (the web's `takeShared`). Nothing of it is sent before the
        // person picks the chat and taps Send there.
        takeShareIfAny()
    }

    /// The web's status word for a socket state (`chats.status`).
    private func webWord(for status: SocketStatus) -> String {
        switch status {
        case .online: return "online"
        case .connecting: return "connecting"
        case .offline: return "offline"
        case .removed: return "removed"
        case .forgotten: return "forgotten"
        case .unproven: return "unproven"
        }
    }

    /// What the status says, as a word.
    private func statusText(for status: SocketStatus) -> String {
        switch status {
        case .online: return "connected"
        case .connecting: return "connecting"
        case .offline: return "disconnected"
        case .removed: return "removed"
        case .forgotten: return "forgotten"
        case .unproven: return "forgotten (unproven)"
        }
    }

    /// What the planner decided outside the database.
    ///
    /// The receipts are the driver's job (it has the socket and the keys); the
    /// pop-ups are the app's, and the files are not here yet.
    private func apply(_ effects: [BatchEffect]) {
        for effect in effects {
            switch effect {
            case .receipt(let peer, let kind, let id, let g):
                // The other side's message arrived, or was read: the receipt
                // waits for its moment (three seconds, a minute in a group)
                // and rides along with the next message to that person (the
                // web's `noteReceipt`).
                noteReceipt(peer: peer, kind: kind == .read ? .read : .delivered,
                            ids: [id], group: g)
            case .notify(let title, let body, let pub):
                // The chat the notice is about travels with it, so a tap on
                // the notice opens that chat (the web's `onOpen`).
                notify(title: title, body: body, peer: pub)
            case .fetch(let message):
                // The file of a message: it comes down, it is opened, and it
                // is written to the disk.
                Task { await fetchMedia(message) }
            case .deleteFile(let id):
                // A deleted message's file goes with it.
                mediaStore?.remove(id)
            case .members(let pubs):
                Task { await tellMembers(pubs) }
            case .groupTimer(let gid, let who):
                Task { await tellGroupTimer(gid: gid, who: who) }
            case .p2p(let from, let payload, let age, let late):
                // A call (or the end of one) came in: the calls' own rules
                // decide what it means (the web's `calls.onSignal`).
                calls.onSignal(from: from, payload: payload, age: age, late: late)
                // And a P2P chat: the offer, the answer, or the end of it
                // (the web's `p2p.onSignal`).
                p2p.onSignal(from: from, payload: payload, age: age, late: late)
            case .groupCall(let from, let group, let payload, let age, let late):
                // The signalling of a call in a group (the web's
                // `groupcall.onSignal`).
                groupCalls.onSignal(from: from, group: group, payload: payload, age: age, late: late)
            case .share(let peer, let id):
                // Another device of mine wants this message's file: my copy
                // goes up to my own inbox again (the same key, the same
                // pieces) and it is told it is there (the web's `shareFile`).
                Task { await shareFile(peer: peer, id: id) }
            case .frame, .syncContact:
                break
            }
        }
    }

    /// The chat is open now.
    ///
    /// What was not looked at becomes looked at, and the other side is told:
    /// the `read` receipt is what the web client sends when a chat is opened
    /// (`chats.svelte.ts`'s `noteReceipt`), and it carries the ids of the
    /// messages that were read.
    func openChat(_ peer: String) async {
        openPeer = peer
        // The draft of this chat (the web reads its row when the chat
        // opens), so switching chats does not lose what was being written.
        await loadDraft(for: peer)
        // `reload` is the whole job: it reads the chat (rows, counter, receipt —
        // and the line that says where the unread began) and then reads the
        // lists with the new numbers, so a chat that was just read is not also
        // drawn with a badge.
        reload()
    }

    // ---------- sending ----------

    /// A message to the open chat.
    ///
    /// The row goes in first, as "sending": the web client's outbox does the
    /// same, so the bubble is there before the server has heard of it, and a
    /// message that could not go out says so.
    func send(_ text: String) async {
        guard let peer = openPeer, let store else { return }
        // A todo list (my notes): every line typed becomes a task, and the
        // switch is off again after this message (the web's `todoText`).
        let typed = draft.todoArmed ? todoDraft(text) : text
        draft.todoArmed = false
        // The links lose their trackers and their AMP wrappers before the
        // text is sealed (the web client's `send` does `cleanLinks` first), so
        // the text that travels is the same one the web client sends.
        let body = LinkClean.cleanLinks(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !body.isEmpty else { return }
        // View once: the toggle is for the NEXT message only, and then it is
        // off again.
        let once = draft.onceArmed
        draft.onceArmed = false
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = Date().millisSinceEpoch
        // A chat with a disappearing-messages timer: the message goes out
        // under it, so the other side knows when to delete it (the web sends
        // the timer with every message of a chat that has one).
        let ttl = timer(of: peer)
        // A group: the members the words name with @ travel with the message,
        // so the other side knows it is for them (the web's `mentionsIn`).
        let named = mentions(in: body, of: peer)
        let payload = Payload.text(.init(text: body, name: myName,
                                          mentions: named.isEmpty ? nil : named,
                                          once: once ? true : nil,
                                          ttl: ttl > 0 ? ttl : nil))
        // And this device deletes it at the same hour (the web's `exp`).
        let exp = ttl > 0 ? Cha7Expire.expiry(sent: ts, ttl: ttl, now: DeviceClock.now()) : nil
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: "text", kind: .text, text: body,
                          once: once ? OnceInfo(st: .out, k: .text) : nil,
                          ttl: ttl > 0 ? ttl : nil, exp: exp)
        _ = try? store.save(row)
        loadMessages()
        // My notes: the note never goes to the server. It is done at once, and
        // my other devices get the sync copy (the web's `enqueue` in the
        // notes: the row is stored with the status "sent" and nothing is
        // queued for anybody).
        if isNotes(peer) {
            row.status = .sent
            _ = try? store.save(row)
            loadMessages()
            await syncOutgoing(row: row, text: body, al: nil)
            refreshLast(peer)
            return
        }
        // A message of mine in a group goes out once per member: the same
        // envelope, sealed for each one.
        if let group = groupInfo(of: peer) {
            await deliverToGroup(row, payload: payload, group: group)
            return
        }
        // The receipts waiting for this person ride along with the message:
        // one request for both (the web's `queueReceipts`).
        let error = await sendWithReceipts(to: peer, id: id, ts: ts, payload: payload)
        // Two answers, and `SendError.retry` is what tells them apart: a
        // failure that can go away (no network, a 5xx, an inbox that is full,
        // a key that is too old) leaves the row QUEUED — the ladder tries it
        // again — and one that cannot (over 10 KB, not a contact key) leaves
        // it failed, with the reason in `errorText`, waiting for a tap.
        row.status = error == nil ? .sent : (error?.retry == true ? .sending : .failed)
        _ = try? store.save(row)
        loadMessages()
        if let error {
            errorText = error.message
            NSLog("cha7: send failed (%d, retry %@): %@", error.status,
                  error.retry ? "yes" : "no", error.message)
            // The queue takes it from here.
            if error.retry { armOutboxRetry() }
        } else {
            // The message left: this device drops its own copy of the content.
            dropOnceContent(peer: peer, id: id)
            // My other devices learn the outbound message from the sync copy.
            await syncOutgoing(row: row, text: body, al: nil)
        }
    }

    /// The app with a database of its own: the render mode, and anything else
    /// that needs a window-less app.
    func use(_ store: Store) { self.store = store }

    /// The window, with something in it: the throwaway database of the sample
    /// data, the first chat open, and then the picture.
    private func drawItself() async {
        // The picture is not the user: its seed is kept in memory, so the
        // Keychain of this Mac is left exactly as it was.
        Self.seeds = MemorySeeds()
        guard let store = try? Store(path: ":memory:") else { return }
        // The picture always opens unlocked: the throwaway database has no
        // lock record, and a locked window says nothing about the app.
        locked = false
        Sample.populate(store)
        // The account of the picture: a device with a key and a name, so the
        // settings screen has what it exists to show. The seed is fixed, because
        // a picture whose key changes between runs cannot be compared with the
        // last one.
        await store.set("identity", .object([
            ("v", .number(1)),
            ("seed", .string(Base64URL.encode(Data((0 ..< 32).map { UInt8($0) })))),
            ("name", .string("Sam Ruiz")),
            ("cert", .string("")),
            ("admin", .bool(false)),
            ("created", .number(Date().millisSinceEpoch - 40 * 24 * 3600 * 1000)),
            ("backedUpAt", .null),
        ]))
        if let (identity, name) = try? await Self.loadIdentity(store) {
            self.identity = identity
            myPub = identity.publicKeyB64
            myName = name
        }
        use(store)
        // The picture is of a device with the read receipts on, and the group's
        // own switch on too: the ticks of a group's message say how many read
        // it, and that is only drawn with the switch on.
        readReceipts = true
        groupReadReceipts = true
        // A group chat, so the picture shows what a group looks like: the
        // name of the sender over its bubble and the line the chat says
        // about itself.
        Sample.populateGroup(store, me: myPub)
        // And one that waits for my answer: the invitation bar over an empty log.
        Sample.populateInvite(store, me: myPub)
        // A media folder of its own, with the sample's photo written into it:
        // the picture then shows the file, which is what the media stage is for.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cha7-sample-media", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        mediaStore = try? MediaStore(folder: folder)
        if let bytes = Sample.sunset(), let mediaStore {
            try? mediaStore.store(bytes, for: Sample.photoBlobId)
            if var row = try? store.message(peer: Sample.peerAKey, id: "m3"), var meta = row.media {
                meta.have = true
                row.media = meta
                _ = try? store.save(row)
            }
        }
        // The lists are read here; the chat is opened by the window, which is
        // the path a click takes (`ChatView.onAppear` → `openChat`). Reading it
        // before the window exists would hide the line that says where the
        // unread began, and the picture would show a chat that was never unread.
        reload()
        openPeer = Sample.peerAKey
        guard let at = CommandLine.arguments.first(where: { $0.hasPrefix("--snapshot=") }) else { return }
        let dir = String(at.dropFirst("--snapshot=".count))
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // The picture is of the app IN FRONT: started from a terminal, cha7 is
        // not the active app, and an app that is not in front keeps its messages
        // unread (the web's `document.hidden`) — which would hide the very
        // things the picture is meant to show.
        NSApp.activate(ignoringOtherApps: true)
        setBackground(false)
        // The picture can be asked for one appearance or the other, because
        // every colour in this app is a named one that changes with it — a
        // bubble that reads in the dark is not proven until it reads in the
        // light too.
        if let want = CommandLine.arguments.first(where: { $0.hasPrefix("--appearance=") }) {
            let name = String(want.dropFirst("--appearance=".count))
            NSApp.appearance = NSAppearance(named: name == "light" ? .aqua : .darkAqua)
        }
        // A window of a workable size: the picture is looked at for its
        // content, and a chat with a photo in it does not fit in the default.
        let main = NSApp.keyWindow ?? NSApp.windows.first
        main?.setContentSize(NSSize(width: 1000, height: 1000))
        main?.center()
        // Let the window settle: the first draw is not the picture a user
        // would see.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let ok = Snapshot.window(to: dir + "/window.png")
        // The same chat in a narrow window and in a wide one: the bubbles have
        // to hold at any size (the web caps a row at 85% of the log and 620 px,
        // and a message of one emoji has no bubble at all).
        main?.setContentSize(NSSize(width: 560, height: 900))
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okNarrow = Snapshot.window(to: dir + "/narrow.png")
        main?.setContentSize(NSSize(width: 1400, height: 900))
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okWide = Snapshot.window(to: dir + "/wide.png")
        main?.setContentSize(NSSize(width: 1000, height: 1000))
        try? await Task.sleep(nanoseconds: 500_000_000)
        // The list in its "Groups" tab: only the groups are in it, and the
        // tab is this device's own choice (the web's `chatTab`).
        chatTab = .groups
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okGroupsTab = Snapshot.window(to: dir + "/groups-tab.png")
        chatTab = .all
        try? await Task.sleep(nanoseconds: 400_000_000)
        // The group chat: the sender's name over its bubble, with that
        // member's colour, and the line the chat says about itself. The same
        // chat in a narrow window, because the bubbles have to hold there too.
        openPeer = Sample.groupId
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okGroup = Snapshot.window(to: dir + "/group.png")
        // And the window with its title bar, so the group's own header is in
        // the picture: its name and its sub-line (the number of members).
        let okGroupHeader = Snapshot.wholeWindow(to: dir + "/group-header.png")
        main?.setContentSize(NSSize(width: 560, height: 900))
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okGroupNarrow = Snapshot.window(to: dir + "/group-narrow.png")
        // El menu de mi mensaje del grupo: las lineas que dicen cuantos lo leyeron
        // y cada miembro con su hora. Es un panel de su propio, asi que su
        // picture es la prueba de que esas lineas se dibujan.
        var okGroupMenu = false
        menuFor = Sample.groupId + "/g3"
        try? await Task.sleep(nanoseconds: 900_000_000)
        okGroupMenu = Snapshot.popover(to: dir + "/group-menu.png")
        menuFor = nil
        try? await Task.sleep(nanoseconds: 400_000_000)
        main?.setContentSize(NSSize(width: 1000, height: 1000))
        // And the group's own page: its members, and what its owner can do
        // with them.
        AppModel.groupPanelState.target = GroupPanelTarget(gid: Sample.groupId)
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okGroupPanel = Snapshot.sheet(to: dir + "/group-panel.png")
        AppModel.groupPanelState.target = nil
        // The invitation: a group that waits for my answer. Nobody is told
        // until I say yes, so the log is empty and the bar with Join and
        // Ignore is all there is.
        openPeer = Sample.inviteGroupId
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okInvite = Snapshot.window(to: dir + "/invite.png")
        // Y en una ventana estrecha: la barra tiene que caber ahi tambien.
        main?.setContentSize(NSSize(width: 560, height: 900))
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okInviteNarrow = Snapshot.window(to: dir + "/invite-narrow.png")
        main?.setContentSize(NSSize(width: 1000, height: 1000))
        openPeer = Sample.peerAKey
        try? await Task.sleep(nanoseconds: 500_000_000)
        // The composer with a file ready to go: the pending panel REPLACES the
        // field, so it is a screen of its own and it gets its own picture.
        if let bytes = Sample.sunset() {
            let file = folder.appendingPathComponent("sample-photo.png")
            try? bytes.write(to: file)
            if let prepared = try? await prepareMedia(from: file) {
                PendingAttachment.shared.media = prepared
                PendingAttachment.shared.caption = "el atardecer"
            }
        }
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okPending = Snapshot.window(to: dir + "/pending.png")
        PendingAttachment.shared.clear()
        // And the first screen: the one a device shows when it has no
        // account of its own yet.
        needsWelcome = true
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okWelcome = Snapshot.window(to: dir + "/welcome.png")
        needsWelcome = false
        // The account's own screen, where the server address lives — the one
        // setting the web client cannot have. It is a sheet, and this is the
        // same flag the gear and ⌘, move.
        AppModel.settingsState.shown = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okSettings = Snapshot.sheet(to: dir + "/settings.png")
        // The privacy card, with the switch of the group's read receipts: it
        // is the card that says when a message is "read".
        let okPrivacy = Snapshot.sheetScrolled(by: 800, to: dir + "/settings-privacy.png")
        // And back to the top, so the pictures below are the ones they were.
        _ = Snapshot.sheetScrolled(by: -2000, to: dir + "/settings.png")
        // The admin's usage card, with the numbers a real answer would carry:
        // it is a screen of its own, and the picture is the only proof that
        // the card draws.
        AppModel.usageState.today = Sample.usage()
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okUsage = Snapshot.sheetScrolled(by: 2_150, to: dir + "/usage.png")
        // And the rest of that sheet, scrolled: the settings screen is taller
        // than any window.
        let okSettingsBottom = Snapshot.sheetScrolled(by: 900, to: dir + "/settings-bottom.png")
        // The backup card, where the automatic backup lives: the picture is
        // the only proof that these rows draw.
        let okSettingsBackup = Snapshot.sheetScrolled(by: -2000, to: dir + "/settings-backup.png")
        // The invite card, with the link it made: the picture is the proof
        // that the card draws.
        InviteState.shared.link = InviteLink(
            link: "https://cha7.pages.dev/#invite=abcdefghijklmnopqrst&c=" + myPub + ".QW5h",
            exp: Date().millisSinceEpoch + 6 * 86_400_000)
        AppModel.settingsState.scrollTo = "invite"
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okSettingsInvite = Snapshot.sheet(to: dir + "/settings-invite.png")
        // And the admin's panel: the settings of the server, the members and
        // the invites nobody has used. It is a sheet of its own, and the
        // picture is the only proof that it draws.
        AdminState.shared.config = ServerConfig()
        AdminState.shared.defaults = ServerConfig.defaultConfig
        AdminState.shared.members = [
            MemberRow(pub: myPub, joined: Int(Date().millisSinceEpoch - 40 * 86_400_000),
                      admin: true, invitedBy: nil),
            MemberRow(pub: Sample.peerAKey, joined: Int(Date().millisSinceEpoch - 21 * 86_400_000),
                      admin: false, invitedBy: myPub),
            MemberRow(pub: Sample.peerBKey, joined: Int(Date().millisSinceEpoch - 3 * 86_400_000),
                      admin: false, invitedBy: Sample.peerAKey),
        ]
        AdminState.shared.invites = [
            InviteRow(id: String(repeating: "i", count: 43),
                      created: Int(Date().millisSinceEpoch - 86_400_000),
                      exp: Int(Date().millisSinceEpoch + 6 * 86_400_000),
                      by: Sample.peerAKey),
        ]
        AdminState.shared.shown = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okAdmin = Snapshot.nestedSheet(to: dir + "/admin.png")
        // And the members, further down the same screen.
        let okAdminMembers = Snapshot.nestedSheetScrolled(by: 2_400, to: dir + "/admin-members.png")
        AdminState.shared.shown = false
        InviteState.shared.link = nil
        // The devices of the account: the list with the name of each one, the
        // one that is connected right now, and the question about a device
        // that has been away for days. The picture is the proof that the
        // screen draws all of it.
        let deviceHere = String(repeating: "a", count: 22)
        let devicePhone = String(repeating: "b", count: 22)
        let deviceOld = String(repeating: "c", count: 22)
        let nowMs = Date().millisSinceEpoch
        cha7Devices.set([
            Hello.Device(id: deviceHere, added: Int(nowMs - 40 * 86_400_000), seen: Int(nowMs), push: true, on: true),
            Hello.Device(id: devicePhone, added: Int(nowMs - 20 * 86_400_000), seen: Int(nowMs - 86_400_000), push: false, on: false),
            Hello.Device(id: deviceOld, added: Int(nowMs - 60 * 86_400_000), seen: Int(nowMs - 4 * 86_400_000), push: false, on: false),
        ], thisDevice: deviceHere, forgetDays: 30)
        cha7Devices.setNames([
            deviceHere: DeviceNameEntry(auto: "cha7 for Mac", autoAt: nowMs),
            devicePhone: DeviceNameEntry(auto: "Safari on iPhone", autoAt: nowMs),
            deviceOld: DeviceNameEntry(auto: "Chrome on Windows", autoAt: nowMs, name: "Work laptop", at: nowMs),
        ])
        // With the rename of one of them open, so the picture shows the
        // field, Save and Cancel.
        DevicesState.shared.snapshotRename = deviceOld
        DevicesState.shared.shown = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okDevices = Snapshot.nestedSheet(to: dir + "/devices.png")
        DevicesState.shared.snapshotRename = nil
        DevicesState.shared.shown = false
        // The search over the chat (the web's Ctrl/Cmd+F): its own picture,
        // because it is a screen of its own.
        AppModel.settingsState.shown = false
        // The screen that makes a group: a sheet of its own, and the picture
        // is the proof that the screen draws.
        AppModel.newGroupState.shown = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okNewGroup = Snapshot.sheet(to: dir + "/newgroup.png")
        AppModel.newGroupState.shown = false
        chatSearchVisible = true
        chatSearchText = "hola"
        searchFor("hola")
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okSearch = Snapshot.window(to: dir + "/search.png")
        closeSearch()
        // What a double click on a bubble looks like: the reply bar over the
        // field, with the caret in it.
        if let some = messages.first(where: { !$0.out && $0.kind == .text }) {
            beginReply(some)
        }
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okReply = Snapshot.window(to: dir + "/reply.png")
        draft.clear()
        // The forward picker: which chats a copy goes to. It is a sheet of its
        // own, so it is a window of its own, and the picture is the proof
        // that the panel draws: the ticks, the "this chat" mark and the
        // button that says how many are ticked.
        if let some = messages.first(where: { !$0.out && $0.kind == .text }) {
            ForwardPicker.shared.begin([some])
        }
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okForward = Snapshot.sheet(to: dir + "/forward.png")
        ForwardPicker.shared.close()
        // The safety number's screen: the sixty digits and the code that
        // carries them. It is a sheet of its own, and the picture is the only
        // proof that the screen draws.
        AppModel.safetyState.peer = Sample.peerAKey
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okSafety = Snapshot.sheet(to: dir + "/safety.png")
        AppModel.safetyState.peer = nil
        // And the window with its title bar: the header's own block, with the
        // tick next to the name.
        try? await Task.sleep(nanoseconds: 500_000_000)
        let okHeader = Snapshot.wholeWindow(to: dir + "/header.png")
        // The call of two people: first the one that comes in (with Accept and
        // Decline), then the call itself, with its timer.
        calls.call = CallInfo(peer: Sample.peerAKey, sid: "snapshot", out: false,
                              state: .ringing, since: 0, muted: false)
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okCallRinging = Snapshot.window(to: dir + "/call-ringing.png")
        calls.call = CallInfo(peer: Sample.peerAKey, sid: "snapshot", out: true,
                              state: .connected, since: Date().millisSinceEpoch - 65_000, muted: false)
        calls.canVideo = true
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okCall = Snapshot.window(to: dir + "/call.png")
        // And the same call with the light on: the frame of colour around it.
        calls.camOn = true
        calls.lightOn = true
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okCallLight = Snapshot.window(to: dir + "/call-light.png")
        calls.lightOn = false
        calls.camOn = false
        calls.call = nil
        calls.canVideo = false
        // The call of a group: its own screen, with the members of it.
        groupCalls.call = GroupCallInfo(group: Sample.groupId, title: "Viaje", out: true,
                                        state: .connected, since: Date().millisSinceEpoch - 42_000,
                                        muted: false,
                                        members: [GroupCallMember(pub: myPub, name: "Sam", connected: true,
                                                                  muted: false, speaking: true),
                                                  GroupCallMember(pub: Sample.peerAKey, name: "Ana", connected: true,
                                                                  muted: false, speaking: false),
                                                  GroupCallMember(pub: Sample.peerBKey, name: "Beto", connected: true,
                                                                  muted: true, speaking: false)])
        try? await Task.sleep(nanoseconds: 700_000_000)
        let okGroupCall = Snapshot.window(to: dir + "/group-call.png")
        groupCalls.call = nil
        // The nearby chat: the code on the screen and the words of how it
        // works. It is a sheet of its own.
        AppModel.nearbyState.peer = NearbyPeer(id: Sample.peerAKey)
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okNearby = Snapshot.sheet(to: dir + "/nearby.png")
        AppModel.nearbyState.peer = nil
        // The P2P chat: the page that starts it, and then the chat itself
        // with its bubbles. Both are sheets of their own.
        AppModel.p2pState.peer = P2PPeer(id: Sample.peerAKey)
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okP2P = Snapshot.sheet(to: dir + "/p2p.png")
        // And the chat, with a few messages in it.
        p2p.session = P2PChat.Session(peer: Sample.peerAKey, sid: "snapshot", state: .connected)
        var p2pMessages: [P2PMessage] = []
        p2pMessages.append(P2PMessage(id: "abcdefghijklmnopqrstuv", out: false,
                                      text: "This chat goes straight between the two devices.",
                                      ts: Date().millisSinceEpoch - 120_000))
        p2pMessages.append(P2PMessage(id: "bcdefghijklmnopqrstuvw", out: true,
                                      text: "And none of it is saved.",
                                      ts: Date().millisSinceEpoch - 60_000, acked: true))
        if let bytes = Sample.sunset() {
            let file = P2PFile(kind: .image, mime: "image/png", size: bytes.count,
                               name: "sunset.png", w: 400, h: 300, done: bytes.count, bytes: bytes)
            p2pMessages.append(P2PMessage(id: "cdefghijklmnopqrstuvx", out: false, text: "",
                                          ts: Date().millisSinceEpoch, file: file))
        }
        p2p.messages = p2pMessages
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okP2PChat = Snapshot.sheet(to: dir + "/p2p-chat.png")
        p2p.messages = []
        p2p.session = nil
        AppModel.p2pState.peer = nil
        // What another app shared into cha7 waits for a chat to be picked: the
        // panel of the chats it can go to.
        AppModel.shareState.shared = SharedIn(files: [SharedFile(name: "sunset.png",
                                                                  mime: "image/png",
                                                                  path: "/tmp/sunset.png")],
                                              text: "A photo to send")
        try? await Task.sleep(nanoseconds: 900_000_000)
        let okShare = Snapshot.window(to: dir + "/share.png")
        AppModel.shareState.shared = nil
        let all = ok && okNarrow && okWide && okPending && okSettings && okPrivacy && okWelcome && okGroupMenu && okInviteNarrow && okSearch && okSettingsBottom && okReply && okForward && okUsage && okSafety && okHeader && okNewGroup && okGroup && okGroupHeader && okGroupNarrow && okGroupPanel && okInvite && okSettingsBackup && okCallRinging && okCall && okCallLight && okGroupCall && okNearby && okP2P && okP2PChat && okShare && okSettingsInvite && okAdmin && okAdminMembers && okDevices
        print(all
              ? "snapshot: \(dir)/window.png + narrow.png + wide.png + pending.png + settings.png + settings-bottom.png + settings-backup.png + settings-invite.png + usage.png + welcome.png + search.png + reply.png + forward.png + safety.png + header.png + newgroup.png + group.png + group-header.png + group-narrow.png + group-panel.png + group-menu.png + invite.png + invite-narrow.png + settings-privacy.png + call-ringing.png + call.png + call-light.png + group-call.png + nearby.png + p2p.png + p2p-chat.png + share.png + admin.png + admin-members.png + devices.png"
              : "snapshot: FAILED (\(ok)) (\(okNarrow)) (\(okWide)) (\(okPending)) (\(okSettings)) (\(okWelcome)) (\(okSearch)) (\(okUsage)) (\(okSafety))")
        exit(all ? 0 : 1)
    }

    /// The app starts again with the account it has now: the socket, the
    /// keyring and the driver are all made of the seed, so a device that
    /// kept the old ones would be talking to the wrong inbox.
    ///
    /// This is what the device link does: the other device's account comes
    /// over, and everything this app had (a seed of its own, a socket of its
    /// own) goes with it.
    func restart() async {
        await driver?.stop()
        driver = nil
        identity = nil
        ring = nil
        myPub = ""
        myName = ""
        await start()
    }

    // ---------- the app's own proof ----------

    /// The app layer, checked from a terminal: a database, a chat, a message,
    /// and what the list and the window would show.
    ///
    /// It is the same path the window takes — the store's reads, the model's
    /// reload — so a failure here is a failure of the app and not of a mock.
    static func selftest() async -> Bool {
        // The Keychain belongs to the user, not to this check: the proof
        // runs on a seed kept in memory.
        Self.seeds = MemorySeeds()
        do {
            let store = try Store(path: ":memory:")
            let now = Date().millisSinceEpoch
            try store.save(Contact(pub: Sample.peerAKey, name: "Ann", status: .accepted, added: now,
                                    lastTs: now - 1000, lastText: "hola", unread: 1))
            try store.save(Message(peer: Sample.peerAKey, id: "m1", out: false, ts: now - 1000,
                                   status: .received, type: "text", kind: .text, text: "hola *there*"))

            let chats = try store.chatList()
            let messages = try store.listMessages(peer: Sample.peerAKey, limit: 10)
            let badge = try store.unreadTotal()

            print("chats: \(chats.map { "\($0.displayName) (\($0.lastText))" })")
            print("messages: \(messages.map { "\($0.id): \($0.text)" })")
            print("badge: \(badge)")

            // The file that is going out: its facts, its preview, and the
            // reference the wire needs. The photo is the sample's own, so this
            // is the same picture the window draws.
            var mediaOk = false
            if let bytes = Sample.sunset() {
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("cha7-selftest-photo.png")
                try? bytes.write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                if let prepared = try? await MediaPrepare.prepare(from: file) {
                    let thumb = prepared.thumb.flatMap { Base64URL.decode($0) }
                    print("media: \(prepared.kind.rawValue) \(prepared.mime) "
                          + "\(Int(prepared.w ?? 0))×\(Int(prepared.h ?? 0)) "
                          + "\(prepared.bytes.count) bytes, thumb \(thumb?.count ?? 0) bytes")
                    mediaOk = prepared.kind == .image
                        && prepared.mime == "image/png"
                        // The sample's photo is 4:3, whatever the screen's
                        // scale made its pixels.
                        && abs((prepared.w ?? 0) / (prepared.h ?? 1) - 4.0 / 3.0) < 0.01
                        && prepared.blob.n == 1
                        && prepared.blob.size == prepared.bytes.count
                        // The preview is a JPEG: the other side draws it as one.
                        && (thumb?.starts(with: [0xFF, 0xD8, 0xFF]) == true)
                }
            }

            let ok = chats.count == 1
                && chats[0].displayName == "Ann"
                && messages.count == 1
                && messages[0].text == "hola *there*"
                && badge == 1
                && mediaOk
                && plainText(messages[0].text) == "hola there"
            print(ok ? "selftest: ok" : "selftest: FAILED")
            return ok
        } catch {
            print("selftest: FAILED — \(error)")
            return false
        }
    }

    // ---------- this device's identity ----------

    /// Where this device's seed is kept: the Keychain, in the app. The tests
    /// and the picture mode put their own there.
    /// Where the seed of this device's account is kept.
    ///
    /// The finger is in front of it: the person answers with the finger and
    /// the Keychain never asks for the password of the Mac. The gate only
    /// opens when there is something behind it (a first run has no seed
    /// yet), so the app does not ask for the finger before there is anything
    /// to open.
    static var seeds: SeedKeeping = KeychainSeeds(gate: BiometricGate())

    /// What the first screen says, when the app has something to say about
    /// why this device has no account (a key that can no longer be read).
    var welcomeNote: String?
    /// This device's seed, from the keys' store, or a new one.
    ///
    /// The web client keeps it in IndexedDB as raw bytes; here it is the same
    /// `kv` row, with the seed as text (the store's values are text). The
    /// Keychain is a later stage: until then this file is the account, and it
    /// is worth protecting with the file system's own permissions.
    static func loadIdentity(_ store: Store) async throws -> (Identity, String) {
        // The key can be behind the finger. Then the system asks, and asking
        // again is all it takes when the person does not put it on: the
        // account is not lost.
        do {
            return try await Account.load(store: store, seeds: seeds)
        } catch is SeedNotOpened {
            throw FingerprintNeeded()
        }
    }

    /// The finger was asked for and not given.
    ///
    /// The seed is still there: nothing was lost, and the person can try
    /// again. It is not SeedLost: that one means the key is gone for good.
    struct FingerprintNeeded: Error {}

    /// The finger, asked for again.
    ///
    /// What the screen of the waiting finger calls. It opens the account and
    /// starts the inbox, the same way the first run does.
    func unlockWithFingerprint() async {
        guard let store, !needsFingerprint else { return }
        statusText = "Asking for the fingerprint…"
        do {
            let (identity, name) = try await Self.loadIdentity(store)
            self.identity = identity
            myPub = identity.publicKeyB64
            myName = name
            needsFingerprint = false
            try await continueAfterIdentity(store, identity: identity, name: name)
        } catch is SeedLost {
            needsWelcome = true
            welcomeNote = "This device's key can no longer be read. Link this device again, or restore it from a backup file."
            statusText = "This device's key is gone"
        } catch {
            statusText = "The fingerprint was not accepted"
        }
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
    /// This device's id, as the server wants it: TWENTY-TWO characters of
    /// base64url — sixteen random bytes, the way the web client makes it
    /// (`toB64url(randomBytes(16))`).
    ///
    /// Not a UUID: the server's rule is `/^[A-Za-z0-9_-]{22}$/` (`DEVICE_RE`),
    /// and a UUID with its dashes is thirty-six characters — so the inbox
    /// answered the upgrade with a 400 and the socket never opened, and the
    /// only sign of it was a connect that timed out.
    static func loadDeviceId(_ store: Store) async -> String {
        if let row = await store.get("device"), let id = row["id"]?.stringValue,
           id.count == 22, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            return id
        }
        // The old id (a UUID) is replaced: the server never knew it, and a
        // device that has never connected has no history to keep.
        let id = Base64URL.encode(cha7RandomBytes(16))
        await store.set("device", .object([("id", .string(id))]))
        return id
    }

    // ---------- the lock ----------

    /// The record in the kv, or nil when the lock is off.
    static func loadLockRecord(_ store: Store) async -> LockRecord? {
        LockRecord.fromJSON(await store.get("lock"))
    }

    /// What a PIN is allowed to be, out of Cha7Core's numbers (the web's rule):
    /// digits only, 6 or more, 32 or less.
    static func pinsProblem(_ pin: String) -> String? {
        guard pin.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return "Digits only." }
        guard pin.count >= MIN_PIN_DIGITS else { return "At least \(MIN_PIN_DIGITS) digits." }
        guard pin.count <= MAX_PIN_DIGITS else { return "At most \(MAX_PIN_DIGITS) digits." }
        return nil
    }

    /// What a PIN gives (the web's `pinProof`): Cha7Core's scrypt over the PIN
    /// and the salt (N = 2^15, r = 8, p = 1), HKDF under the "cha7-lock-proof"
    /// label. The proof is what is stored — never the PIN.
    static func pinProof(_ pin: String, salt: Data) -> String {
        guard let p = Scrypt.derive(password: Data(pin.utf8), salt: salt, N: 1 << 15, r: 8, p: 1, dkLen: 32) else { return "" }
        return Base64URL.encode(Kdf.hkdfSha256(ikm: p, info: Data("cha7-lock-proof".utf8), length: 32))
    }

    /// The panic PIN's local hash (the web's `panicLocalHash`): HKDF over the
    /// panic PIN's slow hash, under the "cha7-lock-panic-local" label. The
    /// panic PIN is recognised on this device, never at the inbox.
    static func panicLocalHash(_ pin: String, salt: Data) -> String? {
        guard let p = Scrypt.derive(password: Data(pin.utf8), salt: salt, N: 1 << 15, r: 8, p: 1, dkLen: 32) else { return nil }
        return Base64URL.encode(Kdf.hkdfSha256(ikm: p, info: Data("cha7-lock-panic-local".utf8), length: 32))
    }

    /// Saves the record of the lock (the kv row "lock", and the model's
    /// own copy of it).
    func saveLockRecord(_ rec: LockRecord?) async {
        guard let store else { return }
        lockRecord = rec
        if let rec { await store.set("lock", rec.kvValue) } else { await store.del("lock") }
    }

    /// Turns the lock on: the record at the inbox FIRST (signed `set`). The
    /// record is only valid as a server-registered one — on failure the lock
    /// stays off and the reason is returned. The inbox's secret is stored in
    /// the kv record: with the PIN's own half it wraps the database key.
    @discardableResult
    func turnOnLock(pin: String) async -> String? {
        guard lockRecord == nil else { return "The lock is already on." }
        if let problem = Self.pinsProblem(pin) { return problem }
        guard let identity, let _ = net, let store else { return "The app is not ready yet." }
        let device = await Self.loadDeviceId(store)
        let salt = cha7RandomBytes(16)
        let proof = Self.pinProof(pin, salt: salt)
        guard !proof.isEmpty else { return "Could not use that PIN." }
        let id = Base64URL.encode(cha7RandomBytes(16))
        let answer: (s: String, tok: String)
        do {
            answer = try await lockSet(id: id, proof: proof, device: device, from: nil)
        } catch {
            return (error as? LockFailure)?.message ?? "Could not turn the lock on."
        }
        // The record, with the database key wrapped for the PIN: the rows
        // of this device are sealed with it while the lock is on. The record
        // is saved BEFORE the first row changes, with the flag that says the
        // sealing is pending: a device that is closed in the middle of it
        // unlocks and finishes (the web's `mig`).
        var rec = LockRecord(id: id, pub: identity.publicKeyB64,
                             salt: Base64URL.encode(salt), proof: proof,
                             after: LockRecord.defaultAfter, tries: 0,
                             tok: answer.tok, s: answer.s)
        if let made = newSealedKey(pin: pin, rec: rec) {
            rec.dkWrap = made.wrapped
            rec.mig = "on"
            await saveLockRecord(rec)
            // The sealing: the flag stays until it is done, so a device that
            // is closed in the middle of it finishes it on the next unlock
            // (the web's `mig`).
            do {
                // The web's progress row (LockSettings.svelte:138-140): while
                // the lock is being turned on, the panel says so.
                lockMigration = .sealing
                try sealRows(with: made.dk) { [weak self] p in self?.lockMigrationProgress = p }
                lockMigration = nil
                lockMigrationProgress = nil
                // The sealing is done: the flag goes away.
                rec.mig = nil
                await saveLockRecord(rec)
            } catch {
                // The flag stays: the next unlock tries again.
                lockMigration = .stuck
                lockMigrationError = "Could not finish."
                errorText = "Could not finish encrypting. Try again."
                NSLog("cha7: the sealing did not finish: %@", String(describing: error))
            }
        } else {
            await saveLockRecord(rec)
        }
        NSLog("cha7: lock on")
        return nil
    }

    // ---------- the panic PIN ----------

    /// Whether a panic PIN is set on this device (the web's `lock.panic`).
    var hasPanicPin: Bool { lockRecord?.panicHash != nil }

    /// Sets or changes the panic PIN: the proof goes to the inbox (the signed
    /// `panic`), and this device keeps its own salt and hash of it — the PIN
    /// itself is never stored.
    ///
    /// Typed on the lock screen, it wipes everything cha7 keeps here and
    /// makes the server forget this device.
    ///
    /// Returns nothing when it was set, or the words it was refused for.
    @discardableResult
    func setPanicPin(_ pin: String) async -> String? {
        guard let rec = lockRecord else { return "The lock is not on." }
        if let problem = Self.pinsProblem(pin) { return problem }
        guard let salt = Base64URL.decode(rec.salt) else { return "Could not use that PIN." }
        let proof = Self.pinProof(pin, salt: salt)
        guard !proof.isEmpty else { return "Could not use that PIN." }
        // The proof of the PIN itself: the inbox refuses a panic PIN that is
        // the PIN, and so does this device.
        if proof == rec.proof { return "The panic PIN must be different from your PIN." }
        do {
            try await lockPanic(id: rec.id, proof: proof)
        } catch {
            return (error as? LockFailure)?.message ?? "Could not set the panic PIN."
        }
        // This device's own half: a fresh salt and the hash of the PIN under
        // it (the web's `panicLocalHash`).
        let panicSalt = cha7RandomBytes(16)
        guard let hash = Self.panicLocalHash(pin, salt: panicSalt) else { return "Could not use that PIN." }
        var next = rec
        next.panicSalt = Base64URL.encode(panicSalt)
        next.panicHash = hash
        await saveLockRecord(next)
        NSLog("cha7: panic PIN set")
        return nil
    }

    /// Takes the panic PIN away: the inbox is told, and this device forgets
    /// its own hash of it.
    ///
    /// Returns nothing when it was taken away, or the words it was refused
    /// for.
    @discardableResult
    func removePanicPin() async -> String? {
        guard let rec = lockRecord, rec.panicHash != nil else { return "There is no panic PIN." }
        do {
            try await lockRemovePanic(id: rec.id)
        } catch {
            return (error as? LockFailure)?.message ?? "Could not remove the panic PIN."
        }
        var next = rec
        next.panicSalt = nil
        next.panicHash = nil
        await saveLockRecord(next)
        NSLog("cha7: panic PIN removed")
        return nil
    }

    /// A new PIN: a new record at the inbox (the same salt — the web's rule —
    /// so the panic proof, if one exists, keeps working), then the old record
    /// is deleted there. The old record is queued for a later retry on failure.
    @discardableResult
    func changePin(to pin: String) async -> String? {
        guard let rec = lockRecord else { return "The lock is not on." }
        if let problem = Self.pinsProblem(pin) { return problem }
        guard let _ = net, let store else { return "The app is not ready yet." }
        let device = await Self.loadDeviceId(store)
        let proof = Self.pinProof(pin, salt: Base64URL.decode(rec.salt) ?? Data())
        guard !proof.isEmpty else { return "Could not use that PIN." }
        let oldId = rec.id
        let newId = Base64URL.encode(cha7RandomBytes(16))
        let answer: (s: String, tok: String)
        do {
            answer = try await lockSet(id: newId, proof: proof, device: device, from: oldId)
        } catch {
            return (error as? LockFailure)?.message ?? "Could not change the PIN."
        }
        var next = LockRecord(id: newId, pub: rec.pub, salt: rec.salt,
                              proof: proof, after: rec.after, tries: 0,
                              tok: answer.tok, s: answer.s,
                              panicSalt: rec.panicSalt, panicHash: rec.panicHash)
        // The same database key, wrapped again for the new record: the
        // wrapped key names the lock it belongs to, and the lock now has
        // another id.
        if let dk = self.store?.currentDbKey, let wrapped = rewrapSealedKey(dk: dk, pin: pin, rec: next) {
            next.dkWrap = wrapped
        }
        await saveLockRecord(next)
        // The secret in the Keychain belongs to one lock: the new record has
        // its own id and its own proof.
        refreshBiometricSecret(rec: next)
        // The old record is deleted at the inbox, and queued for a later retry.
        let oldGone = await lockDel(id: oldId)
        if !oldGone { await queueLockDrop(oldId) }
        NSLog("cha7: PIN changed")
        return nil
    }

    /// The web's lockDrop: ids the inbox failed to delete, retried on the next
    /// start (the first try may have made the request offline).
    func queueLockDrop(_ id: String) async {
        guard let store else { return }
        var ids: [String] = []
        if let row = await store.get("lockDrop"), case .array(let items) = row {
            ids = items.compactMap { $0.stringValue }
        }
        if !ids.contains(id) { ids.append(id) }
        await store.set("lockDrop", .array(ids.map { .string($0) }))
    }

    private func retryLockDrops() async {
        guard let store,
              let row = await store.get("lockDrop"),
              case .array(let items) = row else { return }
        let ids = items.compactMap { $0.stringValue }
        guard !ids.isEmpty else { return }
        var kept: [String] = []
        for id in ids {
            if await lockDel(id: id) { continue }
            kept.append(id)
        }
        if kept.isEmpty { await store.del("lockDrop") }
        else { await store.set("lockDrop", .array(kept.map { .string($0) })) }
    }

    /// Removes the lock: the record goes locally and at the inbox (signed del).
    /// A failed del is retried on the next start. The app starts as it would
    /// have started unlocked.
    func removeLock() async {
        cancelAutoLockTimer()
        hiddenAt = nil
        let oldId = lockRecord?.id
        // The record says "being removed" BEFORE anything is opened (the
        // web's `lockRemove`): a device that is closed in the middle of the
        // work finishes it on the next unlock, instead of leaving rows and
        // files sealed with a key that goes away with the record.
        if var rec = lockRecord {
            rec.mig = "off"
            await saveLockRecord(rec)
        }
        // The rows go back to the clear before the lock goes: the key that
        // opens them is the one the lock holds. If it fails, the flag stays
        // put and the next unlock tries again.
        do {
            // And the same when the lock goes off.
            lockMigration = .removing
            try openRows(with: store?.currentDbKey) { [weak self] p in self?.lockMigrationProgress = p }
            lockMigration = nil
            lockMigrationProgress = nil
        } catch {
            lockMigration = .stuck
            lockMigrationError = "Could not finish."
            errorText = "Could not finish removing the lock. Try again."
            NSLog("cha7: the rows could not be opened: %@", String(describing: error))
            return
        }
        await saveLockRecord(nil)
        // The lock is off: the unlock secret goes with it.
        disableBiometricUnlock()
        if let oldId {
            let gone = await lockDel(id: oldId)
            if !gone { await queueLockDrop(oldId) }
        }
        NSLog("cha7: lock off")
        await start()
    }

    /// Lock now: the socket is stopped, the window is the lock screen, the
    /// settings sheet is closed.
    func lockNow() {
        cancelAutoLockTimer()
        hiddenAt = nil
        locked = true
        // The last answer is about the last try: it says nothing about the
        // next one.
        lockState = .pin
        AppModel.settingsState.shown = false
        statusText = "Locked"
        let d = driver
        driver = nil
        Task { await d?.stop() }
        NSLog("cha7: locked")
    }

    /// The PIN at the lock screen. The server decides, like the web: the inbox
    /// gives its half of the key for the right one and counts the wrong ones.
    /// The panic PIN is recognised here, by the hash this device keeps — it
    /// wipes the device (never returns). Local PIN validation stays; the local
    /// proof check is gone.
    func unlock(pin: String) async {
        guard let rec = lockRecord else { locked = false; await start(); return }
        guard Self.pinsProblem(pin) == nil, let salt = Base64URL.decode(rec.salt) else { return }
        errorText = nil
        let proof = Self.pinProof(pin, salt: salt)

        // The panic PIN: recognised locally, wiped here, the device forgotten
        // at the inbox (and nothing else as a local action).
        if let panicSaltString = rec.panicSalt,
           let panicSalt = Base64URL.decode(panicSaltString),
           let panic = Self.panicLocalHash(pin, salt: panicSalt),
           rec.panicHash != nil, sameB64(panic, rec.panicHash!) {
            // The inbox forgets this device (it doesn't wait long), then the wipe.
            let _ = await lockOpen(rec: rec, proof: proof, timeout: 6)
            await wipeDevice()
            return
        }

        // The key the rows are sealed with: the PIN opens it. A record from
        // before the sealing has none, and this one gets one now (its rows
        // are sealed from here on).
        //
        // A record that is being removed ("off") is the other way round: the
        // rows have to be opened, not sealed, so no new key is made for it.
        var dk = sealedKey(pin: pin, rec: rec)
        var recForAnswer = rec
        if dk == nil, rec.mig != "off", let made = newSealedKey(pin: pin, rec: rec) {
            recForAnswer.dkWrap = made.wrapped
            recForAnswer.mig = "on"
            dk = made.dk
            await saveLockRecord(recForAnswer)
        }
        let answer = await lockOpen(rec: rec, proof: proof)
        await handleLockAnswer(answer, rec: recForAnswer, dk: dk)
    }

    /// What the inbox answered: the record is updated and the lock opens, or
    /// the screen shows what came of it.
    ///
    /// The answer is the same for the PIN and for the finger, and so is this:
    /// the token is refreshed and the record updated exactly as after a right
    /// PIN (the web's `unlockWithPin`).
    func handleLockAnswer(_ answer: LockOpenAnswer, rec: LockRecord, dk: Data? = nil) async {
        switch answer {
        case .ok(let next):
            var newRec = rec
            newRec.tok = next
            newRec.tries = 0
            await saveLockRecord(newRec)
            // The rows of this device are sealed with the key the PIN (or the
            // finger) gave: the key goes into the store, and a sealing (or an
            // unsealing) that was interrupted is finished here.
            //
            // While the lock is being removed the rows that are written from
            // now on go plain, and the ones that are still sealed open (the
            // web's `setDbKey(dk, rec.mig !== 'off')`).
            if let dk {
                setSealedKey(dk, sealing: newRec.mig != "off")
                await finishSealing(rec: newRec, dk: dk)
            }
            // The inbox takes the new token only from now on.
            Task { await lockAck(rec: newRec, tok: next) }
            lockState = .pin
            locked = false
            await start()
            NSLog("cha7: unlocked")
            // The secret in the Keychain shows the token too: the new one.
            refreshBiometricSecret(rec: newRec)
        case .wrong(let left), .stale(let left):
            // The server counted the try: the record's count is its answer's.
            var newRec = rec
            newRec.tries = max(0, LOCK_MAX_TRIES - left)
            await saveLockRecord(newRec)
            // A stale answer is not a wrong PIN: the screen says so.
            lockState = LockScreenState.state(for: answer)
            NSLog("cha7: unlock refused (\(left) left)")
        case .gone, .wiped:
            // The record is dead at the inbox: nothing left to show, only the wipe.
            var newRec = rec
            newRec.tries = LOCK_MAX_TRIES
            newRec.tok = nil
            await saveLockRecord(newRec)
            lockState = .gone
            NSLog("cha7: PIN gone")
        case .error(let message):
            errorText = message
            NSLog("cha7: unlock refused: %@", message)
        }
    }

    /// The web's "Forgot the PIN?": everything stored here goes. Account,
    /// chats, keys, files, the lock record — the world the web's `wipeLocal`
    /// takes away. The identity is re-read next start: a fresh install.
    func wipeDevice() async {
        cancelAutoLockTimer()
        hiddenAt = nil
        locked = false
        let d = driver
        driver = nil
        Task { await d?.stop() }
        if let mediaStore {
            for (id, _) in mediaStore.inventory() { mediaStore.remove(id) }
        }
        await forgetThisDevice()
        // The secret in the Keychain goes with everything else.
        disableBiometricUnlock()
        await store?.del("lock")
        await store?.del("autoClean")
        await store?.del("lockDrop")
        lockRecord = nil
        autoCleanDays = 0
        AppModel.settingsState.forgotten = false
        await start()
        NSLog("cha7: device wiped")
    }

    /// Auto-lock, the web's rule: while the window is behind another one, the
    /// record's own limit is the limit — right away (0), or a timer the same
    /// length. Coming back before the limit undoes it.
    func noteBackground(_ hidden: Bool) {
        guard hidden else {
            cancelAutoLockTimer()
            // The web sweeps when the page becomes visible again
            // (chats.svelte.ts's `setVisible`): a view-once message that
            // expired while the app was in the background goes now, and not
            // hours later.
            Task { await sweepOnce() }
            guard let at = hiddenAt else { return }
            hiddenAt = nil
            if let rec = lockRecord, Date().timeIntervalSince1970 - at >= Double(rec.after) / 1000 {
                lockNow()
            }
            return
        }
        guard let rec = lockRecord else { return }
        if rec.after <= 0 { lockNow(); return }
        hiddenAt = Date().timeIntervalSince1970
        cancelAutoLockTimer()
        autoLockTimer = Timer.scheduledTimer(withTimeInterval: Double(rec.after) / 1000, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.lockNowIfBackgrounded() }
        }
    }

    private func lockNowIfBackgrounded() {
        if inBackground { lockNow() }
    }

    private func cancelAutoLockTimer() {
        autoLockTimer?.invalidate()
        autoLockTimer = nil
    }

    /// The record's "lock when backgrounded" choice.
    func setAutoLockAfter(_ ms: Int) async {
        guard let rec = lockRecord else { return }
        var next = rec
        next.after = ms
        await saveLockRecord(next)
    }

    // ---------- the storage ----------

    /// The stored files' room, in all and by chat. The folder is the truth
    /// about the disk (the web reads numbers out of the rows, which would lie
    /// about a file whose row was deleted); the rows are the truth about the
    /// chats.
    func loadStorage() async -> StorageStats {
        var stats = StorageStats()
        guard let mediaStore, let store else { return stats }
        let items = mediaStore.inventory()
        stats.files = items.count
        stats.bytes = items.reduce(0) { $0 + $1.bytes }
        var perChat: [String: Int] = [:]
        do {
            try store.db.query("SELECT peer, media FROM messages WHERE have = 1") { row in
                guard let mediaText = row.text(1),
                      let m = JSONValue.tryParse(mediaText),
                      let size = m["size"]?.intValue, size > 0 else { return }
                perChat[row.text(0) ?? "", default: 0] += Int(size)
            }
        } catch {
            // The per-chat list is missing; the totals are the disk's.
        }
        for (pub, bytes) in perChat.sorted(by: { $0.value > $1.value }).prefix(10) {
            let name = (try? store.contact(pub: pub))?.displayName ?? pub
            stats.top.append(StorageChatTop(pub: pub, name: name, bytes: bytes))
        }
        return stats
    }

    /// The old-media choice (0: never, 30 or 90 days), as the web keeps it.
    static func loadAutoCleanDays(_ store: Store) async -> Int {
        let v = await store.get("autoClean")?.intValue.map(Int.init) ?? 0
        return (v == 30 || v == 90) ? v : 0
    }

    func setAutoCleanDays(_ days: Int) async {
        let d = (days == 30 || days == 90) ? days : 0
        autoCleanDays = d
        guard let store else { return }
        await store.set("autoClean", .number(Double(d)))
    }

    /// The web's `sweepOldMedia`, for one choice: every stored file of a
    /// message older than the chosen days goes. The messages stay (the rows
    /// keep everything but the file); view once, mine still going out and
    /// starred messages keep theirs; a file another row holds here is kept.
    /// Returns the files removed.
    @discardableResult
    func cleanOldMedia(days: Int) async -> Int {
        guard days == 30 || days == 90, let store, let mediaStore else { return 0 }
        let before = Date().millisSinceEpoch - Double(days) * 86_400_000

        struct Holder { let peer: String; let id: String; let fileId: String; let deletable: Bool }
        var holders: [Holder] = []
        do {
            try store.db.query(
                "SELECT peer, id, ts, out, media, starred, once, deleted FROM messages WHERE have = 1") { row in
                guard let mediaText = row.text(4),
                      let m = JSONValue.tryParse(mediaText),
                      let fid = m["id"]?.stringValue else { return }
                let ts = row.double(2)
                let out = row.int(3) != 0
                let starred = row.int(5) != 0
                let once = row.text(6) != nil
                let deleted = row.int(7) != 0
                let uploaded = m["uploaded"]?.boolValue == true
                let deletable = ts < before && !starred && !once && !deleted && !(out && !uploaded)
                holders.append(Holder(peer: row.text(0) ?? "", id: row.text(1) ?? "", fileId: fid, deletable: deletable))
            }
        } catch {
            return 0
        }

        var removed = 0
        for fid in Set(holders.filter { $0.deletable }.map(\.fileId)) {
            // Every row holding this file must go with it: a file that any
            // present row keeps is not deleted.
            guard holders.filter({ $0.fileId == fid }).allSatisfy({ $0.deletable }) else { continue }
            mediaStore.remove(fid)
            removed += 1
            // The watched rows lose their file too (the web's `media.have = false`).
            for h in holders where h.fileId == fid {
                markMediaDeleted(peer: h.peer, id: h.id)
            }
        }
        return removed
    }

    /// `have` is a column; the media record keeps its own `have`. Both are
    /// written to false in one `UPDATE` — a row claiming a file that is not
    /// here is worse than a row that claims none.
    private func markMediaDeleted(peer: String, id: String) {
        guard let store else { return }
        do {
            guard let mediaText = try store.db.scalar("SELECT media FROM messages WHERE peer = ? AND id = ?",
                                                      [.text(peer), .text(id)])?.textValue,
                  let m = JSONValue.tryParse(mediaText), case .object(let pairs) = m else {
                _ = try? store.db.run("UPDATE messages SET have = 0 WHERE peer = ? AND id = ?",
                                      [.text(peer), .text(id)])
                return
            }
            let rewritten = pairs.map { pair -> (String, JSONValue) in
                pair.0 == "have" ? ("have", .bool(false)) : (pair.0, pair.1)
            }
            _ = try? store.db.run("UPDATE messages SET have = 0, media = ? WHERE peer = ? AND id = ?",
                                  [.text(JSONValue.stringify(.object(rewritten))), .text(peer), .text(id)])
        } catch {
            // The row keeps its flags; the file is gone and a reload says so.
        }
    }
}