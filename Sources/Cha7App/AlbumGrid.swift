// An album: photos picked together, drawn as one grid — two columns, the
// theme's gap apart, a max of 264 px wide on the conversation column, the first
// tile full width when the count is odd. One options menu on the inside edge
// (the actions of the lead photo), the caption under the grid once, and one
// footer with that photo's time and one status for the whole album.
//
// The grouping is a copy of the web client's `logRows` in
// web/src/lib/group.ts, kept pure (the caller supplies the album id — it is
// not part of the row). The photos are the same tiles the bubble draws:
// MediaView, the same rendering, not a second photo renderer. What the web
// also does — a per-tile menu and per-tile reactions — this port does not
// do yet: an album is ONE unit here, like the singleton bubble.

import SwiftUI
import Cha7Core

/// At most this many photos in one grid (the web: ALBUM_MAX).
let ALBUM_MAX = 10

/// A row of the log: where it starts in the message list (`i`) and how many
/// messages it holds (`n`: 1 — a message by its own; 2 or more — an album).
struct AlbumRow: Equatable {
    let i: Int
    let n: Int
}

/// The grouping, `logRows` in web/src/lib/group.ts, verbatim.
///
/// `sys` in the web is a row that is not a bubble at all (a line about the
/// group); here a row with no `kind` is the same thing, and there is no `from`
/// to check — a 1:1 message carries no group sender. The album id does NOT
/// live on the row: the caller supplies it (the in-memory map for a sent row,
/// the stored payload for a received one), so the function stays pure.
func albumRuns(_ messages: [Message],
               albumId: (Message) -> String?,
               breakAt: String? = nil) -> [AlbumRow] {
    func albumPhoto(_ message: Message?) -> Bool {
        guard let message else { return false }
        return albumId(message) != nil && !message.deleted && message.kind != nil
            && message.once == nil && message.media?.kind == .image
    }
    func sameAlbum(_ a: Message?, _ b: Message?) -> Bool {
        guard let a, let b, albumPhoto(a), albumPhoto(b) else { return false }
        if albumId(a) != albumId(b) || a.out != b.out { return false }
        let calendar = Calendar.current
        return calendar.isDate(calendar.startOfDay(for: Date(timeIntervalSince1970: a.ts / 1000)),
                               inSameDayAs: Date(timeIntervalSince1970: b.ts / 1000))
    }
    var rows: [AlbumRow] = []
    var i = 0
    while i < messages.count {
        var n = 1
        while n < ALBUM_MAX, i + n < messages.count, messages[i + n].id != breakAt,
              sameAlbum(messages[i + n - 1], messages[i + n]) {
            n += 1
        }
        rows.append(AlbumRow(i: i, n: n))
        i += n
    }
    return rows
}

// MARK: - The grid

/// An album: the photos of one pick, drawn as the web draws them.
struct AlbumGrid: View {
    /// The whole run, first first. The lead (the first photo) carries the
    /// caption and the reactions in this port, the way the web's first tile
    /// does — the grid never shows two captions.
    let messages: [Message]
    let mineName: String
    let mediaFolder: URL?
    /// The width of the log: the web caps a row at 85% of it.
    var logWidth: CGFloat = 0
    /// Where the album sits in a run of messages from one side.
    var run: BubbleRun = .alone
    /// Whether the album is the LAST of its run: the time line is drawn only
    /// there, unless a status has to be visible at all times.
    var isLastOfRun: Bool = true

    @EnvironmentObject private var model: AppModel

    @State private var revealedSpoilers = false
    @State private var hovering = false
    @State private var confirmingDelete = false

    /// The web's `width: min(264px, 62vw)` — a Mac window has no viewport
    /// width to measure, so the fixed 264 is the same rule read once.
    static let gridWidth: CGFloat = 264
    /// The web's `gap: 3px` (ChatView.svelte:4521).
    static let gridSpacing: CGFloat = 3
    /// The web's `.tile { border-radius: 4px }`.
    static let tileRadius: CGFloat = 4

