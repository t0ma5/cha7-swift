// The account, the server, and the two things the browser read off its own page.
//
// The web client has no setting for either of the two page facts: which chat is
// open is `chats.active` and whether the tab is behind another one is
// `document.hidden`, and the batch planner reads both at the moment it plans
// (`Batch.swift`: `viewing = active == from && !hidden`). That is what decides
// whether what arrives counts as read or unread, and whether it is worth a
// pop-up. A Mac app has no page and no tab, so the two facts have to be TOLD to
// the driver — and told again every time one of them changes, because a driver
// working from a stale picture of the window marks the wrong chats read.
//
// Which is also why this screen's model code and the app's lifecycle are one
// file: the settings say what the account IS (whose key, which server), and the
// lifecycle says what the app IS DOING right now (which chat, front or back).
// The driver needs both to decide what the person has seen.
//
// The server's address is the one thing here the web client cannot have: a page
// is served FROM the origin it talks to, so it never asks. Here it is a row in
// the kv, and changing it is a restart rather than a redirect — the socket
// signs its auth over the origin (`Signing.authBytes`), so a new address in the
// middle of a connection is a different account on a different server, not the
// same conversation somewhere else.

import AppKit
import SwiftUI
import Cha7Core

/// What the settings window shows and remembers, and what only it asks the
/// store for.
///
/// None of this is the protocol's, so the model proper does not carry it, and
/// an extension cannot add a stored property to the model anyway. There is one
/// settings window per app, so one shared object is the honest shape: the
/// window, the gear and ⌘, all talk to the same one.
@MainActor
final class SettingsState: ObservableObject {
    /// Whether the settings are on screen.
    @Published var shown = false
    /// When this account was made, in ms since the epoch (the web's `created`).
    @Published var createdMs: Double?
    /// The last backup this device saved, or nil. The web shows it next to the
    /// contact link, and it is the one number that says whether a wipe hurts.
    @Published var backedUpAtMs: Double?
    /// The server's name for this device. Two of my devices are otherwise
    /// indistinguishable, and support asks for exactly this.
    @Published var deviceId = ""
    /// The account is gone from this device: what is left on screen is the
    /// memory of it, until cha7 is started again.
    @Published var forgotten = false
    /// Whether this account is the admin's (the web's `me.admin`): the
    /// admin's account cannot be deleted.
    @Published var isAdmin = false
    /// The card the window is to scroll to (its `.id`). The reminder asks
    /// for the backup card this way; the picture asks for the invite one.
    @Published var scrollTo: String? = nil
}

extension AppModel {
    /// The settings window's state (`SettingsState`).
    static let settingsState = SettingsState()

    // ---------- the two facts the page used to know ----------

    /// The driver is told what the window knows: which chat is on the screen,
    /// and whether anyone is looking at it.
    ///
    /// `setBatchInputs` takes the media rule along with the two: it is the
    /// web's own rule, the choice of "Photos, audio and files" in Settings
    /// (always, only the small ones, or never).
    func updateBatchInputs() async {
        guard let driver else { return }
        await driver.setBatchInputs(active: openPeer, hidden: inBackground,
                                    autoOk: { media in cha7AutoDownload.current.allows(media) })
    }

    /// The app went to the background, or came back: the web's
    /// `document.hidden` and its `visibilitychange` handler.
    ///
    /// Coming back does the two things the web does with it: the socket is
    /// poked (a night of failed retries does not get to charge a long wait to a
    /// person who is HERE), and what arrived in the open chat while we were
    /// away becomes read. Going away is the flag alone: from now on what
    /// arrives is unread and worth a pop-up, which is the driver's decision,
    /// not ours.
    func setBackground(_ hidden: Bool) {
        guard inBackground != hidden else { return }
        inBackground = hidden
        // The cover of the app switcher goes up and comes down with it
        // (the web’s `watchCover`).
        if hidden {
            SwitcherState.shared.backgrounded()
        } else {
            SwitcherState.shared.foregrounded()
        }
        Task { await updateBatchInputs() }
        if hidden {
            // The window went to the background: the receipts that are waiting
            // go out now, whatever their time (the web's `flushReceipts(true)`).
            Task { await flushReceipts(all: true) }
            return
        }
        Task { await driver?.poke() }
        // A person came back: the requests the server keeps refusing may
        // be tried again (the web’s `resumeSigned`).
        resumeSignedRequests()
        reload()
    }

