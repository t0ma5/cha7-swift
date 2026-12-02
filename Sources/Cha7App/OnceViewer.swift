// The view-once content, on screen.
//
// The content of a view-once message is in memory and nowhere else: the file
// was deleted and the row was scrubbed the moment it was opened, so this is
// the only copy there is. It is shown once, and closing the window is what
// makes it disappear.
//
// The web client has a full-screen view for it (`OnceView.svelte`); here it is
// a sheet over the chat, which is the same thing on a Mac.

import SwiftUI
import AppKit
import Cha7Core

struct OnceViewer: View {
    let content: AppModel.OnceContent
    @State private var revealed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.headline)
            body_
            Button("Close") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(minWidth: 360, idealWidth: 560, minHeight: 280)
    }

    /// What it was, as a title.
    private var title: String {
        switch content.kind {
        case .image: return "Photo"
        case .audio: return content.name ?? "Voice message"
        case .voice: return "Voice message"
        case .video: return content.name ?? "Video"
        case .file: return content.name ?? "File"
        case .text: return "Message"
        }
    }

    /// The content itself: the picture, the words, or the file's name — a file
    /// is never shown, only named (the web's rule for a file bubble).
    @ViewBuilder
    private var body_: some View {
        switch content.kind {
        case .image:
            if let bytes = content.bytes, let image = NSImage(data: bytes) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 520, maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Text("The file is no longer on this device.")
                    .foregroundStyle(.secondary)
            }
        case .text:
            ScrollView {
                MessageBlocks(text: content.text, link: .accentColor,
                              textColor: .primary, quiet: .secondary,
                              baseSize: 16, revealed: $revealed)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 520, maxHeight: 320)
        case .audio, .voice, .file, .video:
            VStack(spacing: 6) {
                Image(systemName: content.kind == .file ? "doc" : content.kind == .video ? "video" : "waveform")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(content.name ?? "Voice message")
                    .font(.callout)
                if let duration = content.duration {
                    Text(String(format: "%d:%02d", Int(duration) / 60, Int(duration) % 60))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