    private var lead: Message { messages[0] }
    private var tail: Message { messages[messages.count - 1] }
    private var palette: BubblePalette { lead.out ? .mine : .theirs }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            // The options are on the INSIDE edge, beside the bubble — the same
            // shape a message bubble has, mirrored by the side.
            if lead.out {
                Spacer(minLength: Cha7Metrics.tapTarget)
                options
                column
            } else {
                column
                options
                Spacer(minLength: Cha7Metrics.tapTarget)
            }
        }
        // A bubble on a wide window is still a bubble, and so is an album: the
        // web's `max-width: min(85%, 620px)`.
        .frame(maxWidth: bubbleMaxWidth, alignment: lead.out ? .trailing : .leading)
        .frame(maxWidth: .infinity)
        // The pointer is on the row: the options appear (the web's rule).
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .confirmationDialog(Text("Delete the lead photo of this album for everyone? Their app hides it. "
                                 + "The other photos are not deleted."),
                            isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Yes, delete for everyone", role: .destructive) {
                let peer = lead.peer, id = lead.id
                Task { await model.delete(to: peer, id: id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The widest the album may be: the web's `min(85%, 620px)`.
    private var bubbleMaxWidth: CGFloat {
        guard logWidth > 0 else { return 620 }
        return min(logWidth * 0.85, 620)
    }

    private var column: some View {
        VStack(alignment: lead.out ? .trailing : .leading, spacing: 2) {
            bubble
            reactionPill
            // Under the grid there is only what needs a line of its own (the
            // web's `.under`): the album that did not go.
            underNotes
        }
    }

    /// Whether the time and the ticks are drawn inside the bubble: on the
    /// last row of a run, or when a status has to be visible at all times.
    private var showsMeta: Bool {
        if isLastOfRun { return true }
        guard lead.out else { return false }
        return albumStatus == .sending || albumStatus == .failed
    }

    private var bubble: some View {
        // The background lives in its own layer, behind the words: the
        // double-tap that starts a reply lands on it, so a double-click on
        // a word stays a word selection.
        ZStack(alignment: .topLeading) {
            let corners = run.corners(mine: lead.out)
            // An album without a caption stands on its own: no bubble around
            // it (the web's `bareAlbum`). The shape is still there, so the
            // double click on the space around the grid keeps working.
            UnevenRoundedRectangle(topLeadingRadius: corners.topLeading,
                                   bottomLeadingRadius: corners.bottomLeading,
                                   bottomTrailingRadius: corners.bottomTrailing,
                                   topTrailingRadius: corners.topTrailing,
                                   style: .continuous)
                .fill(bareAlbum ? .clear : palette.background)
                .contentShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                .onTapGesture(count: 2) { doubleTapReply() }
            VStack(alignment: .leading, spacing: 4) {
                if let quote = lead.reply {
                    BubbleQuote(quote: quote, author: model.quoteAuthor(quote),
                                once: model.showsOnce(quote), mine: lead.out)
                }
                if lead.fwd {
                    Label {
                        Text("Forwarded")
                    } icon: {
                        FaIcon("forward", size: 12.8)
                    }
                        .font(Cha7Type.note)
                        .italic()
                        .foregroundStyle(palette.quiet)
                }
                if let sender = lead.sender, sender != lead.peer, !lead.out {
                    Text(sender == model.myPub ? mineName : sender)
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(palette.quiet)
                }
                grid
                caption
                // The time of the last photo, the lead's "edited" and the one
                // status for the whole album, inside the bubble (the web's
                // `meta`).
                if showsMeta {
                    metaRow
                }
            }
            .padding(.horizontal, Cha7Metrics.bubblePaddingH)
            .padding(.vertical, Cha7Metrics.bubblePaddingV)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Double-click on the background starts a reply (the web's desktop rule):
    /// not in a blocked chat and not in a deleted lead photo.
    private func doubleTapReply() {
        guard !lead.deleted, !chatBlocked else { return }
        model.beginReply(lead)
    }

    /// Whether the chat is dead: mirrors the composer's `words.blocked`.
    private var chatBlocked: Bool {
        let contact = model.chats.first { $0.pub == lead.peer }
            ?? model.requests.first { $0.pub == lead.peer }
        return contact?.status == .blocked
    }

    // ---------- the grid ----------

    /// Two columns, 3 px apart, 264 px max; an odd count makes the FIRST tile
    /// full width. The tiles are the same MediaView a bubble photo draws —
    /// here as 130 px-wide cells, not a second renderer.
    @ViewBuilder
    private var grid: some View {
        let odd = messages.count % 2 == 1
        let cell = (Self.gridWidth - Self.gridSpacing) / 2
        VStack(alignment: .leading, spacing: Self.gridSpacing) {
            // The odd one out stands first, as wide as both columns.
            if odd {
                tile(lead, width: Self.gridWidth)
            }
            ForEach(Array(pairRows(odd: odd).enumerated()), id: \.offset) { _, rows in
                HStack(spacing: Self.gridSpacing) {
                    tile(rows[0], width: cell)
                    if rows.count > 1 {
                        tile(rows[1], width: cell)
                    }
                }
            }
        }
        .frame(maxWidth: Self.gridWidth, alignment: .leading)
    }

    /// The pairs of photos below the optional full-width first tile.
    private func pairRows(odd: Bool) -> [[Message]] {
        let rest = Array(messages.dropFirst(odd ? 1 : 0))
        var pairs: [[Message]] = []
        var i = 0
        while i < rest.count {
            pairs.append(Array(rest[i...min(i + 1, rest.count - 1)]))
            i += 2
        }
        return pairs
    }

    private func tile(_ row: Message, width: CGFloat) -> some View {
        MediaView(message: row, palette: palette, folder: mediaFolder,
                  cornerRadius: Self.tileRadius, tile: true,
                  load: { Task { await model.fetchMedia(row) } })
            // A square of the web's grid (`.img.tile`: `aspect-ratio: 1 / 1`).
            .frame(width: width, height: width)
    }

    /// The caption: the lead's text, once, under the grid — the same rules the
    /// bubble's own caption follow.
    @ViewBuilder
    private var caption: some View {
        if !lead.text.isEmpty {
            MessageBlocks(text: lead.text, link: palette.link,
                          textColor: palette.text, quiet: palette.quiet,
                          baseSize: 13, revealed: $revealedSpoilers)
        }
    }

    /// The pill under the grid: the lead photo's reactions, the one pill this
    /// port shows for an album (the web shows each tile its own reactions).
    @ViewBuilder
    private var reactionPill: some View {
        let pills = reactionSummary
        if !pills.isEmpty {
            Button {
                guard let mine = lead.reactMe else { return }
                let peer = lead.peer, id = lead.id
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
                // The pill is at the bubble's LEFT corner, for mine and for
                // theirs alike (the web's `align-self`).
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(lead.reactMe == nil)
            .help(lead.reactMe == nil ? "Their reaction" : "Remove your reaction")
        }
    }

    /// Inside the bubble, at its trailing edge: the time of the LAST photo,
    /// the lead's "edited" and the one status for the whole album (the web's
    /// `meta`).
    @ViewBuilder
    private var metaRow: some View {
        HStack(spacing: 6) {
            if !lead.deleted, let edited = lead.edited {
                FaIcon("edit", size: 11.2)
                    .foregroundStyle(Cha7Palette.muted)
                    .help(lead.imported != nil ? "edited" : "edited " + clock(edited))
                    .accessibilityLabel(lead.imported != nil ? "edited" : "edited " + clock(edited))
            }
            Text(clock(tail.ts))
                .font(Cha7Type.digits(11.2))
            if lead.out, !lead.deleted {
                let shown = albumStatus
                if shown == .failed {
                    Text("!")
                        .font(Cha7Type.digits(11.2).weight(.bold))
                        .foregroundStyle(Cha7Palette.danger)
                        .help("Not sent")
                        .accessibilityLabel("Not sent")
                } else {
                    // The ticks know two things the model holds: whether the
                    // line is up, and whether my read receipts are on.
                    BubbleTicks(status: shown,
                                online: model.online,
                                readReceipts: model.readReceipts)
                }
            }
        }
        .foregroundStyle(Cha7Palette.muted)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Under the grid: only what needs a line of its own (the web's
    /// `.under`): the album that did not go.
    @ViewBuilder
    private var underNotes: some View {
        if lead.out, !lead.deleted, albumStatus == .failed {
            Button {
                Task {
                    for row in messages where row.status == .failed {
                        await model.retry(message: row)
                    }
                }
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
            .accessibilityLabel("Not sent. Retry sending the photos of this album.")
        }
    }

    /// An album without a caption stands on its own, with no bubble around it
    /// (the web's `bareAlbum`).
    private var bareAlbum: Bool {
        lead.text.isEmpty && lead.reply == nil
    }

    /// The one status for the album: the furthest-behind of its photos —
    /// failed, then sending, then the least far tick (the web's `albumStatus`).
    private var albumStatus: MessageStatus {
        let order: [MessageStatus] = [.failed, .sending, .sent, .delivered, .read]
        var worst = order.last!
        for status in messages.map(\.status) {
            if let idx = order.firstIndex(of: status), idx < order.firstIndex(of: worst)! {
                worst = status
            }
        }
        return worst
    }

    // ---------- the options ----------

    /// The `…`, on the bubble's inside edge, centred on it — the lead photo's
    /// actions, the same menu the bubble draws.
    private var options: some View {
        Menu {
            actions
        } label: {
            FaIcon("more", size: 16)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // The web shows them when the pointer is on the row: a permanent
        // column of dots is noise.
        .opacity(hovering ? 1 : 0)
        .help("Album options")
        .accessibilityLabel("Album options")
    }

    /// Everything a message can be asked to do, in the web's order, for the
    /// lead photo — the album is one unit here, so the actions speak of the
    /// lead row, like the singletons.
    @ViewBuilder
    private var actions: some View {
        let message = lead
        if !message.deleted {
            Menu {
                ForEach(Array(Cha7Core.reactions.enumerated()), id: \.offset) { _, emoji in
                    Button {
                        let peer = message.peer, id = message.id
                        Task { await model.react(to: peer, id: id, emoji: emoji, mine: true) }
                    } label: {
                        // Old school: the reaction is drawn as its text
                        // emoticon (the only difference from the web). By the
                        // cable it is still the emoji.
                        let shown = TextEmoji.emoticon(forEmoji: emoji) ?? emoji
                        if message.reactMe == emoji {
                            Label {
                                Text(shown)
                            } icon: {
                                FaIcon("check", size: 13.6)
                            }
                        } else {
                            Text(shown)
                        }
                    }
                }
            } label: {
                Label {
                    Text("React")
                } icon: {
                    FaIcon("hand.thumbsup", size: 13.6)
                }
            }
            if model.canEdit(message) {
                Button {
                    model.beginEdit(message)
                } label: {
                    Label {
                        Text("Edit")
                    } icon: {
                        FaIcon("edit", size: 13.6)
                    }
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
            if !message.text.isEmpty && message.once == nil {
                Button {
                    model.copyText(of: message)
                } label: {
                    Label {
                        Text("Copy text")
                    } icon: {
                        FaIcon("copy", size: 13.6)
                    }
                }
            }
            if message.once == nil, message.media != nil || !message.text.isEmpty {
                forwardMenu
            }
        }
        if model.canDeleteForAll(message) {
            Divider()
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

    /// Forward: this device's other chats, the same filter the bubble uses.
    private var forwardMenu: some View {
        Menu {
            ForEach(forwardTargets) { chat in
                Button(chat.displayName + (chat.status == .request ? " (request)" : "")) {
                    let peer = chat.pub
                    let copy = lead
                    Task { await model.forward(copy, to: peer) }
                }
            }
        } label: {
            Label {
                Text("Forward to…")
            } icon: {
                FaIcon("forward", size: 13.6)
            }
        }
        .disabled(forwardTargets.isEmpty)
    }

    private var forwardTargets: [Contact] {
        let others = (model.chats + model.requests).filter { $0.pub != lead.peer }
        return others.filter { $0.status != .request } + others.filter { $0.status == .request }
    }

    /// Each emoji once, with how many chose it — the web's `reactSummary`, over
    /// the two fields this port writes.
    private var reactionSummary: [(emoji: String, count: Int)] {
        var out: [(emoji: String, count: Int)] = []
        for emoji in [lead.reactThem, lead.reactMe] {
            guard let emoji else { continue }
            if let n = out.firstIndex(where: { $0.emoji == emoji }) { out[n].count += 1 }
            else { out.append((emoji, 1)) }
        }
        return out
    }

    /// Half past ten, the way the web's `time` does it: 24 hours, no date.
    private func clock(_ ms: Double) -> String {
        Cha7Time.time(ms)
    }
}
