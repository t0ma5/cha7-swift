// The automatic backup in the settings: a copy of the account written
// into a folder of the person's own, every day or every week, without being
// asked (the web's `components/AutoBackup.svelte`).
//
// The passphrase is asked once, when it is turned on, and is not kept: the
// key that opens the files is (the system's Keychain). The files are the
// normal backup format, so "Restore" opens them with the passphrase.

import AppKit
import SwiftUI
import Cha7Core

/// The automatic backup's rows: where it goes, when it last ran, and the
/// buttons.
struct AutoBackupSection: View {
    @EnvironmentObject private var model: AppModel

    /// The settings, when it is on.
    @State private var settings: AutoBackupSettings?
    /// The sheet that turns it on.
    @State private var settingUp = false
    /// A run is going on.
    @State private var busy = false
    /// What the last run did.
    @State private var outcome: String?
    /// Why it did not work.
    @State private var errorText: String?
    /// Stopping is asked for twice.
    @State private var confirmStop = false

    /// When the last automatic backup was written, in words and in date
    /// (the web says both: "today, 14/03/2026, 09:12").
    private var lastText: String {
        guard let last = settings?.last else { return "No automatic backup yet." }
        let at = Date(timeIntervalSince1970: last / 1000)
        let when = at.formatted(date: .abbreviated, time: .shortened)
        return "Last automatic backup: \(AutoBackup.agoText(at: at, now: Date())), \(when)."
    }

    /// How often, as a choice.
    private var everyChoice: Binding<AutoBackup.Every> {
        Binding(
            get: { settings?.every ?? .week },
            set: { value in
                settings?.every = value
                Task { await model.setAutoBackupOptions(every: value) }
            })
    }

