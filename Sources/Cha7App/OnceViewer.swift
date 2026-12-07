// The view-once content, on screen.
//
// The content of a view-once message is in memory and nowhere else: the file
// was deleted and the row was scrubbed the moment it was opened, so this is
// the only copy there is. It is shown once, and closing the window is what
// makes it disappear.
//
// The web client has a full-screen view for it (`OnceView.svelte`); here it is
// a sheet over the chat, which is the same thing on a Mac. Audio plays inline
// and the overlay closes when it ends; a video plays the same way and shows
// its first frame; a file is never shown and can be saved once; an image is
// shown whole; a text is shown as message blocks (unchanged).

import SwiftUI
import AppKit
import AVFoundation
import Combine
import Cha7Core

struct OnceViewer: View {
    let content: AppModel.OnceContent
    @State private var revealed = false
    @State private var mediaPlayer: AVPlayer?
    @State private var tempFile: URL?
    @State private var playing = false
    @State private var position = 0.0
    @State private var mediaError: String?
    @State private var fileSaved = false
    @State private var fileOutcome = ""
    @State private var endCancellable: AnyCancellable?
    // The reply: a field and a button at the bottom, like the web's box. The
    // reply is sent as view once and closes the sheet on success.
    @State private var reply = ""
    @State private var sending = false
    @State private var replyError = ""
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel

    private var isMedia: Bool {
        content.kind == .audio || content.kind == .voice || content.kind == .video
    }

