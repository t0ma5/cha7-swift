// The storage screen: this device's stored files, and what to do about old ones.
//
// The web client keeps the bytes in IndexedDB (media object store) and reads
// the numbers out of the message rows (`mediaUsage`): this app keeps the
// bytes in `MediaStore.folder` (one file per blob, named by the blob's id) and
// the same numbers fall out of the rows that have one, with the folder as the
// source of the "this device's stored files" total — the inventory is the
// truth about the disk, the rows are the truth about the chats.
//
// The old-media clean-up is the web's own rule, in all chats: every stored
// photo/audio/video/file of a message older than the chosen days goes from
// this device (the messages stay and say "Removed from this device" — the
// rows keep the rest of their account), skipped view-once messages, skipped
// mine, still being sent, skipped starred messages, and never a file that
// another row holds on this device.

import SwiftUI
import Cha7Core

/// One chat on the storage page: its pub, its name, its stored bytes.
struct StorageChatTop: Equatable {
    var pub: String
    var name: String
    var bytes: Int
}

/// What the storage page shows: this device's stored files in all, and the
/// ten chats that hold the most.
struct StorageStats {
    var bytes: Int = 0
    var files: Int = 0
    /// The chats with the most stored media.
    var top: [StorageChatTop] = []
}

/// The web's choices for "Remove local copies … older than" (days; 0: never).
let autoCleanDays: [(days: Int, label: String)] = [
    (0, "Never"),
    (30, "30 days"),
    (90, "90 days"),
]

func fmtBytes(_ bytes: Int) -> String {
    if bytes < 1000 { return "\(bytes) B" }
    if bytes < 1_000_000 { return String(format: "%.1f KB", Double(bytes) / 1000) }
    if bytes < 1_000_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000) }
    return String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
}

/// The storage section of the settings page.
struct StorageView: View {
    @EnvironmentObject private var model: AppModel
    @State private var shown = false
    @State private var stats = StorageStats()
    @State private var busy = false
    @State private var msg = ""
    /// A choice of "Remove local copies … older than" that waits for a yes.
    @State private var cleanAsk: Int?
    @State private var cleanBusy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !shown {
                Text("How much room cha7 takes on this device, and which chats hold the most photos, videos, audio and files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Show storage") { shown = true; load() }
            } else {
                storageView
            }
            oldMediaView
        }
    }

    // ---------- the stored files ----------

    private var storageView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if stats.files > 0 {
                Text("Photos, videos, audio and files: \(fmtBytes(stats.bytes)) in \(stats.files) \(stats.files == 1 ? "file" : "files")")
                    .font(.callout)
                if !stats.top.isEmpty {
                    Text("Chats that use the most.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(stats.top, id: \.pub) { entry in
                        HStack {
                            Text(entry.name)
                            Spacer(minLength: 0)
                            Text(fmtBytes(entry.bytes))
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            } else {
                Text("Nothing stored here: no photos, videos, audio or files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button(busy ? "Reading…" : "Refresh") { load() }
                .buttonStyle(.link)
                .disabled(busy)
        }
    }

    private func load() {
        busy = true
        msg = ""
        Task {
            let s = await model.loadStorage()
            stats = s
            busy = false
        }
    }

    // ---------- old media ----------

    private var oldMediaView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Remove local copies of photos, videos, audio and files older than:")
                .font(.callout)
            HStack(spacing: 0) {
                ForEach(autoCleanDays, id: \.days) { option in
                    Toggle(isOn: Binding(
                        get: { cleanAsk == option.days || (cleanAsk == nil && model.autoCleanDays == option.days) },
                        set: { if $0 { pickAutoClean(option.days) } }
                    )) {
                        Text(option.label)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.borderless)
                }
            }
            if let ask = cleanAsk {
                Text("Remove every photo, video, audio and file older than \(ask) days from this device now, and keep doing so? This can't be undone here.")
                    .font(.callout)
                HStack(spacing: 10) {
                    Button(cleanBusy ? "Removing…" : "Yes, remove", role: .destructive) { confirmAutoClean(ask) }
                        .disabled(cleanBusy)
                    Button("Keep") { cleanAsk = nil }
                        .disabled(cleanBusy)
                }
            }
            if !msg.isEmpty {
                Text(msg).font(.callout).foregroundStyle(.secondary)
            }
            Text("Like Clean up in a chat's media, for all chats, by itself: the messages stay. View once messages, files still being sent and starred messages keep theirs. Only this device: nothing is deleted for anyone else.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func pickAutoClean(_ days: Int) {
        msg = ""
        if days != 0 && days != model.autoCleanDays {
            cleanAsk = days
            return
        }
        cleanAsk = nil
        Task { await model.setAutoCleanDays(days) }
    }

    private func confirmAutoClean(_ days: Int) {
        guard !cleanBusy else { return }
        cleanBusy = true
        Task {
            let removed = await model.cleanOldMedia(days: days)
            await model.setAutoCleanDays(days)
            cleanAsk = nil
            busy = false
            if removed > 0 {
                msg = "Removed \(removed) \(removed == 1 ? "file" : "files") older than \(days) days."
            } else {
                msg = "Nothing older than \(days) days to remove."
            }
            load()
            cleanBusy = false
        }
    }
}
