// The import screen: the two buttons, the preview, the step "Which one is
// you?" and the Import button.
//
// The web client has this in the chat`s info page (`ChatView.svelte`, the
// "Import WhatsApp" and "Import Telegram" buttons, and the box that opens
// under them). Here it is a section of its own, so it can be dropped into
// the chat`s info page or shown in a sheet of its own.

import SwiftUI
import Cha7Core

/// What the chat`s menu asks for: the import screen, for this chat.
///
/// The screen is a sheet of the view that opens it, so the state of it
/// belongs to that view.
struct ImportChatRequest: Identifiable {
    /// The chat the export goes into.
    let peer: String
    var id: String { peer }
}

/// The import screen, as a section: the chat it is about.
struct ImportChatSection: View {
    @EnvironmentObject private var model: AppModel
    /// The chat the export goes into.
    let peer: String
    @StateObject private var importer = ImportModel()

    var body: some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            HStack(spacing: Cha7Metrics.gap) {
                Button {
                    importer.source = .whatsapp
                    importer.chooseFile()
                } label: {
                    Text("Import WhatsApp…").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(importer.busy)
                Button {
                    importer.source = .telegram
                    importer.chooseFile()
                } label: {
                    Text("Import Telegram…").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
                .disabled(importer.busy)
            }
            Text("Import your history from WhatsApp & Telegram chats. Saved on this device only.")
                .font(Cha7Type.note)
                .lineSpacing(3.84)
                .foregroundStyle(Cha7Palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let picked = importer.picked {
                box(picked)
            }
            if let errorText = importer.errorText {
                Text(errorText)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let outcome = importer.outcome {
                Text(outcome)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The box that opens when a file has been read: what it holds, who is
    /// me, and the Import button.
    @ViewBuilder
    private func box(_ picked: PickedChat) -> some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            Text(summary(picked))
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Which one is you?")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
            Picker("Which one is you?", selection: $importer.me) {
                ForEach(importer.senders, id: \.id) { sender in
                    Text("\(sender.name) (\(sender.count))").tag(sender.id)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            Text("The other side\u{2019}s messages go in as \(model.contactName(peer))\u{2019}s. Nothing is sent; importing the same file again adds nothing twice.")
                .font(Cha7Type.note)
                .lineSpacing(3.84)
                .foregroundStyle(Cha7Palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            preview
            HStack(spacing: Cha7Metrics.gap) {
                Button {
                    Task { await importer.importInto(peer: peer, model: model) }
                } label: {
                    Text(importer.busy
                         ? "Importing… \(importer.done)/\(importer.count)"
                         : "Import").cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(importer.busy || importer.me.isEmpty)
                Button {
                    importer.cancel()
                } label: {
                    Text("Cancel").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
                .disabled(importer.busy)
            }
        }
        .padding(Cha7Metrics.panelPadding)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// What the file holds, in one line.
    private func summary(_ picked: PickedChat) -> String {
        let msgs = picked.chat.msgs
        guard let first = msgs.first, let last = msgs.last else { return "" }
        let from = picked.chat.source == .whatsapp ? "WhatsApp" : "Telegram"
        return "\(msgs.count) messages from \(from), \(Cha7Day.label(first.ts)) – \(Cha7Day.label(last.ts))."
    }

    /// The first messages of the file, as the screen shows them.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(importer.preview.enumerated()), id: \.offset) { _, m in
                HStack(alignment: .top, spacing: Cha7Metrics.gap) {
                    Text(Cha7Time.time(m.ts))
                        .font(Cha7Type.time)
                        .foregroundStyle(Cha7Palette.muted)
                    Text(importer.name(of: m.sender))
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(Cha7Palette.text)
                    Text(importer.text(of: m))
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Cha7Palette.panel2)
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }
}

/// The import screen, as a sheet of its own.
struct ImportChatSheet: View {
    @EnvironmentObject private var model: AppModel
    /// The chat the export goes into.
    let peer: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Cha7Metrics.gap) {
                Text("Import a chat").font(Cha7Type.heading)
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Text("Done").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            }
            .padding(Cha7Metrics.panelPadding)
            Rectangle().fill(Cha7Palette.border).frame(height: 1)
            ScrollView {
                ImportChatSection(peer: peer)
                    .padding(Cha7Metrics.panelPadding)
            }
        }
        .frame(minWidth: 480, minHeight: 460)
        .background(Cha7Palette.bg)
    }
}