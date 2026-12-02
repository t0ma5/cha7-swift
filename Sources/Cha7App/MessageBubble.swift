// One message, as a bubble.
//
// The shape is the web client's (ChatView.svelte, the markup around each row of
// `chats.messages`): the bubble, the reply quote inside it, "Forwarded" above
// the content, the reactions in a pill under it, and the time, the "edited" mark
// and the ticks under that. The options are on the bubble's inside edge, as the
// web's `…` button is — outside the bubble, not in it — and the same actions are
// under the right-click menu, because that is how a Mac reaches them.
//
// The text is drawn with the same rules as the web client: the markers are out,
// the links are links, and `code` is monospaced. The port of that parser is
// `Cha7Core.MessageText`, so a message drawn here and a message drawn in the
// browser look the same, and a message that disagrees with the browser is a bug
// in the parser and not in this file.
//
// The colours are not one accent with different opacities, and the reason is
// worth keeping in mind before changing them: `Color.secondary.opacity(0.12)` is
// a LIGHT grey in a dark window, so a bubble painted with it and drawn in the
// default label colour is white on white and vanishes — that is the incoming
// bubble nobody saw. Each half of the pair now comes from the system, so the
// bubble and its text are decided by the same appearance: theirs is the darker
// control background with the label colour on it, mine is the accent with white
// on it. Nothing inside a bubble picks its own colour except the links.

import AppKit
import SwiftUI
import Cha7Core

struct MessageBubble: View {
    let message: Message
    /// My own display name. A 1:1 names nobody — the chat already says who — so
    /// this is only for a message that carries its author: a group's, when the
    /// group stage puts `sender` to use.
    let mineName: String
    /// Where the decrypted files live, or nil when nothing has been downloaded.
    /// A photo is drawn from the file when it is here, and from the small preview
    /// that travelled inside the message until then — which is the only part of a
    /// file that can be shown before the media stage fetches it.
    var mediaFolder: URL?
    @EnvironmentObject private var model: AppModel

    /// The `…` button, shown faintly and fully under the pointer (the web shows
    /// it on hover and focus, and hides it on touch screens).
    @State private var hovering = false
    /// Deleting for everyone is asked for, not assumed: their app hides a message
    /// the person may already have read.
    @State private var confirmingDelete = false

