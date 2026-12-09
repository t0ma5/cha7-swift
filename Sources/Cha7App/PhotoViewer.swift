// The photo that is open on the screen, big.
//
// The port of the web's `components/ImageViewer.svelte`: the picture on
// the window's own colour, a tap on it (or the X, or the Escape key) puts
// it away, and under its bottom right corner its time and, for mine, its
// ticks. In the chat a photo shows neither of those (the web's `bareMedia`):
// they are here, in the viewer.
//
// The picture is the one that is on this device: the file that was
// downloaded, not the small preview that travelled inside the message.

import AppKit
import SwiftUI
import Cha7Core

/// The open photo: the message it belongs to, and the picture itself.
struct PhotoViewerState: Identifiable {
    /// The message's id: one photo is open at a time.
    let id: String
    let message: Message
    let image: NSImage
}

extension AppModel {
    /// Opens a photo on the screen (the web's `viewer`).
    func openPhoto(_ message: Message, _ image: NSImage) {
        photoViewer = PhotoViewerState(id: message.id, message: message, image: image)
    }

    /// Puts the photo away.
    func closePhoto() {
        photoViewer = nil
    }
}

/// The photo on the screen (the web's `ImageViewer.svelte`).
struct PhotoViewer: View {
    let state: PhotoViewerState
    /// Puts it away: a tap on the dark area, the X, or the Escape key.
    let close: () -> Void

    @EnvironmentObject private var model: AppModel
    /// The layers the Escape key unwinds: the open photo is one of them.
    @ObservedObject private var layers = Cha7Layers.shared

    var body: some View {
        ZStack {
            // The dark area: a tap on it closes the photo.
            Color.black.opacity(0.85)
                .onTapGesture { close() }

            // The picture, and under its bottom right corner the time and
            // the ticks. The line is as wide as the picture, so it ends
            // where the picture ends (the web's `cap`).
            VStack(alignment: .trailing, spacing: 6) {
                Image(nsImage: state.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 900, maxHeight: 640)
                caption
            }
                .padding(16)
        }
        // The X, in the corner.
        .overlay(alignment: .topTrailing) {
            Button {
                close()
            } label: {
                FaIcon("close", size: 16)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 28, height: 28)
            }
                .buttonStyle(.plain)
                .padding(12)
                .help("Close")
                .accessibilityLabel("Close")
        }
        .onAppear { layers.mediaPreviewOpen = true }
        .onDisappear {
            if layers.mediaPreviewOpen { layers.mediaPreviewOpen = false }
        }
        .onChange(of: layers.mediaPreviewOpen) { _, open in
            if !open { close() }
        }
    }

    /// When the photo was sent and, for mine, how far it got (the web's
    /// `cap`).
    @ViewBuilder
    private var caption: some View {
        let m = state.message
        HStack(spacing: 6) {
            Text(Cha7Time.time(m.ts))
                .font(Cha7Type.digits(11.2))
            if m.out, !m.deleted, m.imported == nil {
                BubbleTicks(status: m.status,
                            online: model.online,
                            readReceipts: model.readReceipts)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
            .foregroundStyle(.white.opacity(0.8))
    }
}
