// "Send to…": what another app shared into cha7 waits here for a chat to be
// picked (the web's `ShareTo.svelte`).
//
// Picking one opens that chat with the files in the usual preview, or the
// text in the message box: nothing is sent before Send is tapped there.

import SwiftUI
import Cha7Core

/// The panel of the share: the chats it can go to.
struct ShareInView: View {
    /// What was shared.
    let shared: SharedIn
    /// The chat is picked.
    let onPick: (String) -> Void
    /// The share is left alone.
    let onCancel: () -> Void

    @EnvironmentObject private var model: AppModel
    /// The words of the filter.
    @State private var filter = ""

    /// The chats something can be sent to (contacts, Notes, groups), in the
    /// order of the chat list.
    private var targets: [Contact] {
        model.chats.filter { contact in
            guard contact.status == .accepted else { return false }
            // A group that was left, or one that is still an invitation, is
            // not a chat to send to.
            if let group = contact.group, group.out != nil { return false }
            return true
        }
    }

    /// The ones the filter leaves.
    private var shown: [Contact] {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return targets }
        return targets.filter { $0.displayName.lowercased().contains(q) }
    }

    /// What is being shared, in a line (the web's `what`).
    private var what: String {
        let n = shared.files.count
        if n > 1 { return "\(n) files" }
        if n == 1 { return shared.files[0].name.isEmpty ? "1 file" : shared.files[0].name }
        let line = shared.text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }

    var body: some View {
        ZStack {
            // The panel of the web covers the app with a dark backdrop, so it
            // is clear that it is over it and not part of it.
            Color.black.opacity(0.55)
            panel
        }
    }

    /// The panel itself.
    private var panel: some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            HStack {
                FaIcon("forward", size: 15.3)
                    .foregroundStyle(Cha7Palette.accent)
                Text("Send to…")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                Spacer(minLength: 0)
                Button {
                    onCancel()
                } label: {
                    FaIcon("close", size: 13.6)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .help("Cancel")
                .accessibilityLabel("Cancel")
            }
            Text(what)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .lineLimit(1)
                .truncationMode(.tail)
            if targets.count > 8 {
                TextField("Search chats", text: $filter)
                    .cha7Field()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { contact in
                        Button {
                            onPick(contact.pub)
                        } label: {
                            HStack(spacing: 8) {
                                Text(contact.displayName)
                                    .font(Cha7Type.body)
                                    .foregroundStyle(Cha7Palette.text)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                FaIcon("forward", size: 12.8)
                                    .foregroundStyle(Cha7Palette.muted)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if shown.isEmpty {
                        Text(targets.isEmpty ? "No chats to send to yet." : "No chat with that name.")
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 320)
            .cha7Card()
            Text("Nothing is sent until you tap Send in the chat.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 420)
        .background(Cha7Palette.bg)
    }
}