    var body: some View {
        Group {
            if message.isBubble {
                row
            } else {
                // A row the app keeps that is not a message (a group's line about
                // itself is the first of these): quiet, centred, no bubble — the
                // web's `.sysline`. Drawing it as a bubble would show an empty one.
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 2)
            }
        }
    }

    private var row: some View {
        HStack(alignment: .center, spacing: 6) {
            // The options are on the INSIDE edge — the side that faces the
            // middle of the window — as the web's `…` button is: beside the
            // bubble, never in it. So a row is the same three pieces, mirrored.
            if message.out {
                Spacer(minLength: 40)
                options
                column
            } else {
                column
                options
                Spacer(minLength: 40)
            }
        }
        // A bubble on a wide window is still a bubble: the web caps a row at 85%
        // of the log and 620 px, which is the same number here — a line of text
        // that runs the width of a 27" screen is not a message.
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .contextMenu { actions }
        .confirmationDialog(Text("Delete this message for everyone? Their app hides it. "
                                 + "If they already saw it or saved a copy, that can't be undone."),
                            isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Yes, delete for everyone", role: .destructive) {
                let peer = message.peer, id = message.id
                Task { await model.delete(to: peer, id: id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The bubble, its reactions and its time line, stacked and pulled to the
    /// side the row belongs to.
    private var column: some View {
        VStack(alignment: message.out ? .trailing : .leading, spacing: 2) {
            bubble
            reactionPill
            footer
        }
    }

    // ---------- the bubble itself ----------

    /// The bubble: what it quotes, then what it is.
    private var bubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let quote = message.reply {
                BubbleQuote(quote: quote, author: model.quoteAuthor(quote),
                            once: model.showsOnce(quote), mine: message.out)
            }
            if message.fwd {
                // The one thing a forwarded message owes its reader: it was
                // written somewhere else.
                Label("Forwarded", systemImage: "arrowshape.turn.up.right")
                    .font(.caption2)
                    .foregroundStyle(palette.quiet)
            }
            if let sender = message.sender, sender != message.peer, !message.out {
                Text(sender == model.myPub ? mineName : sender)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.quiet)
            }
            content
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        // 8 px, the web's `--radius`; the hairline is on the same shape.
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.background))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.stroke, lineWidth: 1))
        // A long word has to break: the bubble is as wide as its content, and the
        // window is not always wide enough for it (`overflow-wrap: anywhere`).
        .fixedSize(horizontal: false, vertical: true)
    }

    /// While the content is coming: the closed bubble says `Opening…`.
    @State private var opening = false

    /// The tap: the file comes if it is not here, the content goes into
    /// memory, the row is scrubbed, the file is deleted, and the content is on
    /// screen — once.
    private func openOnce() {
        guard !opening else { return }
        opening = true
        let row = message
        Task {
            let content = await model.openOnce(row)
            opening = false
            if let content { model.onceContent = content }
        }
    }

    /// What the bubble holds. Four answers, in the order the web asks them:
    /// deleted, view once, a file, text.
    @ViewBuilder
    private var content: some View {
        if message.deleted {
            // The placeholder is the message: the row stayed behind to say there
            // was one. Mine says who deleted it, because I know.
            Label(message.out ? "You deleted this message" : "This message was deleted",
                  systemImage: "nosign")
                .font(.callout.italic())
                .foregroundStyle(palette.quiet)
        } else if message.once != nil {
            // A view-once bubble never shows its content: the row holds no text
            // and no file — only what kind of thing it was, and what became of it.
            // The icon is the kind's for one of mine and for the ones whose
            // content never reached this device; theirs, once it is here, is an
            // eye: what it says is that someone looked (§3, onceIcon).
            let openable = OnceWords.canOpen(message, now: Date().millisSinceEpoch)
            let shown = OnceWords.label(for: message, now: Date().millisSinceEpoch)
            let label = Label(opening ? "Opening…" : shown, systemImage: OnceWords.onceIcon(message))
                .font(openable ? .callout.weight(.semibold) : .callout.italic())
                .foregroundStyle(openable ? palette.accent : palette.quiet)
                .help(openable ? "Tap to open — shown once, then deleted from this device" : shown)
            if openable {
                // One tap opens it: the content is shown, and then it is gone
                // from this device (the web's `openOnce`).
                Button { openOnce() } label: { label }
                    .buttonStyle(.plain)
                    .disabled(opening)
            } else {
                label
            }
        } else if let media = message.media {
            BubbleMedia(media: media, caption: message.text, palette: palette,
                        mine: message.out, folder: mediaFolder)
        } else if !message.text.isEmpty {
            text(message.text)
        } else if message.kind == .image {
            Label("Photo", systemImage: "photo")
                .font(.callout.italic())
                .foregroundStyle(palette.quiet)
        }
    }

    /// The text, with the formatting the web client draws.
    private func text(_ string: String) -> some View {
        Text(messageText(string, link: palette.link))
            .font(.body)
            .foregroundStyle(palette.text)
            .textSelection(.enabled)
            .multilineTextAlignment(message.out ? .trailing : .leading)
    }

    /// The pill under the bubble: each emoji once, theirs first and mine last,
    /// with a count when both chose the same one. Tapping it takes MY reaction
    /// back; with none of mine there is nothing to take, so it is not a button.
    @ViewBuilder
    private var reactionPill: some View {
        let pills = reactionSummary
        if !pills.isEmpty {
            Button {
                guard let mine = message.reactMe else { return }
                let peer = message.peer, id = message.id
                Task { await model.react(to: peer, id: id, emoji: mine, mine: true) }
            } label: {
                HStack(spacing: 3) {
                    ForEach(pills, id: \.emoji) { pill in
                        Text(pill.emoji)
                        if pill.count > 1 {
                            Text(String(pill.count))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout)
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(message.reactMe == nil)
            .help(message.reactMe == nil ? "Their reaction" : "Remove your reaction")
        }
    }

    /// Under the bubble: when, whether it was edited, and how far one of mine
    /// got (§3.5). Outside the bubble, on the window's own colour, where the
    /// system's secondary colour reads in either appearance.
    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 6) {
            Text(clock(message.ts))
            // A deleted row keeps nothing else of the time line: no "edited", no
            // ticks. The placeholder is the news.
            if !message.deleted {
                if let edited = message.edited {
                    Text("edited " + clock(edited))
                }
                if message.out {
                    // A message that did not go has no glyph: the web puts the
                    // words in its place, because the thing to say is what to do.
                    if message.status == .failed {
                        RetryButton(message: message)
                    } else {
                        BubbleTicks(status: message.status)
                    }
                }
            }
            // The web keeps its stars in a list of its own and marks nothing on
            // the bubble; with no starred list in this app yet, the mark is the
            // only way to see that this device has one.
            if message.starred {
                Image(systemName: "star.fill")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    // ---------- the actions ----------

    /// The `…`, on the bubble's inside edge and centred on it: the web's options
    /// button, which is beside the bubble and never inside it.
    private var options: some View {
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 20)
        .opacity(hovering ? 1 : 0.35)
        .onHover { hovering = $0 }
        .help("Message options")
        .accessibilityLabel("Message options")
    }

    /// Everything a message can be asked to do, in the web's order: react, then
    /// Edit for mine and Reply for theirs, then the rest.
    ///
    /// The windows are the model's (`canEdit`, `canDeleteForAll`) and are asked
    /// when the menu opens, so a message does not offer an edit at minute 20
    /// because the window was drawn at minute 2.
    @ViewBuilder
    private var actions: some View {
        if !message.deleted {
            Menu {
                ForEach(Array(Cha7Core.reactions.enumerated()), id: \.offset) { _, emoji in
                    Button {
                        let peer = message.peer, id = message.id
                        Task { await model.react(to: peer, id: id, emoji: emoji, mine: true) }
                    } label: {
                        if message.reactMe == emoji {
                            Label(emoji, systemImage: "checkmark")
                        } else {
                            Text(emoji)
                        }
                    }
                }
            } label: {
                Label("React", systemImage: "hand.thumbsup")
            }
            if model.canEdit(message) {
                Button {
                    model.beginEdit(message)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
            Button {
                model.beginReply(message)
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            if !message.text.isEmpty && message.once == nil {
                Button {
                    model.copyText(of: message)
                } label: {
                    Label("Copy text", systemImage: "doc.on.doc")
                }
            }
            if message.once == nil, message.media != nil || !message.text.isEmpty {
                forwardMenu
            }
        }
        Button {
            model.star(to: message.peer, id: message.id)
        } label: {
            Label(message.starred ? "Unstar" : "Star",
                  systemImage: message.starred ? "star.slash" : "star")
        }
        if model.canDeleteForAll(message) {
            Divider()
            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Label("Delete for everyone", systemImage: "trash")
            }
        }
    }

    /// Forward: this device's other chats, because forwarding is choosing where
    /// a copy goes. The open chat is not offered (it already has the message),
    /// and the chats waiting for an answer are, since a message can be forwarded
    /// to someone who has not been accepted yet.
    private var forwardMenu: some View {
        Menu {
            ForEach(forwardTargets) { chat in
                Button(chat.displayName + (chat.status == .request ? " (request)" : "")) {
                    let peer = chat.pub
                    let copy = message
                    Task { await model.forward(copy, to: peer) }
                }
            }
        } label: {
            Label("Forward to…", systemImage: "arrowshape.turn.up.right")
        }
        .disabled(forwardTargets.isEmpty)
    }

    /// The chats a copy could go to. Requests come last: a forwarded message to
    /// someone who has not been accepted starts a conversation they did not ask
    /// for, and the words say so.
    private var forwardTargets: [Contact] {
        let others = (model.chats + model.requests).filter { $0.pub != message.peer }
        return others.filter { $0.status != .request } + others.filter { $0.status == .request }
    }

    /// Each emoji once, with how many chose it — the web's `reactSummary`, over
    /// the two fields a 1:1 has. (A group's per-member list is the group stage's;
    /// when it arrives, it joins the same loop.)
    private var reactionSummary: [(emoji: String, count: Int)] {
        var out: [(emoji: String, count: Int)] = []
        for emoji in [message.reactThem, message.reactMe] {
            guard let emoji else { continue }
            if let n = out.firstIndex(where: { $0.emoji == emoji }) { out[n].count += 1 }
            else { out.append((emoji, 1)) }
        }
        return out
    }

    /// The bubble's look, chosen by whose message it is.
    private var palette: BubblePalette { message.out ? .mine : .theirs }

    /// Half past ten, the way the web's `time` does it: 24 hours, no date. The
    /// day separators are the chat window's, not the bubble's.
    private func clock(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000).formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - The two looks

/// The bubble's colours, as a pair rather than as two opacities of one colour.
///
/// The `stroke` is why a bubble is still a bubble when the window's background
/// and its own are close: a hairline is cheaper than a shadow and it does not
/// change what the text sits on.
struct BubblePalette {
    let background: Color
    let stroke: Color
    /// What the message's own words are drawn with.
    let text: Color
    /// What says something ABOUT the message — "Forwarded", the view-once line,
    /// a deleted placeholder — and is never the message itself.
    let quiet: Color
    /// The one colour that means "this one is waiting for you": a view-once
    /// message that can still be opened. The web uses its green; here it is the
    /// accent, and for one of mine (never openable here) it never shows.
    let accent: Color
    let link: Color

    /// Mine: the accent, with white on it. `controlAccentColor` and not
    /// `Color.accentColor` because this is a fill, and the accent as a fill is a
    /// system colour that knows about contrast.
    static let mine = BubblePalette(background: Color(nsColor: .controlAccentColor),
                                    stroke: .clear,
                                    text: .white,
                                    quiet: Color.white.opacity(0.8),
                                    accent: .white,
                                    link: .white)
    /// Theirs: the control background — DARKER than the window in a dark window,
    /// lighter in a light one — with the label colour, which is the system's own
    /// answer to "text on that".
    static let theirs = BubblePalette(background: Color(nsColor: .controlBackgroundColor),
                                      stroke: Color.secondary.opacity(0.22),
                                      text: Color(nsColor: .labelColor),
                                      quiet: Color(nsColor: .secondaryLabelColor),
                                      accent: Color(nsColor: .controlAccentColor),
                                      link: Color(nsColor: .linkColor))
}

// MARK: - The pieces of a bubble

/// The quoted message inside a bubble: who wrote it, and what it said.
///
/// The snippet travels in the quote, so it shows even when the message it quotes
/// is gone; a view-once quote shows the words that stand for its content, because
/// its content is the one thing that never travels. The card is the other side's
/// colour whatever bubble it sits in (the web does the same: a quote inside my
/// bubble looks like their bubble) with the accent bar the web's has.
struct BubbleQuote: View {
    let quote: Quote
    let author: String
    /// The quoted message's content must not be shown: its own `once` flag, or
    /// this device holding that message as a view-once one.
    let once: Bool
    let mine: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(author)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color(nsColor: .labelColor))
            HStack(spacing: 4) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.caption2)
                }
                Text(once ? OnceWords.quotePreview : quote.snippet)
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: 320, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
        // The same hairline the bubble has: a quote inside someone else's bubble
        // is painted the very colour it sits on, and the accent bar alone would
        // leave the other three edges undecided.
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
        // The bar on the side the bubble points from, which is why it is on the
        // right for one of mine.
        .overlay(alignment: mine ? .trailing : .leading) {
            Rectangle()
                .fill(Color(nsColor: .controlAccentColor))
                .frame(width: 3)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        // Inside one of mine, the card is the same colour as their bubbles, and
        // the accent bar is what separates the two.
        .padding(.leading, mine ? 0 : 3)
        .padding(.trailing, mine ? 3 : 0)
    }

    /// The icon says what kind of thing was quoted; a quoted text needs none.
    private var icon: String? {
        switch quote.kind {
        case .image: return "photo"
        case .audio: return "music.note"
        case .video: return "video"
        case .file: return "doc"
        case .text: return nil
        }
    }
}

/// A message's file, as far as this device knows it.
///
/// A photo is the file when it is on this device and the tiny preview that
/// travelled inside the message (`thumb`) until the download lands; a file is the
/// row the web's file row is — icon, name, size; and a voice note or an audio
/// file is the same row called by what it is, because the person is not choosing
/// a file. A voice note is an audio file WITHOUT a name: that absence is the
/// whole difference between "Voice message" and "Audio", and it is decided by
/// `OnceInfo.kind`, the same rule the closed view-once bubble uses, so the two
/// never disagree about what the same message is.
///
/// The play/pause bar, the `Load photo (1.2 MB)` link and the `Save` link are the
/// media stage's: they need the bytes, and until they are here this row says what
/// it is and how big it would be.
struct BubbleMedia: View {
    /// The box a photo is drawn in. The web client caps it in CSS
    /// (`MediaView.svelte`: `width: min(260px, 60vw); max-height: 360px`); a fixed
    /// box is the same rule read once, because a Mac window has no viewport width
    /// to measure and a bubble taller than the screen is the failure both clients
    /// have to avoid.
    static let photoMaxWidth: CGFloat = 260
    static let photoMaxHeight: CGFloat = 360

    let media: MediaMeta
    let caption: String
    let palette: BubblePalette
    let mine: Bool
    /// Where the decrypted files live. Nil, or a file that is not there yet, and
    /// the bubble falls back to what travelled inside the message.
    var folder: URL? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let photo {
                // A capped box, not the file's own size: the web client caps a
                // preview with CSS (`max-width` / `max-height`), and a 4000x3000
                // phone photo drawn at its own size is a bubble taller than the
                // window. `scaledToFit` is what keeps it inside the box — `.fill`
                // overflows the frame it is given and the bubble grows with it.
                Image(nsImage: photo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: BubbleMedia.photoMaxWidth, maxHeight: BubbleMedia.photoMaxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    // The size is what a preview is made of: the web gives the
                    // not-yet-loaded photo `Load photo (1.2 MB)` as its name.
                    .accessibilityLabel(media.have ? "Photo" : "Photo, \(sizeLabel)")
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(palette.quiet)
                        .frame(width: 22, alignment: .center)
                    VStack(alignment: .leading, spacing: 1) {
                        // The name IS the message when it has one: "report.pdf"
                        // is what the person is looking at, and the icon already
                        // says it is a file. A voice note and a photo have no
                        // name, and are called by what they are instead.
                        Text(headline)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(palette.text)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(palette.quiet)
                    }
                }
            }
            if !caption.isEmpty {
                Text(messageText(caption, link: palette.link))
                    .font(.callout)
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
            }
        }
    }

    /// What this file is called, by the one rule that decides it: no name on an
    /// audio file means it was recorded here.
    ///
    /// A media record's kind has no `text` case — a file is always one of three
    /// things — so the conversion can only lose nothing.
    private var kind: OnceKind {
        OnceInfo.kind(of: MessageKind(rawValue: media.kind.rawValue) ?? .text, fname: media.fname)
    }

    /// The one line that says what this is. A file is called by its name — the
    /// web's file row is icon, name, size, and nothing else. An audio file is
    /// called by what it is (`Voice message` or `Audio`), because its name is
    /// whichever player recorded it and the person is not choosing a file.
    private var headline: String {
        if kind == .file, let name = media.fname, !name.isEmpty { return name }
        return OnceWords.name(kind)
    }

    private var icon: String { OnceWords.icon(kind) }

    /// How big it is, how long it is, and whether the bytes are here — in the
    /// web's order: what is happening first, then the size (`Loading… · 1.2 MB`),
    /// and the size alone once the file is here (§3).
    private var detail: String {
        if let error = media.error { return error }
        var parts: [String] = []
        if let dur = media.dur, dur > 0 { parts.append(duration(dur)) }
        // Not here yet. Mine is still going up; theirs has not come down, and the
        // words say only what this row knows. The link that fixes it — `Load
        // photo (1.2 MB)`, `Try again` — is the media stage's.
        if !media.have { parts.append(mine && media.uploaded != true ? "Uploading…" : "Loading…") }
        parts.append(sizeLabel)
        return parts.joined(separator: " · ")
    }

    /// `1.2 MB`. The web gives a photo this as its accessible name, and it is the
    /// one number a person uses to decide whether to wait for the file.
    private var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(media.size), countStyle: .file)
    }

    /// The picture, as far as this device has one: the file itself once the media
    /// stage has written it, and the small preview that travelled inside the
    /// message (`thumb`) until then — the one part of a photo that can be shown
    /// before the file arrives.
    private var photo: NSImage? {
        guard media.kind == .image else { return nil }
        if media.have, let folder {
            if let image = NSImage(contentsOf: folder.appendingPathComponent(media.id)) { return image }
        }
        guard let raw = media.thumb, !raw.isEmpty, let data = Base64URL.decode(raw) else { return nil }
        return NSImage(data: data)
    }

    /// `m:ss`, which is how a voice note's length is written everywhere.
    private func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// The ticks of a message of mine: how far it got (§3.5).