    /// The AppKit half of the front/back story. `scenePhase` knows about the
    /// window; only AppKit knows that another app is in front of ours while our
    /// window is still on the screen — the case the web has no equivalent for,
    /// because a visible tab is never "not in front".
    ///
    /// Installed once, for the life of the process: the model lives as long as
    /// the app does, so nothing has to let go of the tokens, and a second call
    /// (a second window) changes nothing.
    func watchAppActivation() {
        guard AppModel.appObservers.isEmpty else { return }
        let center = NotificationCenter.default
        AppModel.appObservers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                               object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.setBackground(false)
                    // A share that came in while the app was running waits
                    // for a chat to be picked (the web's `takeShared`).
                    self?.takeShareIfAny()
                }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification,
                               object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.setBackground(true) }
            },
        ]
    }

    /// The tokens, and the proof they were installed only once.
    private static var appObservers: [NSObjectProtocol] = []

    // ---------- the settings this device keeps ----------

    /// The settings, read from the kv store.
    ///
    /// The web's own rows and the web's own defaults: `notify` holds the
    /// two notification switches (off), and `readReceipts`, `hidePreviews`
    /// and `blurPhotos` hold one boolean each (on, off, off).
    /// The text size: this device's own, read before the window is drawn.
    ///
    /// It is applied here and not in the view, because every font in the app
    /// asks for it: the app has to be drawn at the right size from its first
    /// frame, like the web's page.
    /// The auto-download rule, read from this device's own settings.
    ///
    /// It is the rule the driver is handed (`setBatchInputs`): the web's
    /// `autoOk`, which asks whether a file may come down without a tap.
    func loadAutoDownload() {
        autoDownload = AutoDownload.load()
        cha7AutoDownload.set(autoDownload)
    }

    /// The rule, changed. The driver is told at once: a file that was
    /// waiting for a tap is not waiting any more.
    func setAutoDownload(_ value: AutoDownload) {
        guard value != autoDownload else { return }
        autoDownload = value
        value.save()
        cha7AutoDownload.set(value)
        Task { await updateBatchInputs() }
    }

    func loadTextSize() {
        let size = Cha7TextSize.load()
        textSize = size
        cha7TextScale.set(size.factor)
    }

    /// The size of the text, changed. It is kept and the whole app is drawn
    /// at it from now on.
    func setTextSize(_ size: Cha7TextSize) {
        guard size != textSize else { return }
        textSize = size
        size.save()
    }

    func loadSettings() async {
        guard let store else { return }
        loadingSettings = true
        defer { loadingSettings = false }
        let notify = await store.get("notify")
        notifyEnabled = notify?["enabled"]?.boolValue ?? false
        notifyPreview = notify?["preview"]?.boolValue ?? false
        readReceipts = (await store.get("readReceipts"))?.boolValue ?? false
        groupReadReceipts = (await store.get("groupReadReceipts"))?.boolValue ?? false
        hidePreviews = (await store.get("hidePreviews"))?.boolValue ?? false
        blurPhotos = (await store.get("blurPhotos"))?.boolValue ?? false
        relayOnly = (await store.get("relayOnly"))?.boolValue ?? false
        // The tab of the chat list, remembered (the web's `chatTab`).
        if let raw = (await store.get("chatTab"))?.stringValue, let tab = ChatTab(rawValue: raw) {
            chatTab = tab
        }
    }

    /// One setting, saved at once (the web's `kvSet`).
    func saveSetting(_ key: String, _ value: JSONValue) async {
        guard let store else { return }
        await store.set(key, value)
    }

    /// The two notification switches, in the web's own row.
    func saveNotifySettings() async {
        guard let store else { return }
        await store.set("notify", .object([
            ("enabled", .bool(notifyEnabled)),
            ("preview", .bool(notifyPreview)),
        ]))
    }

    // ---------- the account's facts ----------

    /// What the settings window shows that the window itself does not: when the
    /// account was made, its last backup, and this device's id. The name, the
    /// key and the server the model already publishes.
    func loadAccountFacts() async {
        guard let store else { return }
        let state = AppModel.settingsState
        let row = await store.get("identity") ?? .object([])
        state.createdMs = row["created"]?.numberValue
        // null until a backup file has been saved, like the web's `backedUpAt`.
        state.backedUpAtMs = row["backedUpAt"]?.numberValue
        state.deviceId = await AppModel.loadDeviceId(store)
        state.isAdmin = row["admin"]?.boolValue == true
    }

    /// The name, cleaned and saved. Returns nothing when it was taken, or the
    /// words the rule refused.
    ///
    /// `cleanName` is not a courtesy: the name travels inside every message's
    /// payload, and the reader's parser refuses a payload whose name is not
    /// already clean (`PayloadDecode`), so what a person types here has to be
    /// cleaned BEFORE it is stored — otherwise the next message out is the one
    /// that fails, in someone else's chat.
    func saveName(_ raw: String) async -> String? {
        let cleaned = Names.cleanName(raw)
        guard !cleaned.isEmpty else { return "A name is needed: it is what the other side sees." }
        await rename(cleaned)
        return nil
    }

    /// A server address, as the socket wants it: a scheme (a bare host means
    /// `https://`; `http://` is kept for someone's own test server), a host, and
    /// no trailing slash — the socket writes `<origin>/api/…`, and the double
    /// slash is exactly what a person types without thinking about it.
    static func normalizedOrigin(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty,
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return text
    }

    /// The address, saved. Returns nothing when it was taken, or the words it
    /// was refused for.
    func saveOrigin(_ raw: String) async -> String? {
        guard let origin = AppModel.normalizedOrigin(raw) else {
            return "That is not an address: cha7 wants https://your.server, or your.server."
        }
        await setOrigin(origin)
        return nil
    }

    // ---------- forgetting this device ----------

    /// "Forget this device": the keys are gone from this Mac, the chats go with
    /// them, and the connection is ended.
    ///
    /// The chats die with the keys because they are already dead: every message
    /// on disk was sealed to this device, so without the seed the rows are
    /// ciphertext nobody can open, and a list of them is a promise the app
    /// cannot keep. This is what the web means by "everything on it is wiped".
    ///
    /// The server's half is the `unlink` frame: from then on the server stops
    /// keeping messages for the device, and hands the device the statement
    /// that says so (the web's `unlinkDevice`). The local half is exactly
    /// the web's `deleteIdentity`: the seed, the chain it came from, and the
    /// ask that was going.
    ///
    /// `tellServer` is false when the server has already said so — another
    /// device of this account forgot this one, and the statement it sent was
    /// checked — and then there is nothing left to ask.
    func forgetThisDevice(tellServer: Bool = true) async {
        guard let store else { return }
        // The frame goes first: it is the one thing that needs the keys, and
        // they are gone a few lines below.
        if tellServer { await tellServerToForgetThisDevice() }
        // The connection is ended next: after the keys are gone there is
        // nothing left to send, and an inbox that keeps connecting would be
        // writing an auth signature with no account behind it.
        await driver?.end()
        for key in ["identity", "pendingSeed", "fs", "fsAsk"] {
            await store.del(key)
        }
        // The seed goes with them: this device is nobody now.
        try? AppModel.seeds.clear()
        var peers: [String] = []
        peers += ((try? store.chatList()) ?? []).map(\.pub)
        peers += ((try? store.requestList()) ?? []).map(\.pub)
        for peer in peers { _ = try? store.deleteChat(peer: peer) }

        myName = ""
        myPub = ""
        openPeer = nil
        reload()
        statusText = "This device forgot its account"
        let state = AppModel.settingsState
        state.forgotten = true
        state.createdMs = nil
        state.backedUpAtMs = nil
    }

    /// The `unlink` frame for THIS device: the statement, signed by the
    /// account key, that says this device is forgotten (the web's
    /// `unlinkDevice`).
    ///
    /// The inbox keeps the statement and hands it to the device it names,
    /// which wipes itself only if the signature checks out — the server's
    /// word alone proves nothing.
    private func tellServerToForgetThisDevice() async {
        guard let driver, let identity, let store, !myPub.isEmpty else { return }
        let device = await Self.loadDeviceId(store)
        let ts = Int64(Date().millisSinceEpoch)
        let sig = Base64URL.encode(identity.signature(
            for: Unlink.signingBytes(inbox: myPub, device: device, ts: ts)))
        await driver.send(.unlink(id: device, ts: ts, sig: sig))
    }
}

