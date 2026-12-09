// The media stage of a bubble: a photo, a video, an audio note or a file,
// drawn the way the web client draws it (web/src/components/MediaView.svelte
// — the exact 1:1 spec).
//
// Photos show the file when it is here, and the small preview that travelled
// inside the message until then. Videos show the first frame with a play
// button; the player itself opens on tap, exactly as the web's does. Audio is
// a real control: play or pause, a seek bar, the time, and the web's speed
// toggle (1× → 1.5× → 2×). A file is a row with its name and size — the web
// never opens or plays it, and saves it under its own name — so the same
// Save link is here, and it exports the file from the device.
//
// The states when the file is not on this device (loading, error, expired,
// asked of my other devices, taken off this device) are the web's own words.
// What the web does and this app does not is asking the other devices for a
// file: the state is drawn when a row carries the asking, but this app has
// no way to start one yet.

import AppKit
import AVKit
import Combine
import Foundation
import SwiftUI
import Cha7Core

/// The words of a file that is not here for a reason of its own (the web's
/// `MediaView.svelte`): asked of my other devices, and taken off this
/// device.
enum MediaMissing {
    /// I asked my other devices for it and one that has it has not answered
    /// yet (the web's `askedDevices`).
    static let asked = "Asked your other devices…"
    /// I took it off this device with "Clean up" (the web's `removed`).
    static let removed = "Removed from this device"
    /// The video's own words.
    static let removedVideo = "Video removed from this device"
    /// The link that asks my other devices for a file that is missing (the
    /// web's own words).
    static let ask = "Get it from my other devices"
}

struct MediaView: View {
    /// The whole message: the media record, whether it is one of mine, and
    /// the time line under it.
    let message: Message
    let palette: BubblePalette
    /// Where the decrypted files live. Nil, or a file that is not there, means
    /// the view falls back to what travelled inside the message.
    var folder: URL?
    /// The radius of the picture's own box: the web's 8 px, or 4 px for a
    /// square of an album's grid.
    var cornerRadius: CGFloat = Cha7Metrics.radius
    /// A square of an album's grid: the picture is cropped to the cell the
    /// album gives it (the web's `.img.tile`), and the state in it is the
    /// smaller one.
    var tile: Bool = false
    /// The load link: asks the model to fetch the file.
    var load: () -> Void

    /// The model: the photo-blur setting lives there.
    @EnvironmentObject private var model: AppModel
    /// The shared layers: the Escape key unwinds an open media preview.
    @ObservedObject private var layers = Cha7Layers.shared
    /// The photo was tapped, so it is not blurred any more.
    @State private var revealed = false

    private var media: MediaMeta? { message.media }

    // Audio player.
    @State private var audioPlayer: AVPlayer?
    @State private var audioPos: Double = 0
    @State private var audioLength: Double = 0
    @State private var playing = false
    @State private var rate: Double = 1

    // Video player.
    @State private var videoOpen = false
    @State private var videoPlayer: AVPlayer?
    @State private var videoPlaying = false
    @State private var videoLen: Double = 0
    /// The state of the video, watched: its own controls can start it too,
    /// and then the other players stop (the web's `solo.ts`).
    @State private var videoStatus: AnyCancellable?

