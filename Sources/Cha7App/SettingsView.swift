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

    var body: some View {
        Form {
            accountSection
            usageSection
            serverSection
            deviceSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 340)
        .task { await load() }
    }

    // ---------- the account ----------

    private var accountSection: some View {
        Section {
            LabeledContent("Name") {
                HStack(spacing: 8) {
                    TextField("Your name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .disabled(account.forgotten)
                        .onSubmit { saveName() }
                    Button("Save", action: saveName)
                        .disabled(account.forgotten)
                }
            }
            copyRow("This device's key", model.myPub, mono: true)
            copyRow("My contact link", contactLink)
            LabeledContent("Made") {
                Text(when(account.createdMs))
                    .foregroundStyle(account.createdMs == nil ? .secondary : .primary)
            }
            if let backup = account.backedUpAtMs {
                LabeledContent("Last backup") { Text(when(backup)) }
            }
        } header: {
            Text("Account")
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
                    TextField("https://…", text: $server)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .onSubmit { saveServer() }
                    Button("Save", action: saveServer)
                }
            }
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.online ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(model.statusText)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Server")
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
                Spacer(minLength: 0)
                if confirmForget {
                    Text("Keys and chats, gone from this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Forget") { forget() }
                    Button("Keep") { confirmForget = false }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Forget…") { confirmForget = true }
                        .disabled(model.myPub.isEmpty || account.forgotten)
                }
            }
            if account.forgotten {
                Text("This device forgot its account. Start cha7 again to make one, or bring a backup.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("This device")
        } footer: {
            notes("The chats go with the keys: every message on disk was sealed to this device, so without its key the chat can never be opened again. What is missing is the server's half — the web tells it (the `unlink` frame) and the server stops keeping messages for a forgotten device. That is not wired here yet, so until it is, the server keeps this device on the account and stores what arrives for it.",
                  nil)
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
                    .font(mono ? .caption.monospaced() : .caption)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260, alignment: .leading)
                    .help(value)
                Button(copied == title ? "Copied" : "Copy") { copy(value, as: title) }
                    .disabled(value.isEmpty)
            }
        }
    }

    /// The footer of a section: the line that explains the rule, then whatever
    /// the last Save said when it refused.
    ///
    /// Leading, across the whole width: a `Form` hands a trailing edge to
    /// whatever is not a row, and three lines of right-aligned prose are three
    /// lines whose left edges do not line up — the one thing a paragraph needs.
    @ViewBuilder private func notes(_ text: String, _ refused: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.caption).foregroundStyle(.secondary)
            if let refused { Text(refused).font(.caption).foregroundStyle(.red) }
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
        content
            .onChange(of: phase) { _, now in
                model.setBackground(now == .background || !NSApp.isActive)
            }
            .onChange(of: model.openPeer) { _, _ in
                Task { await model.updateBatchInputs() }
            }
            .task {
                model.watchAppActivation()
                // An app started from a terminal, or as an accessory, is not in
                // front: the first messages of that session are unread.
                model.setBackground(!NSApp.isActive)
                await model.updateBatchInputs()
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
        content
            .sheet(isPresented: $account.shown) {
                SettingsView()
                    .environmentObject(model)
            }
            // ⌘,, the one shortcut a settings window has by convention. A view
            // button carries the key equivalent without being seen: the menu
            // bar's copy of it belongs to a `Settings` scene, which this app
            // does not have.
            .background(
                Button("Settings…") { account.shown = true }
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
    @ObservedObject private var account = AppModel.settingsState

    var body: some View {
        Button {
            account.shown = true
        } label: {
            Image(systemName: "gearshape")
        }
        .help("Settings… (⌘,)")
    }
}
