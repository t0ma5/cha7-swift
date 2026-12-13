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
    /// The width of the log this bubble is in: the web caps a row at 85% of it
    /// and at 620 px (ChatView.svelte:4143).
    var logWidth: CGFloat = 0
    /// Where the bubble sits in a run of messages from one side: the corners
    /// that join the run are the web's smaller ones.
    var run: BubbleRun = .alone
    /// Whether this bubble is the LAST of its run. The time line is drawn only
    /// there (the web's `endsRun`), unless a status has to be visible at all
    /// times: mine still sending, or failed.
    var isLastOfRun: Bool = true
    @EnvironmentObject private var model: AppModel

    /// Whether the spoilers in this bubble have been tapped open. One tap
    /// reveals every spoiler in the bubble.
    @State private var revealedSpoilers = false
    @State private var hovering = false
    /// The swipe in progress: how far the bubble has travelled, what it
    /// would do if it were let go now, and whether that is already enough
    /// (the web's `swipe`).
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeAction: Swipe.Action?
    @State private var swipeArmed = false
    /// The axis of the drag: 0 undecided, 1 horizontal (ours), -1 vertical
    /// (the log's).
    @State private var swipeAxis = 0
    /// The menu is open: the `…` button's own panel. It is the model's,
    /// because a menu belongs to the chat and not to one bubble (and the
    /// picture of the app can open it, like a person does).
    private var menuOpen: Bool { model.menuFor == MessageBubble.menuKey(message) }
    /// The panel's own two-step for "delete for everyone": the first tap arms
    /// it, the second one does it.
    @State private var confirmingDeleteForAll = false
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
                Text(systemLine)
                    .font(Cha7Type.time)
                    .foregroundStyle(Cha7Palette.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Cha7Palette.panel))
                    .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private var row: some View {
        HStack(alignment: .center, spacing: 0) {
            // The options are on the INSIDE edge — the side that faces the
            // middle of the window — as the web's `…` button is: beside the
            // bubble, never in it. So a row is the same three pieces, mirrored.
            if message.out {
                // The double click of the web's desktop rule, on the row
                // and never on the bubble: `rowDblClick` returns as soon
                // as the click is inside the bubble, where the double
                // click selects the word. The empty space of the row is a
                // colour and not a spacer: a spacer is not drawn, and a
                // gesture on what is not drawn never fires.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { doubleTapReply() }
            }
            column
                // A bubble on a wide window is still a bubble: the web caps a
                // row at 85% of the log and 620 px (ChatView.svelte:4143) — a
                // line of text that runs the width of a 27" screen is not a
                // message.
                .frame(maxWidth: bubbleMaxWidth, alignment: .leading)
            if !message.out {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { doubleTapReply() }
            }
        }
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

    /// The widest this bubble may be: the web's `max-width: min(85%, 620px)`.
    private var bubbleMaxWidth: CGFloat {
        guard logWidth > 0 else { return 620 }
        return min(logWidth * 0.85, 620)
    }

    /// The bubble, its reactions and what may be under it, stacked and pulled
    /// to the side the row belongs to.
    ///
    /// The time and the ticks are INSIDE the bubble now (the web's `meta`),
    /// so under the bubble there is only what needs a line of its own: not
    /// sent, who it did not reach, and whose copy still waits.
    private var column: some View {
        VStack(alignment: message.out ? .trailing : .leading, spacing: 2) {
            bubble
            reactionPill
            underNotes
        }
        // The hint of the swipe, drawn where the bubble was: the bubble goes
        // over it (the web's `.swipe-hint`, which is before the bubble in
        // the row).
        .background(alignment: swipeHintSide) {
            swipeHint
        }
    }

    /// Whether the time and the ticks are drawn inside this bubble: on the
    /// last bubble of a run, or when a status has to be visible at all times
    /// (the web's `needsMeta`: mine still sending, or failed).
    private var showsMeta: Bool {
        if isLastOfRun { return true }
        guard message.out else { return false }
        return message.status == .sending || message.status == .failed
    }

    // ---------- the bubble itself ----------

    /// The bubble: what it quotes, then what it is.
    private var bubble: some View {
        // The background lives in its own layer, behind the words, and the
        // double-click is on the WORDS: the layer with the words is the one
        // the pointer meets, so the gesture has to be there or it never fires.
        ZStack(alignment: .topLeading) {
            // The web draws no border on a bubble (ChatView.svelte:4179): the
            // surface and the words are enough. The corners are the run's:
            // the ones that join it are the web's 4 px.
            let corners = run.corners(mine: message.out)
            // A message of one emoji has no bubble behind it (the web's
            // `.bare`): the emoji IS the message, and a bubble around it is
            // a box around a picture. With a quote or "Forwarded" above it
            // the bubble stays, to hold them.
            if !bareBubble {
                UnevenRoundedRectangle(topLeadingRadius: corners.topLeading,
                                       bottomLeadingRadius: corners.bottomLeading,
                                       bottomTrailingRadius: corners.bottomTrailing,
                                       topTrailingRadius: corners.topTrailing,
                                       style: .continuous)
                    .fill(palette.background)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let quote = message.reply {
                    BubbleQuote(quote: quote, author: model.quoteAuthor(quote),
                                once: model.showsOnce(quote), mine: message.out)
                }
                if message.fwd {
                    // The one thing a forwarded message owes its reader: it was
                    // written somewhere else.
                    Label {
                        Text("Forwarded")
                    } icon: {
                        FaIcon("forward", size: 11.52)
                    }
                        .font(Cha7Type.digits(11.52))
                        .italic()
                        .foregroundStyle(palette.quiet)
                }
                if let sender = message.sender, sender != message.peer, !message.out {
                    // In a group, every bubble says who wrote it, with that
                    // member's colour (the web's `.sender`).
                    if sender == model.myPub {
                        Text(mineName)
                            .font(Cha7Type.time.weight(.semibold))
                            .foregroundStyle(palette.quiet)
                    } else {
                        Text(model.memberName(sender, in: model.groupInfo(of: message.peer)))
                            .font(Cha7Type.time.weight(.semibold))
                            .foregroundStyle(model.memberColour(sender))
                    }
                }
                content
                // The time and the ticks, inside the bubble (the web's
                // `meta`). The web puts them at the end of the last line of
                // the text; here they are a line of their own, at the
                // bubble's trailing edge.
                if showsMeta, !bareMedia {
                    metaRow
                }
            }
            .padding(.horizontal, bareBubble ? 2 : Cha7Metrics.bubblePaddingH)
            .padding(.vertical, bareBubble ? 4 : Cha7Metrics.bubblePaddingV)
            // A long word has to break: the bubble is as wide as its content, and the
            // window is not always wide enough for it (`overflow-wrap: anywhere`).
            .fixedSize(horizontal: false, vertical: true)
            // The double click that starts a reply (the web's desktop rule).
            // It is on the bubble's own layer, so a double click on the words
            // answers too — and it is a HIGH priority gesture, so it wins over
            // the text's own "select the word" (dragging over the text still
            // selects it).
            .contentShape(Rectangle())
            // One tap: in selection mode it picks the message (the web's
            // `togglePick`).
            .onTapGesture { singleTap() }
            // The swipe (the web's `swipeStart`, `swipeMove` and
            // `swipeEnd`): a horizontal drag moves the bubble and offers the
            // action, and the vertical axis is left to the log.
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in swipeChanged(value) }
                    .onEnded { _ in swipeEnded() }
            )
        }
        // The bubble travels with the drag (the web's `--sw`).
        .offset(x: swipeOffset)
        // The options are drawn over the bubble's edge, not beside it in the
        // flow: the web's `…` is absolutely positioned (ChatView.svelte:4313),
        // so it costs the bubble no width.
        .overlay(alignment: message.out ? .leading : .trailing) {
            // The web hides the options while selecting: the row is picked
            // with a tap then.
            if !model.selecting {
                options
                    .offset(x: message.out ? -22 : 22)
            }
        }
    }

    /// Double-click on the row, next to the bubble: the web's desktop rule —
    /// starts a reply, mine or theirs. It is never on the bubble: there the
    /// double click selects the word (`rowDblClick` returns as soon as the
    /// click is inside the bubble). Not on a deleted message (the reply would
    /// quote a ghost) and not in a blocked chat (the composer is dead there
    /// too).
    private func doubleTapReply() {
        cancelOnceOpen()
        guard !model.selecting else { return }
        guard !message.deleted, !chatBlocked else { return }
        model.beginReply(message)
    }

    // ---------- the swipe ----------

    /// The drag moves the bubble: the axis is locked once, and only one way.
    ///
    /// The vertical axis belongs to the log, so a drag that is clearly
    /// vertical does nothing here (the web's `swipeAxis`).
    private func swipeChanged(_ value: DragGesture.Value) {
        guard !model.selecting, !chatFrozen else { return }
        let dx = Double(value.translation.width)
        let dy = Double(value.translation.height)
        if swipeAxis == 0 {
            swipeAxis = Swipe.axis(dx: dx, dy: dy)
            if swipeAxis != 1 { return }
            // The menu of the message goes away when the drag becomes
            // horizontal (the web's `swipeMove`).
            model.menuFor = nil
        }
        guard swipeAxis == 1 else { return }
        let action = Swipe.action(dx: dx, ctx: swipeAllowed)
        swipeAction = action
        swipeArmed = Swipe.armed(dx: dx, action: action)
        swipeOffset = action.map { Swipe.clamp(dx: dx, action: $0) } ?? 0
    }

    /// The bubble is let go: the action, if the bubble went far enough.
    private func swipeEnded() {
        let action = swipeArmed ? swipeAction : nil
        swipeAxis = 0
        swipeAction = nil
        swipeArmed = false
        withAnimation(.easeOut(duration: 0.15)) { swipeOffset = 0 }
        guard let action else { return }
        perform(swipe: action)
    }

    /// What the bubble is allowed to do (the web's `swipeAllowed`).
    private var swipeAllowed: Swipe.Allowed {
        Swipe.Allowed(out: message.out,
                      deleted: message.deleted,
                      canEdit: model.canEdit(message) && !chatFrozen,
                      canReply: !message.out && !chatFrozen)
    }

    /// What the swipe does when the bubble is let go (the web's `swipeEnd`).
    private func perform(swipe action: Swipe.Action) {
        switch action {
        case .reply:
            model.beginReply(message)
        case .edit:
            model.beginEdit(message)
        case .delete:
            // Everything but media and unsent rows can come back from the
            // undo bar (the web's `undoable`). The others have no way back,
            // so the menu opens instead, as it does in the web.
            if undoable {
                model.deleteForMe(ids: [message.id])
            } else {
                model.menuFor = MessageBubble.menuKey(message)
            }
        }
    }

    /// Whether the delete can be taken back (the web's `undoable`).
    private var undoable: Bool {
        message.media == nil && !message.deleted
            && message.status != .sending && message.status != .failed
    }

    /// The hint of the swipe: the action the drag would do, drawn where the
    /// bubble was (the web's `.swipe-hint`).
    @ViewBuilder
    private var swipeHint: some View {
        if let action = swipeAction {
            FaIcon(swipeIcon(action), size: 17)
                .foregroundStyle(swipeArmed ? Cha7Palette.accent : Cha7Palette.muted)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Cha7Palette.panel))
                .overlay(Circle().strokeBorder(swipeArmed ? Cha7Palette.accent : Cha7Palette.border,
                                               lineWidth: 1))
                .accessibilityHidden(true)
        }
    }

    /// The icon of an action: the web's `trash`, `edit` and `reply`.
    private func swipeIcon(_ action: Swipe.Action) -> String {
        switch action {
        case .edit: return "edit"
        case .delete: return "trash"
        case .reply: return "reply"
        }
    }

    /// Where the hint goes: where the bubble came from.
    private var swipeHintSide: Alignment {
        swipeOffset > 0 ? .leading : .trailing
    }

    /// One tap on the bubble. It only means something in selection mode,
    /// where it picks the message (the web's `togglePick`).
    private func singleTap() {
        guard model.selecting else { return }
        model.toggleSelect(message.id)
    }

    /// Whether the chat is frozen: nothing can be changed in it (the web's
    /// `frozen` - a blocked contact, or a group I am out of).
    private var chatFrozen: Bool {
        model.isFrozen(message.peer)
    }

    /// Whether this message may be answered alone, in the chat with the
    /// member who wrote it: in a group, on another member's message, and only
    /// when that member is a contact of mine (the web's `replyPrivately`).
    private var canReplyPrivately: Bool {
        MessageActions.canReplyPrivately(message: message,
                                         isGroup: model.groupInfo(of: message.peer) != nil,
                                         isContact: { model.isContact($0) })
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
            Label {
                Text(message.out ? "You deleted this message" : "This message was deleted")
            } icon: {
                FaIcon("ban", size: 12.8)
            }
                .font(Cha7Type.note)
                .italic()
                .foregroundStyle(palette.quiet)
        } else if message.once != nil {
            // A view-once bubble never shows its content: the row holds no text
            // and no file — only what kind of thing it was, and what became of it.
            // The icon is the kind's for one of mine and for the ones whose
            // content never reached this device; theirs, once it is here, is an
            // eye: what it says is that someone looked (`3, onceIcon).
            let openable = OnceWords.canOpen(message, now: Date().millisSinceEpoch)
            let shown = OnceWords.label(for: message, now: Date().millisSinceEpoch)
            let label = Label {
                Text(opening ? "Opening…" : shown)
            } icon: {
                FaIcon(OnceWords.onceIcon(message), size: openable ? 16 : 13.6)
            }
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
                // On a picture that stands alone there is only what waits
                // (the web's `picStat`): a clock while it is sending, a red
                // "!" if it did not go, and the timer of a message that
                // disappears.
                .overlay(alignment: .bottomTrailing) {
                    if bareMedia {
                        picStat
                    }
                }
        } else if let card = message.card {
            // A shared contact: a card with the name, the word "Contact" and
            // a button that never adds anyone by itself: "Add" for a
            // stranger, "Open chat" for a contact of mine (the web's `card`).
            SharedContactCard(card: card)
        } else if let place = message.loc {
            // A shared place: the coordinates as text, and a link to a maps
            // app. Nothing is loaded from anywhere (the web's `loc`).
            SharedPlaceCard(place: place)
        } else if !message.text.isEmpty {
            text(message.text)
        } else if message.kind == .image {
            Label {
                Text("Photo")
            } icon: {
                FaIcon("image", size: 13.6)
            }
                .font(Cha7Type.small)
                .italic()
                .foregroundStyle(palette.quiet)
        }
    }

    /// The text, with the formatting the web client draws.
    private func text(_ string: String) -> some View {
        MessageBlocks(text: string, link: palette.link,
                      textColor: palette.text, quiet: palette.quiet,
                      out: message.out, big: bigEmoji,
                      mentions: mentionNames.names, mentionsMe: mentionNames.me,
                      revealed: $revealedSpoilers,
                      onTask: taskTap)
            .textSelection(.enabled)
    }

    /// The mentions of this message: the names they may stand under in the
    /// text, and whether one of them is me (the web's `mentionNames`).
    ///
    /// Empty in a 1:1: there are no members with a name in it.
    private var mentionNames: MessageMentions {
        MessageMentions.of(message, model: model, group: model.groupInfo(of: message.peer))
    }

    /// What a tap on a task box does (nil: the boxes are only drawn).
    ///
    /// Only in my notes, and only on a message of mine that may still be
    /// rewritten: the web's `taskTap`.
    private var taskTap: ((Int) -> Void)? {
        guard model.isNotes(message.peer), message.out, !message.deleted,
              model.canEdit(message) else { return nil }
        return { n in
            let peer = message.peer, id = message.id
            Task { await model.tickTask(peer: peer, id: id, box: n) }
        }
    }

    /// What a row that is not a message says: the chat talking about itself
    /// (a group's line, the disappearing-messages timer, the pinned message).
    ///
    /// The words are the web's (`Groups.sysText`), with the names this device
    /// knows.
    private var systemLine: String {
        guard let line = message.sys else { return message.text }
        let group = model.groupInfo(of: message.peer)
        return Groups.sysText(line, nameOf: { model.memberName($0, in: group) }, me: model.myPub)
    }

    /// The bubble is not drawn: a message of one emoji stands on its own (the
    /// web's `.bare`), and so does a photo or a video that is alone (the web's
    /// `bareMedia`).
    private var bareBubble: Bool {
        (bigEmoji && message.reply == nil && !message.fwd) || bareMedia
    }

    /// A photo or a video by itself is drawn with no bubble, no time and no
    /// ticks (the web's `bareMedia`): the full-screen view shows them, and on
    /// the picture itself there is only what waits.
    private var bareMedia: Bool {
        guard let media = message.media else { return false }
        guard media.kind == .image || media.kind == .video else { return false }
        return !message.deleted && message.once == nil
            && message.text.isEmpty && message.reply == nil && !message.fwd
    }

    /// What waits, drawn on a picture that stands alone (the web's
    /// `picStat`): a clock while it is sending, a red "!" if it did not go,
    /// and the timer of a message that disappears.
    @ViewBuilder
    private var picStat: some View {
        let failed = shownStatus == .failed
        let sending = shownStatus == .sending
        if failed || sending || message.exp != nil {
            HStack(spacing: 4) {
                if message.exp != nil {
                    FaIcon("timer", size: 11.2)
                }
                if failed {
                    Text("!")
                        .font(Cha7Type.digits(11.2).weight(.bold))
                        .foregroundStyle(Cha7Palette.danger)
                } else if sending {
                    FaIcon("clock", size: 11.2)
                }
            }
                .foregroundStyle(Cha7Palette.muted)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Cha7Palette.bg.opacity(0.6)))
                .padding(6)
        }
    }

    /// The web's `bigOf`: a message that is only one emoji is drawn large and
    /// without a bubble. Text alone: a caption under a photo, a file, a
    /// contact or a place stays small.
    private var bigEmoji: Bool {
        guard !message.text.isEmpty, !message.deleted, message.once == nil,
              message.media == nil, message.card == nil, message.loc == nil else { return false }
        return TextEmoji.bigEmoji(message.text) > 0
    }

    /// The text as it is drawn: as it was typed. The old-school emoticons are
    /// only for the reactions (the menu that opens when a message is picked);
    /// the text of a message is the message, emoji included, as the web draws
    /// it.

    /// The pill under the bubble: each emoji once, theirs first and mine last,
    /// with a count when both chose the same one. Tapping it takes MY reaction
    /// back; with none of mine there is nothing to take, so it is not a button.
    @ViewBuilder
    private var reactionPill: some View {
        let pills = reactionSummary
        if !pills.isEmpty, !message.deleted {
            Button {
                guard let mine = message.reactMe else { return }
                let peer = message.peer, id = message.id
                Task { await model.react(to: peer, id: id, emoji: mine, mine: true) }
            } label: {
                HStack(spacing: 2) {
                    ForEach(pills, id: \.emoji) { pill in
                        // Old school: the reaction is drawn as its text
                        // emoticon, not as a colour emoji (the only difference
                        // from the web). By the cable it is still the emoji.
                        Text(TextEmoji.emoticon(forEmoji: pill.emoji) ?? pill.emoji)
                        if pill.count > 1 {
                            Text(String(pill.count))
                                .font(Cha7Type.digits(11.2))
                                .foregroundStyle(Cha7Palette.muted)
                        }
                    }
                }
                .font(Cha7Type.small)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Cha7Palette.panel))
                .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
                // The pill overlaps the bubble's edge (the web's
                // `margin: -8px 0 0 8px`), at the bubble's LEFT corner:
                // the time and the ticks are at the right, so the reactions
                // are on the same side for mine and for theirs (the web's
                // `align-self`).
                .padding(.top, -8)
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            // The row is inert when I have no reaction to take back, and in a
            // frozen chat (the web's rule).
            .disabled(message.reactMe == nil || chatFrozen)
            .help(message.reactMe == nil ? "Their reaction" : "Remove your reaction")
            .accessibilityLabel(reactionName)
        }
    }

    /// The pill's accessible name (the web's): the reactions, and the words
    /// that say the row takes mine away.
    private var reactionName: String {
        let list = reactionSummary.map { pill in
            pill.count > 1 ? "\(pill.emoji) \(pill.count)" : pill.emoji
        }.joined(separator: " ")
        let base = "Reactions: \(list)"
        return message.reactMe != nil ? base + ". Tap to remove yours" : base
    }

    /// Inside the bubble, at its trailing edge: the time, the ticks and the
    /// marks of a message that was changed or that disappears (the web's
    /// `meta`).
    @ViewBuilder
    private var metaRow: some View {
        HStack(spacing: 6) {
            // A pencil for a message that was changed: the pointer says when
            // (the web's `edited`).
            if let edited = message.edited, !message.deleted {
                FaIcon("edit", size: 11.2)
                    .foregroundStyle(Cha7Palette.muted)
                    .help(editedText(edited))
                    .accessibilityLabel(editedText(edited))
            }
            // The timer of a message that disappears.
            if message.exp != nil {
                FaIcon("timer", size: 11.2)
                    .foregroundStyle(Cha7Palette.muted)
                    .help("Disappearing message")
                    .accessibilityLabel("Disappearing message")
            }
            // A voice message shows no time (the web's `noTime`).
            if !noTime {
                Text(clock(message.ts))
                    .font(Cha7Type.digits(11.2))
            }
            // Where an imported message came from.
            if let imported = message.imported {
                Text("· " + (imported == "whatsapp" ? "WhatsApp" : "Telegram"))
                    .font(Cha7Type.digits(11.2))
            }
            // My own marks: the ticks. Theirs has none, and neither has a
            // message of my notes (the web's `shown`).
            if message.out, !message.deleted, message.imported == nil, !model.isNotes(message.peer) {
                if shownStatus == .failed {
                    // A message that did not go says so with a mark of its own
                    // (the web's `!`); the words under the bubble say what to
                    // do about it.
                    Text("!")
                        .font(Cha7Type.digits(11.2).weight(.bold))
                        .foregroundStyle(Cha7Palette.danger)
                        .help("Not sent")
                        .accessibilityLabel("Not sent")
                } else {
                    // The ticks know two things the model holds: whether the
                    // line is up (a sending message waits for it) and
                    // whether my read receipts are on (a read is then drawn
                    // as a delivered).
                    BubbleTicks(status: shownStatus,
                                online: model.online,
                                readReceipts: showRead,
                                words: tickWords)
                }
            }
        }
        .foregroundStyle(Cha7Palette.muted)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// What the pencil of a changed message says: when it was changed, and
    /// only "edited" for an imported one, which has no time of its own.
    private func editedText(_ edited: Double) -> String {
        message.imported != nil ? "edited" : "edited " + clock(edited)
    }

    /// A voice message shows no time (the web's `noTime`).
    private var noTime: Bool {
        message.media?.kind == .audio && !message.deleted
    }

    /// Under the bubble: what needs a line of its own (the web's `.under`): a
    /// message that did not go, one that did not reach everybody, and a copy
    /// that still waits.
    @ViewBuilder
    private var underNotes: some View {
        if message.out, !message.deleted {
            if shownStatus == .failed {
                retryLink
            } else {
                // A group message of mine: who it did not reach, and whose copy is
                // still waiting (the web's two lines under the bubble).
                groupNotes
            }
        }
    }

    // ---------- the ticks of a group message ----------

    /// The group this message belongs to, when it is a group's message.
    private var group: GroupInfo? {
        message.mem != nil ? model.groupInfo(of: message.peer) : nil
    }

    /// The members whose copy counts for the ticks: those in the group now,
    /// and not someone I blocked (the web's `counts`).
    private var counted: [String: MemberState] {
        guard let mem = message.mem, let group else { return message.mem ?? [:] }
        return Groups.countedMem(mem, group, blocked: { model.isBlocked($0) })
    }

    /// The status as it is shown: a group message's is worked out from its
    /// members as the group is now, so a member who left since does not hold
    /// the ticks back (the web's `statusOf`).
    private var shownStatus: MessageStatus {
        guard message.out, message.mem != nil, group != nil else { return message.status }
        return MessageStatus(rawValue: Groups.groupStatus(counted)) ?? .sent
    }

    /// Is a "read" shown as a "read" here? A 1:1 follows the main switch, a
    /// group follows its own (the web's `showRead`).
    private var showRead: Bool {
        group != nil ? model.readOn(group: true) : model.readReceipts
    }

    /// What the ticks say when they are pointed at: a group's message says
    /// how many got it and how many read it ("Read by 3 of 4 · last 21:07"), a
    /// 1:1 says when it was delivered or read ("Read 21:07").
    private var tickWords: String? {
        guard shownStatus != .sending, shownStatus != .failed else { return nil }
        if group != nil {
            return Receipts.groupTickText(counted, showRead: showRead) { Cha7Time.time($0) }
        }
        let shown = shownStatus == .read && !showRead ? MessageStatus.delivered : shownStatus
        return Receipts.tickText(shown, message.rc) { Cha7Time.time($0) }
    }

    /// The two lines a group message of mine may say under the ticks: who it
    /// did not reach (with the retry), and whose copy is still waiting (the
    /// web's `unreached` and `waitingFor`).
    @ViewBuilder
    private var groupNotes: some View {
        if message.out, !message.deleted, message.mem != nil, group != nil {
            if shownStatus != .failed, !unreached.isEmpty {
                notDeliveredLink
            }
            if shownStatus != .sending, shownStatus != .failed, !waitingFor.isEmpty {
                Text("waiting for " + memberNames(waitingFor))
                    .font(Cha7Type.digits(11.2))
            }
        }
    }

    /// The members it did not reach.
    private var unreached: [String] { Groups.unreached(counted) }

    /// The members whose copy still waits to go out.
    private var waitingFor: [String] { Groups.waitingFor(counted) }

    /// The web's "Not delivered to Ann, Bob · retry".
    private var notDeliveredLink: some View {
        Button {
            Task { await model.retry(message: message, person: true) }
        } label: {
            Label {
                Text("Not delivered to " + memberNames(unreached) + " · retry")
            } icon: {
                FaIcon("warn", size: 13.6)
            }
                .font(Cha7Type.smallMedium)
                .foregroundStyle(Cha7Palette.danger)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Not delivered to " + memberNames(unreached) + ". Retry sending this message.")
    }

    /// The names of some members, as the web writes them: with a comma.
    private func memberNames(_ pubs: [String]) -> String {
        pubs.map { model.memberName($0, in: group) }.joined(separator: ", ")
    }

    /// The web's failed tail: no glyph, only the words — as a danger link,
    /// because the thing to say is what to do. Same action and labels as the
    /// shared `RetryButton`, painted in the theme.
    private var retryLink: some View {
        Button {
            Task { await model.retry(message: message, person: true) }
        } label: {
            Label {
                Text("Not sent · retry")
            } icon: {
                FaIcon("warn", size: 13.6)
            }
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
        Button {
            model.menuFor = MessageBubble.menuKey(message)
        } label: {
            FaIcon("more", size: 16)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        }
        .buttonStyle(.plain)
        // The web shows them when the pointer is on the row (`.more` is
        // `opacity: 0` until then): a permanent column of dots is noise.
        .opacity(hovering || menuOpen ? 1 : 0)
        .help("Message options")
        .accessibilityLabel("Message options")
        // The web's menu, drawn as a panel of its own: its first item is a ROW
        // of six emoji, and a native menu cannot lay items out side by side.
        .popover(isPresented: Binding(
            get: { menuOpen },
            set: { if !$0 { model.menuFor = nil } }), arrowEdge: .top) {
            MessageMenuPanel(message: message,
                             frozen: chatFrozen,
                             pinned: model.pinnedMessageId == message.id,
                             confirmingDeleteForAll: $confirmingDeleteForAll,
                             close: { model.menuFor = nil })
                .environmentObject(model)
        }
    }

    /// The delivery stamps (the web's `stamps`) are gone: the menu of THEIR
    /// message does not list the times any more (the upstream's `ad3ac04`).

    /// Everything a message can be asked to do, in the web's order: react, then
    /// Edit for mine and Reply for theirs, then the rest.
    ///
    /// The windows are the model's (`canEdit`, `canDeleteForAll`) and are asked
    /// when the menu opens, so a message does not offer an edit at minute 20
    /// because the window was drawn at minute 2.
    @ViewBuilder
    private var actions: some View {
        if !message.deleted && !chatFrozen {
            Menu {
                ForEach(Array(Cha7Core.reactions.enumerated()), id: \.offset) { _, emoji in
                    Button {
                        let peer = message.peer, id = message.id
                        Task { await model.react(to: peer, id: id, emoji: emoji, mine: true) }
                    } label: {
                        if message.reactMe == emoji {
                            Label {
                                Text(emoji)
                            } icon: {
                                FaIcon("check", size: 13.6)
                            }
                        } else {
                            Text(emoji)
                        }
                    }
                    .accessibilityLabel(message.reactMe == emoji ? "Remove \(emoji)" : "React \(emoji)")
                }
            } label: {
                Label {
                    Text("React")
                } icon: {
                    FaIcon("hand.thumbsup", size: 13.6)
                }
            }
            Button {
                model.beginReply(message)
            } label: {
                Label {
                    Text("Reply")
                } icon: {
                    FaIcon("reply", size: 13.6)
                }
            }
        }
        // In a group, on the message of another member: answer them alone, in
        // the chat with them (the web's `replyPrivately`).
        if canReplyPrivately {
            Button {
                model.replyPrivately(to: message)
            } label: {
                Label {
                    Text("Reply privately")
                } icon: {
                    FaIcon("user", size: 13.6)
                }
            }
        }
        if !message.deleted && !message.text.isEmpty && message.once == nil {
            Button {
                model.copyText(of: message)
            } label: {
                Label {
                    Text("Copy")
                } icon: {
                    FaIcon("copy", size: 13.6)
                }
            }
        }
        // A shared place: the coordinates on the pasteboard, as they are
        // shown (the web's `copyCoords`).
        if !message.deleted, let place = message.loc {
            Button {
                model.copyCoordinates(place)
            } label: {
                Label {
                    Text("Copy coordinates")
                } icon: {
                    FaIcon("copy", size: 13.6)
                }
            }
        }
        if !message.deleted && message.once == nil && (message.media != nil || !message.text.isEmpty) {
            Button {
                // The picker is a sheet of its own, and it asks which chats
                // the copy goes to (the web's forward panel).
                ForwardPicker.shared.begin([message])
            } label: {
                Label {
                    Text("Forward")
                } icon: {
                    FaIcon("forward", size: 13.6)
                }
            }
        }
        if model.canEdit(message) {
            Button {
                model.beginEdit(message)
            } label: {
                Label {
                    Text(message.media != nil ? "Edit caption" : "Edit")
                } icon: {
                    FaIcon("edit", size: 13.6)
                }
            }
        }
        Button {
            // The web's startSelect: the mode starts with this message picked.
            model.startSelect()
            model.toggleSelect(message.id)
        } label: {
            Label {
                Text("Select")
            } icon: {
                FaIcon("check", size: 13.6)
            }
        }
        if model.pinnedMessageId == message.id {
            Button {
                model.unpinMessage()
            } label: {
                Label {
                    Text("Unpin")
                } icon: {
                    FaIcon("pin", size: 13.6)
                }
            }
        } else if !message.deleted && message.once == nil && !chatFrozen {
            Button {
                model.pinMessage(id: message.id)
            } label: {
                Label {
                    Text("Pin")
                } icon: {
                    FaIcon("pin", size: 13.6)
                }
            }
        }
        Divider()
        if model.isNotes(message.peer) {
            // My notes: nobody else has it. One Delete, on all my devices.
            Button(role: .destructive) {
                let id = message.id
                Task { await model.deleteNote(id: id) }
            } label: {
                Label {
                    Text("Delete")
                } icon: {
                    FaIcon("trash", size: 13.6)
                }
            }
        } else {
            Button(role: .destructive) {
                model.deleteForMe(ids: [message.id])
            } label: {
                Label {
                    Text("Delete for me")
                } icon: {
                    FaIcon("trash", size: 13.6)
                }
            }
        }
        if model.canDeleteForAll(message) {
            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Label {
                    Text("Delete for everyone")
                } icon: {
                    FaIcon("trash", size: 13.6)
                }
            }
        }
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

    /// The key of a message's menu: the chat and the message, so the same id
    /// in two chats is not the same menu.
    static func menuKey(_ message: Message) -> String {
        message.peer + "/" + message.id
    }

    /// The bubble's look, chosen by whose message it is.
    private var palette: BubblePalette { message.out ? .mine : .theirs }

    /// Half past ten, the way the web's `time` does it: 24 hours, no date. The
    /// day separators are the chat window's, not the bubble's.
    private func clock(_ ms: Double) -> String {
        Cha7Time.time(ms)
    }
}

// MARK: - The per-message menu

/// The web's per-message menu, drawn as a panel of its own (WEB-UI-SPEC `5).
///
/// The order is the web's, word for word: the reaction row, then Reply,
/// Reply privately, Copy text, Copy coordinates, Forward, Edit, Select, Pin,
/// the delivery stamps, and the two deletes at the end, apart. It is a panel
/// and not a native menu because the first item is a ROW of six emoji, and a
/// native menu cannot lay its items out side by side.
struct MessageMenuPanel: View {
    let message: Message
    /// The chat is frozen: nothing can be changed in it.
    let frozen: Bool
    /// This message is the one the chat has pinned.
    let pinned: Bool
    /// The last step of "delete for everyone": the first tap arms it.
    @Binding var confirmingDeleteForAll: Bool
    /// Puts the panel away: a popover on a Mac does not close itself when a
    /// button inside it is pressed.
    let close: () -> Void

    @EnvironmentObject private var model: AppModel
    /// "Delete…" was tapped: the two choices are shown apart (the web's
    /// `delAsk`).
    @State private var askingDelete = false

    var body: some View {
        items
            .padding(6)
        // The panel is only as wide as its entries need (the web's
        // `width: max-content`), and never wider than the window.
        .fixedSize(horizontal: false, vertical: true)
        // The panel's own background: the popover's is the system's, which in a
        // Mac in light mode is white, and the text here is the app's own
        // colour (light on dark).
        .background(Cha7Palette.bg)
    }

    // ---------- the items ----------

    @ViewBuilder
    private var items: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. The reaction row: the six emoji, side by side (the whole
            // width of the panel).
            if !message.deleted && !frozen {
                reactionRow
                Divider().padding(.vertical, 4)
            }
            // 2. The entries, two to a row (the web's grid).
            if !entries.isEmpty {
                entryGrid
            }
            // 3. A group message of mine: how many got it and read it, and
            // then each member with the time (the web's `groupTally` and its
            // per-member lines).
            ForEach(groupLines, id: \.self) { line in
                Text(line)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().padding(.vertical, 4)
            // 4. The delete entries, over the whole width.
            ForEach(Array(deleteEntries.enumerated()), id: \.offset) { _, entry in
                line(entry)
            }
        }
    }

    /// One entry of the menu: its words, its icon, and what it does.
    private struct Entry {
        let title: String
        let icon: String?
        /// A note at the end of the entry's row ("42 min" on Edit).
        var note: String? = nil
        var destructive: Bool = false
        /// The panel stays open after the entry is used (one step of two).
        var closes: Bool = true
        let action: () -> Void
    }

    /// The entries the message offers, in the web's order: Reply, Reply
    /// privately, Copy, Copy coordinates, Forward, Edit, Select, Pin. An entry
    /// that is missing leaves no hole: the rest move up (the web's two
    /// columns).
    private var entries: [Entry] {
        var out: [Entry] = []
        if !message.deleted && !frozen {
            out.append(Entry(title: "Reply", icon: "reply") { model.beginReply(message) })
        }
        // In a group, on the message of another member: answer them alone, in
        // the chat with them (the web's `replyPrivately`).
        if canReplyPrivately {
            out.append(Entry(title: "Reply privately", icon: "user") {
                model.replyPrivately(to: message)
            })
        }
        if !message.deleted && !message.text.isEmpty && message.once == nil {
            out.append(Entry(title: "Copy", icon: "copy") { model.copyText(of: message) })
        }
        // A shared place: the coordinates on the pasteboard, as they are
        // shown (the web's `copyCoords`).
        if !message.deleted, let place = message.loc {
            out.append(Entry(title: "Copy coordinates", icon: "copy") {
                model.copyCoordinates(place)
            })
        }
        if !message.deleted && message.once == nil && (message.media != nil || !message.text.isEmpty) {
            // The picker is a sheet of its own: the panel goes away first.
            out.append(Entry(title: "Forward", icon: "forward") {
                ForwardPicker.shared.begin([message])
            })
        }
        if model.canEdit(message) {
            out.append(Entry(title: message.media != nil ? "Edit caption" : "Edit",
                             icon: "edit", note: editNote) {
                model.beginEdit(message)
            })
        }
        out.append(Entry(title: "Select", icon: "check") {
            model.startSelect()
            model.toggleSelect(message.id)
        })
        if pinned {
            out.append(Entry(title: "Unpin", icon: "pin") { model.unpinMessage() })
        } else if canPin {
            out.append(Entry(title: "Pin", icon: "pin") { model.pinMessage(id: message.id) })
        }
        return out
    }

    /// The entries, in rows of two (the web's `grid-template-columns`).
    private var entryRows: [[Entry]] {
        let all = entries
        return stride(from: 0, to: all.count, by: 2).map { start in
            Array(all[start..<min(start + 2, all.count)])
        }
    }

    /// The entries, two to a row: the web's grid. The panel is as wide as
    /// these entries need and not as wide as a long bubble.
    private var entryGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 2) {
            ForEach(Array(entryRows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, entry in
                        line(entry)
                    }
                    if row.count == 1 {
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
        }
    }

    /// The minutes the edit window has left ("42 min"). My notes have no
    /// window to run out (the web's `editLeft`).
    private var editNote: String? {
        guard !model.isNotes(message.peer) else { return nil }
        let left = max(1, Int(ceil((message.ts + Cha7Protocol.editWindowMs - DeviceClock.now()) / 60_000)))
        return "\(left) min"
    }

    /// The delete entries (the web's `delAsk`): one "Delete" in my notes,
    /// "Delete for me" when nobody else has the message, and "Delete…" that
    /// asks which one it is when both are possible.
    private var deleteEntries: [Entry] {
        if model.isNotes(message.peer) {
            // My notes: nobody else has it. One Delete, on all my devices.
            return [Entry(title: "Delete", icon: "trash", destructive: true) {
                let id = message.id
                Task { await model.deleteNote(id: id) }
            }]
        }
        if !model.canDeleteForAll(message) {
            return [Entry(title: "Delete for me", icon: "trash", destructive: true) {
                model.deleteForMe(ids: [message.id])
            }]
        }
        if askingDelete {
            // The two choices, apart, so they cannot be mixed up.
            return [
                Entry(title: "Delete for me", icon: "trash", destructive: true) {
                    model.deleteForMe(ids: [message.id])
                },
                Entry(title: "Delete for everyone", icon: "trash", destructive: true) {
                    confirmingDeleteForAll = true
                },
                Entry(title: "Cancel", icon: nil, closes: false) { askingDelete = false },
            ]
        }
        if confirmingDeleteForAll {
            return [
                Entry(title: "Yes, delete for everyone", icon: "trash", destructive: true) {
                    let peer = message.peer, id = message.id
                    Task { await model.delete(to: peer, id: id) }
                },
                Entry(title: "Cancel", icon: nil, closes: false) { confirmingDeleteForAll = false },
            ]
        }
        return [Entry(title: "Delete…", icon: "trash", destructive: true, closes: false) {
            askingDelete = true
        }]
    }

    /// One line of the grid. The panel goes away after the line is used,
    /// unless the line is one step of the two-step (the first tap of
    /// "delete for everyone" and its Cancel).
    private func line(_ entry: Entry) -> some View {
        Button {
            entry.action()
            if entry.closes { close() }
        } label: {
            HStack(spacing: 8) {
                if let icon = entry.icon {
                    FaIcon(icon, size: 13.6)
                        .frame(width: 16)
                }
                Text(entry.title)
                Spacer(minLength: 0)
                // A note at the end of the entry's row ("42 min" on Edit).
                if let note = entry.note {
                    Text(note)
                        .font(Cha7Type.digits(9.6))
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
                .font(Cha7Type.small)
                .foregroundStyle(entry.destructive ? Cha7Palette.danger : Cha7Palette.text)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The lines of a group message of mine: the count, and then each member
    /// with the time (the web's `groupTally` and its per-member lines).
    private var groupLines: [String] {
        guard let mem = message.mem, !mem.isEmpty,
              let group = model.groupInfo(of: message.peer) else { return [] }
        let counted = Groups.countedMem(mem, group, blocked: { model.isBlocked($0) })
        let showRead = model.readOn(group: true)
        var lines = [Groups.groupTally(counted, showRead: showRead)]
        for member in mem.keys.sorted() {
            guard let state = mem[member] else { continue }
            var line = model.memberName(member, in: group) + ": "
                + Groups.memberLine(state, showRead: showRead) { Cha7Time.time($0) }
            if counted[member] == nil {
                line += model.isBlocked(member) ? " · blocked, not counted" : " · no longer in the group"
            }
            lines.append(line)
        }
        return lines
    }

    /// The six emoji, side by side: the web's reaction row.
    private var reactionRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(Cha7Core.reactions.enumerated()), id: \.offset) { _, emoji in
                Button {
                    let peer = message.peer, id = message.id
                    close()
                    Task { await model.react(to: peer, id: id, emoji: emoji, mine: true) }
                } label: {
                    // The six reactions, drawn as their text emoticons: this
                    // app does not draw colour emoji.
                    Text(TextEmoji.emoticon(forEmoji: emoji) ?? emoji)
                        .font(Cha7Type.body)
                        .frame(width: 36, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(message.reactMe == emoji ? "Remove \(emoji)" : "React \(emoji)")
            }
        }
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .fill(Cha7Palette.panel2))
    }

    /// One line of the menu. The panel goes away after the line is used,
    /// unless the line is one step of the two-step (the first tap of
    /// "delete for everyone" and its Cancel).
    private func item(_ title: String, _ icon: String?,
                      destructive: Bool = false,
                      closes: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button {
            action()
            if closes { close() }
        } label: {
            HStack(spacing: 8) {
                if let icon {
                    FaIcon(icon, size: 13.6)
                        .frame(width: 16)
                }
                Text(title)
                Spacer(minLength: 0)
            }
            .font(Cha7Type.small)
            .foregroundStyle(destructive ? Cha7Palette.danger : Cha7Palette.text)
            .padding(.horizontal, 8)
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Whether this message may be pinned here: not deleted, not view-once,
    /// and the chat is not frozen.
    private var canPin: Bool {
        !message.deleted && message.once == nil && !frozen
    }

    /// Whether this message may be answered alone, in the chat with the
    /// member who wrote it: in a group, on another member's message, and only
    /// when that member is a contact of mine (the web's `replyPrivately`).
    private var canReplyPrivately: Bool {
        MessageActions.canReplyPrivately(message: message,
                                         isGroup: model.groupInfo(of: message.peer) != nil,
                                         isContact: { model.isContact($0) })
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
    /// Theirs: the web's `--in`. The web draws no border on a bubble, so
    /// there is no hairline here either.
    static let theirs = BubblePalette(background: Cha7Palette.bubbleIn,
                                      stroke: .clear,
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
    /// Whether the card is drawn inside a bubble: outside one (the reply bar)
    /// it is the web's `.quote.static`.
    var inBubble: Bool = true

    @EnvironmentObject private var model: AppModel

    /// Tapping the quote scrolls the log to the message it quotes (the web's
    /// quote button); the model does the scrolling.
    var body: some View {
        Button {
            model.scroll(to: quote.id)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(author)
                    .font(Cha7Type.time.weight(.semibold))
                    .foregroundStyle(Cha7Palette.text)
                HStack(spacing: 4) {
                    if let icon = icon {
                        FaIcon(icon, size: 13.6)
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
                .fill(cardBackground))
            // The web's bar is on the LEFT, always (ChatView.svelte:4261) — a
            // reply quote reads the same on both sides of the chat.
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Cha7Palette.accent)
                    .frame(width: 3)
            }
            .padding(.leading, 3)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .help("Go to the quoted message")
    }

    /// The card's own colour: inside their bubble the web darkens it
    /// (rgba(0,0,0,.22)), inside mine it is the colour of their bubble
    /// (`.out .quote`), and on its own, outside a bubble, it is panel-2
    /// (`.quote.static`).
    private var cardBackground: Color {
        if !inBubble { return Cha7Palette.panel2 }
        return mine ? Cha7Palette.bubbleIn : Color.black.opacity(0.22)
    }

    /// The icon says what kind of thing was quoted; a quoted text needs none.
    private var icon: String? {
        switch quote.kind {
        case .image: return "image"
        case .audio: return "music"
        case .video: return "video"
        case .file: return "file"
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

    @EnvironmentObject private var model: AppModel

    private var caption: String { message.text }

    /// The mentions of this message: the caption of a photo mentions too
    /// (the web draws it with the same names).
    private var mentionNames: MessageMentions {
        MessageMentions.of(message, model: model, group: model.groupInfo(of: message.peer))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MediaView(message: message, palette: palette, folder: folder, load: load)
            if !caption.isEmpty {
                MessageBlocks(text: caption, link: palette.link,
                              textColor: palette.text, quiet: palette.quiet,
                              baseSize: 13,
                              mentions: mentionNames.names, mentionsMe: mentionNames.me,
                              revealed: revealed)
            }
        }
    }
}

/// The ticks of a message of mine: how far it got (`3.5).
///
/// One check for the server, two for their device taking it off the server, and
/// the SAME two in the accent colour once it has been read — `read` is a colour,
/// not a shape, so the two are told apart by brightness and by the pointer's
/// words. `failed` shows nothing here: its bubble says `Not sent · retry`
/// instead, which is `RetryButton`'s job.
struct BubbleTicks: View {
    let status: MessageStatus
    /// Whether the line is up. While it is down, a sending message says
    /// "Waiting for connection" instead of "Sending" (the web's label).
    var online: Bool = true
    /// Whether my own read receipts are on. With them off, a "read" is drawn
    /// as a "delivered": the tick must not say it was read.
    var readReceipts: Bool = true
    /// The words the pointer says, when they are more than the status alone:
    /// "Read by 3 of 4 · last 21:07" in a group, "Read 21:07" in a 1:1.
    var words: String?

    /// The status as it is drawn: a read is downgraded when my receipts are off.
    private var shown: MessageStatus {
        if status == .read && !readReceipts { return .delivered }
        return status
    }

    var body: some View {
        Group {
            switch shown {
            case .sending:
                FaIcon("clock", size: 13.6)
            case .sent:
                FaIcon("check", size: 13.6)
            case .delivered:
                checkmark
            case .read:
                checkmark
            case .failed, .received, .seen:
                EmptyView()
            }
        }
        .font(Cha7Type.small)
        .foregroundStyle(shown == .read ? Cha7Palette.accent : Cha7Palette.muted)
        .help(spoken)
        // The glyph's label is the word: Sending, Sent, Delivered or Read -
        // and "Waiting for connection" while the line is down.
        .accessibilityLabel(spoken)
    }

    /// Two checks, drawn as ONE glyph: a double checkmark is not in the
    /// system's set, and two separate ticks look like two ticks.
    private var checkmark: some View {
        DoubleCheckShape()
            .stroke(shown == .read ? Cha7Palette.accent : Cha7Palette.muted,
                    style: StrokeStyle(lineWidth: DoubleCheckShape.pen(for: 12),
                                       lineCap: .round, lineJoin: .round))
            .frame(width: 16, height: 12)
    }

    /// What the pointer says, which is the part the shape cannot carry. The words
    /// are the web's, and they are the accessible name as much as the tooltip.
    private var spoken: String { words ?? plain }

    /// The word of the status alone: Sending, Sent, Delivered or Read.
    private var plain: String {
        switch shown {
        case .sending: return online ? "Sending" : "Waiting for connection"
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
                                mine: true,
                                inBubble: false)
                    Button {
                        draft.clear()
                    } label: {
                        FaIcon("close", size: 16)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel the reply")
                }
            } else if let editing = draft.editing {
                HStack(spacing: 8) {
                    // The web's QuoteBox: the label above and the words under
                    // it, and the words may take two lines (it is the text
                    // being rewritten).
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Editing")
                            .font(Cha7Type.time.weight(.semibold))
                            .foregroundStyle(Cha7Palette.text)
                        Text(messagePreview(editing))
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: 320, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                        .fill(Cha7Palette.panel2))
                    // The web's bar is on the LEFT, always.
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Cha7Palette.accent)
                            .frame(width: 3)
                    }
                    .padding(.leading, 3)
                    Spacer(minLength: 8)
                    Button {
                        draft.clear()
                    } label: {
                        FaIcon("close", size: 16)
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
        // A quote that was waiting for this chat ("Reply privately") goes into
        // the draft now: the chat view clears the draft when it opens, and the
        // box has to answer the message that was quoted.
        .onAppear {
            Task { @MainActor in
                await Task.yield()
                PrivateReply.shared.place(in: model.openPeer)
            }
        }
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
        case .image: return "image"
        case .audio: return "music"
        case .voice: return "mic"
        case .video: return "video"
        case .file: return "file"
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
        return "eye-slash"
    }

    /// The words on a view-once bubble (`onceLabel`): what it was, until
    /// someone opened it, or until it was too late.
    ///
    /// Mine says "Opened" the moment THEY opened it — their receipt wrote the
    /// stamp — and theirs says it once it was opened HERE. The two are different
    /// facts and the row keeps them apart. In a group mine says how many of
    /// the members opened it: "Photo · view once · Opened 2/4".
    static func label(for message: Message, now: Double) -> String {
        guard let once = message.once else { return "" }
        let closed = "\(name(once.k)) · view once"
        if message.out {
            // In a group: how many of the members it went to opened it (the
            // web's `onceOpened`, once.ts:78). The words are the web's.
            if let mem = message.mem {
                let count = Once.openedCount(mem)
                return count.opened > 0
                    ? "\(closed) · Opened \(count.opened)/\(count.of)" : closed
            }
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

// MARK: - The mentions of a message

/// The names a message's mentions may stand under in its text, and whether
/// one of them is me.
///
/// The web's `mentionNames` (ChatView.svelte:197): the names under which the
/// people a message mentions may stand in its text, so that the "@Name" in it
/// can be drawn as a mention. A 1:1 has none: there are no members with a
/// name in it.
@MainActor
struct MessageMentions {
    /// The names to look for in the text.
    var names: [String]
    /// One of the mentions is me: it stands out more (the web's `mentionsMe`).
    var me: Bool

    /// Nothing: a 1:1, or a message that names nobody.
    static var none: MessageMentions { MessageMentions(names: [], me: false) }

    /// The mentions of a message: the names of the members it names, and
    /// whether I am one of them.
    static func of(_ message: Message, model: AppModel, group: GroupInfo?) -> MessageMentions {
        guard let group, let pubs = message.mentions, !pubs.isEmpty else { return .none }
        var names: [String] = []
        for pub in pubs {
            // The name the member shows in the group...
            let shown = model.memberName(pub, in: group)
            if !shown.isEmpty { names.append(shown) }
            // ...and the name they gave themselves: the mention is written
            // with the second one (the web pushes both, ChatView.svelte:199).
            let own = ownName(pub, of: model, in: group)
            if !own.isEmpty { names.append(own) }
        }
        return MessageMentions(names: names, me: pubs.contains(model.myPub))
    }

    /// The name a member gave themselves, if it is known (the web's `ownName`,
    /// groups.ts:146): the name of the contact, else the name the group holds.
    private static func ownName(_ pub: String, of model: AppModel, in group: GroupInfo) -> String {
        let contact = model.chats.first { $0.pub == pub } ?? model.requests.first { $0.pub == pub }
        if let name = contact?.name, !name.isEmpty { return name }
        return group.name(of: pub) ?? ""
    }
}

