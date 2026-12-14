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

/// The photo in the editor, waiting (the sheet's own item).
struct AvatarEdit: Identifiable {
    let data: Data
    var id: String { "avatar" }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AppModel.settingsState
    /// The "No backup yet" reminder: it asks for the backup card to be shown.
    @ObservedObject private var reminder = AppModel.backupReminderState
    /// The card the window is scrolled to (the reminder's "Backup file").
    @State private var scrolledTo: String?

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
    /// What the system said when the finger could not be set up.
    @State private var biometricNote: String?
    // ---------- the devices ----------

    /// The account's devices: the list, the "forget" of another one, and
    /// the link that brings a new device in (the web's `Devices.svelte`).
    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Devices")
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.text)
                Spacer(minLength: 0)
                Button {
                    devices.shown = true
                } label: {
                    Text("Manage…").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
                .help("Every device of this account holds every message, sealed to its own key. A device can be forgotten here, and a new one can be brought in with a link and its code.")
            }
        }
    }
    // ---------- the invite ----------

    /// The web's invite card: one link that creates the account of the
    /// other person and connects the two.
    private var inviteSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                FaIcon("add-user", size: 13.6)
                    .foregroundStyle(Cha7Palette.muted)
                Text("Invite someone")
                    .font(Cha7Type.heading)
                    .foregroundStyle(Cha7Palette.text)
            }
            if let link = invite.link {
                VStack(alignment: .leading, spacing: 8) {
                    Text(link.link)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(link.link)
                    Button {
                        copy(link.link, as: "Invite link")
                    } label: {
                        Text(copied == "Invite link" ? "Copied" : "Copy").cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    Text("Expires " + inviteExpiry(link.exp) + ".")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                makeInvite()
            } label: {
                Text(inviteButtonTitle)
                    .cha7Button(.primary)
            }
            .buttonStyle(.plain)
            .disabled(invite.busy)
            .help("One link does it all: it creates their account and connects you two. Each link works once and expires in 7 days. Send it privately to one person."
                 + (isAdmin ? "" : " You can have 3 open invites, 5 a day; the admin sees who invited whom."))
            if !invite.error.isEmpty {
                Text(invite.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The words of the invite button.
    ///
    /// One piece at a time: the nested ternary in one line was more than the
    /// compiler could type-check in time.
    private var inviteButtonTitle: String {
        if invite.busy { return "Creating…" }
        if invite.link == nil { return "Create invite link" }
        return "Create another"
    }

    /// The invite is made: the link goes to one person, in private.
    private func makeInvite() {
        Task {
            if case .failure(let failure) = await model.createInviteLink() {
                InviteState.shared.error = failure.message
            }
        }
    }

    /// The day the invite dies, as the web writes it.
    private func inviteExpiry(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened)
    }

    // ---------- the admin's screen ----------

    /// The web's admin tab, in a window of its own: the settings of the
    /// server, the members of the account and the invites nobody has used.
    private var adminSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Admin")
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.text)
                Spacer(minLength: 0)
                Button {
                    AdminState.shared.shown = true
                } label: {
                    Text("Manage\u{2026}").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
                .help("The settings of the server, the members of this account and the invites nobody has used yet. Only the admin's account has this.")
            }
        }
    }

    // ---------- deleting the account ----------

    /// The web's "Delete my account": the words, the word to type, and the
    /// button that only comes alive when the word is right.
    private var deleteAccountSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isAdmin {
                Text("The admin account can't be deleted: nobody could invite new members after that.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            } else {
                TextField("Type DELETE to confirm", text: $deleteText)
                    .cha7Field()
                    .frame(maxWidth: 220, alignment: .leading)
                HStack(spacing: 8) {
                    Button(action: deleteAccount) {
                        Text(deleteBusy ? "Deleting…" : "Delete my account")
                            .cha7Button(.danger)
                    }
                    .buttonStyle(.plain)
                    .disabled(deleteText != "DELETE" || deleteBusy)
                    .help("Ends your membership, wipes your inbox on the server, and erases your account and all chats from this Mac. Contacts can't message you any more. This can't be undone; a backup file won't bring the account back.")
                    Spacer(minLength: 0)
                }
                if let deleteError {
                    Text(deleteError)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.danger)
                }
            }
        }
    }

    /// Whether this account is the admin's (the web's `me.admin`).
    private var isAdmin: Bool { account.isAdmin }

    /// Deletes the account: the server's half, and then this device's.
    private func deleteAccount() {
        guard !deleteBusy else { return }
        deleteBusy = true
        deleteError = nil
        Task {
            if let failure = await model.deleteAccount() {
                deleteError = failure
                deleteBusy = false
            }
            // The account is gone: the settings window goes with it.
        }
    }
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
    /// What is typed in the delete box: the word DELETE, or something else.
    @State private var deleteText: String = ""
    /// While the account is being deleted.
    @State private var deleteBusy = false
    /// What the server said when it refused.
    @State private var deleteError: String?
    /// The devices screen, open.
    @ObservedObject private var devices = DevicesState.shared
    // ---------- the invite ----------
    /// The invite card's own state (the link, the work and the refusal).
    @ObservedObject private var invite = InviteState.shared
    /// The admin's panel, open.
    @ObservedObject private var admin = AdminState.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    group("Account") { accountSection }
                    group("Backup") { backupSection }
                    group("Notifications") { notificationsSection }
                    group("Privacy") { privacySection }
                    group("Text size") { textSizeSection }
                    group("Photos, videos, audio and files") { autoDownloadSection }
                    group("Disappearing messages") { defaultTimerSection }
                    group("App lock", help: "With the lock on, cha7 asks for a PIN when it is opened — and when it is in the background for as long as you choose.") { lockSection }
                    group("Storage") { StorageView() }
                    group("Usage") { UsageView() }
                    group("Server") { serverSection }
                    group("This device") { deviceSection }
                    group("Delete my account") { deleteAccountSection }
                    group("Devices") { devicesSection }
                    group("Invite someone") { inviteSection }
                        .id("invite")
                    // The web's admin tab only exists for the admin's account.
                    if isAdmin {
                        group("Admin") { adminSection }
                    }
                }
                .padding(16)
            }
            // The card the reminder asked for (the web's `mePanel = 'backup'`).
            .scrollPosition(id: $scrolledTo, anchor: .top)
            // The rules that are read once: at the foot of the window, where
            // they do not get in the way of the rows above.
            SettingsFooter(rules: footerRules)
        }
        .background(Cha7Palette.bg)
        // The sheet is the size of its content, up to a window that fits the
        // screen: the cards scroll when there is more than that.
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, maxHeight: 900)
        .task { await load() }
        // The devices screen (the list, the link, and the log).
        .sheet(isPresented: Binding(get: { devices.shown }, set: { devices.shown = $0 })) {
            DevicesView()
                .environmentObject(model)
        }
        // The admin's screen (the settings of the server, the members and
        // the open invites).
        .sheet(isPresented: Binding(get: { admin.shown }, set: { admin.shown = $0 })) {
            AdminView()
                .environmentObject(model)
        }
        // The photo editor: the square crop of a profile photo.
        .sheet(item: Binding(
            get: { editingAvatar.map { AvatarEdit(data: $0) } },
            set: { if $0 == nil { editingAvatar = nil } })) { item in
            PhotoEditorView(source: item.data, avatar: true,
                           onAvatar: { encoded in
                               editingAvatar = nil
                               Task { await model.setAvatar(encoded) }
                           },
                           onCancel: { editingAvatar = nil })
        }
        // The reminder's "Backup file": the backup card is shown, not just
        // the window (the web's `mePanel = 'backup'`).
        .onAppear { showBackupCard() }
        .onChange(of: reminder.showBackup) { _, _ in showBackupCard() }
        // And a card the window is asked to scroll to (the invite one).
        .onChange(of: account.scrollTo) { _, id in
            if let id { scrolledTo = id }
        }
    }

    // ---------- the backup group ----------

    /// The web's own paragraph above the backup cards (Home.svelte:979-982)
    /// and the cards themselves.
    ///
    /// The paragraph is the web's: the account is only on this device, and a
    /// backup is the only way back — and the best backup is both ways, a
    /// passkey and a file.
    private var backupSection: some View {
        BackupSection()
            .id("backup")
    }

    /// Shows the backup card: the reminder's "Backup file" button asks for it.
    private func showBackupCard() {
        guard reminder.showBackup else { return }
        reminder.showBackup = false
        scrolledTo = "backup"
    }

    // ---------- the rules at the foot ----------

    /// The rules that are read once, at the foot of the window.
    ///
    /// The web puts each of them next to the row it belongs to. On macOS
    /// the foot of the window is the place for them: they are read once, and
    /// then they do not get in the way. The security ones are never hidden.
    private var footerRules: [String] {
        var rules: [String] = []
        // The account is only on this device: the backup is the only way
        // back, and nobody can recover it.
        rules.append("Your account exists only on this device. If cha7 data is cleared or the Mac is lost, a backup is the only way back. Save one, ideally both: a passkey in your Keychain, and a file. Nobody can recover it.")
        // The PIN: only its proof is kept, never the PIN itself.
        rules.append("The PIN is not stored: only its proof, derived the same way the web client derives it.")
        // The local database: encrypted while the lock is on, plain while it
        // is off (the same rule as the web client).
        rules.append(model.lockRecord == nil
                     ? "The database on this Mac is encrypted while the lock is on: the rows are sealed with a key the PIN gives, and the text never reaches the file. With the lock off, the file is plain, like the web client's."
                     : "The messages on this Mac are encrypted while the lock is on: the rows are sealed with a key the PIN gives, and the text never reaches the file.")
        // The invite: it goes to one person, in private.
        rules.append("It is not stored anywhere else: copy it now.")
        return rules
    }

    // ---------- the cards ----------

    /// One group: the web's `.group` (Home.svelte:1460) — a name in capitals
    /// over a bordered card, with the card's own rows 16 px apart.
    private func group<C: View>(_ title: String,
                                help: String? = nil,
                                @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            groupTitle(title, help)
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

    /// The name of a group, with the "why" it may carry.
    ///
    /// The name is what the window shows; the tooltip is where the reason
    /// for the group goes, when it has one.
    @ViewBuilder
    private func groupTitle(_ title: String, _ help: String?) -> some View {
        if let help, !help.isEmpty {
            Text(title)
                .font(Cha7Type.cardTitle)
                .tracking(0.69)
                .textCase(.uppercase)
                .foregroundStyle(Cha7Palette.muted)
                .padding(.horizontal, 6)
                .help(help)
        } else {
            Text(title)
                .font(Cha7Type.cardTitle)
                .tracking(0.69)
                .textCase(.uppercase)
                .foregroundStyle(Cha7Palette.muted)
                .padding(.horizontal, 6)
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
                        .help("The name is what other people see, on their screen. It is kept to \(Names.maxNameChars) characters with no line breaks and it travels inside every message, so a name the protocol cannot say is refused here rather than in someone's chat.")
                    Button(action: saveName) {
                        Text("Save")
                            .cha7Button(.primary)
                            .frame(height: Cha7Metrics.fieldHeight)
                    }
                    .buttonStyle(.plain)
                    .disabled(account.forgotten)
                }
            }
            // What the last Save refused: the error stays next to the row.
            refusal(nameNote)
            copyRow("This device's key", model.myPub, mono: true)
            copyRow("My contact link", contactLink, mono: true)
            // The code of my own link, as the web's "My link" tab draws it:
            // a friend scans it with their phone's camera.
            contactQR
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
            // The profile photo: a small square that everybody who knows me
            // sees. The web has it in the same place.
            avatarRow
        }
    }

    /// The profile photo: the picture on the left, and the two buttons.
    private var avatarRow: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Cha7Palette.panel2)
                    .frame(width: 64, height: 64)
                if let img = model.myAvatar, let data = Base64URL.decode(img),
                   let ns = NSImage(data: data) {
                    Image(nsImage: ns)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(Circle())
                } else {
                    Text(String(model.myName.prefix(1)).uppercased())
                        .font(Cha7Type.avatar)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            .frame(width: 64, height: 64)
            HStack(spacing: 8) {
                Button("Change photo…") { pickAvatar() }
                    .buttonStyle(.plain)
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.accent)
                    .help("Shared only with your contacts, end-to-end encrypted, like a message; the server never sees it.")
                if model.myAvatar != nil {
                    Button("Remove") {
                        Task { await model.removeAvatar() }
                    }
                    .buttonStyle(.plain)
                    .font(Cha7Type.body)
                    .foregroundStyle(Cha7Palette.danger)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 72)
    }

    /// The file of the new photo.
    private func pickAvatar() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Set"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The editor: a square crop and a turn, the web's own two tools for
        // a profile photo.
        guard let data = try? Data(contentsOf: url) else { return }
        editingAvatar = data
    }

    /// The avatar in the editor, waiting.
    @State private var editingAvatar: Data?

    /// My contact link, as the web writes it: this server, this key, this name.
    /// It is what a friend pastes to add me.
    private var contactLink: String {
        guard !model.myPub.isEmpty else { return "" }
        return "\(model.origin)/#\(ContactLink.contactFragment(pub: model.myPub, name: model.myName))"
    }

    /// My contact link, as a picture: the system's own generator
    /// (`Cha7QR`), the same code the safety number's screen uses.
    @ViewBuilder
    private var contactQR: some View {
        if let image = Cha7QR.image(for: contactLink) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: 180, height: 180)
                .padding(8)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                .accessibilityLabel("My contact link as a code")
        }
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
                    .help("Works while cha7 is open (also minimized). When the app is fully closed, nothing arrives until you open it. Text preview is off by default.")
            }
            row("Show message text in notifications") {
                Cha7Switch(isOn: $model.notifyPreview)
                    .disabled(!model.notifyEnabled)
                    .help("Works while cha7 is open (also minimized). When the app is fully closed, nothing arrives until you open it. Text preview is off by default.")
            }
            // What the system said when it refused: the error stays visible.
            refusal(notifyNote)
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
                    .help("On: photos in chats stay blurred until you tap one, so nobody sees them over your shoulder. Kept on this device.")
            }
            row("Send read receipts") {
                Cha7Switch(isOn: $model.readReceipts)
                    .help("Off: contacts see your messages as delivered, never as read, and you don't see when they read yours either. Kept on this device.")
            }
            row("Read receipts in groups") {
                Cha7Switch(isOn: Binding(
                    get: { model.readReceipts && model.groupReadReceipts },
                    set: { model.groupReadReceipts = $0 }), disabled: !model.readReceipts)
                    .help("Off: group members see your messages as delivered, not as read, and you don't see when they read yours. Saves requests on the server. Kept on this device.")
            }
            row("Hide message previews in the chat list") {
                Cha7Switch(isOn: $model.hidePreviews)
                    .help("On: the chat list shows names, \u{201C}New message\u{201D} and unread counts only: no text, no \u{201C}Photo\u{201D}, no file names. Kept on this device.")
            }
            row("P2P chat and calls: relay only") {
                Cha7Switch(isOn: $model.relayOnly)
                    .help("On: P2P chats and calls always go through a relay, so contacts never see your IP address. A little slower, and none starts while the relay is unavailable. Turning it on ends an open P2P chat or call. Kept on this device.")
            }
            row("Hide cha7 in the app switcher") {
                Cha7Switch(isOn: Binding(
                    get: { SwitcherState.shared.hideInSwitcher },
                    set: { SwitcherState.shared.set($0) }))
                    .help("On: while cha7 is in the background, the system keeps no picture of its chats. Kept on this device.")
            }
        }
    }

    // ---------- the text size ----------

    /// The three sizes, each written at the size it gives (the web's
    /// `.sizes`): the current choice must not change how the choices look.
    private var textSizeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 4) {
                ForEach(Cha7TextSize.allCases, id: \.rawValue) { size in
                    Button {
                        model.setTextSize(size)
                    } label: {
                        Text(size.label)
                            .font(.custom(Cha7Font.family, size: size.buttonSize).weight(.semibold))
                            .foregroundStyle(model.textSize == size ? Cha7Palette.text : Cha7Palette.muted)
                            .frame(maxWidth: .infinity)
                            .frame(height: Cha7Metrics.controlHeight)
                            .background(model.textSize == size ? Cha7Palette.panel2 : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("The size of text in the whole app. Kept on this device.")
                }
            }
            .padding(4)
            .background(Cha7Palette.panel)
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                .strokeBorder(Cha7Palette.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        }
    }

    // ---------- the automatic download ----------

    /// The three choices, as the web's own: a radio each, and the one that
    /// is in force is the one marked.
    private var autoDownloadSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Download received files by themselves:")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
            ForEach(AutoDownload.allCases, id: \.rawValue) { choice in
                Button {
                    model.setAutoDownload(choice)
                } label: {
                    HStack(spacing: 12) {
                        FaRadio(on: model.autoDownload == choice, size: 16)
                            .foregroundStyle(model.autoDownload == choice ? Cha7Palette.accent : Cha7Palette.muted)
                        Text(choice.label)
                            .font(Cha7Type.body)
                            .foregroundStyle(Cha7Palette.text)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: Cha7Metrics.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Files that wait show their size; tap to load them. Useful on a metered connection: a Mac should not be made to pull a 20 MB video without being asked. A waiting file stays on the server as long as the server keeps it, and then it is gone.")
            }
        }
    }

    // ---------- the disappearing messages ----------

    /// The timer a new chat starts with (the web's "Default timer for new
    /// chats"): the four choices, as radios.
    private var defaultTimerSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Cha7Expire.choices, id: \.ttl) { choice in
                Button {
                    model.setDefaultTimer(choice.ttl)
                } label: {
                    HStack(spacing: 12) {
                        FaRadio(on: model.defaultTimer == choice.ttl, size: 16)
                            .foregroundStyle(model.defaultTimer == choice.ttl ? Cha7Palette.accent : Cha7Palette.muted)
                        Text(choice.label)
                            .font(Cha7Type.body)
                            .foregroundStyle(Cha7Palette.text)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: Cha7Metrics.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New chats start with this timer. The messages of a chat with a timer are deleted by every device that holds them, one hour, one day or one week after they were sent. Chats that already exist keep the timer they have. Kept on this device.")
            }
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
                        .help("The web client never asks for this: a page is served from the server it talks to. cha7 starts again before a new address is used — the connection signs its proof over the address, so a new one is another server and not a redirect.")
                    Button(action: saveServer) {
                        Text("Save")
                            .cha7Button(.primary)
                            .frame(height: Cha7Metrics.fieldHeight)
                    }
                    .buttonStyle(.plain)
                }
            }
            // What the server said when it refused: the error stays next to
            // the row it belongs to.
            refusal(serverNote)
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
                    .help("The chats go with the keys: every message on disk was sealed to this device, so without its key the chat can never be opened again. The server is told too (the 'unlink' frame), and from then on it stops keeping messages for a forgotten device.")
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
                notes(notice)
            }
            // The server that keeps refusing this device: the app stops
            // asking by itself for a quarter of an hour.
            if let notice = model.refusalNotice {
                notes(notice)
            }
            // The server that asked this device to wait: nothing goes out
            // for that inbox until then.
            if let notice = model.holdNotice {
                notes(notice)
            }
        }
    }

    // ---------- the lock ----------

    /// The web's LockSettings: turn the lock on with a PIN, lock now, the
    /// auto-lock choice, change or remove the PIN, and the panic PIN. And
    /// the finger that opens it: the web's biometric unlock is a passkey
    /// with the PRF extension, and here it is the system's own gate
    /// (Touch ID, Face ID) over a secret kept in the Keychain
    /// (AppModel+LockBiometrics.swift).
    private var lockSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The web's progress row (LockSettings.svelte:138-140): while the
            // lock is being turned on or taken off, this is the whole panel.
            if let migration = model.lockMigration {
                Text(migration == .removing
                     ? "Removing the lock… keep cha7 open."
                     : "Encrypting what is stored here… keep cha7 open.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                ProgressView(value: model.lockMigrationProgress ?? 0)
                if let error = model.lockMigrationError {
                    Text(error).font(Cha7Type.small).foregroundStyle(Cha7Palette.danger)
                }
            } else if let rec = model.lockRecord {
                lockOnView(rec)
                biometricRow
            } else {
                lockOffView
            }
            if !lockError.isEmpty {
                Text(lockError).font(Cha7Type.small).foregroundStyle(Cha7Palette.danger)
            }
            if !lockDone.isEmpty {
                Text(lockDone).font(Cha7Type.small).foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    /// The finger that opens the lock, next to the PIN.
    ///
    /// The system's own gate: the secret lives in the Keychain and only the
    /// finger (or the password of the Mac) releases it. Without a lock
    /// there is nothing to open, so the row only shows when the lock is on.
    private var biometricRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Unlock with \(biometryTitle)") {
                Cha7Switch(isOn: Binding(get: { model.biometricUnlockOn }, set: { on in
                    if on {
                        Task { await enableBiometricUnlock() }
                    } else {
                        model.disableBiometricUnlock()
                        biometricNote = nil
                    }
                }))
                .disabled(!biometryAvailable)
                .help("On: the lock opens with the finger of this Mac, and the PIN is only for the case the finger is not there.")
            }
            if let note = biometricNote {
                Text(note)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.danger)
            }
        }
    }

    /// The system's name for the finger of this Mac, when it has one.
    private var biometryTitle: String {
        if case .available(let kind) = model.lockBiometry { return kind.title }
        return "biometrics"
    }

    /// Whether this Mac has a finger to ask.
    private var biometryAvailable: Bool {
        if case .available = model.lockBiometry { return true }
        return false
    }

    /// Turning it on asks the system once: the secret goes to the Keychain
    /// behind the finger. When the system says no, the reason is said here.
    private func enableBiometricUnlock() async {
        biometricNote = await model.enableBiometricUnlock()
    }

    /// Off: the web's picture of what this buys, and the two fields.
    private var lockOffView: some View {
        VStack(alignment: .leading, spacing: 8) {
            pinFields()
            HStack(spacing: 8) {
                Button(action: turnOn) {
                    Text(lockBusy ? "Turning on…" : "Turn on the lock")
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(lockBusy || lockPin1.isEmpty || lockPin2.isEmpty)
                .help("Off. With the lock on, cha7 asks for a PIN when it is opened, and the window is covered while it is locked.")
            }
            Text("A forgotten PIN can't be reset: without it (or biometric unlock) the data on this device is lost.")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
    }

    /// On: the lock now button, the background-time choice, change/remove.
    private func lockOnView(_ rec: LockRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: lockNow) {
                Text("Lock now").cha7Button(.ghost)
            }
            .buttonStyle(.plain)
            .help("On. cha7 asks for your PIN when it is opened, and the window is covered while it is locked.")
            Text("Lock when cha7 was in the background:")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            ForEach(lockAfterChoices, id: \.ms) { choice in
                HStack(spacing: 8) {
                    FaRadio(on: rec.after == choice.ms, size: 16)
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

    /// The refusal of an action: what the last Save said when it refused.
    ///
    /// The "why" of a row lives in its tooltip; the error the server said
    /// stays on the screen, where it is read.
    @ViewBuilder private func refusal(_ refused: String?) -> some View {
        if let refused {
            Text(refused)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.danger)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A notice under a card's rows: the state of something that is
    /// happening now (the clock is off, the server is refusing this device).
    ///
    /// The "why" of a setting lives in its tooltip; this is what the app
    /// has to say right now, and it stays on the screen.
    @ViewBuilder private func notes(_ text: String) -> some View {
        Text(text)
            .font(Cha7Type.note)
            .lineSpacing(3)
            .foregroundStyle(Cha7Palette.muted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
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
                // The automatic backup runs when the app comes back to the
                // front (the web's `Home.svelte`: `runAutoBackup()`), and the
                // passkey backup's data goes with it (the web's `pkTick`:
                // at most one upload a day).
                if now == .active {
                    Task {
                        await model.runAutoBackup()
                        await model.refreshPasskeyBackup()
                        // The automatic backup may have just written a
                        // backup: the reminder reads that row.
                        await model.refreshBackupReminder()
                    }
                }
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
            FaIcon("gear", size: 16)
        }
        .help("Settings… (⌘,)")
    }
}
