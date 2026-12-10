// The P2P chat with one contact: the page that starts it (the web's
// `P2PInfo.svelte`) and the chat itself (the web's `P2PChat.svelte`).
//
// The chat runs straight between the two devices over a WebRTC data channel:
// nothing is stored, and it ends when either of the two closes it. The
// words are the web's own.

import SwiftUI
import AppKit
import Cha7Core

/// The screen of a P2P chat with one contact.
struct P2PChatView: View {
    /// The contact's public key.
    let peer: String
    /// The name the screen calls them by.
    let peerName: String
    /// The screen is closed.
    let onClose: () -> Void

    @EnvironmentObject private var model: AppModel
    /// What is being written.
    @State private var draft = ""
    /// The message being answered: its quote goes with the next thing sent.
    @State private var replyTo: P2pQuote?
    /// Whether a file is being read and prepared.
    @State private var preparing = false
    /// The menu that is open over a message.
    @State private var menuFor: String?

    /// The chat of this device.
    private var p2p: P2PChat { model.p2p }
    /// The chat that is open with this contact (nil: none).
    private var session: P2PChat.Session? {
        guard let s = p2p.session, s.peer == peer else { return nil }
        return s
    }
    /// Whether this contact is asking for a P2P chat.
    private var invited: Bool { p2p.invites[peer] != nil }
    /// Whether a P2P chat can be started with this contact at all.
    private var can: Bool {
        guard let contact = model.chats.first(where: { $0.pub == peer }) else { return false }
        return contact.status == .accepted && contact.group == nil && peer != model.myPub
    }
    /// Why a P2P chat can't be started with this contact (the web's `why`).
    private var why: String {
        guard let contact = model.chats.first(where: { $0.pub == peer }) else {
            return "This contact is not in your chats."
        }
        if contact.group != nil { return "A group has no P2P chat." }
        if peer == model.myPub { return "This is your own device." }
        switch contact.status {
        case .blocked: return "Unblock this contact first."
        case .accepted: return ""
        default: return "Accept this contact first."
        }
    }
    /// The line about the addresses of the two (the web's `ipLine`).
    private var ipLine: String {
        model.relayOnly
            ? "Relay only is on: your IP address stays hidden from them (theirs may not)."
            : "You'll both see each other's IP address."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if session != nil {
                log
            } else {
                info
            }
        }
        .padding(18)
        .frame(width: 460, height: 660)
        .background(Cha7Palette.bg)
    }

    // ---------- the title ----------

    /// The web's header: the way out, the icon and the words.
    private var header: some View {
        HStack(spacing: 6) {
            Button {
                onClose()
            } label: {
                FaIcon("back", size: 14.7)
                    .foregroundStyle(Cha7Palette.muted)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
            FaIcon("p2p", size: 14.7)
                .foregroundStyle(Cha7Palette.accent)
            Text("P2P Cha7")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 0)
        }
    }

    // ---------- the page that starts the chat ----------

    /// The web's `P2PInfo`: where the chat stands, and the way in.
    private var info: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                now
                privacy
                how
                nearby
            }
        }
    }

    /// The web's last panel: what a P2P chat is, point by point (the web's
    /// `P2PInfo.svelte`, the section "How it works").
    private var how: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How it works")
                .font(Cha7Type.bodyMedium)
            bullet("Direct.", "Your two browsers talk straight to each other (WebRTC data channel), encrypted end to end (DTLS). The cha7 server doesn't carry the chat.")
            bullet("Setting up.", "Two encrypted, signed cha7 messages (an offer and an answer) carry the connection details. They prove the other side is really \(peerName), so nobody in between can listen in.")
            bullet("Finding a path.", "A STUN server (Cloudflare) helps both sides find a direct path. When the networks block that (strict mobile or company networks), a TURN relay (Cloudflare) passes the encrypted traffic along. It can't read it.")
            bullet("Not saved.", "Messages live in memory only: nothing is stored on the server or on your devices, synced, backed up or exported.")
            bullet("Photos, voice notes, files.", "Up to 25 MB each, straight to \(peerName). Photos are shrunk and lose their location data; other files go as they are and can only be saved, not opened here.")
            bullet("Ends", "when either of you taps End, closes cha7, or leaves it in the background for more than a minute.")
            bullet("Both online.", "The other side must have cha7 open to see the request (no notification), and has a minute to join.")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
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

    /// What there is to do with this contact right now.
    ///
    /// The chat that is open has its own panel (the one with the messages),
    /// so here there is only the way in: start it, or join the request of the
    /// contact.
    private var now: some View {
        VStack(alignment: .leading, spacing: 10) {
            if invited, can {
                Text("\(peerName) wants a P2P chat. \(ipLine) Nothing is saved. It ends when either of you closes it.")
                    .font(Cha7Type.bodyMedium)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        Task { await p2p.join(peer) }
                    } label: {
                        Text("Join")
                            .cha7Button(.primary)
                    }
                    .buttonStyle(.plain)
                    Button {
                        p2p.decline(peer)
                    } label: {
                        Text("Decline")
                            .cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
            } else if can {
                Text("Peer to peer chat with \(peerName) when you are both online. Not saved anywhere.")
                    .font(Cha7Type.bodyMedium)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(ipLine) It ends when either of you closes it.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await p2p.start(peer) }
                } label: {
                    Label {
                        Text("Start P2P chat")
                    } icon: {
                        FaIcon("p2p", size: 13.6)
                    }
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
            } else {
                Text(why)
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !p2p.error.isEmpty {
                Text(p2p.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cha7Card()
    }

    /// The privacy of the connection: only the relay (the web's own panel).
    private var privacy: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Privacy")
                .font(Cha7Type.bodyMedium)
            Toggle(isOn: Binding(get: { model.relayOnly },
                   set: { model.relayOnly = $0 })) {
                Text("Relay only (hide my IP address)")
                    .font(Cha7Type.small)
            }
            // The web's own paragraph of the privacy panel, word for word.
            Text("On: every P2P chat and call goes through a relay (TURN), so contacts never see your IP address. A little slower, and none starts while the relay is unavailable. Turning it on ends an open P2P chat or call. For all your contacts; kept on this device (also in Settings › Privacy).")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cha7Card()
    }

    /// The way in without any server (the web's own panel).
    private var nearby: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No internet?")
                .font(Cha7Type.bodyMedium)
            Text("When you and \(peerName) are together on the same wifi or hotspot, a P2P chat can start without any server: you scan each other's code.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                AppModel.nearbyState.peer = NearbyPeer(id: peer)
                onClose()
            } label: {
                Label {
                    Text("Nearby (no internet)")
                } icon: {
                    FaIcon("qr", size: 13.6)
                }
                    .cha7Button(.ghost)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cha7Card()
    }

    // ---------- the chat ----------

    /// The chat itself.
    private var log: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                FaIcon("p2p", size: 12.8)
                    .foregroundStyle(Cha7Palette.accent)
                Text("P2P · not saved")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                Spacer(minLength: 0)
                Button {
                    p2p.end()
                } label: {
                    Text("End")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .help("End the P2P chat")
                .accessibilityLabel("End the P2P chat")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(p2p.messages) { message in
                        bubble(message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 380)
            .cha7Card()
            if p2p.typing {
                Text("\(peerName) is typing…")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            if let replyTo {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(replyTo.out ? "You" : peerName)
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.muted)
                        Text(replyTo.snippet)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.text)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button {
                        self.replyTo = nil
                    } label: {
                        FaIcon("close", size: 12.8)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel the reply")
                    .accessibilityLabel("Cancel the reply")
                }
                .padding(8)
                .cha7Card()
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
                .disabled(preparing || session?.state != .connected)
                TextField("Message", text: $draft)
                    .cha7Field()
                    .onChange(of: draft) { _, _ in
                        p2p.sendTyping(true)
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
    private func bubble(_ message: P2PMessage) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.out { Spacer(minLength: 0) }
            VStack(alignment: message.out ? .trailing : .leading, spacing: 2) {
                if let reply = message.reply {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reply.out ? "You" : peerName)
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.muted)
                        Text(reply.snippet)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.text)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, Cha7Metrics.bubblePaddingH)
                    .padding(.vertical, 4)
                    .background(Cha7Palette.panel2)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                }
                if let file = message.file {
                    P2PFileBubble(file: file, mine: message.out)
                } else {
                    Text(message.text)
                        .font(Cha7Type.bubble)
                        .foregroundStyle(Cha7Palette.text)
                        .padding(.horizontal, Cha7Metrics.bubblePaddingH)
                        .padding(.vertical, Cha7Metrics.bubblePaddingV)
                        .background(message.out ? Cha7Palette.bubbleOut : Cha7Palette.bubbleIn)
                        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 4) {
                    if let theirs = message.reactThem {
                        Text(TextEmoji.emoticon(forEmoji: theirs) ?? theirs)
                            .font(Cha7Type.note)
                    }
                    if let mine = message.reactMe {
                        Text(TextEmoji.emoticon(forEmoji: mine) ?? mine)
                            .font(Cha7Type.note)
                    }
                    Text(clock(message.ts))
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                    if message.out {
                        // One tick when the other side said it arrived (the
                        // double check of the normal chat, drawn as one glyph).
                        if message.acked {
                            DoubleCheckShape()
                                .stroke(Cha7Palette.muted,
                                        style: StrokeStyle(lineWidth: DoubleCheckShape.pen(for: 11),
                                                           lineCap: .round, lineJoin: .round))
                                .frame(width: 14, height: 11)
                        } else {
                            FaIcon("check", size: 11.2)
                                .foregroundStyle(Cha7Palette.muted)
                        }
                    }
                }
            }
            if !message.out { Spacer(minLength: 0) }
        }
        // The menu of a message: reply, the reactions and copy (the web's
        // `MsgMenu`, here the menu of the system).
        .contextMenu {
            Button("Reply") {
                replyTo = p2p.quote(message)
            }
            ForEach(Cha7Core.reactions, id: \.self) { emoji in
                Button(emoji) {
                    p2p.react(message.id, emoji)
                }
            }
            if !message.text.isEmpty {
                Button("Copy") {
                    copy(message.text)
                }
            }
        }
    }

    /// Puts the text on the pasteboard.
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The time of a message, as the chat shows it.
    private func clock(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    // ---------- what the buttons do ----------

    /// Sends what is written.
    private func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        if p2p.send(body, re: replyTo?.id) {
            draft = ""
            replyTo = nil
        }
    }

    /// Picks a file to send.
    private func pick() {
        preparing = true
        Task {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let url = panel.url {
                await p2p.sendFile(url)
            }
            preparing = false
        }
    }
}

/// The file of a message of a P2P chat: a picture for a photo, the first
/// frame for a video, the player for an audio, and a row with the name for
/// anything else.
struct P2PFileBubble: View {
    /// The file.
    let file: P2PFile
    /// Whether it is mine.
    let mine: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if file.gone {
                row(icon: "file", name: file.name, meta: "no longer kept")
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
                        row(icon: "image", name: file.name, meta: nearSizeText(file.size))
                    }
                case .video:
                    video
                case .audio:
                    VoicePlayerView(bytes: bytes, dur: Double(file.dur ?? 0), wave: file.wave)
                    if file.wave == nil {
                        Text("\(file.name) · \(nearSizeText(file.size))")
                            .font(Cha7Type.note)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                case .file:
                    row(icon: "file", name: file.name, meta: nearSizeText(file.size))
                }
            } else {
                row(icon: icon, name: file.name, meta: nearSizeText(file.size))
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

    /// A video: its first frame, and what is known of it.
    @ViewBuilder
    private var video: some View {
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
    private func row(icon: String, name: String, meta: String) -> some View {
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
    private var icon: String {
        switch file.kind {
        case .image: return "image"
        case .audio: return "music"
        case .video: return "video"
        case .file: return "file"
        }
    }
}
