// Settings: the account, the server, and the app's life.
//
// The web client's Settings is a pane of cards (Home.svelte:1460): each group
// is a name in capitals over a bordered card, and the card holds the rows.
// This is the same thing, drawn with SwiftUI: the macOS grouped `Form` is not
// it, and a card is the web's own shape.
//
// What a Mac person actually needs is the short version of two of the web's
// tabs: which account is this (my name, my key, when it was made, how to stop
// being it) and which server does it live on. Those are the two groups here.
//
// The rest of the file is the wiring the window cannot do by itself. The batch
// planner decides read-vs-unread from two facts the browser reads off the page —
// which chat is open and whether the tab is in front — and a SwiftUI window has
// neither. `cha7Lifecycle()` hands both to the model, from `scenePhase` and
// from AppKit's idea of who is in front; `cha7Settings()` is the sheet and its
// ⌘,.
//
// One shortcut the app does NOT have is ⌘N: the web has no new chat without an
// invite, so the New menu is emptied in `Cha7App.swift` rather than pointed at
// something that does not exist.

import AppKit
import SwiftUI
import UserNotifications
import Cha7Core

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AppModel.settingsState

    /// What is typed in the two editable rows, until it is saved. Drafts stay
    /// here and not in the model: a half-typed address is not the server.
    @State private var name: String = ""
    @State private var server: String = ""
    /// What the last Save refused, in the words of the rule it broke.
    @State private var nameNote: String?
    @State private var serverNote: String?
    /// The second half of "Forget this device" — the web asks the same question
    /// (Forget / Keep) before anything goes.
    @State private var confirmForget = false
    /// Which thing went on the pasteboard, so the button says so for a moment
    /// and a person knows their click did something.
    @State private var copied: String?
    // ---------- the lock ----------
    /// The PIN and its confirmation, shown while the lock is off or while
    /// changing it — the web's two fields.
    @State private var lockPin1 = ""
    @State private var lockPin2 = ""
    /// Window for the lock row's small forms: change PIN, remove PIN.
    @State private var lockForm: String? = nil
    @State private var lockBusy = false
    @State private var lockError = ""
    @State private var lockDone = ""
    /// What the system said about the notifications, when it refused them.
    @State private var notifyNote: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                group("Account") { accountSection }
                group("Backup") { BackupSection() }
                group("Notifications") { notificationsSection }
                group("Privacy") { privacySection }
                group("App lock") { lockSection }
                group("Storage") { StorageView() }
                group("Usage") { UsageView() }
                group("Server") { serverSection }
                group("This device") { deviceSection }
            }
            .padding(16)
        }
        .background(Cha7Palette.bg)
        // The sheet is the size of its content, up to a window that fits the
        // screen: the cards scroll when there is more than that.
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, maxHeight: 900)
        .task { await load() }
    }

    // ---------- the cards ----------

    /// One group: the web's `.group` (Home.svelte:1460) — a name in capitals
    /// over a bordered card, with the card's own rows 16 px apart.
    private func group<C: View>(_ title: String,
                                @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(Cha7Type.cardTitle)
                .tracking(0.69)
                .textCase(.uppercase)
                .foregroundStyle(Cha7Palette.muted)
                .padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 16) {
                content()
            }
            .padding(.top, 12)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                .strokeBorder(Cha7Palette.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        }
    }

    /// A row of a card: the name on the left, the value on the right.
    private func row<C: View>(_ title: String,
                              @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 8)
            content()
        }
    }

    // ---------- the account ----------

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Name") {
                HStack(spacing: 8) {
                    TextField(name.isEmpty ? "Your name" : "", text: $name)
                        .cha7Field()
                        .frame(maxWidth: 220, alignment: .leading)
                        .disabled(account.forgotten)
                        .onSubmit { saveName() }
                    Button(action: saveName) {
                        Text("Save")
                            .cha7Button(.primary)
                            .frame(height: Cha7Metrics.fieldHeight)
                    }
                    .buttonStyle(.plain)
                    .disabled(account.forgotten)
                }
            }
            copyRow("This device's key", model.myPub, mono: true)
            copyRow("My contact link", contactLink, mono: true)
            row("Made") {
                Text(when(account.createdMs))
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let backup = account.backedUpAtMs {
                row("Last backup") {
                    Text(when(backup))
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            notes("The name is what other people see, on their screen. It is kept to \(Names.maxNameChars) characters with no line breaks and it travels inside every message, so a name the protocol cannot say is refused here rather than in someone's chat.",
                  nameNote)
        }
    }

    /// My contact link, as the web writes it: this server, this key, this name.
    /// It is what a friend pastes to add me.
    private var contactLink: String {
        guard !model.myPub.isEmpty else { return "" }
        return "\(model.origin)/#\(ContactLink.contactFragment(pub: model.myPub, name: model.myName))"
    }

    // ---------- the notifications ----------

    /// The web's Notifications card: the two switches, and what they say.
    ///
    /// Turning the first one on asks the system for the permission first: a
    /// pop-up cha7 is not allowed to show is no pop-up at all, so the switch
    /// goes back where it was and the card says why.
    private var notificationsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Pop-ups while the app is open in the background") {
                Cha7Switch(isOn: notifyOn)
            }
            row("Show message text in notifications") {
                Cha7Switch(isOn: $model.notifyPreview)
                    .disabled(!model.notifyEnabled)
            }
            notes("Works while cha7 is open (also minimized). When the app is fully closed, nothing arrives until you open it. Text preview is off by default because notifications show on the lock screen.",
                  notifyNote)
        }
    }

    /// The notifications switch: turning it on asks the system, and a refusal
    /// puts it back where it was.
    private var notifyOn: Binding<Bool> {
        Binding(get: { model.notifyEnabled },
                set: { want in
                    notifyNote = nil
                    guard want else {
                        model.notifyEnabled = false
                        return
                    }
                    Task {
                        if await askForNotifications() {
                            model.notifyEnabled = true
                        } else {
                            model.notifyEnabled = false
                            notifyNote = "Notifications are blocked for cha7 in System Settings. Allow them there, then try again."
                        }
                    }
                })
    }

    /// The system's answer: may cha7 show a pop-up?
    private func askForNotifications() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    // ---------- the privacy ----------

    /// The web's Privacy card: the three switches that are this device's own.
    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Blur photos") {
                Cha7Switch(isOn: $model.blurPhotos)
            }
            notes("On: photos in chats stay blurred until you tap one, so nobody sees them over your shoulder. Kept on this device.",
                  nil)
            row("Send read receipts") {
                Cha7Switch(isOn: $model.readReceipts)
            }
            notes("Off: contacts see your messages as delivered, never as read, and you don't see when they read yours either. Kept on this device.",
                  nil)
            row("Hide message previews in the chat list") {
                Cha7Switch(isOn: $model.hidePreviews)
            }
            notes("On: the chat list shows names, \u{201C}New message\u{201D} and unread counts only: no text, no \u{201C}Photo\u{201D}, no file names. Kept on this device.",
                  nil)
        }
    }

    // ---------- the server ----------

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Address") {
                HStack(spacing: 8) {
                    TextField(server.isEmpty ? "https://…" : "", text: $server)
                        .cha7Field()
                        .frame(maxWidth: 220, alignment: .leading)
                        .onSubmit { saveServer() }
                    Button(action: saveServer) {
                        Text("Save")
                            .cha7Button(.primary)
                            .frame(height: Cha7Metrics.fieldHeight)
                    }
                    .buttonStyle(.plain)
                }
            }
            row("Status") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.online ? Cha7Palette.accent : Cha7Palette.danger)
                        .frame(width: 8, height: 8)
                        .shadow(color: model.online ? Cha7Palette.accent.opacity(0.25) : .clear,
                                radius: 3)
                    Text(model.statusText)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            notes("The web client never asks for this: a page is served from the server it talks to. cha7 starts again before a new address is used — the connection signs its proof over the address, so a new one is another server and not a redirect.",
                  serverNote)
        }
    }

    // ---------- this device ----------

    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            copyRow("Device id", account.deviceId, mono: true)
            HStack(spacing: 8) {
                Text("Forget this device")
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.text)
                Spacer(minLength: 0)
                if confirmForget {
                    Text("Keys and chats, gone from this Mac.")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                    Button(action: forget) {
                        Text("Forget").cha7Button(.danger)
                    }
                    .buttonStyle(.plain)
                    Button(action: { confirmForget = false }) {
                        Text("Keep").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                } else {
                    Button(action: { confirmForget = true }) {
                        Text("Forget…").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.myPub.isEmpty || account.forgotten)
                }
            }
            if account.forgotten {
                Text("This device forgot its account. Start cha7 again to make one, or bring a backup.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            // The clock, when it is off: the times in the chats are the
            // server's, so a message sent "now" looks an hour old.
            if let notice = model.clockNotice {
                notes(notice, nil)
            }
            notes("The chats go with the keys: every message on disk was sealed to this device, so without its key the chat can never be opened again. The server is told too (the `unlink` frame), and from then on it stops keeping messages for a forgotten device.",
                  nil)
        }
    }

    // ---------- the lock ----------

    /// The web's LockSettings: turn the lock on with a PIN, lock now, the
    /// auto-lock choice, change or remove the PIN, and the panic PIN. No
    /// biometric unlock: that one is not wired in this port yet.
    private var lockSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let rec = model.lockRecord {
                lockOnView(rec)
            } else {
                lockOffView
            }
            if !lockError.isEmpty {
                Text(lockError).font(Cha7Type.small).foregroundStyle(Cha7Palette.danger)
            }
            if !lockDone.isEmpty {
                Text(lockDone).font(Cha7Type.small).foregroundStyle(Cha7Palette.muted)
            }
            notes("With the lock on, cha7 asks for a PIN when it is opened — and when it is in the background for as long as you choose. The PIN is not stored: only its proof, derived the same way the web client derives it.",
                  nil)
        }
    }

    /// Off: the web's picture of what this buys, and the two fields.
    private var lockOffView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Off. With the lock on, cha7 asks for a PIN when it is opened, and what it keeps on this device is encrypted: message text, photos and files, names, your account key.")
                .font(Cha7Type.small)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
            pinFields()
            HStack(spacing: 8) {
                Button(action: turnOn) {
                    Text(lockBusy ? "Turning on…" : "Turn on the lock")
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(lockBusy || lockPin1.isEmpty || lockPin2.isEmpty)
            }
            Text("A forgotten PIN can't be reset: without it (or biometric unlock) the data on this device is lost.")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
    }

    /// On: the lock now button, the background-time choice, change/remove.
    private func lockOnView(_ rec: LockRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On. What cha7 keeps on this device is encrypted and opens with your PIN.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            Button(action: lockNow) {
                Text("Lock now").cha7Button(.ghost)
            }
            .buttonStyle(.plain)
            Text("Lock when cha7 was in the background:")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            ForEach(lockAfterChoices, id: \.ms) { choice in
                HStack(spacing: 8) {
                    Image(systemName: "circle")
                        .foregroundStyle(rec.after == choice.ms ? Cha7Palette.accent : Cha7Palette.muted)
                    Button {
                        setAutoLock(choice.ms)
                    } label: {
                        Text(choice.label)
                            .font(Cha7Type.body)
                            .foregroundStyle(rec.after == choice.ms ? Cha7Palette.text : Cha7Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                }
            }
            switch lockForm {
            case "pin":
                pinFields()
                HStack(spacing: 8) {
                    Button(action: changePin) {
                        Text(lockBusy ? "Changing…" : "Change PIN").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy || lockPin1.isEmpty || lockPin2.isEmpty)
                    Button(action: { lockForm = nil }) {
                        Text("Cancel").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                }
            case "panic":
                // The web's panic PIN: a second PIN for an emergency, typed on
                // the lock screen, that wipes this device at once.
                Text("A second PIN for an emergency. Typed on the lock screen, it deletes everything cha7 keeps on this device, at once and without asking, and the server forgets this device. The screen then looks like a new install. It must differ from your PIN. Other devices of yours and a backup file are not touched.")
                    .font(Cha7Type.small)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
                pinFields(first: "Panic PIN", second: "Panic PIN confirmation")
                HStack(spacing: 8) {
                    Button(action: setPanic) {
                        Text(lockBusy ? "Saving…" : (model.hasPanicPin ? "Change panic PIN" : "Set panic PIN"))
                            .cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy || lockPin1.isEmpty || lockPin2.isEmpty)
                    if model.hasPanicPin {
                        Button(role: .destructive, action: removePanic) {
                            Text(lockBusy ? "Removing…" : "Remove panic PIN").cha7Button(.danger)
                        }
                        .buttonStyle(.plain)
                        .disabled(lockBusy)
                    }
                    Button(action: { lockForm = nil }) {
                        Text("Cancel").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                }
            case "remove":
                Text("Removes the lock: what is stored on this device is decrypted again, and anyone holding it can open cha7.")
                    .font(Cha7Type.small)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
                HStack(spacing: 8) {
                    Button(role: .destructive, action: removeLock) {
                        Text(lockBusy ? "Removing…" : "Remove PIN").cha7Button(.danger)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                    Button(action: { lockForm = nil }) {
                        Text("Cancel").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                }
            default:
                HStack(spacing: 8) {
                    Button(action: { lockForm = "pin"; resetLockForm() }) {
                        Text("Change PIN").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                    Button(action: { lockForm = "remove"; resetLockForm() }) {
                        Text("Remove PIN").cha7Button(.danger)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                    Button(action: { lockForm = "panic"; resetLockForm() }) {
                        Text(model.hasPanicPin ? "Change Panic PIN" : "Add Panic PIN").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(lockBusy)
                }
            }
        }
    }

    private func pinFields(first: String = "PIN",
                             second: String = "PIN confirmation") -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(first)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                SecureField("Required", text: $lockPin1)
                    .cha7Field(monospaced: true)
                    .disabled(lockBusy)
                    .onSubmit { changePin() }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(second)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                SecureField("Required", text: $lockPin2)
                    .cha7Field(monospaced: true)
                    .disabled(lockBusy)
                    .onSubmit { changePin() }
            }
        }
    }

    private let lockAfterChoices = [
        (ms: 0, label: "Right away"),
        (ms: 60_000, label: "After 1 minute"),
        (ms: 5 * 60_000, label: "After 5 minutes"),
        (ms: 3_600_000, label: "After 1 hour"),
    ]

    private func turnOn() {
        runPinAction(action: { await model.turnOnLock(pin: lockPin1) }, success: "The lock is on.")
    }

    private func changePin() {
        runPinAction(action: { await model.changePin(to: lockPin1) }, success: "PIN changed.")
    }

    /// The shared shape of "Turn on the lock" and "Change PIN": the two fields,
    /// the problem words on failure, the success line on the right pin.
    private func runPinAction(action: @escaping () async -> String?, success: String) {
        let problem = AppModel.pinsProblem(lockPin1)
            ?? (lockPin1 != lockPin2 ? "The two PINs don't match." : nil)
        if let problem {
            lockError = problem
            return
        }
        runLockAction(action, success: success)
    }

    private func removeLock() {
        // Confirmation is the form itself: two buttons, one of them red.
        runLockAction({ await model.removeLock(); return nil }, success: "The lock is off.")
    }

    /// The panic PIN is set or changed. The model answers with the reason it
    /// was refused for, or with nothing when it was taken.
    private func setPanic() {
        guard lockPin1 == lockPin2 else {
            lockError = "The two PINs don't match."
            return
        }
        lockBusy = true
        lockError = ""
        lockDone = ""
        Task {
            let refusal = await model.setPanicPin(lockPin1)
            lockBusy = false
            if let refusal {
                lockError = refusal
                return
            }
            lockDone = "The panic PIN is set."
            lockForm = nil
            resetLockForm()
        }
    }

    /// The panic PIN is taken away.
    private func removePanic() {
        lockBusy = true
        lockError = ""
        lockDone = ""
        Task {
            let refusal = await model.removePanicPin()
            lockBusy = false
            if let refusal {
                lockError = refusal
                return
            }
            lockDone = "The panic PIN is removed."
            lockForm = nil
            resetLockForm()
        }
    }

    private func lockNow() {
        model.lockNow()
    }

    private func setAutoLock(_ ms: Int) {
        Task { await model.setAutoLockAfter(ms) }
    }

    private func resetLockForm() {
        lockPin1 = ""
        lockPin2 = ""
        lockError = ""
        lockDone = ""
    }

    private func runLockAction(_ what: @escaping () async -> String?, success: String) {
        lockBusy = true
        lockError = ""
        lockDone = ""
        Task {
            let failure = await what()
            lockBusy = false
            if let failure {
                lockError = failure
                return
            }
            lockDone = success
            lockForm = nil
            resetLockForm()
        }
    }

    // ---------- the parts ----------

    /// A machine's string, with a Copy: the key, the link, the device id. A
    /// person needs to be able to select them (they are the things support
    /// asks for), so they are selectable text, not a label.
    private func copyRow(_ title: String, _ value: String, mono: Bool = false) -> some View {
        row(title) {
            HStack(spacing: 8) {
                Text(value.isEmpty ? "—" : value)
                    .font(mono ? Cha7Type.small.monospaced() : Cha7Type.small)
                    .monospacedDigit()
                    .foregroundStyle(Cha7Palette.muted)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260, alignment: .leading)
                    .help(value)
                Button(action: { copy(value, as: title) }) {
                    Text(copied == title ? "Copied" : "Copy").cha7Button(.link)
                }
                .buttonStyle(.plain)
                .disabled(value.isEmpty)
            }
        }
    }

    /// The note under a card's rows: the line that explains the rule, then
    /// whatever the last Save said when it refused.
    @ViewBuilder private func notes(_ text: String, _ refused: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.leading)
            if let refused {
                Text(refused)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.danger)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // ---------- what the rows do ----------

    /// The account's facts come from the store, not from the window, so the
    /// window asks once when it opens.
    private func load() async {
        await model.loadAccountFacts()
        name = model.myName
        server = model.origin
    }

    private func saveName() {
        Task {
            nameNote = await model.saveName(name)
            // The field shows what was stored, not what was typed.
            name = model.myName
        }
    }

    private func saveServer() {
        Task {
            serverNote = await model.saveOrigin(server)
            server = model.origin
        }
    }

    private func forget() {
        confirmForget = false
        Task {
            await model.forgetThisDevice()
            name = ""
            server = model.origin
        }
    }

    /// Onto the pasteboard, with a word on the button that goes away by itself:
    /// a silent Copy is indistinguishable from a dead button.
    private func copy(_ text: String, as what: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        copied = what
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copied == what { copied = nil }
        }
    }

    /// An account's date: the day and the time it was made — the moment a
    /// person is comparing against a backup.
    private func when(_ ms: Double?) -> String {
        guard let ms else { return "unknown" }
        return Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened)
    }
}

// ---------- the window's wiring ----------

/// The two facts the batch planner needs and only the window knows: which chat
/// is on the screen, and whether anyone is looking at it.
///
/// `scenePhase` is SwiftUI's `visibilitychange`. Its `.inactive` is deliberately
/// NOT enough on its own: with two windows of one app — cha7 and the settings
/// sheet — the window that is not key reports `.inactive` while the person is
/// still in cha7, and a background tab is a different thing from a window that
/// is merely not key. So the phase says background only when the window is gone
/// from the screen, and AppKit's own idea of who is frontmost says the rest.
/// Both are true when they fire, which is why the one asked last is the one
/// believed.
private struct Cha7LifecycleModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        return content
            .onChange(of: phase) { _, now in
                let hidden = now == .background || !NSApp.isActive
                model.setBackground(hidden)
                // Auto-lock: the web's onHidden/onShown, after the flag that
                // sets the driver's picture.
                model.noteBackground(hidden)
            }
            .onChange(of: model.openPeer) { _, _ in
                Task { await model.updateBatchInputs() }
            }
            .task {
                model.watchAppActivation()
                // An app started from a terminal, or as an accessory, is not in
                // front: the first messages of that session are unread.
                model.setBackground(!NSApp.isActive)
                model.noteBackground(!NSApp.isActive)
                await model.updateBatchInputs()
            }
            // The lock gate: the same overlay the web's reload shows, covered over
            // everything — the chat, the settings sheet's toolbar button,
            // the status line.
            .overlay {
                if model.locked {
                    LockScreen()
                        .environmentObject(model)
                }
            }
    }
}

