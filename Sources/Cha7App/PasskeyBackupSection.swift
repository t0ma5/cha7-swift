// The passkey backup card of the settings window: the web's
// PasskeyBackup.svelte, with the password manager replaced by the system's
// Keychain (the macOS stand-in for a passkey: a secret this Mac keeps and
// only the finger opens).
//
// The card says the same things the web's does: whether the backup is on,
// which passkeys are saved (where from, which address, when), "Check
// passkey" and "Remove" per line, and when the chats were last saved.

import SwiftUI
import Cha7Core

struct PasskeyBackupSection: View {
    @EnvironmentObject private var model: AppModel

    /// The saved passkeys, as the server has them.
    @State private var rows: [PasskeyRow] = []
    /// What this device remembers about the backup.
    @State private var state: PasskeyState?
    /// Whether the list has been read at least once.
    @State private var loaded = false
    /// What is going on: making the passkey, saving, checking or removing
    /// one line, refreshing.
    @State private var busy = ""
    /// What went wrong, in the web client's words.
    @State private var errorText: String?
    /// What the last thing that worked said.
    @State private var said: String?
    /// The line that is waiting for a "yes".
    @State private var confirmRemove: String?
    /// What "Check passkey" found, per line.
    @State private var checked: [String: String] = [:]
    /// The lines that checked well.
    @State private var checkedOk: Set<String> = []

    /// Why the passkey backup can't be offered here ("" when it can).
    /// The upstream's own rule: a passkey that stays on this device is no
    /// backup, and the app says so instead of pretending.
    private var why: String {
        PasskeyStore.backupLine(for: AppModel.passkeyVault())
    }

    /// The last time the chats were saved, in the words the settings use.
    private var savedLine: String? {
        guard let at = state?.at, at > 0 else { return nil }
        return "Contacts and groups last saved: " + agoText(at)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                FaIcon("key", size: 14)
                Text("Passkey backup")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
            }