///
/// One check for the server, two for their device taking it off the server, and
/// the SAME two in the accent colour once it has been read — `read` is a colour,
/// not a shape, so the two are told apart by brightness and by the pointer's
/// words. `failed` shows nothing here: its bubble says `Not sent · retry`
/// instead, which is `RetryButton`'s job.
struct BubbleTicks: View {
    let status: MessageStatus

    var body: some View {
        Group {
            switch status {
            case .sending:
                Image(systemName: "clock")
            case .sent:
                Image(systemName: "checkmark")
            case .delivered:
                checkmark
            case .read:
                checkmark.foregroundStyle(Color(nsColor: .controlAccentColor))
            case .failed, .received, .seen:
                EmptyView()
            }
        }
        .font(.caption2)
        .help(words)
    }

    /// Two checks, spaced as one glyph: a double checkmark is not in the system's
    /// set, and the web draws it as an icon of its own for the same reason.
    private var checkmark: some View {
        HStack(spacing: -1) {
            Image(systemName: "checkmark")
            Image(systemName: "checkmark")
        }
    }

    /// What the pointer says, which is the part the shape cannot carry. The words
    /// are the web's, and they are the accessible name as much as the tooltip.
    private var words: String {
        switch status {
        case .sending: return "Sending"
        case .sent: return "Sent"
        case .delivered: return "Delivered"
        case .read: return "Read"
        case .failed: return "Not sent"
        case .received, .seen: return ""
        }
    }
}

