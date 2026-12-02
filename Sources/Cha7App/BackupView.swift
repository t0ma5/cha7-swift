// The backup section of the settings window: the two buttons and the outcome
// line. The web client asks for a passphrase twice (create) and once (restore);
// a Mac does the same, and the file goes to the path the user picks.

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

    var body: some View {
        Section {
            Text("Your account exists only on this device. If cha7 data is cleared — or the Mac is lost — the backup file is the only way back. Nobody, including the admin, can read it.")
                .font(.callout)
                .foregroundStyle(.secondary)
            SecureField("Passphrase (12+ characters)", text: $passphrase)
                .textFieldStyle(.roundedBorder)
                .disabled(busy)
                .onChange(of: passphrase) { _, _ in errorText = nil; outcome = nil }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            SecureField("Repeat passphrase", text: $confirm)
                .textFieldStyle(.roundedBorder)
                .disabled(busy)
                .onChange(of: confirm) { _, _ in errorText = nil; outcome = nil }
            if confirmMismatch {
                Text("Passphrases don't match.").font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button("Create backup…") { create() }
                    .disabled(busy || passphrase.isEmpty || problem != nil || passphrase != confirm)
                Button("Restore…") { restore() }
                    .disabled(busy || passphrase.isEmpty)
            }
            if busy {
                Text("Encrypting the account…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Text(errorText).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let outcome {
                Text(outcome).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("No media bytes are in the file: chats come back with their files marked as not on this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Backup")
        } footer: {
            Text("Store the file elsewhere — a cloud drive, a USB stick, email to yourself — and the passphrase in a password manager. Forgetting it makes the file useless.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