    var body: some View {
        VStack(spacing: 14) {
            titleBar
            body_
            Text(foot)
                .font(Cha7Type.note)
                .foregroundStyle(Color.white.opacity(0.7))
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            replyRow
        }
        .padding(24)
        .frame(minWidth: 360, idealWidth: 560, minHeight: 280)
        // The web's overlay (OnceView.svelte:224): black, nearly opaque, and
        // white words on it.
        .background(Color.black.opacity(0.96))
        .foregroundStyle(.white)
        .onExitCommand { dismiss() }
        .onAppear { stageMedia() }
        .onDisappear { teardown() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                tick()
            }
        }
    }

    /// The sheet's header: the view-once icon, what it was, and the quiet
    /// close button at the top right (the web's close icon).
    private var titleBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.accent)
            Text(title)
                .font(Cha7Type.smallTitle)
                .tracking(-0.14)
                .foregroundStyle(.white)
            Spacer(minLength: 16)
            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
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

    /// The foot, like the web's: file can be saved once, audio/video plays once.
    private var foot: String {
        switch content.kind {
        case .file:
            return "It can be saved once. When you close this, it is gone from this device."
        case .audio, .voice, .video:
            return "It plays once. When it ends or you close this, it is gone from this device."
        case .image, .text:
            return "When you close this, it is gone from this device."
        }
    }

    /// The content itself: the picture, the words, the audio/video player, or
    /// the file's name — a file is never shown, only named (the web's rule
    /// for a file bubble).
    @ViewBuilder
    private var body_: some View {
        switch content.kind {
        case .image:
            if let bytes = content.bytes, let image = NSImage(data: bytes) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 520, maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius))
            } else {
                Text("The file is no longer on this device.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
        case .text:
            ScrollView {
                MessageBlocks(text: content.text, link: Cha7Palette.accent,
                              textColor: Cha7Palette.text, quiet: Cha7Palette.muted,
                              baseSize: 16, revealed: $revealed)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 520, maxHeight: 320)
        case .audio, .voice:
            VStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(Cha7Type.title)
                    .foregroundStyle(Cha7Palette.muted)
                Text(content.name ?? "Voice message")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                if mediaPlayer != nil {
                    playerRow
                } else {
                    Text(mediaError ?? "The file is no longer on this device.")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
        case .video:
            VStack(spacing: 10) {
                if let player = mediaPlayer {
                    InlineVideoPlayer(player: player)
                        .frame(maxWidth: 520, maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius))
                    playerRow
                } else {
                    Text(mediaError ?? "The file is no longer on this device.")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
        case .file:
            fileView
        }
    }

    /// The play/pause row: a toggle, the progress, the time — like the web's
    /// `.player`. Shows the full duration until something has played, then the
    /// position (the web's `playing || pos ? pos : length`).
    private var playerRow: some View {
        HStack(spacing: 10) {
            Button(action: togglePlayback) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.accentInk)
                    .frame(width: 36, height: 36)
                    .background(Cha7Palette.accent)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(playing ? "Pause" : "Play")
            ProgressView(value: min(position, max(mediaDuration, 0.001)),
                         total: max(mediaDuration, 0.001))
                .tint(Cha7Palette.accent)
                .frame(minWidth: 80)
            Text(fmt(position > 0 || playing ? position : mediaDuration))
                .font(Cha7Type.digits(13))
                .foregroundStyle(Cha7Palette.muted)
                .frame(minWidth: 46, alignment: .trailing)
        }
        .frame(maxWidth: 420)
    }

    /// The file: never shown, only named, with a save button that writes the
    /// bytes to a location the user picks (a Save… dialog). One save; the
    /// outcome is said under the button.
    private var fileView: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: "doc")
                    .font(Cha7Type.title)
                    .foregroundStyle(Cha7Palette.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Names.cleanFileName(content.name ?? ""))
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.text)
                        .lineLimit(1)
                    if !sizeText.isEmpty {
                        Text(sizeText)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                }
                .frame(maxWidth: 260, alignment: .leading)
                Spacer()
                if fileSaved {
                    Label("Saved", systemImage: "checkmark")
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.accent)
                } else if content.bytes != nil {
                    Button("Save to…", action: saveFile)
                        .buttonStyle(.plain)
                        .cha7Button(.primary)
                }
            }
            if !fileOutcome.isEmpty {
                Text(fileOutcome)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
        .frame(maxWidth: 460)
    }

    // MARK: - Reply (sent as view once)

    /// The reply box at the bottom: the text field and its send button, with
    /// the error under it when the send fails. Enter sends (a person on a
    /// desktop can submit without the button).
    private var replyRow: some View {
        VStack(spacing: 6) {
            if !replyError.isEmpty {
                Text(replyError)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 8) {
                TextField("Reply · view once", text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Cha7Type.body)
                    .lineLimit(1...6)
                    .onSubmit(submitReply)
                    .accessibilityLabel("Reply sent as view once")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                                .fill(Color.white.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                             .strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                Button(action: submitReply) {
                    Image(systemName: "paperplane.fill")
                        .font(Cha7Type.bodyMedium)
                        .foregroundStyle(Cha7Palette.accentInk)
                        .frame(width: Cha7Metrics.fieldHeight, height: Cha7Metrics.fieldHeight)
                        .background(Cha7Palette.accent)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send reply as view once")
                .disabled(sending || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(sending ? 0.5 : 1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Sends the reply as view once. On success the sheet closes (as the web's
    /// overlay does); on failure the error is said under the box and the sheet
    /// stays open.
    private func submitReply() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !text.isEmpty else { return }
        // The reply rides the same chat this content belongs to. The one
        // construction site knows the peer; the fallback is the open chat.
        let peer = content.peer.isEmpty ? (model.openPeer ?? "") : content.peer
        sending = true
        replyError = ""
        Task {
            let sent = await model.sendOnceReply(to: peer, text: text)
            await MainActor.run {
                sending = false
                if sent {
                    dismiss()
                } else {
                    replyError = model.errorText ?? "Couldn’t send the reply."
                }
            }
        }
    }

    // MARK: - Media staging

    /// Stages the audio/video bytes as a temp file the player reads. The file
    /// is removed when the sheet closes (nothing else holds the content).
    private func stageMedia() {
        guard isMedia, let bytes = content.bytes, !bytes.isEmpty else { return }
        let dir = FileManager.default.temporaryDirectory
        let tmp = dir.appendingPathComponent("cha7-once-\(UUID().uuidString).\(extensionFor(content.mime))")
        do {
            try bytes.write(to: tmp)
        } catch {
            mediaError = "Couldn’t load the media."
            return
        }
        tempFile = tmp
        // AVPlayer plays every codec the web's <audio>/<video> would; audio
        // included, since AVAudioPlayer can't do ogg/flac/opus.
        let player = AVPlayer(url: tmp)
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = true
        mediaPlayer = player
        // The media is in the list of the sounds: it stops the others and
        // they stop it (the web's `solo.ts`).
        Solo.shared.join(ObjectIdentifier(player), pause: { player.pause() })
        // Close the overlay when the media plays to its end (the web closes
        // the overlay too — there is no reply box here to keep it up).
        endCancellable = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .sink { note in
                guard let item = note.object as? AVPlayerItem,
                      item === player.currentItem else { return }
                let player = player
                Task { @MainActor in
                    player.pause()
                    // A reply being typed keeps the sheet: the audio/video does
                    // not play again (the web does the same, the picture goes
                    // and the reply box stays).
                    if sending || !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
                    dismiss()
                }
            }
    }

    private func teardown() {
        endCancellable?.cancel()
        endCancellable = nil
        if let mediaPlayer { Solo.shared.leave(ObjectIdentifier(mediaPlayer)) }
        mediaPlayer?.pause()
        mediaPlayer = nil
        if let tempFile { try? FileManager.default.removeItem(at: tempFile) }
        tempFile = nil
    }

    private var mediaDuration: Double {
        if let item = mediaPlayer?.currentItem,
           item.duration.seconds.isFinite, item.duration.seconds > 0 {
            return item.duration.seconds
        }
        return content.duration ?? 0
    }

    /// Progress. Playback ends are reported by the notification (see above).
    private func tick() {
        guard let player = mediaPlayer else { return }
        playing = player.timeControlStatus == .playing
        position = max(0, player.currentTime().seconds)
    }

    private func togglePlayback() {
        guard let player = mediaPlayer else { return }
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            Solo.shared.started(ObjectIdentifier(player))
            player.play()
        }
    }

    // MARK: - File save

    private func saveFile() {
        guard let bytes = content.bytes, !fileSaved else { return }
        let panel = NSSavePanel()
        panel.title = "Save view-once file"
        panel.nameFieldStringValue = Names.cleanFileName(content.name ?? "file")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try bytes.write(to: url)
            fileSaved = true
            fileOutcome = "Saved “\(url.lastPathComponent)”."
        } catch {
            fileOutcome = "Couldn’t save: \(error.localizedDescription)"
        }
    }

    // MARK: - Formatting

    private var sizeText: String {
        guard let bytes = content.bytes, !bytes.isEmpty else { return "" }
        let n = bytes.count
        return n > 1024 * 1024
            ? String(format: "%.1f MB", Double(n) / 1024 / 1024)
            : "\(Int(ceil(Double(n) / 1024))) KB"
    }

    private func fmt(_ s: Double) -> String {
        let secs = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }

    /// A file extension the player understands, from the mime (the bytes are
    /// trusted as-is, like the web's blob URL).
    private func extensionFor(_ mime: String) -> String {
        let m = mime.lowercased()
        if m.contains("webm") { return "webm" }
        if m.contains("quicktime") || m.contains("mov") { return "mov" }
        if m.contains("mp4") || m.contains("m4v") { return "mp4" }
        if m.contains("mpeg") || m.contains("mp3") { return "mp3" }
        if m.contains("m4a") || m.contains("mp4a") || m.contains("aac") { return "m4a" }
        if m.contains("wav") { return "wav" }
        if m.contains("ogg") { return "ogg" }
        if m.contains("flac") { return "flac" }
        if m.contains("opus") { return "opus" }
        return "dat"
    }
}

/// The video: a player layer in a plain AppKit view. macOS 14's SwiftUI
/// VideoPlayer is not wired into this SDK, so the layer does the same job —
/// it shows the first frame until play is pressed and is closed by the sheet,
/// not by any player controls.
struct InlineVideoPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.layer?.addSublayer(view.playerLayer)
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {}

    final class PlayerNSView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            playerLayer.videoGravity = .resizeAspect
            wantsLayer = true
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            playerLayer.videoGravity = .resizeAspect
            wantsLayer = true
        }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }
    }
}
