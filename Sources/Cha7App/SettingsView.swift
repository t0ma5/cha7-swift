// Settings: the account, the server, and the app's life.
//
// The web client's Settings is a pane with six tabs, and most of them are about
// things the browser owns — push, storage, the PWA install, the admin's server
// knobs. What a person actually needs on a Mac is the short version of two of
// them: which account is this (my name, my key, when it was made, how to stop
// being it) and which server does it live on. Those are the two sections here.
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

    var body: some View {
        Form {
            accountSection
            backupSection
            lockSection
            storageSection
            usageSection
            serverSection
            deviceSection
        }
        .formStyle(.grouped)
        .background(Cha7Palette.bg)
        // The sheet is the size of its content, up to a window that fits the
        // screen: the Form scrolls when there is more than that.
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, maxHeight: 900)
        .task { await load() }
    }

    // ---------- the account ----------

    private var accountSection: some View {
        Section {
            LabeledContent("Name") {
                HStack(spacing: 8) {
                    TextField(name.isEmpty ? "Your name" : "", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .frame(height: Cha7Metrics.fieldHeight)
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
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            copyRow("This device's key", model.myPub, mono: true)
            copyRow("My contact link", contactLink, mono: true)
            LabeledContent("Made") {
                Text(when(account.createdMs))
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let backup = account.backedUpAtMs {
                LabeledContent("Last backup") {
                    Text(when(backup))
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
        } header: {
            Text("Account").font(Cha7Type.heading).foregroundStyle(Cha7Palette.text)
        } footer: {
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

    // ---------- backup ----------

    private var backupSection: some View {
        BackupSection()
    }

    // ---------- usage today ----------

    /// This server's own usage numbers: this account's use against the
    /// Free plan's limits, and this instance's own numbers. It fetches when
    /// the window opens, and the Refresh button asks again.
    private var usageSection: some View {
        Section {
            UsageView()
        }
    }

    // ---------- the server ----------

    private var serverSection: some View {
        Section {
            LabeledContent("Address") {
                HStack(spacing: 8) {
                    TextField(server.isEmpty ? "https://…" : "", text: $server)
                        .textFieldStyle(.roundedBorder)
                        .frame(height: Cha7Metrics.fieldHeight)
                        .frame(maxWidth: 220, alignment: .leading)
                        .onSubmit { saveServer() }
                    Button(action: saveServer) {
                        Text("Save")
                            .cha7Button(.primary)
                            .frame(height: Cha7Metrics.fieldHeight)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.online ? Cha7Palette.accent : Cha7Palette.muted)
                        .frame(width: 7, height: 7)
                    Text(model.statusText)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
        } header: {
            Text("Server").font(Cha7Type.heading).foregroundStyle(Cha7Palette.text)
        } footer: {
            notes("The web client never asks for this: a page is served from the server it talks to. cha7 starts again before a new address is used — the connection signs its proof over the address, so a new one is another server and not a redirect.",
                  serverNote)
        }
    }

    // ---------- this device ----------

    private var deviceSection: some View {
        Section {
            copyRow("Device id", account.deviceId, mono: true)
            HStack(spacing: 8) {
                Text("Forget this device")
                    .font(Cha7Type.bodyMedium)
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
        } header: {
            Text("This device").font(Cha7Type.heading).foregroundStyle(Cha7Palette.text)
        } footer: {
            notes("The chats go with the keys: every message on disk was sealed to this device, so without its key the chat can never be opened again. What is missing is the server's half — the web tells it (the `unlink` frame) and the server stops keeping messages for a forgotten device. That is not wired here yet, so until it is, the server keeps this device on the account and stores what arrives for it.",
                  nil)
        }
    }

    // ---------- the lock ----------

    /// The web's LockSettings: turn the lock on with a PIN, lock now, the
    /// auto-lock choice, change or remove the PIN. No biometric unlock,
    /// no panic PIN: those are not wired in this port yet.
    private var lockSection: some View {
        Section {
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
        } header: {
            Text("App lock").font(Cha7Type.heading).foregroundStyle(Cha7Palette.text)
        } footer: {
            notes("With the lock on, cha7 asks for a PIN when it is opened — and when it is in the background for as long as you choose. The PIN is not stored: only its proof, derived the same way the web client derives it.", nil)
        }
    }

    /// Off: the web's picture of what this buys, and the two fields.
    private var lockOffView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Off. With the lock on, cha7 asks for a PIN when it is opened, and what it keeps on this device is encrypted: message text, photos and files, names, your account key.")
                .font(Cha7Type.small)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
            pinFields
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
                pinFields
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
                }
            }
        }
    }

    private var pinFields: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text("PIN")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                SecureField("Required", text: $lockPin1)
                    .textFieldStyle(.roundedBorder)
                    .frame(height: Cha7Metrics.fieldHeight)
                    .disabled(lockBusy)
                    .onSubmit { changePin() }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("PIN confirmation")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                SecureField("Required", text: $lockPin2)
                    .textFieldStyle(.roundedBorder)
                    .frame(height: Cha7Metrics.fieldHeight)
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

    // ---------- storage ----------

    private var storageSection: some View {
        Section {
            StorageView()
        } header: {
            Text("Storage").font(Cha7Type.heading).foregroundStyle(Cha7Palette.text)
        }
    }

    // ---------- the parts ----------

    /// A machine's string, with a Copy: the key, the link, the device id. A
    /// person needs to be able to select them (they are the things support
    /// asks for), so they are selectable text, not a label.
    private func copyRow(_ title: String, _ value: String, mono: Bool = false) -> some View {
        LabeledContent(title) {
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
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// The footer of a section: the line that explains the rule, then whatever
    /// the last Save said when it refused.
    ///
    /// Leading, across the whole width: a `Form` hands a trailing edge to
    /// whatever is not a row, and three lines of right-aligned prose are three
    /// lines whose left edges do not line up — the one thing a paragraph needs.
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

/// The settings, and ⌘, to reach them.
///
/// A sheet, because the app's scenes are not this file's to edit: a
/// `Settings { SettingsView() }` scene in `Cha7App.swift` does the same job with
/// macOS's own window and its own ⌘,, and then this modifier is only the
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
