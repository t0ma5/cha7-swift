// One message, as a bubble.
//
// The text is drawn with the same rules as the web client: the markers are
// out, the links are links, and `code` is monospaced. The port of that
// parser is `Cha7Core.MessageText`, so a message drawn here and a message
// drawn in the browser look the same.

import SwiftUI
import Cha7Core

struct MessageBubble: View {
    let message: Message
    let mineName: String

    var body: some View {
        HStack {
            if message.out { Spacer(minLength: 40) }
            VStack(alignment: message.out ? .trailing : .leading, spacing: 2) {
                body_(message)
                HStack(spacing: 4) {
                    Text(when(message.ts))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if message.out { Ticks(status: message.status) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(bubble, in: RoundedRectangle(cornerRadius: 12))
            if !message.out { Spacer(minLength: 40) }
        }
        .frame(maxWidth: .infinity, alignment: message.out ? .trailing : .leading)
    }

    /// The bubble's own colour: mine is the accent, theirs is the window's.
    private var bubble: some ShapeStyle {
        message.out ? AnyShapeStyle(Color.accentColor.opacity(0.22)) : AnyShapeStyle(Color.secondary.opacity(0.12))
    }

    /// What is inside the bubble.
    @ViewBuilder
    private func body_(_ message: Message) -> some View {
        if message.deleted {
            Text("Message deleted")
                .italic()
                .foregroundStyle(.secondary)
        } else if message.once != nil {
            // A view-once message never shows its content here: it is closed.
            Text(onceLabel)
                .foregroundStyle(.secondary)
        } else if let media = message.media {
            MediaBubble(media: media, caption: message.text)
        } else {
            Text(attributed(message.text))
                .textSelection(.enabled)
                .multilineTextAlignment(message.out ? .trailing : .leading)
        }
    }

    /// What a closed view-once bubble says.
    private var onceLabel: String {
        guard let once = message.once else { return "" }
        switch once.k {
        case .image: return "Photo · view once"
        case .audio: return "Audio · view once"
        case .voice: return "Voice message · view once"
        case .file: return "File · view once"
        case .text: return "Message · view once"
        }
    }

    /// The text, with the formatting the web client draws.
    private func attributed(_ text: String) -> AttributedString {
        var out = AttributedString()
        for span in MessageText.format(text) {
            var piece = AttributedString(span.text)
            if let href = span.href, let url = URL(string: href) {
                piece.link = url
                piece.foregroundColor = .accentColor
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

    /// When the message was.
    private func when(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000).formatted(date: .omitted, time: .shortened)
    }
}

/// A message with a file. The bytes are not on this device yet (that is the
/// media stage), so the bubble says what it is.
struct MediaBubble: View {
    let media: MediaMeta
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.medium))
                    if let name = media.fname {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !caption.isEmpty {
                Text(caption).font(.callout)
            }
        }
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
            Image(systemName: "clock").font(.caption2).foregroundStyle(.tertiary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.red)
        case .sent:
            Image(systemName: "checkmark").font(.caption2).foregroundStyle(.tertiary)
        case .delivered:
            Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary)
        case .read:
            HStack(spacing: 1) {
                Image(systemName: "checkmark")
                Image(systemName: "checkmark")
            }
            .font(.caption2)
            .foregroundStyle(Color.accentColor)
        case .received, .seen:
            EmptyView()
        }
    }
}