    /// Whether the chat history goes into the files.
    private var historyChoice: Binding<Bool> {
        Binding(
            get: { settings?.history ?? false },
            set: { value in
                settings?.history = value
                Task { await model.setAutoBackupOptions(history: value) }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Automatic backup to a folder")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
            Text("A copy of your account is written into a folder of your own, every day or every week, without being asked. The last four files are kept, and nothing else in the folder is touched. The passphrase is asked once and never stored: only the key that opens the files is kept, in the system Keychain.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let settings {
                Text("Folder: \(settings.folder)")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                Text(lastText)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                HStack(spacing: 8) {
                    Picker("Every", selection: everyChoice) {
                        Text("day").tag(AutoBackup.Every.day)
                        Text("week").tag(AutoBackup.Every.week)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    Text("Every")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                    Toggle("Chat history in the files", isOn: historyChoice)
                        .toggleStyle(.switch)
                        .font(Cha7Type.small)
                }
                if let error = settings.error {
                    Text(error)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Button(action: runNow) {
                        Text(busy ? "Writing…" : "Back up now…").cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    // Stopping is asked for twice, as in the web: it forgets
                    // the folder and the key.
                    if confirmStop {
                        Button(action: stop) {
                            Text("Yes, stop").cha7Button(.danger)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        Button {
                            confirmStop = false
                        } label: {
                            Text("Keep on").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    } else {
                        Button {
                            confirmStop = true
                        } label: {
                            Text("Stop automatic backups").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                }
                if confirmStop {
                    Text("cha7 forgets the folder and the backup key. The files already in the folder stay; delete them yourself if you want.")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Button {
                    settingUp = true
                } label: {
                    Text("Set up automatic backups…").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }

            if busy {
                Text("Encrypting the account…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let errorText {
                Text(errorText).font(Cha7Type.small).foregroundStyle(Cha7Palette.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let outcome {
                Text(outcome).font(Cha7Type.small).foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { await refresh() }
        .sheet(isPresented: $settingUp) {
            AutoBackupSetupSheet { message in
                // What the first backup said, if it said anything.
                outcome = message
                await refresh()
            }
            .environmentObject(model)
        }
    }

    private func refresh() async {
        settings = await model.loadAutoBackup()
    }

    /// "Back up now": one file, right away, whatever the schedule says.
    private func runNow() {
        guard !busy else { return }
        busy = true
        outcome = nil
        errorText = nil
        Task {
            let result = await model.runAutoBackup(force: true)
            switch result {
            case .done(let name):
                outcome = "Automatic backup written: \(name)."
            case .failed(let why):
                errorText = why
            case .off:
                errorText = "Automatic backups are not set up."
            case .notDue:
                outcome = "Nothing was due."
            }
            await refresh()
            busy = false
        }
    }

    /// "Stop": the folder and the key are forgotten. The files that were
    /// written stay where they are.
    private func stop() {
        guard !busy else { return }
        busy = true
        Task {
            await model.turnOffAutoBackup()
            await refresh()
            confirmStop = false
            outcome = "Automatic backups stopped. The files that were written are still there."
            busy = false
        }
    }
}

/// Turning the automatic backup on: the passphrase, how often, whether the
/// history goes in, and the folder.
struct AutoBackupSetupSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// Called when it is on, so the rows read it again. It carries what
    /// the first backup said (the web writes one the moment it is turned on).
    let done: (String?) async -> Void

    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var every: AutoBackup.Every = .week
    @State private var history = false
    @State private var folder: URL?
    @State private var busy = false
    @State private var errorText: String?

    /// The passphrase's own rules (the web's `passphraseProblem`).
    private var problem: String? {
        passphrase.isEmpty ? nil : BackupCodec.passphraseProblem(passphrase, name: model.myName)
    }

    private var mismatch: Bool {
        !confirm.isEmpty && passphrase != confirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Automatic backup to a folder")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
            Text("The passphrase is asked once and never stored: what is kept is the key that opens the files, in the system Keychain. The files are the normal backup format, so Restore opens them with this passphrase.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            SecureField("Passphrase (12+ characters)", text: $passphrase)
                .cha7Field()
                .disabled(busy)
            if let problem {
                Text(problem).font(Cha7Type.note).foregroundStyle(Cha7Palette.danger)
            }
            SecureField("Repeat passphrase", text: $confirm)
                .cha7Field()
                .disabled(busy)
            if mismatch {
                Text("Passphrases don't match.").font(Cha7Type.note).foregroundStyle(Cha7Palette.danger)
            }

            HStack(spacing: 8) {
                Text("Every")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                Picker("Every", selection: $every) {
                    Text("day").tag(AutoBackup.Every.day)
                    Text("week").tag(AutoBackup.Every.week)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                Toggle("Chat history in the files", isOn: $history)
                    .toggleStyle(.switch)
                    .font(Cha7Type.small)
            }

            HStack(spacing: 8) {
                Button(action: pickFolder) {
                    Text("Choose folder…").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
                if let folder {
                    Text(folder.path)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if busy {
                Text("Encrypting the account…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let errorText {
                Text(errorText).font(Cha7Type.small).foregroundStyle(Cha7Palette.danger)
            }

            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Cha7Palette.muted)
                Spacer(minLength: 0)
                Button(action: turnOn) {
                    Text("Turn on").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(busy || folder == nil || passphrase.count < 12 || problem != nil || passphrase != confirm)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// The folder where the files go.
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            folder = url
        }
    }

    private func turnOn() {
        guard !busy, let folder, passphrase.count >= 12, passphrase == confirm, problem == nil else { return }
        busy = true
        errorText = nil
        Task {
            do {
                try await model.turnOnAutoBackup(folder: folder, passphrase: passphrase,
                                                 every: every, history: history)
                passphrase = ""
                confirm = ""
                // The web writes the first backup the moment it is turned on.
                let result = await model.runAutoBackup(force: true)
                let message: String?
                switch result {
                case .done(let name): message = "Backup written: \(name)."
                case .failed(let why): message = "The first backup did not work: \(why)"
                case .off, .notDue: message = nil
                }
                await done(message)
                dismiss()
            } catch {
                if let failure = error as? BackupFailure, failure.errorDescription != nil {
                    errorText = failure.errorDescription
                } else {
                    errorText = "Automatic backups could not be turned on."
                }
            }
            busy = false
        }
    }
}