/// The settings, and ⌘,, to reach them.
///
/// A sheet, because the app's scenes are not this file's to edit: a
/// `Settings { SettingsView() }` scene in `Cha7App.swift` does the same job with
/// macOS's own window and its own ⌘,,, and then this modifier is only the
/// button's target.
private struct Cha7SettingsModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AppModel.settingsState

    func body(content: Content) -> some View {
        // ⌘,, the one shortcut a settings window has by convention. A view
        // button carries the key equivalent without being seen: the menu
        // bar's copy of it belongs to a `Settings` scene, which this app
        // does not have. While the lock is on the settings button stands
        // down — the web shows the lock screen, which takes the whole window.
        let isLocked = model.locked
        return content
            .sheet(isPresented: $account.shown) {
                SettingsView()
                    .environmentObject(model)
            }
            .background(
                Button("Settings…") { if !isLocked { account.shown = true } }
                    .keyboardShortcut(",", modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            )
    }
}

extension View {
    /// Tell the driver which chat is open and whether the app is in front.
    /// Apply it to the window's root, after `.environmentObject(model)`.
    func cha7Lifecycle() -> some View {
        modifier(Cha7LifecycleModifier())
    }

    /// The settings sheet, and ⌘, to open it. Same place, same order.
    func cha7Settings() -> some View {
        modifier(Cha7SettingsModifier())
    }
}

/// The gear that opens the settings, for a toolbar: the web's gear in the
/// corner of its header, where macOS puts such things.
struct SettingsToolbarButton: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AppModel.settingsState

    var body: some View {
        Button {
            if !model.locked { account.shown = true }
        } label: {
            Image(systemName: "gearshape")
        }
        .help("Settings… (⌘,)")
    }
}
