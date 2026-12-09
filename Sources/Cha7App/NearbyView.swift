// "Nearby (no internet)": the screen that sets up a chat with no server.
//
// The web client's own page is `web/src/components/P2PNear.svelte`, and this
// is its port: the same steps, the same words, the same refusals. What the
// web draws with its own components is drawn here with the app's.
//
// The screen opens with the two ways in ("Show my code" and "Scan their
// code"), the code itself is a picture the camera of the other device reads,
// and the chat opens on both once both codes have been scanned.

import SwiftUI
import AppKit
import AVFoundation
import Cha7Core

/// The screen of Nearby: the codes, and then the chat.
struct NearbyView: View {
    /// The contact's public key.
    let peer: String
    /// The name the screen calls them by.
    let peerName: String
    /// The key the two accounts share (32 bytes).
    let key: Data
    /// My own account key (base64url): the tag of my codes names me.
    let myPub: String
    /// The screen is closed.
    let onClose: () -> Void

    @StateObject private var chat: NearChat
    /// Whether a code is being made.
    @State private var busy = false
    /// Whether the camera is open on the other person's code.
    @State private var scanning = false
    /// Why a code was not taken.
    @State private var hint = ""
    /// The code that was pasted.
    @State private var pasted = ""
    /// Whether the code was copied.
    @State private var copied = false
    /// What is being written.
    @State private var draft = ""
    /// Whether a file is being read and prepared.
    @State private var preparing = false