/// The media rule the app hands the driver: every file downloads without a tap.
///
/// The web's own default is "smaller files only", because a phone on a mobile
/// connection should not be made to pull a 20 MB video. A Mac is not a phone,
/// and the row on screen wants its photo, so here the answer is always yes.
///
/// A plain function, not a method: the driver calls it from its own actor while
/// it plans a batch, and a rule that is a constant is not a fact about the
/// window. (Swift will not hand out a `@Sendable` reference to a `MainActor`
/// static, so this could not be `AppModel.downloadsEverything`.)
/// The media rule the app hands the driver: whether a file may come down
/// without a tap.
///
/// It is the web's own rule (`autoOk`): always, only the small ones (up to a
/// megabyte) or never. The choice lives on this device, so it is kept in a
/// box with a lock: the driver calls this from its own actor while it plans
/// a batch, and a rule that is a constant is not a fact about the window.
///
/// (Swift will not hand out a `@Sendable` reference to a `@MainActor` static,
/// so the choice cannot be read from the model itself.)
final class AutoDownloadRule: @unchecked Sendable {
    private var choice: AutoDownload = .always
    private let lock = NSLock()

    /// The choice in force.
    var current: AutoDownload {
        lock.lock()
        defer { lock.unlock() }
        return choice
    }

    /// Sets it.
    func set(_ value: AutoDownload) {
        lock.lock()
        choice = value
        lock.unlock()
    }
}

/// The one rule of the app.
let cha7AutoDownload = AutoDownloadRule()

