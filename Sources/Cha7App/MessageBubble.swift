// One message, as a bubble.
//
// The text is drawn with the same rules as the web client: the markers are
// out, the links are links, and `code` is monospaced. The port of that
// parser is `Cha7Core.MessageText`, so a message drawn here and a message
// drawn in the browser look the same.
//
// The colours are the one thing that is NOT the web client's: the browser
// draws on a page it controls, and a Mac app draws in whatever appearance
// the user has chosen. So both sides have to read in both appearances: the
// other side's bubble is a shade of the window's own background (dark in the
// dark appearance, light in the light one) and mine is the accent colour,
// with the text in the colour that reads on it.

import SwiftUI
import Cha7Core

struct MessageBubble: View {
    let message: Message
    let mineName: String
    /// Where the files are, when the message has one here.
    var mediaFolder: URL?

    var body: some View {
        HStack {
            if message.out { Spacer(minLength: 40) }
            VStack(alignment: message.out ? .trailing : .leading, spacing: 2) {
                body_(message)
                meta
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(bubble, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(message.out ? Color.white : Color.primary)
            if !message.out { Spacer(minLength: 40) }
        }
        .frame(maxWidth: .infinity, alignment: message.out ? .trailing : .leading)
    }

    /// The bubble's own colour: mine is the accent, theirs is the window's.
    private var bubble: some ShapeStyle {
        message.out
            ? AnyShapeStyle(Color.accentColor)
            : AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
    }

    /// What is inside the bubble.
    @ViewBuilder
    private func body_(_ message: Message) -> some View {
        if message.deleted {
            // The web's words, which differ by whose message it was.
            HStack(spacing: 4) {
                Image(systemName: "nosign")
                Text(message.out ? "You deleted this message" : "This message was deleted")
                    .italic()
            }
            .font(.callout)
        } else if let once = message.once {
            // A view-once message never shows its content here: it is closed.
            HStack(spacing: 4) {
                Image(systemName: onceIcon(once))
                Text(onceLabel(once))
            }
            .font(.callout)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let reply = message.reply {
                    ReplyQuote(reply: reply)
                }
                if message.fwd {
                    Label("Forwarded", systemImage: "arrowshape.turn.up.right")
                        .font(.caption)
                        .opacity(0.8)
                }
                if let media = message.media {
                    MediaBubble(media: media, caption: message.text, folder: mediaFolder)
                } else {
                    Text(attributed(message.text))
                        .textSelection(.enabled)
                        .multilineTextAlignment(message.out ? .trailing : .leading)
                }
            }
        }
    }

    /// The line under the bubble: the time, the edited marker, and the ticks
    /// of a message of mine.
    private var meta: some View {
        HStack(spacing: 4) {
            Text(when(message.ts))
                .font(.caption2)
                .opacity(0.7)
            if let edited = message.edited {
                Text("edited \(when(edited))")
                    .font(.caption2)
                    .opacity(0.7)
            }
            if message.out { Ticks(status: message.status) }
        }
    }

    /// The text, with the formatting the web client draws.
    private func attributed(_ text: String) -> AttributedString {
        var out = AttributedString()
        for span in MessageText.format(text) {
            var piece = AttributedString(span.text)
            if let href = span.href, let url = URL(string: href) {
                piece.link = url
                piece.foregroundColor = message.out ? Color.white : Color.accentColor
                piece.underlineStyle = .single
            }
            if span.code {
                piece.font = .system(size: 12, design: .monospaced)
            } else {
                var font = Font.body
                if span.bold { font = .body.bold() }
                if span.italic { font = font.italic() }
                if span.struck { piece.strikethroughStyle = .single }
                piece.font = font
            }
            out += piece
        }
        return out
    }

    /// When the message was: the time of day, like the web client (24 hours).
    private func when(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000)
            .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// The icon of a view-once bubble: the kind's own icon.
    private func onceIcon(_ once: OnceInfo) -> String {
        switch once.k {
        case .image: return "photo"
        case .audio: return "waveform"
        case .voice: return "mic"
        case .file: return "doc"
        case .text: return "eye"
        }
    }

    /// What a closed view-once bubble says.
    private func onceLabel(_ once: OnceInfo) -> String {
        let name: String
        switch once.k {
        case .image: name = "Photo"
        case .audio: name = "Audio"
        case .voice: name = "Voice message"
        case .file: name = "File"
        case .text: name = "Message"
        }
        switch once.st {
        case .opened: return "Opened"
        case .expired: return "Expired"
        case .noOnce: return "\(name) · view once · not on this device"
        case .out: return once.at == nil ? "\(name) · view once" : "Opened"
        case .closed: return "\(name) · view once"
        }
    }
}

/// The quote of a message that answered another one.
struct ReplyQuote: View {
    let reply: Quote

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            VStack(alignment: .leading, spacing: 0) {
                Text(author)
                    .font(.caption.weight(.semibold))
                // A quote of a view-once message never shows what it said.
                Text(reply.once == true ? "View once message" : reply.snippet)
                    .font(.caption)
                    .opacity(0.85)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private var author: String { reply.author.isEmpty ? "Unknown" : reply.author }

    private var icon: String {
        switch reply.kind {
        case .image: return "photo"
        case .audio: return "waveform"
        case .file: return "doc"
        case .text: return "text.bubble"
        }
    }
}

/// A message with a file. The bytes are a file on disk when they are here,
/// and a placeholder when they are not.
struct MediaBubble: View {
    let media: MediaMeta
    let caption: String
    let folder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.callout.weight(.medium))
                        if let name = media.fname {
                            Text(name).font(.caption).opacity(0.8)
                        }
                        Text(media.have ? "" : "Not on this device yet")
                            .font(.caption2)
                            .opacity(0.7)
                    }
                }
            }
            if !caption.isEmpty {
                Text(caption).font(.callout)
            }
        }
    }

    /// The photo, when the file is on this device.
    private var image: Image? {
        guard media.kind == .image, media.have, let folder else { return nil }
        let url = folder.appendingPathComponent(media.id)
        guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
    }

    private var icon: String {
        switch media.kind {
        case .image: return "photo"
        case .audio: return "waveform"
        case .file: return "doc"
        }
    }

    private var title: String {
        switch media.kind {
        case .image: return "Photo"
        case .audio: return media.fname == nil ? "Voice message" : "Audio"
        case .file: return "File"
        }
    }
}

/// The ticks of a message of mine: sent, delivered, read.
struct Ticks: View {
    let status: MessageStatus

    var body: some View {
        switch status {
        case .sending:
            Image(systemName: "clock")
                .help("Sending")
        case .failed:
            // The web draws no glyph at all for a failed message: it offers
            // "Not sent · retry" instead.
            EmptyView()
        case .sent:
            Image(systemName: "checkmark").help("Sent")
        case .delivered:
            Image(systemName: "checkmark").help("Delivered")
        case .read:
            HStack(spacing: 1) {
                Image(systemName: "checkmark")
                Image(systemName: "checkmark")
            }
            .help("Read")
        case .received, .seen:
            EmptyView()
        }
    }
}