    @MainActor
    init(peer: String, peerName: String, key: Data, myPub: String, onClose: @escaping () -> Void = {}) {
        self.peer = peer
        self.peerName = peerName
        self.key = key
        self.myPub = myPub
        self.onClose = onClose
        _chat = StateObject(wrappedValue: NearChat(peer: peer, peerName: peerName, key: key, myPub: myPub))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if chat.state == .open || chat.state == .connecting {
                log
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    now
                    noCamera
                    how
                }
            }
        }
        .padding(18)
        .frame(width: 460, height: 660)
        .background(Cha7Palette.bg)
        .sheet(isPresented: $scanning) {
            NearScannerView(name: peerName) { text in
                take(text)
            }
        }
    }

    // ---------- the title ----------

    /// The web's header: the way out, the icon and the words.
    private var header: some View {
        HStack(spacing: 6) {
            Button {
                chat.close()
                onClose()
            } label: {
                FaIcon("back", size: 14.7)
                    .foregroundStyle(Cha7Palette.muted)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
            FaIcon("qr", size: 14.7)
                .foregroundStyle(Cha7Palette.accent)
            Text("Nearby (no internet)")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 0)
        }
    }

    // ---------- the code, or the two ways in ----------

    /// The web's first panel: the code when there is one, and the two ways in
    /// when there is not.
    private var now: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code = chat.code {
                if chat.state == .offering {
                    Text("1. Let \(peerName) scan this code.")
                        .font(Cha7Type.bodyMedium)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Now let \(peerName) scan this code.")
                        .font(Cha7Type.bodyMedium)
                        .fixedSize(horizontal: false, vertical: true)
                }
                qr(code)
                if chat.state == .offering {
                    Text("2. \(peerName)'s device then shows a code of its own. Scan it.")
                        .font(Cha7Type.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        scanning = true
                    } label: {
                        Label {
                            Text("Scan theirs")
                        } icon: {
                            FaIcon("qr", size: 13.6)
                        }
                            .cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("The chat opens by itself once it is scanned. The code may change while you wait: the one on screen is always the right one.")
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    startOver()
                } label: {
                    Text("Start over")
                        .cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            } else if busy {
                Text("Making your code…")
                    .font(Cha7Type.bodyMedium)
                Button {
                    startOver()
                } label: {
                    Text("Start over")
                        .cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            } else {
                intro
            }
            if !hint.isEmpty && !scanning {
                Label {
                    Text(hint)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    FaIcon("warn", size: 13.6)
                }
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.yellow)
            }
            if !chat.error.isEmpty {
                Text(chat.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if chat.failed {
                Text("Couldn't connect. Both devices must be on the same wifi or hotspot, and the network must let its devices reach each other (guest wifi often doesn't: use a phone's hotspot).")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cha7Card()
    }

    /// The two ways in, and what the web says about them.
    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chat with \(peerName) when there is no internet: straight between your two devices, over the wifi or hotspot you are both on. No server takes part. Nothing is saved.")
                .font(Cha7Type.body)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                step(1, "One of you taps Show my code. The other taps Scan their code and scans it.")
                step(2, "The device that scanned then shows a code of its own. The first device scans that.")
                step(3, "The chat opens on both.")
            }
            HStack(spacing: 8) {
                Button {
                    show()
                } label: {
                    Label {
                        Text("Show my code")
                    } icon: {
                        FaIcon("qr", size: 13.6)
                    }
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
                Button {
                    scanning = true
                } label: {
                    Text("Scan their code")
                        .cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            }
            Text("Allow the camera when asked: it reads the codes, and lets the two devices find each other on this network. You'll both see each other's address on this network.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One step of the list.
    private func step(_ n: Int, _ words: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n).")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
            Text(words)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The code, as a picture the other camera reads.
    private func qr(_ code: String) -> some View {
        Group {
            if let image = Cha7QR.image(for: code) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 224, height: 224)
                    .padding(8)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // ---------- the code as text ----------

    /// The web's "No camera?" panel: the codes can also go as text.
    private var noCamera: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No camera?")
                .font(Cha7Type.bodyMedium)
            Text("The codes can also go as text, when there is a way to pass text between the two devices (two browsers on one computer, for example).")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let code = chat.code {
                TextField("My code", text: .constant(code))
                    .cha7Field(monospaced: true)
                    .disabled(true)
                HStack(spacing: 8) {
                    Button {
                        copy(code)
                    } label: {
                        Label {
                            Text(copied ? "Copied" : "Copy my code")
                        } icon: {
                            FaIcon("copy", size: 13.6)
                        }
                            .cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
            }
            if chat.code == nil || chat.state == .offering {
                HStack(spacing: 8) {
                    TextField("Paste their code", text: $pasted)
                        .cha7Field(monospaced: true)
                        .onSubmit { usePasted() }
                    Button {
                        usePasted()
                    } label: {
                        Text("Use this code")
                            .cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .cha7Card()
    }

    // ---------- how it works ----------

    /// The web's last panel: what the codes are and are not.
    private var how: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How it works")
                .font(Cha7Type.bodyMedium)
            bullet("No server.", "The two codes carry what your browsers need to find each other (a local address, a one-time password, the fingerprint of the encryption key). Nothing is sent to cha7, and no STUN or TURN server is asked.")
            bullet("Contacts only.", "Each code is sealed with a key that only your account and \(peerName)'s can make. A code from anyone else, or made for someone else, is refused.")
            bullet("Encrypted.", "The chat is the usual P2P chat (WebRTC data channel, DTLS), tied to the two codes, so nobody else on the network can read it or step in.")
            bullet("Same network.", "Both devices on one wifi, or one on the other's hotspot. A network that keeps its devices apart can't be used.")
        }
        .cha7Card()
    }

    /// One point of "How it works": the word in bold, and the rest.
    private func bullet(_ head: String, _ words: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(head)
                .font(Cha7Type.smallMedium)
                .foregroundStyle(Cha7Palette.text)
            Text(words)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // ---------- the chat ----------

    /// The chat itself, once the two have found each other.
    private var log: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(chat.messages) { message in
                        bubble(message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 300)
            .cha7Card()
            if chat.typing {
                Text("\(peerName) is typing…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            HStack(spacing: 8) {
                Button {
                    pick()
                } label: {
                    FaIcon("attach", size: 14.7)
                        .foregroundStyle(Cha7Palette.muted)
                        .frame(width: 26, height: Cha7Metrics.controlHeight)
                }
                .buttonStyle(.plain)
                .help("Photo, video, audio or file (up to 25 MB)")
                .accessibilityLabel("Attach a photo, a video, an audio or a file")
                .disabled(preparing || chat.state != .open)
                TextField("Message", text: $draft)
                    .cha7Field()
                    .onChange(of: draft) { _, _ in
                        chat.sendTyping(true)
                    }
                    .onSubmit { send() }
                Button {
                    send()
                } label: {
                    FaIcon("send", size: 14.7)
                        .foregroundStyle(Cha7Palette.accentInk)
                        .padding(.horizontal, 14)
                        .frame(minHeight: Cha7Metrics.controlHeight)
                        .background(Cha7Palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if preparing {
                Text("Preparing the file…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    /// One message of the chat.
    private func bubble(_ message: NearMessage) -> some View {
        HStack {
            if message.mine { Spacer(minLength: 0) }
            VStack(alignment: message.mine ? .trailing : .leading, spacing: 2) {
                if let file = message.file {
                    fileBubble(file, mine: message.mine)
                } else {
                    Text(message.text)
                        .font(Cha7Type.bubble)
                        .foregroundStyle(Cha7Palette.text)
                        .padding(.horizontal, Cha7Metrics.bubblePaddingH)
                        .padding(.vertical, Cha7Metrics.bubblePaddingV)
                        .background(message.mine ? Cha7Palette.bubbleOut : Cha7Palette.bubbleIn)
                        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reaction = message.reaction {
                    // Old school: the reaction is drawn as its text emoticon.
                    Text(TextEmoji.emoticon(forEmoji: reaction) ?? reaction)
                        .font(Cha7Type.note)
                }
            }
            if !message.mine { Spacer(minLength: 0) }
        }
    }

    /// The file of a message, as the web draws it (the file bubbles of
    /// P2PChat.svelte): a picture for a photo, the first frame for a video,
    /// the player for an audio, and a row with the name for anything else.
    @ViewBuilder
    private func fileBubble(_ file: NearFile, mine: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if file.gone {
                fileRow(icon: "file", name: file.name, meta: "no longer kept", mine: mine)
            } else if let bytes = file.bytes {
                switch file.kind {
                case .image:
                    if let image = NSImage(data: bytes) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 220, maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                            .accessibilityLabel("Photo")
                    } else {
                        fileRow(icon: "image", name: file.name, meta: nearSizeText(file.size), mine: mine)
                    }
                case .video:
                    videoBubble(file)
                case .audio:
                    VoicePlayerView(bytes: bytes, dur: Double(file.dur ?? 0), wave: file.wave)
                    if file.wave == nil {
                        Text("\(file.name) · \(nearSizeText(file.size))")
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                case .file:
                    fileRow(icon: "file", name: file.name, meta: nearSizeText(file.size), mine: mine)
                }
            } else {
                fileRow(icon: nearIcon(file.kind), name: file.name, meta: nearSizeText(file.size), mine: mine)
            }
            if file.failed {
                Label {
                    Text(mine ? "Not sent" : "Not received")
                } icon: {
                    FaIcon("warn", size: 12.8)
                }
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.yellow)
            } else if file.done < file.size {
                // The web's own line: the bar, and how much has gone.
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: Double(file.done), total: Double(max(1, file.size)))
                        .progressViewStyle(.linear)
                    Text("\(mine ? "Sending" : "Receiving") \(file.done * 100 / max(1, file.size))%")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
        }
    }

    /// A video: its first frame, and what is known of it (the web draws the
    /// video itself, with its own controls).
    @ViewBuilder
    private func videoBubble(_ file: NearFile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let poster = file.poster, let image = NSImage(data: poster) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                    .accessibilityLabel("Video")
            } else {
                Rectangle()
                    .fill(Cha7Palette.panel2)
                    .frame(width: 220, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
            }
            Text(["Video", file.dur.map { nearDurText($0) }, nearSizeText(file.size)]
                .compactMap { $0 }
                .joined(separator: " · "))
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
    }

    /// The row of a file: its icon, its name and what is known of it.
    private func fileRow(icon: String, name: String, meta: String, mine: Bool) -> some View {
        HStack(spacing: 6) {
            FaIcon(icon, size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
            Text(name)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(meta)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
        .padding(.horizontal, Cha7Metrics.bubblePaddingH)
        .padding(.vertical, Cha7Metrics.bubblePaddingV)
        .background(mine ? Cha7Palette.bubbleOut : Cha7Palette.bubbleIn)
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// The icon of a kind of file (the web's own).
    private func nearIcon(_ kind: MediaKind) -> String {
        switch kind {
        case .image: return "image"
        case .audio: return "music"
        case .video: return "video"
        case .file: return "file"
        }
    }

    // ---------- what the buttons do ----------

    /// My code: the offer, made and sealed.
    private func show() {
        reset()
        busy = true
        Task {
            let made = await chat.myOfferText()
            busy = false
            if made == nil, !chat.error.isEmpty { hint = chat.error }
        }
    }

    /// One scanned or pasted code. true: it was taken, the scan is over.
    private func take(_ text: String) -> Bool {
        reset()
        let kind = nearKind(text)
        if kind == .offer {
            busy = true
            Task {
                do {
                    let answer = try await chat.takeOffer(text)
                    busy = false
                    _ = answer
                } catch let e as NearError {
                    busy = false
                    hint = e.message(for: peerName)
                } catch {
                    busy = false
                    hint = NearError.noCode.message(for: peerName)
                }
            }
            return true
        }
        if kind == .answer {
            busy = true
            Task {
                do {
                    try await chat.takeAnswer(text)
                    busy = false
                } catch let e as NearError {
                    busy = false
                    hint = e.message(for: peerName)
                } catch {
                    busy = false
                    hint = NearError.noCode.message(for: peerName)
                }
            }
            return true
        }
        hint = NearError.notACode.message(for: peerName)
        return false
    }

    /// The code that was pasted: the web takes the part from the prefix on,
    /// and drops the line breaks that came along with the copy.
    private func usePasted() {
        hint = ""
        let at = pasted.range(of: nearQrPrefix)
        let text = at.map { String(pasted[$0.lowerBound...]) } ?? pasted
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        if take(text) { pasted = "" }
    }

    /// Start over: the code is gone and the screen is as it was.
    private func startOver() {
        chat.startOver()
        reset()
    }

    /// The quiet parts of the screen are cleared.
    private func reset() {
        hint = ""
        copied = false
    }

    /// The code goes to the clipboard.
    private func copy(_ code: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(code, forType: .string)
        copied = true
    }

    /// The message goes.
    private func send() {
        let text = draft
        guard chat.send(text) else { return }
        draft = ""
    }

    /// A file is picked: it goes to the chat, which shows it at once and
    /// sends it in the background (the web's attach button).
    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Send"
        panel.begin { response in
            guard response == .OK, let url = panel.urls.first else { return }
            preparing = true
            Task {
                await chat.sendFile(url)
                preparing = false
            }
        }
    }
}

// MARK: - The camera

/// The screen that reads the code on the other person's screen.
struct NearScannerView: View {
    /// The name the screen calls them by.
    let name: String
    /// The code that was read: true when it was taken and the scan is over.
    let onCode: (String) -> Bool

    @StateObject private var scanner: NearScanner
    @Environment(\.dismiss) private var dismiss

    @MainActor
    init(name: String, onCode: @escaping (String) -> Bool) {
        self.name = name
        self.onCode = onCode
        _scanner = StateObject(wrappedValue: NearScanner())
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            stage
            foot
        }
        .frame(width: 520, height: 540)
        .background(Color.black)
        .onAppear {
            scanner.onCode = onCode
            scanner.start()
        }
        .onDisappear { scanner.stop() }
    }

    /// The title and the way out.
    private var bar: some View {
        HStack(spacing: 8) {
            Text("Scan \(name)'s code")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            Button {
                close()
            } label: {
                FaIcon("close", size: 13.6)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// The camera, with a square where the code is meant to be.
    private var stage: some View {
        ZStack {
            CameraPreview(session: scanner.session)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.85), lineWidth: 3)
                .frame(width: 260, height: 260)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What the screen says.
    private var foot: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Point the camera at the code on \(name)'s screen.")
                .font(Cha7Type.small)
                .foregroundStyle(.white)
            if !scanner.error.isEmpty {
                Text(scanner.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.yellow)
            }
            Button {
                close()
            } label: {
                Text("Cancel")
                    .cha7Button(.ghost)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Cha7Palette.panel)
    }

    private func close() {
        scanner.stop()
        dismiss()
    }
}

/// The camera behind the scanner of a nearby code.
///
/// It answers one question: what does the code in front of it say.
@MainActor
final class NearScanner: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    /// The session the picture comes from.
    let session = AVCaptureSession()
    /// Why the camera is not there.
    @Published private(set) var error = ""
    /// What the code says: true when it was taken and the scan is over.
    var onCode: ((String) -> Bool)?

    /// Whether the camera was already set up.
    private var configured = false
    /// The last code that was read: the camera sees it again many times a second.
    private var last = ""
    /// The session is started and stopped off the main thread: it blocks.
    private let queue = DispatchQueue(label: "app.cha7.mac.near.camera")

    /// Opens the camera and starts looking.
    func start() {
        error = ""
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.configure()
                    } else {
                        self.fail("cha7 is not allowed to use the camera. Allow it in System Settings, or paste the code instead.")
                    }
                }
            }
        default:
            fail("cha7 is not allowed to use the camera. Allow it in System Settings, or paste the code instead.")
        }
    }

    /// The camera is off. Safe to call more than once.
    func stop() {
        guard session.isRunning else { return }
        queue.async { [session] in session.stopRunning() }
    }

    /// The camera could not be opened: the screen says why.
    private func fail(_ text: String) {
        error = text
        stop()
    }

    /// The camera, opened and looking for codes.
    private func configure() {
        if configured {
            queue.async { [session] in session.startRunning() }
            return
        }
        guard let device = AVCaptureDevice.default(for: .video) else {
            fail("No camera found. Paste the code instead.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            session.sessionPreset = .high
            if session.canAddInput(input) { session.addInput(input) }
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
            }
            session.commitConfiguration()
            configured = true
        } catch {
            fail("Can't open the camera. Paste the code instead.")
            return
        }
        queue.async { [session] in session.startRunning() }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput,
                                    didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let text = object.stringValue else { return }
        Task { @MainActor [weak self] in self?.read(text) }
    }

    /// One code in front of the camera.
    private func read(_ text: String) {
        guard text != last else { return }
        last = text
        guard let onCode else { return }
        if onCode(text) { stop() }
    }
}
