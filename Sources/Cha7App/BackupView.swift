// The backup section of the settings window: the two buttons and the outcome
// line. The web client asks for a passphrase twice (create) and once (restore);
// a Mac does the same, and the file goes to the path the user picks.
//
// The card is the web's `Backup.svelte`: it is called "File backup", it
// carries the download icon, and the passphrase line comes first — the web
// asks for the passphrase and repeats it, and only then says what the file
// is and what the buttons do.

import SwiftUI
import Cha7Core

struct BackupSection: View {
    @EnvironmentObject private var model: AppModel

    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var outcome: String?

    private var problem: String? {
        passphrase.isEmpty ? nil : BackupCodec.passphraseProblem(passphrase, name: model.myName)
    }
    private var confirmMismatch: Bool {
        !confirm.isEmpty && passphrase != confirm
    }

    /// The backup card's own rows: the passphrase twice, the two buttons, and
    /// the notes. The card and its name are the settings screen's job.
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The card's own name (the web's `Backup.svelte`: the heading is
            // a download icon and "File backup").
            HStack(spacing: 6) {
                FaIcon("download", size: 14)
                Text("File backup")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
            }
            // The passphrase line comes first, with the web's own label.
            SecureField("Passphrase (12+ characters, a few random words work well)", text: $passphrase)
                .cha7Field()
                .disabled(busy)
                .onChange(of: passphrase) { _, _ in errorText = nil; outcome = nil }
            if let problem {
                Text(problem).font(Cha7Type.note).foregroundStyle(Cha7Palette.danger).frame(maxWidth: .infinity, alignment: .leading)
            }
            SecureField("Repeat passphrase", text: $confirm)
                .cha7Field()
                .disabled(busy)
                .onChange(of: confirm) { _, _ in errorText = nil; outcome = nil }
            if confirmMismatch {
                Text("Passphrases don't match.").font(Cha7Type.note).foregroundStyle(Cha7Palette.danger).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button(action: create) {
                    Text("Create backup…").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(busy || passphrase.isEmpty || problem != nil || passphrase != confirm)
                Button(action: restore) {
                    Text("Restore…").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
                .disabled(busy || passphrase.isEmpty)
            }
            if busy {
                Text("Encrypting the account…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let errorText {
                Text(errorText).font(Cha7Type.small).foregroundStyle(Cha7Palette.danger).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let outcome {
                Text(outcome).font(Cha7Type.small).foregroundStyle(Cha7Palette.muted).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("No media bytes are in the file: chats come back with their files marked as not on this device.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.leading)
            // The web's own line about the passphrase (Backup.svelte: "Choose
            // a passphrase to encrypt the file. Forgetting it makes the file
            // useless.").
            Text("Choose a passphrase to encrypt the file. Forgetting it makes the file useless.")
                .font(Cha7Type.note)
                .lineSpacing(3)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The automatic backup: the same file, written into a folder
            // without being asked (the web's `AutoBackup.svelte`).
            Divider()
            AutoBackupSection()
            // The passkey backup: the account without a passphrase and
            // without a file (the web's `PasskeyBackup.svelte`).
            Divider()
            PasskeyBackupSection()
        }
    }

    private func create() {
        guard !busy, passphrase.count >= 12, passphrase == confirm, problem == nil else { return }
        busy = true
        errorText = nil
        outcome = nil
        Task {
            do {
                if let result = try await model.createBackup(passphrase: passphrase) {
                    outcome = result
                    confirm = ""
                }
            } catch {
                if let failure = error as? BackupFailure, failure != .cancelled, failure.errorDescription != nil {
                    errorText = failure.errorDescription
                } else if error as? BackupFailure == nil {
                    errorText = error.localizedDescription.isEmpty ? "Backup failed." : error.localizedDescription
                }
            }
            busy = false
        }
    }

    private func restore() {
        guard !busy, passphrase.isEmpty == false else { return }
        busy = true
        errorText = nil
        outcome = nil
        Task {
            do {
                outcome = try await model.restoreFromFile(passphrase: passphrase)
                passphrase = ""
                confirm = ""
            } catch {
                if let failure = error as? BackupFailure, failure != .cancelled, failure.errorDescription != nil {
                    errorText = failure.errorDescription
                } else if error as? BackupFailure == nil {
                    errorText = error.localizedDescription.isEmpty ? "Restore failed." : error.localizedDescription
                }
            }
            busy = false
        }
    }
}