/// The banner over the field to write in: what a reply answers, or what is being
/// rewritten (the web's `bar`).
///
/// It is here because the bubble's Reply and Edit items are what fill it: the
/// chat window puts this above its composer and the two halves of the feature
/// agree without talking to each other.
struct ReplyBar: View {
    @ObservedObject var draft: ComposerDraft
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let quote = draft.reply {
                HStack(spacing: 8) {
                    BubbleQuote(quote: quote,
                                author: "Replying to " + model.quoteAuthor(quote),
                                once: model.showsOnce(quote),
                                mine: true)
                    Button {
                        draft.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel the reply")
                }
            } else if let editing = draft.editing {
                HStack(spacing: 8) {
                    Text("Editing: " + messagePreview(editing))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        draft.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Stop editing")
                }
            } else {
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

// MARK: - The words and the fonts

/// What a message is called, and what its little picture is.
///
/// The web client keeps these in once.ts (`onceName`, `onceIcon`, `onceLabel`)
/// because the closed view-once bubble, a media row and a reply quote all name
/// the same thing and must not disagree. The port keeps them in one place for the
/// same reason.
enum OnceWords {
    /// A view-once message that was never opened is deleted here after 14 days
    /// (once.ts's `ONCE_TTL_MS`).
    static let ttlMs: Double = 14 * 24 * 60 * 60 * 1000

    /// What a reply quote shows instead of the content of a view-once message
    /// (`ONCE_PREVIEW`).
    static let quotePreview = "View once message"

    /// The word for what a message is. An audio file has a name; a voice note
    /// does not, and that is the whole difference.
    static func name(_ kind: OnceKind) -> String {
        switch kind {
        case .image: return "Photo"
        case .audio: return "Audio"
        case .voice: return "Voice message"
        case .video: return "Video"
        case .file: return "File"
        case .text: return "Message"
        }
    }

    static func icon(_ kind: OnceKind) -> String {
        switch kind {
        case .image: return "photo"
        case .audio: return "music.note"
        case .voice: return "mic"
        case .video: return "video"
        case .file: return "doc"
        case .text: return "eye"
        }
    }

    /// The icon of a view-once bubble (`onceIcon`): the kind's for one of mine
    /// and for the ones whose content never came here — there was nothing to look
    /// at — and an eye with a line through it for theirs, which says the only
    /// thing that is still true about it: somebody looked.
    static func onceIcon(_ message: Message) -> String {
        guard let once = message.once else { return icon(.text) }
        if message.out || once.st == .noOnce { return icon(once.k) }
        return "eye.slash"
    }

    /// The words on a view-once bubble (`onceLabel`, 1:1): what it was, until
    /// someone opened it, or until it was too late.
    ///
    /// Mine says "Opened" the moment THEY opened it — their receipt wrote the
    /// stamp — and theirs says it once it was opened HERE. The two are different
    /// facts and the row keeps them apart.
    static func label(for message: Message, now: Double) -> String {
        guard let once = message.once else { return "" }
        let closed = "\(name(once.k)) · view once"
        if message.out {
            return once.at == nil ? closed : "Opened"
        }
        switch state(for: message, now: now) {
        case .opened: return "Opened"
        case .expired: return "Expired"
        case .noOnce: return "\(name(once.k)) · view once · not on this device"
        case .out: return closed
        case .closed: return closed
        }
    }

    /// The state to show: one that was closed for longer than the TTL is expired,
    /// even before the sweep got to the row (`onceState`).
    static func state(for message: Message, now: Double) -> OnceStatus {
        guard let once = message.once else { return .closed }
        if !message.out && once.st == .closed && now - message.ts > ttlMs { return .expired }
        return once.st
    }

    /// May this message be opened now? Only a received one, still closed, in
    /// time (`canOpenOnce`). The chat window's job is to open it; this is only
    /// whether the bubble should look like something can happen.
    static func canOpen(_ message: Message, now: Double) -> Bool {
        !message.deleted && !message.out && state(for: message, now: now) == .closed
    }
}

/// A message's text as the browser draws it: markers gone, links open, `code`
/// monospaced, and the styles that really paired applied.
///
/// The runs come out flat because they nest (`*bold _and italic_*`), so each one
/// carries the style it is drawn with; that is also why this is a loop over
/// `MessageText.format` and not a string replacement.
func messageText(_ text: String, link: Color) -> AttributedString {
    var out = AttributedString()
    for span in MessageText.format(text) {
        var piece = AttributedString(span.text)
        if let href = span.href, let url = URL(string: href) {
            // The link attribute is what makes a tap open it; the colour and the
            // rule are what make it look like one.
            piece.link = url
            piece.foregroundColor = link
            piece.underlineStyle = .single
        }
        if span.code {
            // Same size as the text around it, so a line with `code` in it does
            // not shift.
            piece.font = .system(.body, design: .monospaced)
        } else {
            var font = Font.system(.body)
            if span.bold { font = font.bold() }
            if span.italic { font = font.italic() }
            piece.font = font
            if span.struck { piece.strikethroughStyle = .single }
        }
        out += piece
    }
    return out
}
