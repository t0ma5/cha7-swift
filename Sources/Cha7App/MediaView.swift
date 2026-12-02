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
// The states when the file is not on this device (loading, error, expired)
// are the web's own words. What the web knows about other devices (asking
// them, the blur setting, the clean-up that removed the file) is not ported
// here, so the plain states are shown.

import AppKit
import AVKit
import Foundation
import SwiftUI
import Cha7Core

struct MediaView: View {
    /// The whole message: the media record, whether it is one of mine, and
    /// the time line under it.
    let message: Message
    let palette: BubblePalette
    /// Where the decrypted files live. Nil, or a file that is not there, means
    /// the view falls back to what travelled inside the message.
    var folder: URL?
    /// The load link: asks the model to fetch the file.
    var load: () -> Void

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

    /// The web's speed cycle for audio (MediaView.svelte: RATES).
    private let RATES: [Double] = [1, 1.5, 2]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let media {
                content(media)
                if !media.have, !expired(media) { loadLink(media) }
            }
        }
        // ESC closes the topmost layer of the media stage: the open video
        // player. One layer, exactly as the web's ESC unwinds only the topmost
        // (§4 of the spec) — a photo has no layer of its own here.
        .onExitCommand { closeVideo() }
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
        if let image = fileImage(media) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                .background(Cha7Palette.bg)
                .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                .accessibilityLabel(media.have ? "Photo" : "Photo, \(sizeLabel(media))")
        } else if let image = thumbImage(media) {
            ZStack(alignment: .bottom) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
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
            .background(Cha7Palette.bg)
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        } else {
            loadingRow(media)
        }
    }

    private func photoState(_ media: MediaMeta) -> String {
        if let error = media.error { return error }
        if expired(media) { return "No longer on the server" }
        if message.out && media.uploaded != true { return "…" }
        return "Loading…"
    }

    // MARK: - Video

    @ViewBuilder private func video(_ media: MediaMeta) -> some View {
        if videoOpen, let player = videoPlayer {
            VStack(alignment: .leading, spacing: 4) {
                PlayerView(player: player)
                    .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                    .background(Cha7Palette.bg)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                HStack(spacing: 6) {
                    Button {
                        toggleVideoPlay()
                    } label: {
                        Image(systemName: videoPlaying ? "pause.fill" : "play.fill")
                            .font(Cha7Type.button)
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
                    Rectangle().fill(Cha7Palette.bg)
                }
                if media.have && fileURL(media) != nil {
                    // The play circle, as the web's `.vplay`.
                    Circle()
                        .fill(Cha7Palette.bg.opacity(0.6))
                        .frame(width: 48, height: 48)
                        .overlay(Image(systemName: "play.fill")
                            .font(.custom(Cha7Font.family, size: 20))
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
            .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
            .background(Cha7Palette.bg)
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(media.have ? "Play video" : "Load video")
        .accessibilityLabel(videoAccessibilityLabel(media))
        .accessibilityHint("Open the player")
    }

    private func videoState(_ media: MediaMeta) -> String {
        if let error = media.error { return error }
        if expired(media) { return "No longer on the server" }
        if media.have {
            return "\(fmtDur(media.dur ?? 0)) · \(sizeLabel(media))"
        }
        if message.out && media.uploaded != true { return "…" }
        return "Loading video…"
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
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(Cha7Type.button)
                    .frame(width: 34, height: 34)
                    .background(Cha7Palette.accent)
                    .foregroundStyle(Cha7Palette.accentInk)
                    .clipShape(Circle())
                    .shadow(radius: 1)
            }
            .buttonStyle(.plain)
            .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            .accessibilityLabel(playing ? "Pause" : "Play")
            .help(playing ? "Pause" : "Play")

            Slider(value: Binding(
                get: { audioPos },
                set: { newPos in
                    if let player = audioPlayer { seekAudio(newPos, player: player) }
                }),
                in: 0...sliderMax(media),
                step: 0.1)
                .frame(maxWidth: 140)
                .tint(Cha7Palette.muted)
                .accessibilityLabel("Position")

            Text(fmtDur(playing || audioPos > 0 ? audioPos : (audioLength > 0 ? audioLength : (media.dur ?? 0))))
                .font(Cha7Type.digits(13))
                .foregroundStyle(Cha7Palette.muted)
                .frame(minWidth: 34, alignment: .trailing)

            Button {
                cycleRate()
            } label: {
                Text("\(rateLabel(rate))×")
                    .font(Cha7Type.digits(13))
                    .padding(.horizontal, Cha7Metrics.gap)
                    .padding(.vertical, 1)
                    .frame(minHeight: Cha7Metrics.controlHeight)
                    .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .frame(minWidth: Cha7Metrics.tapTarget)
            .foregroundStyle(Cha7Palette.muted)
            .accessibilityLabel("Playback speed \(rate)×. Change speed")
            .help("Playback speed")
        }
        .onAppear { ensureAudioPlayer(media) }
    }

    @ViewBuilder private func audioWaitingRow(_ media: MediaMeta) -> some View {
        HStack(alignment: .top, spacing: Cha7Metrics.gap) {
            Image(systemName: "music.note")
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 1) {
                Text("Audio")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                Text(audioDetail(media))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    private func audioDetail(_ media: MediaMeta) -> String {
        if let error = media.error { return error }
        if expired(media) { return "No longer on the server" }
        var parts: [String] = []
        if let dur = media.dur, dur > 0 { parts.append(fmtDur(dur)) }
        if !media.have { parts.append(message.out && media.uploaded != true ? "Uploading…" : "Loading…") }
        parts.append(sizeLabel(media))
        return parts.joined(separator: " · ")
    }

    // MARK: - File

    @ViewBuilder private func file(_ media: MediaMeta) -> some View {
        HStack(alignment: .top, spacing: Cha7Metrics.gap) {
            Image(systemName: "doc")
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 1) {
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
                Button {
                    saveFile(media)
                } label: {
                    Text("Save")
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .frame(minHeight: Cha7Metrics.tapTarget, alignment: .center)
                .help("Save \(fileName(media))")
                .accessibilityLabel("Save \(fileName(media))")
            }
        }
    }

    private func fileDetail(_ media: MediaMeta) -> String {
        if let error = media.error { return error }
        if expired(media) { return "No longer on the server" }
        if !media.have { return "Loading… · \(sizeLabel(media))" }
        return sizeLabel(media)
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

    private func sizeLabel(_ media: MediaMeta) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(media.size), countStyle: .file)
    }

    private func expired(_ media: MediaMeta) -> Bool {
        !media.have && !message.out && Date().millisSinceEpoch - message.ts > Cha7Protocol.retentionMs
    }

    private func loadingRow(_ media: MediaMeta) -> some View {
        HStack(alignment: .top, spacing: Cha7Metrics.gap) {
            Image(systemName: imageIcon(media))
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 1) {
                Text(headline(media))
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(loadingDetail(media))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    private func imageIcon(_ media: MediaMeta) -> String {
        switch media.kind {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "music.note"
        case .file: return "doc"
        }
    }

    /// The headline: a file is called by its name; everything else by what it is.
    private func headline(_ media: MediaMeta) -> String {
        switch media.kind {
        case .file:
            let name = fileName(media)
            return name.isEmpty ? "File" : name
        case .video: return "Video"
        case .audio: return "Audio"
        case .image: return "Photo"
        }
    }

    private func loadingDetail(_ media: MediaMeta) -> String {
        if let error = media.error { return error }
        var parts: [String] = []
        if let dur = media.dur, dur > 0 { parts.append(fmtDur(dur)) }
        if expired(media) {
            parts.append("No longer on the server")
        } else if !media.have {
            parts.append(message.out && media.uploaded != true ? "Uploading…" : "Loading…")
        }
        parts.append(sizeLabel(media))
        return parts.joined(separator: " · ")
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
            player.play()
            videoPlaying = true
        }
    }

    private func tapVideo(_ media: MediaMeta) {
        guard let url = fileURL(media) else {
            load()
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
        observeVideo(player)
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
    }

    // MARK: - Closing

    /// ESC closes only the topmost layer of the media stage — the open video
    /// player — leaving the photo and the audio controls where they are.
    private func closeVideo() {
        guard videoOpen else { return }
        videoPlayer?.pause()
        videoPlaying = false
        videoOpen = false
    }

    private func teardown() {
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
