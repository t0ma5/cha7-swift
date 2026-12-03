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
// `Cha7Core.formatText` (see `BlocksView.swift` for what is drawn), so a message
// drawn here and a message drawn in the browser look the same, and a message
// that disagrees with the browser is a bug in the parser and not in this file.
//
// The colours come from the theme: mine is `--out` and theirs is `--in`, both
// with the theme's text on them — nothing inside a bubble picks its own colour
// except the links.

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
    /// Whether the spoilers in this bubble have been tapped open. One tap
    /// reveals every spoiler in the bubble.
    @State private var revealedSpoilers = false
    @State private var hovering = false
    /// Deleting for everyone is asked for, not assumed: their app hides a message
    /// the person may already have read.
    @State private var confirmingDelete = false

    /// The row as it is drawn: the same message, with the caption dropped from
    /// a non-first photo of an album — the caption rides on the first one.
    private func albumShown(_ message: Message) -> Message {
        guard let al = model.albumId(for: message), !isLeadPhoto(of: al, message) else {
            return message
        }
        var shown = message
        shown.text = ""
        return shown
    }

    /// Is this the first photo of the album it belongs to? The earliest of its
    /// siblings by time (the same rule as the chat's own order); the caption
    /// rides on it and nowhere else.
    private func isLeadPhoto(of al: String, _ message: Message) -> Bool {
        for row in model.messages where row.id != message.id {
            guard let other = model.albumId(for: row), other == al else { continue }
            if row.ts < message.ts || (row.ts == message.ts && row.id < message.id) {
                return false
            }
        }
        return true
    }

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
                Spacer(minLength: Cha7Metrics.tapTarget)
                options
                column
            } else {
                column
                options
                Spacer(minLength: Cha7Metrics.tapTarget)
            }
        }
        // A bubble on a wide window is still a bubble: the web caps a row at 85%
        // of the log and 620 px, which is the same number here — a line of text
        // that runs the width of a 27" screen is not a message.
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        // The pointer is on the row: the options appear (the web's rule).
        .onHover { hovering = $0 }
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
        // The background lives in its own layer, behind the words, and the
        // double-click is on the WORDS: the layer with the words is the one
        // the pointer meets, so the gesture has to be there or it never fires.
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                .fill(palette.background)
                .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                    .strokeBorder(palette.stroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                if let quote = message.reply {
                    BubbleQuote(quote: quote, author: model.quoteAuthor(quote),
                                once: model.showsOnce(quote), mine: message.out)
                }
                if message.fwd {
                    // The one thing a forwarded message owes its reader: it was
                    // written somewhere else.
                    Label("Forwarded", systemImage: "arrowshape.turn.up.right")
                        .font(Cha7Type.note)
                        .italic()
                        .foregroundStyle(palette.quiet)
                }
                if let sender = message.sender, sender != message.peer, !message.out {
                    Text(sender == model.myPub ? mineName : sender)
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(palette.quiet)
                }
                content
            }
            .padding(.horizontal, Cha7Metrics.bubblePadding)
            .padding(.vertical, Cha7Metrics.bubblePadding)
            // A long word has to break: the bubble is as wide as its content, and the
            // window is not always wide enough for it (`overflow-wrap: anywhere`).
            .fixedSize(horizontal: false, vertical: true)
            // The double click that starts a reply (the web's desktop rule).
            // It is on the bubble's own layer, so a double click on the words
            // answers too — and it is a HIGH priority gesture, so it wins over
            // the text's own "select the word" (dragging over the text still
            // selects it).
            .contentShape(Rectangle())
            .highPriorityGesture(TapGesture(count: 2).onEnded { doubleTapReply() })
        }
    }

    /// Double-click on the bubble's background: the web's desktop rule — starts
    /// a reply, mine or theirs. Not on a deleted message (the reply would quote
    /// a ghost) and not in a blocked chat (the composer is dead there too).
    /// The text is not this layer, so the word stays selected.
    private func doubleTapReply() {
        cancelOnceOpen()
        guard !message.deleted, !chatBlocked else { return }
        model.beginReply(message)
    }

    /// Whether the chat is dead: mirrors the composer's `words.blocked`.
    private var chatBlocked: Bool {
        let contact = model.chats.first { $0.pub == message.peer }
            ?? model.requests.first { $0.pub == message.peer }
        return contact?.status == .blocked
    }

    /// While the content is coming: the closed bubble says `Opening…`.
    @State private var opening = false
    /// The pending open of a closed view-once bubble, counted in seconds.
    @State private var onceTimer: Timer?

    /// The tap: the file comes if it is not here, the content goes into
    /// memory, the row is scrubbed, the file is deleted, and the content is on
    /// screen — once. The web waits 300 ms before doing any of it, so a
    /// double-click can start a reply instead and not spend the one view;
    /// the schedule is cancelled by that double-click and by a second tap.
    private func scheduleOnceOpen() {
        guard !opening else { return }
        onceTimer?.invalidate()
        onceTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
            openOnce()
        }
    }

    private func cancelOnceOpen() {
        onceTimer?.invalidate()
        onceTimer = nil
    }

    private func openOnce() {
        guard !opening else { return }
        cancelOnceOpen()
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
                .font(Cha7Type.note)
                .italic()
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
                .font(openable ? Cha7Type.bodyMedium : Cha7Type.small)
                .italic(!openable)
                .foregroundStyle(openable ? palette.accent : palette.quiet)
                .help(openable ? "Tap to open — shown once, then deleted from this device" : shown)
            if openable {
                // One tap opens it: the content is shown, and then it is gone
                // from this device (the web's `openOnce`).
                Button {
                    scheduleOnceOpen()
                } label: { label }
                    .buttonStyle(.plain)
                    .disabled(opening)
                    .accessibilityLabel("Open view-once message")
                    .onTapGesture(count: 2) { doubleTapReply() }
            } else {
                label
            }
        } else if message.media != nil {
            let message = message
            // An album caption rides on the first photo alone: this is what
            // keeps a body that set the caption on the wrong photo from
            // shouting it twice. The photo itself, and everything else, is
            // the row's own as always.
            let shown = albumShown(message)
            BubbleMedia(message: shown, palette: palette, folder: mediaFolder,
                        load: { Task { await model.fetchMedia(shown) } },
                        revealed: $revealedSpoilers)
        } else if !message.text.isEmpty {
            text(message.text)
        } else if message.kind == .image {
            Label("Photo", systemImage: "photo")
                .font(Cha7Type.small)
                .italic()
                .foregroundStyle(palette.quiet)
        }
    }

    /// The text, with the formatting the web client draws.
    private func text(_ string: String) -> some View {
        MessageBlocks(text: string, link: palette.link,
                      textColor: palette.text, quiet: palette.quiet,
                      out: message.out, revealed: $revealedSpoilers)
            .textSelection(.enabled)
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
                                .font(Cha7Type.note)
                                .foregroundStyle(Cha7Palette.muted)
                        }
                    }
                }
                .font(Cha7Type.small)
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background(Capsule().fill(Cha7Palette.panel))
                .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(message.reactMe == nil)
            .help(message.reactMe == nil ? "Their reaction" : "Remove your reaction")
        }
    }

    /// Under the bubble: when, whether it was edited, and how far one of mine
    /// got (§3.5). Outside the bubble, on the window's own colour, where the
    /// muted colour reads in either appearance.
    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 6) {
            Text(clock(message.ts))
                .font(Cha7Type.digits(13.6))
            // A deleted row keeps nothing else of the time line: no "edited", no
            // ticks. The placeholder is the news.
            if !message.deleted {
                if let edited = message.edited {
                    Text("edited " + clock(edited))
                        .font(Cha7Type.digits(13.6))
                }
                if message.out {
                    // A message that did not go has no glyph: the web puts the
                    // words in its place, because the thing to say is what to do.
                    if message.status == .failed {
                        retryLink
                    } else {
                        BubbleTicks(status: message.status)
                    }
                }
            }
        }
        .foregroundStyle(Cha7Palette.muted)
    }

    /// The web's failed tail: no glyph, only the words — as a danger link,
    /// because the thing to say is what to do. Same action and labels as the
    /// shared `RetryButton`, painted in the theme.
    private var retryLink: some View {
        Button {
            Task { await model.retry(message: message) }
        } label: {
            Label("Not sent · retry", systemImage: "exclamationmark.triangle")
                .font(Cha7Type.smallMedium)
                .foregroundStyle(Cha7Palette.danger)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Not sent. Retry sending this message.")
    }

    // ---------- the actions ----------

    /// The `…`, on the bubble's inside edge and centred on it: the web's options
    /// button, which is beside the bubble and never inside it.
    private var options: some View {
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // The web shows them when the pointer is on the row (`.more` is
        // `opacity: 0` until then): a permanent column of dots is noise.
        .opacity(hovering ? 1 : 0)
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
            // The web's order, by use: Reply, Copy text, Forward, Edit (the
            // last one only when the message can still be rewritten).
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
            if model.canEdit(message) {
                Button {
                    model.beginEdit(message)
                } label: {
                    Label(message.media != nil ? "Edit caption" : "Edit", systemImage: "pencil")
                }
            }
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

    /// Mine: the web's `--out` — a lighter shade of theirs — with the label text.
    static let mine = BubblePalette(background: Cha7Palette.bubbleOut,
                                    stroke: .clear,
                                    text: Cha7Palette.text,
                                    quiet: Cha7Palette.muted,
                                    accent: Cha7Palette.accent,
                                    link: Cha7Palette.accent)
    /// Theirs: the web's `--in`, with the hairline that keeps it a bubble when
    /// the window and the bubble are close (a light appearance is the one).
    static let theirs = BubblePalette(background: Cha7Palette.bubbleIn,
                                      stroke: Cha7Palette.border,
                                      text: Cha7Palette.text,
                                      quiet: Cha7Palette.muted,
                                      accent: Cha7Palette.accent,
                                      link: Cha7Palette.accent)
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

    @EnvironmentObject private var model: AppModel

    /// Tapping the quote scrolls the log to the message it quotes (the web's
    /// quote button); the model does the scrolling.
    var body: some View {
        Button {
            model.scroll(to: quote.id)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(author)
                    .font(Cha7Type.note.weight(.semibold))
                    .foregroundStyle(Cha7Palette.text)
                HStack(spacing: 4) {
                    if let icon = icon {
                        Image(systemName: icon)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    Text(once ? OnceWords.quotePreview : quote.snippet)
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, Cha7Metrics.gap)
            .padding(.vertical, 4)
            .frame(maxWidth: 320, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                .fill(Cha7Palette.panel2))
            // The same hairline the bubble has: a quote inside someone else's bubble
            // is painted the very colour it sits on, and the accent bar alone would
            // leave the other three edges undecided.
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                .strokeBorder(Cha7Palette.border, lineWidth: 1))
            // The bar on the side the bubble points from, which is why it is on the
            // right for one of mine.
            .overlay(alignment: mine ? .trailing : .leading) {
                Rectangle()
                    .fill(Cha7Palette.accent)
                    .frame(width: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            }
            // Inside one of mine, the card is the same colour as their bubbles, and
            // the accent bar is what separates the two.
            .padding(.leading, mine ? 0 : 3)
            .padding(.trailing, mine ? 3 : 0)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .help("Go to the quoted message")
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

/// The media stage: what the bubble draws when it holds a file.
///
/// The drawing lives in `MediaView` — a photo from the file or its preview,
/// a video with a play button and a player on tap, audio with a play/pause
/// control and the web's speed toggle, a file as the row the web draws. The
/// caption is not the media stage's: it is drawn here, as before, and the
/// spoilers in it are shared with the bubble's text.
struct BubbleMedia: View {
    /// The box a photo is drawn in. The web client caps it in CSS
    /// (`MediaView.svelte`: `width: min(260px, 60vw); max-height: 360px`); a fixed
    /// box is the same rule read once, because a Mac window has no viewport width
    /// to measure and a bubble taller than the screen is the failure both clients
    /// have to avoid.
    static let photoMaxWidth: CGFloat = 260
    static let photoMaxHeight: CGFloat = 360

    let message: Message
    let palette: BubblePalette
    /// Where the decrypted files live. Nil, or a file that is not there yet, and
    /// the view falls back to what travelled inside the message.
    var folder: URL? = nil
    /// The load link: asks the model to fetch the file.
    var load: () -> Void
    /// Shared with the bubble's text so that one tap reveals every spoiler.
    var revealed: Binding<Bool> = .constant(false)

    private var caption: String { message.text }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MediaView(message: message, palette: palette, folder: folder, load: load)
            if !caption.isEmpty {
                MessageBlocks(text: caption, link: palette.link,
                              textColor: palette.text, quiet: palette.quiet,
                              baseSize: 13, revealed: revealed)
            }
        }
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
                checkmark
            case .failed, .received, .seen:
                EmptyView()
            }
        }
        .font(Cha7Type.small)
        .foregroundStyle(status == .read ? Cha7Palette.accent : Cha7Palette.muted)
        .help(words)
    }

    /// Two checks, drawn as ONE glyph: a double checkmark is not in the
    /// system's set, and two separate ticks look like two ticks.
    private var checkmark: some View {
        DoubleCheckShape()
            .stroke(status == .read ? Cha7Palette.accent : Cha7Palette.muted,
                    style: StrokeStyle(lineWidth: DoubleCheckShape.pen(for: 12),
                                       lineCap: .round, lineJoin: .round))
            .frame(width: 16, height: 12)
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
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel the reply")
                }
            } else if let editing = draft.editing {
                HStack(spacing: 8) {
                    Text("Editing: " + messagePreview(editing))
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        draft.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Cha7Palette.muted)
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