    /// The web's speed cycle for audio (MediaView.svelte: RATES).
    private let RATES: [Double] = [1, 1.5, 2]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let media {
                content(media)
                // What is under the row, in the web's order (MediaView.svelte:
                // 275-290): a square of an album has nothing under it — the
                // square is the button; a file that is missing can be asked of
                // my other devices; a file I asked for waits for one of them;
                // and anything else that can be loaded has the link that loads
                // it. A photo has no load link: its frame is the button (the
                // web's `.img`).
                if !tile {
                    if canAsk(media) {
                        askLink
                    } else if askedDevices(media) {
                        // The web's hint under a file I asked my other devices
                        // for: it comes by itself when one of them that has it
                        // is open.
                        askedHint
                    } else if !media.have, !expired(media), !removed(media), media.kind != .image {
                        loadLink(media)
                    }
                }
            }
        }
        // ESC closes the topmost layer of the media stage: the open video
        // player. One layer, exactly as the web's ESC unwinds only the topmost
        // (`4 of the spec) — a photo has no layer of its own here.
        .onExitCommand { closeVideo() }
        // The Escape key unwinds the open preview from the composer's chain
        // too (search, selection, media preview, edit, reply): the layer is
        // closed from there, and the player follows.
        .onChange(of: layers.mediaPreviewOpen) { _, open in
            if !open { closeVideo() }
        }
        .onDisappear { teardown() }
    }

    // MARK: - The content, by kind

    @ViewBuilder private func content(_ media: MediaMeta) -> some View {
        switch media.kind {
        case .image: photo(media)
        case .video: video(media)
        case .audio: audio(media)
        case .file: file(media)
        }
    }

    // MARK: - Photo

    @ViewBuilder private func photo(_ media: MediaMeta) -> some View {
        if tile {
            tilePhoto(media)
        } else if let image = fileImage(media) {
            ZStack {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                    // The blur setting: the photo stays blurred until it is
                    // tapped (the web's `class:blur` and its "Tap to view").
                    .blur(radius: blurred ? 18 : 0)
                if blurred {
                    Label {
                        Text("Tap to view")
                    } icon: {
                        FaIcon("image", size: 12.8)
                    }
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.text)
                        .shadow(radius: 2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Cha7Palette.bg.opacity(0.6)))
                }
            }
            .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
            .background(Cha7Palette.panel2)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { if blurred { revealed = true } }
            .accessibilityLabel(media.have ? "Photo" : "Photo, \(sizeLabel(media))")
            .accessibilityHint(blurred ? "Tap to view the photo" : "")
        } else if let image = thumbImage(media) {
            ZStack(alignment: .bottom) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .accessibilityLabel("Photo, \(sizeLabel(media))")
                if !media.have {
                    Text(photoState(media))
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.text)
                        .shadow(radius: 2)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                        .frame(maxWidth: BubbleMedia.photoMaxWidth)
                }
            }
            .background(Cha7Palette.panel2)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            // No picture at all yet: the web still draws the frame — the
            // message's own aspect (4/3 when it is not known), the panel-2 box
            // and the state in it — and a tap on it asks for the file.
            photoFrame(media)
        }
    }

    /// The web's `.img` frame with no picture in it: the state at the bottom
    /// edge, and a tap that asks for the file (the web's `tapImage`).
    @ViewBuilder private func photoFrame(_ media: MediaMeta) -> some View {
        Button { tapPhoto(media) } label: {
            Text(photoState(media))
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.text)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
                .frame(width: BubbleMedia.photoMaxWidth,
                       height: min(BubbleMedia.photoMaxWidth / photoAspect(media), BubbleMedia.photoMaxHeight),
                       alignment: .bottom)
                .background(Cha7Palette.panel2)
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityLabel("Photo, \(sizeLabel(media))")
        .help("Load photo")
    }

    /// A square of an album's grid (the web's `.img.tile`: `aspect-ratio: 1 /
    /// 1`, `object-fit: cover`): the picture cropped to the cell, the state in
    /// it, and a tap that reveals a blurred photo, asks for the file, or picks
    /// the row in selection mode.
    @ViewBuilder private func tilePhoto(_ media: MediaMeta) -> some View {
        Button { tapPhoto(media) } label: {
            ZStack(alignment: .bottom) {
                if let image = fileImage(media) ?? thumbImage(media) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: blurred ? 18 : 0)
                }
                if blurred {
                    Label {
                        Text("Tap to view")
                    } icon: {
                        FaIcon("image", size: 13.6)
                    }
                        .font(Cha7Type.tileState)
                        .foregroundStyle(Cha7Palette.text)
                        .shadow(radius: 2)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Cha7Palette.bg.opacity(0.6)))
                        .padding(.bottom, 4)
                } else if !media.have {
                    Text(photoState(media))
                        .font(Cha7Type.tileState)
                        .foregroundStyle(Cha7Palette.text)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 2)
                        .padding(.bottom, 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background(Cha7Palette.panel2)
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        // The web's `.tile.on`: a ring and a quieter picture when picked.
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Cha7Palette.accent, lineWidth: model.selected.contains(message.id) ? 3 : 0))
        .opacity(model.selected.contains(message.id) ? 0.75 : 1)
        .accessibilityLabel(media.have ? "Photo" : "Photo, \(sizeLabel(media))")
    }

    /// A tap on a photo that is not a picture yet: in selection mode it picks
    /// the row, otherwise it reveals a blurred photo or asks for the file.
    private func tapPhoto(_ media: MediaMeta) {
        if model.selecting {
            model.toggleSelect(message.id)
            return
        }
        if blurred {
            revealed = true
        } else if !media.have, !removed(media) {
            // A square of an album has no link under it: the square itself is
            // the button, and it asks my other devices when the file is
            // missing (the web's `tileTap`).
            if tile, canAsk(media) {
                Task { await model.askDevices(message) }
            } else {
                load()
            }
        } else if let image = fileImage(media) {
            // The photo is here: it opens on the screen, big, with the time
            // and the ticks of its message under it (the web's `viewer`).
            model.openPhoto(message, image)
        }
    }

    /// The frame's aspect: the picture's own, or 4/3 when it is not known
    /// (the web's `ratio`).
    private func photoAspect(_ media: MediaMeta) -> CGFloat {
        guard let w = media.w, let h = media.h, w > 0, h > 0 else { return 4.0 / 3.0 }
        return CGFloat(w / h)
    }

    /// Whether the photo stays blurred until it is tapped (the web's
    /// `chats.blurPhotos`).
    private var blurred: Bool {
        model.blurPhotos && !revealed
    }

    /// The state of a photo that is not here yet (the web's own words).
    private func photoState(_ media: MediaMeta) -> String {
        switch state(media) {
        case .error(let reason): return reason
        case .asked: return MediaMissing.asked
        case .removed: return MediaMissing.removed
        case .expired: return "No longer on the server"
        case .tapToLoad: return "Tap to load · \(sizeLabel(media))"
        case .uploading: return "…"
        case .loading: return "Loading…"
        }
    }

    /// The hint under a file I asked my other devices for (the web's
    /// `askedDevices` hint).
    private var askedHint: some View {
        Text("It loads by itself once one of your devices that has it opens cha7.")
            .font(Cha7Type.note)
            .foregroundStyle(Cha7Palette.muted)
    }

    // MARK: - Video

    @ViewBuilder private func video(_ media: MediaMeta) -> some View {
        if videoOpen, let player = videoPlayer {
            VStack(alignment: .leading, spacing: 4) {
                PlayerView(player: player)
                    .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                HStack(spacing: 6) {
                    Button {
                        toggleVideoPlay()
                    } label: {
                        FaIcon(videoPlaying ? "pause" : "play", size: 14.7)
                    }
                    .buttonStyle(.plain)
                    .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                    .foregroundStyle(Cha7Palette.text)
                    .accessibilityLabel(videoPlaying ? "Pause" : "Play")
                    .help(videoPlaying ? "Pause" : "Play")
                    Spacer()
                    Text(fmtDur(videoLen > 0 ? videoLen : (media.dur ?? 0)))
                        .font(Cha7Type.digits(13))
                        .foregroundStyle(Cha7Palette.muted)
                        .accessibilityLabel("Duration \(fmtDur(videoLen > 0 ? videoLen : (media.dur ?? 0)))")
                }
            }
        } else {
            videoPoster(media)
        }
    }

    @ViewBuilder private func videoPoster(_ media: MediaMeta) -> some View {
        Button {
            tapVideo(media)
        } label: {
            ZStack {
                if let image = thumbImage(media) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .clipped()
                } else {
                    Rectangle().fill(Cha7Palette.panel2)
                }
                if media.have && fileURL(media) != nil {
                    // The play circle, as the web's `.vplay`.
                    Circle()
                        .fill(Cha7Palette.bg.opacity(0.6))
                        .frame(width: 48, height: 48)
                        .overlay(FaIcon("play", size: 20)
                            .foregroundStyle(Cha7Palette.text))
                }
                VStack {
                    Spacer()
                    Text(videoState(media))
                        .font(Cha7Type.note)
                        .foregroundStyle(media.have ? Cha7Palette.muted : Cha7Palette.text)
                        .frame(maxWidth: BubbleMedia.photoMaxWidth)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            }
            // A square of a grid (the gallery's video tile) takes the whole
            // cell; in a bubble the poster keeps the size of a photo.
            .frame(maxWidth: tile ? .infinity : BubbleMedia.photoMaxWidth,
                   maxHeight: tile ? .infinity : BubbleMedia.photoMaxHeight)
            .background(Cha7Palette.panel2)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(media.have ? "Play video" : "Load video")
        .accessibilityLabel(videoAccessibilityLabel(media))
        .accessibilityHint("Open the player")
    }

    private func videoState(_ media: MediaMeta) -> String {
        if media.have {
            return "\(fmtDur(media.dur ?? 0)) · \(sizeLabel(media))"
        }
        switch state(media) {
        case .error(let reason): return reason
        case .asked: return MediaMissing.asked
        case .removed: return MediaMissing.removedVideo
        case .expired: return "No longer on the server"
        case .tapToLoad: return "Tap to load · \(fmtDur(media.dur ?? 0)) · \(sizeLabel(media))"
        case .uploading: return "…"
        case .loading: return "Loading video…"
        }
    }

    private func videoAccessibilityLabel(_ media: MediaMeta) -> String {
        if media.have { return "Play video" }
        if let error = media.error { return "Video: \(error)" }
        if expired(media) { return "Video no longer on the server" }
        return "Load video"
    }

    // MARK: - Audio

    @ViewBuilder private func audio(_ media: MediaMeta) -> some View {
        if media.have, fileURL(media) != nil {
            audioControls(media)
        } else {
            audioWaitingRow(media)
        }
    }

    @ViewBuilder private func audioControls(_ media: MediaMeta) -> some View {
        HStack(spacing: Cha7Metrics.gap) {
            Button {
                toggleAudio(media)
            } label: {
                FaIcon(playing ? "pause" : "play", size: 14.7)
                    .frame(width: 34, height: 34)
                    .background(Cha7Palette.accent)
                    .foregroundStyle(Cha7Palette.accentInk)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            .accessibilityLabel(playing ? "Pause" : "Play")
            .help(playing ? "Pause" : "Play")

            // A recorded note draws its waveform; an audio file draws the
            // plain bar. The slider lies on top of the bars, invisible, for
            // the taps and the keyboard (the web's own rule).
            ZStack {
                if let wave = media.wave, !wave.isEmpty {
                    WaveBars(wave: wave, progress: audioProgress(media))
                        .frame(height: 26)
                }
                Slider(value: Binding(
                    get: { audioPos },
                    set: { newPos in
                        if let player = audioPlayer { seekAudio(newPos, player: player) }
                    }),
                    in: 0...sliderMax(media),
                    step: 0.1)
                    .frame(maxWidth: 140)
                    .tint(Cha7Palette.muted)
                    .opacity(media.wave.map { !$0.isEmpty } == true ? 0 : 1)
                    .accessibilityLabel("Position")
            }

            Text(fmtDur(playing || audioPos > 0 ? audioPos : (audioLength > 0 ? audioLength : (media.dur ?? 0))))
                .font(Cha7Type.digits(11.52))
                .foregroundStyle(Cha7Palette.muted)
                .frame(minWidth: 34, alignment: .trailing)

            Button {
                cycleRate()
            } label: {
                Text("\(rateLabel(rate))×")
                    .font(Cha7Type.time)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .frame(minWidth: Cha7Metrics.tapTarget)
            .foregroundStyle(Cha7Palette.text)
            .accessibilityLabel("Playback speed \(rate)×. Change speed")
            .help("Playback speed")
        }
        .onAppear { ensureAudioPlayer(media) }
    }

    /// How much of the note has been played, from 0 to 1.
    private func audioProgress(_ media: MediaMeta) -> Double {
        let total = audioLength > 0 ? audioLength : (media.dur ?? 0)
        guard total > 0 else { return 0 }
        return max(0, min(1, audioPos / total))
    }

    @ViewBuilder private func audioWaitingRow(_ media: MediaMeta) -> some View {
        HStack(alignment: .top, spacing: Cha7Metrics.gap) {
            FaIcon("music", size: 16)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 1) {
                Text(audioName(media))
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                Text(audioDetail(media))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    /// "Audio" for an audio file, "Voice message" for a recorded note: the
    /// only difference is whether the file has a name (the web's own rule).
    private func audioName(_ media: MediaMeta) -> String {
        guard let fname = media.fname, !fname.isEmpty else { return "Voice message" }
        return "Audio"
    }

    /// The detail under the headline, in the web's words (MediaView.svelte:343).
    private func audioDetail(_ media: MediaMeta) -> String {
        switch state(media) {
        case .error(let reason): return reason
        case .asked: return MediaMissing.asked
        case .removed: return "\(audioName(media)) removed from this device"
        case .expired: return "No longer on the server"
        case .tapToLoad: return "\(audioName(media)) · \(sizeLabel(media))"
        case .uploading, .loading: return "Loading \(audioName(media).lowercased())…"
        }
    }

    // MARK: - File

    @ViewBuilder private func file(_ media: MediaMeta) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // The web's `.ficon`: 34 px, the raised grey, the brand green.
            FaIcon("file", size: 16)
                .foregroundStyle(Cha7Palette.accent)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                    .fill(Cha7Palette.panel2))
            VStack(alignment: .leading, spacing: 2) {
                Text(fileName(media).isEmpty ? "File" : fileName(media))
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(fileDetail(media))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if media.have, fileURL(media) != nil {
                // The web's `.save` is a green link, not a button.
                Button {
                    saveFile(media)
                } label: {
                    Text("Save")
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(Cha7Palette.accent)
                }
                .buttonStyle(.plain)
                .frame(minHeight: Cha7Metrics.tapTarget, alignment: .center)
                .help("Save \(fileName(media))")
                .accessibilityLabel("Save \(fileName(media))")
            }
        }
    }

    private func fileDetail(_ media: MediaMeta) -> String {
        if media.have { return sizeLabel(media) }
        switch state(media) {
        case .error(let reason): return reason
        case .asked: return MediaMissing.asked
        case .removed: return "\(MediaMissing.removed) · \(sizeLabel(media))"
        case .expired: return "No longer on the server"
        case .tapToLoad: return sizeLabel(media)
        case .uploading, .loading: return "Loading… · \(sizeLabel(media))"
        }
    }

    // MARK: - The load link

    @ViewBuilder private func loadLink(_ media: MediaMeta) -> some View? {
        Button {
            load()
        } label: {
            Text(loadText(media))
                .cha7Button(.link)
        }
        .buttonStyle(.plain)
        .frame(minHeight: Cha7Metrics.tapTarget, alignment: .leading)
    }

    private func loadText(_ media: MediaMeta) -> String {
        if media.error != nil { return "Try again" }
        let noun: String = switch media.kind {
        case .image: "photo"
        case .video: "video"
        case .audio: "audio"
        case .file: "file"
        }
        return "Load \(noun) (\(sizeLabel(media)))"
    }

    // MARK: - The link that asks the other devices

    /// The link the web offers when the file is missing and the account has
    /// another device (MediaView.svelte:283): "Get it from my other
    /// devices".
    ///
    /// It is the same link the web draws — a small link under the row — and
    /// it asks: the row is marked as asked and my other devices are told.
    private var askLink: some View {
        Button {
            Task { await model.askDevices(message) }
        } label: {
            Text(MediaMissing.ask)
                .cha7Button(.link)
        }
        .buttonStyle(.plain)
        .frame(minHeight: Cha7Metrics.tapTarget, alignment: .leading)
        .help("Ask my other devices for this file")
    }

    // MARK: - Helpers

    private func fileURL(_ media: MediaMeta) -> URL? {
        guard let folder else { return nil }
        let url = folder.appendingPathComponent(media.id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func fileImage(_ media: MediaMeta) -> NSImage? {
        guard media.kind == .image, media.have, let url = fileURL(media) else { return nil }
        return NSImage(contentsOf: url)
    }

    private func thumbImage(_ media: MediaMeta) -> NSImage? {
        guard let raw = media.thumb, !raw.isEmpty, let data = Base64URL.decode(raw) else { return nil }
        return NSImage(data: data)
    }

    private func fileName(_ media: MediaMeta) -> String {
        Names.cleanFileName(media.fname ?? "")
    }

    /// The size, in the web's own two branches: "1.2 MB" over a megabyte,
    /// and the kilobytes rounded up below it (MediaView.svelte:171).
    private func sizeLabel(_ media: MediaMeta) -> String {
        let bytes = Double(media.size)
        if bytes > 1024 * 1024 {
            return String(format: "%.1f MB", bytes / 1024 / 1024)
        }
        return "\(Int(ceil(bytes / 1024))) KB"
    }

    /// The web's `askedDevices`: I asked my other devices for this file and
    /// one that has it has not answered yet.
    private func askedDevices(_ media: MediaMeta) -> Bool { media.askedDevices }

    /// The web's `removed`: I took this file off this device myself ("Clean
    /// up" in the chat's media). The message stays; the file is gone here.
    private func removed(_ media: MediaMeta) -> Bool { media.removedFromDevice }

    /// The state of a file that is not here, in the web's order: the error,
    /// then the asking, then the removal, then the expiry, and only then
    /// what is left to do about it.
    private func state(_ media: MediaMeta) -> MediaFileState {
        media.fileState(expired: expired(media), waiting: waiting(media), out: message.out)
    }

    /// The web's `waiting`: the file is not here, and this device is the one
    /// that brings it down.
    ///
    /// Mine, the bytes have to be up first; theirs, the chat has to be one
    /// that downloads its files.
    private func waiting(_ media: MediaMeta) -> Bool {
        guard !media.have, !removed(media), media.error == nil,
              media.asked == nil, !expired(media) else { return false }
        if message.out { return media.uploaded == true }
        return contactAccepted
    }

    /// Whether this chat is one whose files come down (the web's
    /// `chats.activeContact?.status === 'accepted'`).
    ///
    /// A chat this device does not know is taken for an accepted one: the
    /// file is not here for a reason of its own.
    private var contactAccepted: Bool {
        guard let contact = model.chats.first(where: { $0.pub == message.peer }) else { return true }
        return contact.status == .accepted
    }

    /// The web's `canAsk`: the file is missing, and the account has another
    /// device that may still have it.
    private func canAsk(_ media: MediaMeta) -> Bool {
        media.canAsk(deleted: message.deleted, expired: expired(media), multi: model.otherDevices)
    }

    private func expired(_ media: MediaMeta) -> Bool {
        !media.have && !message.out && Date().millisSinceEpoch - message.ts > Cha7Protocol.retentionMs
    }


    private func rateLabel(_ rate: Double) -> String {
        rate == rate.rounded() ? String(Int(rate)) : String(rate)
    }

    private func fmtDur(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private func sliderMax(_ media: MediaMeta) -> Double {
        max(audioLength, media.dur ?? 0.1, 0.1)
    }

    // MARK: - Playing and seeking

    private func ensureAudioPlayer(_ media: MediaMeta) {
        guard audioPlayer == nil, let url = fileURL(media) else { return }
        let player = AVPlayer(url: url)
        observeAudio(player)
        // The audio is in the list of the sounds: it stops the others and
        // they stop it (the web's `solo.ts`).
        Solo.shared.join(ObjectIdentifier(player), pause: { player.pause() })
        audioPlayer = player
    }

    private func observeAudio(_ player: AVPlayer) {
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [self] time in
            let s = CMTimeGetSeconds(time)
            if s.isFinite {
                Task { @MainActor in self.audioPos = s }
            }
        }
        if let item = player.currentItem {
            let seconds = item.duration.seconds
            if seconds.isFinite, seconds > 0 {
                Task { @MainActor in self.audioLength = seconds }
            }
        }
    }

    private func toggleAudio(_ media: MediaMeta) {
        if playing {
            audioPlayer?.pause()
            playing = false
            return
        }
        ensureAudioPlayer(media)
        guard let player = audioPlayer else { return }
        player.rate = Float(rate)
        Solo.shared.started(ObjectIdentifier(player))
        player.play()
        playing = true
    }

    private func seekAudio(_ pos: Double, player: AVPlayer) {
        let target = CMTime(seconds: max(0, pos), preferredTimescale: 600)
        Task {
            _ = try? await player.seek(to: target)
        }
        audioPos = pos
    }

    private func cycleRate() {
        let index = RATES.firstIndex(of: rate) ?? 0
        rate = RATES[(index + 1) % RATES.count]
        audioPlayer?.rate = Float(rate)
    }

    private func toggleVideoPlay() {
        guard let player = videoPlayer else { return }
        if videoPlaying {
            player.pause()
            videoPlaying = false
        } else {
            Solo.shared.started(ObjectIdentifier(player))
            player.play()
            videoPlaying = true
        }
    }

    private func tapVideo(_ media: MediaMeta) {
        guard let url = fileURL(media) else {
            // A file that I took off this device does not load by itself.
            if !removed(media) { load() }
            return
        }
        if videoOpen, let existing = videoPlayer {
            // Already open: the tap only toggles playback.
            toggleVideoPlay()
            return
        }
        let player = AVPlayer(url: url)
        videoPlayer = player
        videoOpen = true
        videoPlaying = true
        // The open preview is a layer the Escape key unwinds.
        layers.mediaPreviewOpen = true
        observeVideo(player)
        // The video is in the list of the sounds (the web's `solo.ts`).
        Solo.shared.join(ObjectIdentifier(player), pause: { player.pause() })
        Solo.shared.started(ObjectIdentifier(player))
        player.play()
    }

    private func observeVideo(_ player: AVPlayer) {
        if let item = player.currentItem {
            let seconds = item.duration.seconds
            if seconds.isFinite, seconds > 0 {
                videoLen = seconds
            }
        }
        player.addBoundaryTimeObserver(forTimes: [NSValue(time: .zero)], queue: .main) { [self] in
            Task { @MainActor in self.videoPlaying = false }
        }
        // The video's own controls can start it as well: when it starts, the
        // other players stop.
        videoStatus = player.publisher(for: \.timeControlStatus).sink { status in
            guard status == .playing else { return }
            Task { @MainActor in Solo.shared.started(ObjectIdentifier(player)) }
        }
    }

    // MARK: - Closing

    /// ESC closes only the topmost layer of the media stage — the open video
    /// player — leaving the photo and the audio controls where they are.
    private func closeVideo() {
        guard videoOpen else { return }
        videoPlayer?.pause()
        videoPlaying = false
        videoOpen = false
        if layers.mediaPreviewOpen { layers.mediaPreviewOpen = false }
    }

    private func teardown() {
        if let audioPlayer { Solo.shared.leave(ObjectIdentifier(audioPlayer)) }
        if let videoPlayer { Solo.shared.leave(ObjectIdentifier(videoPlayer)) }
        audioPlayer?.pause()
        videoPlayer?.pause()
        if playing { playing = false }
        if videoPlaying { videoPlaying = false }
    }

    // Save a file the user owns: the decrypted file, under its own name.
    private func saveFile(_ media: MediaMeta) {
        guard let url = fileURL(media) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(media)
        panel.title = "Save file"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.copyItem(at: url, to: dest)
        }
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        nsView.player = player
    }
}