            if !why.isEmpty {
                Text(why)
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Save a backup file instead.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if !rows.isEmpty {
                    Text("On. Your account, contacts and groups come back on a new device: no passphrase, no file.")
                        .font(Cha7Type.small)
                        .lineSpacing(3)
                        .foregroundStyle(Cha7Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(rows) { row in
                            passkeyRow(row)
                        }
                    }
                    if confirmRemove != nil {
                        Text("This passkey can then no longer restore your account. Delete the cha7 backup item in the Keychain too.")
                            .font(Cha7Type.note)
                            .lineSpacing(3)
                            .foregroundStyle(Cha7Palette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let error = state?.error {
                        HStack(spacing: 8) {
                            Text("Contacts and groups are not being saved: " + error)
                                .font(Cha7Type.note)
                                .foregroundStyle(Cha7Palette.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(action: refresh) {
                                Text(busy == "fresh" ? "Trying…" : "Try again").cha7Button(.ghost)
                            }
                            .buttonStyle(.plain)
                            .disabled(!busy.isEmpty)
                        }
                    } else if let savedLine {
                        Text(savedLine)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if loaded {
                    Text("The system Keychain of this Mac. No passphrase, no file.")
                        .font(Cha7Type.small)
                        .lineSpacing(3)
                        .foregroundStyle(Cha7Palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button(action: save) {
                    Text(busy == "make" ? "Waiting for the finger…"
                         : busy == "save" ? "Saving…"
                         : rows.isEmpty ? "Save to passkey" : "Add another passkey")
                        .cha7Button(rows.isEmpty ? .primary : .ghost)
                }
                .buttonStyle(.plain)
                .disabled(!busy.isEmpty)

                if busy == "make" || busy == "save" {
                    Text(busy == "save" ? "Saving…" : "Waiting for the finger…")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                if let said {
                    Text(said)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let errorText {
                    Text(errorText)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Not included in the backup: messages, photos and files. A passkey belongs to the address it was saved on.")
                    .font(Cha7Type.note)
                    .lineSpacing(3)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            if !loaded { load() }
        }
    }

    /// One saved passkey: its name, where it was saved, when, and the two
    /// things that can be done with it.
    @ViewBuilder
    private func passkeyRow(_ row: PasskeyRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                FaIcon("key", size: 12.8)
                Text(row.meta?.label.isEmpty == false ? row.meta!.label : "Passkey")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                Text("· " + (row.meta?.host.isEmpty == false ? row.meta!.host : "unknown address")
                     + " · " + dayText(row.meta?.created ?? row.at))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let line = checked[row.id] {
                Text(line)
                    .font(Cha7Type.note)
                    .foregroundStyle(checkedOk.contains(row.id) ? Cha7Palette.accent : Cha7Palette.danger)
            }
            HStack(spacing: 8) {
                if confirmRemove == row.id {
                    Button(action: { remove(row) }) {
                        Text("Yes, remove").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(!busy.isEmpty)
                    Button(action: { confirmRemove = nil }) {
                        Text("Keep").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: { check(row) }) {
                        Text(busy == "check:" + row.id ? "Checking…" : "Check passkey").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(!busy.isEmpty)
                    Button(action: { confirmRemove = row.id }) {
                        Text("Remove").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    .disabled(!busy.isEmpty)
                }
            }
        }
    }

    // MARK: - The work

    /// The list, read from the server.
    private func load() {
        Task {
            do {
                let got = try await model.passkeyRows()
                rows = got.rows
                state = got.state
            } catch {
                errorText = (error as? PasskeyFailure)?.message ?? PasskeyStore.pkLine(error)
            }
            loaded = true
        }
    }

    /// A passkey is made and the account's data goes to the server.
    private func save() {
        guard busy.isEmpty else { return }
        busy = "make"
        errorText = nil
        said = nil
        Task {
            do {
                let saved = try await model.savePasskeyBackup()
                said = "Saved. On a new device, tap \u{201C}Restore with passkey\u{201D}."
                _ = saved
            } catch {
                errorText = (error as? PasskeyFailure)?.message ?? PasskeyStore.pkLine(error)
            }
            busy = ""
            await loadNow()
        }
    }

    /// "Check passkey": the whole restore, tried, with nothing written
    /// anywhere.
    private func check(_ row: PasskeyRow) {
        guard busy.isEmpty else { return }
        busy = "check:" + row.id
        errorText = nil
        said = nil
        Task {
            do {
                try await model.checkPasskey(row)
                checked[row.id] = "Works"
                checkedOk.insert(row.id)
            } catch {
                checked[row.id] = (error as? PasskeyFailure)?.message ?? PasskeyStore.pkLine(error)
                checkedOk.remove(row.id)
            }
            busy = ""
        }
    }

    /// The passkey goes away: at the server and in this Mac's Keychain.
    private func remove(_ row: PasskeyRow) {
        guard busy.isEmpty else { return }
        busy = "remove:" + row.id
        errorText = nil
        said = nil
        Task {
            do {
                try await model.removePasskey(row)
                said = "Removed here. Delete the cha7 backup item in the Keychain too."
                checked[row.id] = nil
                checkedOk.remove(row.id)
            } catch {
                errorText = (error as? PasskeyFailure)?.message ?? PasskeyStore.pkLine(error)
            }
            confirmRemove = nil
            busy = ""
            await loadNow()
        }
    }

    /// The data goes up again, now.
    private func refresh() {
        guard busy.isEmpty else { return }
        busy = "fresh"
        errorText = nil
        said = nil
        Task {
            state = await model.refreshPasskeyBackup(force: true)
            busy = ""
            await loadNow()
        }
    }

    private func loadNow() async {
        do {
            let got = try await model.passkeyRows()
            rows = got.rows
            state = got.state
        } catch {
            errorText = (error as? PasskeyFailure)?.message ?? PasskeyStore.pkLine(error)
        }
        loaded = true
    }

    /// The date, the way the settings show dates.
    private func dayText(_ at: Double) -> String {
        guard at > 0 else { return "" }
        let date = Date(timeIntervalSince1970: at / 1000)
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// How long ago, in words (the app's own `AutoBackup.agoText`).
    private func agoText(_ at: Double) -> String {
        AutoBackup.agoText(at: Date(timeIntervalSince1970: at / 1000), now: Date())
    }

}
