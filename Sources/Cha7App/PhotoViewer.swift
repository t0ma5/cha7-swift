// The photo that is open on the screen, big.
//
// The port of the web's `components/ImageViewer.svelte`: the picture on
// the window's own colour, a tap on it (or the X, or the Escape key) puts
// it away, and under its bottom right corner its time and, for mine, its
// ticks. In the chat a photo shows neither of those (the web's `bareMedia`):
// they are here, in the viewer.
//
// The web's viewer has three more things, and they are here too: the zoom
// (the button, a double click, or a pinch of the trackpad), the drag that
// pans a photo shown bigger than the screen, and the arrows of an album: a
// photo of an album shows "2 / 5" and the arrows walk the album's photos
// that are on this device (the web's `viewer.album`).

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

    /// The picture of a message's file, as it is on this device: the file
    /// that was downloaded, not the small preview that travelled inside the
    /// message.
    func photoImage(of message: Message) -> NSImage? {
        guard let media = message.media, media.kind == .image, media.have,
              let folder = mediaFolder else { return nil }
        let url = folder.appendingPathComponent(media.id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return NSImage(contentsOf: url)
    }
}

/// Where a photo stands in the album it belongs to (the web's `position`).
enum PhotoAlbum {
    /// The number the web writes between the arrows: "2 / 5".
    static func position(at: Int, of count: Int) -> String {
        "\(at + 1) / \(count)"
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

    /// The zoom: 1 is the photo fitted to the screen, more is it bigger.
    @State private var scale: CGFloat = 1
    /// Where the zoomed photo is panned to.
    @State private var offset: CGSize = .zero
    /// The place the drag started from.
    @State private var dragBase: CGSize = .zero
    /// The zoom the pinch started from.
    @State private var zoomBase: CGFloat = 1
    /// The album: the photos of the album this one belongs to that are on
    /// this device.
    @State private var album: [Message] = []

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // The dark area: a tap on it closes the photo.
                Color.black.opacity(0.85)
                    .onTapGesture { close() }

                // The picture, and under its bottom right corner the time
                // and the ticks. The line is as wide as the picture, so it
                // ends where the picture ends (the web's `cap`).
                VStack(alignment: .trailing, spacing: 6) {
                    picture(in: geo.size)
                    caption
                }
                .padding(16)
            }
        }
        // The bar of the web's viewer: the album's arrows and its number on
        // the left, the zoom and the X on the right.
        .overlay(alignment: .top) { bar }
        .onAppear { layers.mediaPreviewOpen = true }
        .onDisappear {
            if layers.mediaPreviewOpen { layers.mediaPreviewOpen = false }
        }
        .onChange(of: layers.mediaPreviewOpen) { _, open in
            if !open { close() }
        }
        // Another photo of the album: the album is read again and the zoom
        // goes back to the fit (the web resets the zoom with the url).
        .task(id: state.id) {
            album = albumPhotos()
            scale = 1
            zoomBase = 1
            offset = .zero
            dragBase = .zero
        }
    }

    // MARK: - The bar

    /// The bar above the photo: the album's arrows with its number, the zoom
    /// and the X (the web's `.bar`).
    private var bar: some View {
        HStack(spacing: 8) {
            if album.count > 1 {
                Button { step(-1) } label: {
                    FaIcon("left", size: 14)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(at == nil || at == 0)
                .help("Previous photo")
                .accessibilityLabel("Previous photo")
                // The number of the photo in its album: "2 / 5".
                Text(position)
                    .font(Cha7Type.digits(12))
                    .foregroundStyle(.white.opacity(0.8))
                Button { step(1) } label: {
                    FaIcon("right", size: 14)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(at == nil || at == album.count - 1)
                .help("Next photo")
                .accessibilityLabel("Next photo")
            }
            Spacer(minLength: 0)
            Button { toggleZoom() } label: {
                FaIcon(zoomed ? "zoom-out" : "zoom-in", size: 14)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help(zoomed ? "Fit to screen" : "Full size")
            .accessibilityLabel(zoomed ? "Fit to screen" : "Full size")
            Button { close() } label: {
                FaIcon("close", size: 16)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(12)
    }

    // MARK: - The picture

    /// The picture, with the zoom and the drag (the web's `stage` and `img`).
    private func picture(in space: CGSize) -> some View {
        let fitted = fittedSize(in: space)
        let full = max(1, pixels.width / max(fitted.width, 1))
        return Image(nsImage: state.image)
            .resizable()
            .scaledToFit()
            .frame(width: fitted.width, height: fitted.height)
            .scaleEffect(scale)
            .offset(offset)
            .contentShape(Rectangle())
            .gesture(drag)
            .simultaneousGesture(magnify)
            // A double click shows the photo at its full size, and back.
            .onTapGesture(count: 2) { toggleZoom(full: full) }
    }

    /// The size the photo takes when it is fitted to the screen (the web's
    /// `max-width: 100%`, `max-height: calc(100dvh - 70px)`).
    private func fittedSize(in space: CGSize) -> CGSize {
        let room = CGSize(width: max(space.width - 32, 1), height: max(space.height - 60, 1))
        let image = state.image.size
        guard image.width > 0, image.height > 0 else { return room }
        let fit = min(room.width / image.width, room.height / image.height)
        return CGSize(width: image.width * fit, height: image.height * fit)
    }

    /// The photo's own size in pixels (the web's `naturalWidth`).
    private var pixels: CGSize {
        if let rep = state.image.representations.first, rep.pixelsWide > 0 {
            return CGSize(width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
        }
        return state.image.size
    }

    /// Whether the photo is bigger than the screen (the web's `zoom`).
    private var zoomed: Bool { scale > 1.001 }

    /// Fits the photo to the screen, or shows it at its full size (the web's
    /// `toggle`).
    private func toggleZoom(full: CGFloat? = nil) {
        if zoomed {
            scale = 1
            offset = .zero
        } else {
            scale = full ?? 2
        }
        zoomBase = scale
        dragBase = .zero
        offset = .zero
    }

    /// The drag that pans a photo shown bigger than the screen (the web's
    /// `move`).
    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoomed else { return }
                offset = CGSize(width: dragBase.width + value.translation.width,
                                height: dragBase.height + value.translation.height)
            }
            .onEnded { _ in dragBase = offset }
    }

    /// The pinch of the trackpad that zooms (the web's `pinch-zoom`).
    private var magnify: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(8, max(1, zoomBase * value))
            }
            .onEnded { _ in zoomBase = scale }
    }

    // MARK: - The album

    /// The album this photo belongs to: the photos of its run that are on
    /// this device (the web's `openViewer`).
    ///
    /// Empty: this photo is not one of an album, or its album is not on the
    /// screen.
    private func albumPhotos() -> [Message] {
        let rows = albumRuns(model.messages, albumId: { model.albumId(for: $0) })
        for row in rows where row.n > 1 {
            let slice = Array(model.messages[row.i..<(row.i + row.n)])
            if slice.contains(where: { $0.id == state.message.id }) {
                return slice.filter { $0.media?.have == true }
            }
        }
        return []
    }

    /// Where this photo is in its album (the web's `viewer.album.at`).
    private var at: Int? {
        album.firstIndex { $0.id == state.message.id }
    }

    /// The number of the photo in its album: "2 / 5" (the web's `position`).
    private var position: String {
        guard let at, album.count > 0 else { return "" }
        return PhotoAlbum.position(at: at, of: album.count)
    }

    /// The album's photo before or after this one (the web's `viewerStep`).
    private func step(_ direction: Int) {
        guard let at else { return }
        let to = at + direction
        guard to >= 0, to < album.count else { return }
        let next = album[to]
        // Only a photo that is on this device can be shown.
        guard let image = model.photoImage(of: next) else { return }
        model.openPhoto(next, image)
    }

    // MARK: - The caption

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
