// Block rendering for message text: the port of the web client's
// `FormattedText.svelte` (the `blk`/`inl` snippets).
//
// The parser (`Cha7Core.shownBlocks`) hands the tree of blocks to draw —
// paragraphs and headings holding spans, code blocks, rules, quotes, lists and
// tables. What this draws is what the browser draws there: same characters,
// same styles, same spoiler rules. Anything the parser does not model is left
// as it is: a long line keeps its markers, and a long text is drawn as links
// only.
//
// `shownBlocks` is the web's `shownBlocks`: the text is formatted and then
// tidied (the spaces at the end of a line and the empty lines nobody meant
// are left out). It is only what is drawn: the message, the copies, the
// quotes and the search keep the text as typed.

import SwiftUI
import Cha7Core

/// A message drawn as the web client draws it: blocks of spans, headings, code
/// blocks, rules, quotes, lists and tables.
///
/// Spoilers `||…||` start hidden; one tap on one of them reveals every spoiler
/// in the bubble (the `revealed` state is the whole message's).
struct MessageBlocks: View {
    let text: String
    let link: Color
    let textColor: Color
    let quiet: Color
    /// Point size of the base font. 17 for a message, 13 for a caption.
    /// The body's size: the theme's 16, the web's 1rem.
    var baseSize: CGFloat = 16
    /// Whether the message is one of mine (aligned right).
    var out: Bool = false
    /// The message is one emoji: it is drawn large, without a bubble (the
    /// web's `big`).
    var big: Bool = false
    /// The names under which the members this message mentions may stand in
    /// its text (the web's `mentions`, FormattedText.svelte:31). Empty in a
    /// 1:1: there are no mentions there.
    var mentions: [String] = []
    /// One of the mentions is me: it stands out more (the web's `mentionsMe`).
    var mentionsMe: Bool = false
    /// The colour of a mention (the web's `.mention`: its green).
    ///
    /// The web's green is the app's accent: the same colour, the same
    /// meaning ("this one is for you"), so the mention is drawn with
    /// `Cha7Palette.accent` and not with a colour of its own.
    var mentionColor: Color = Cha7Palette.accent
    /// The colour behind the mention that names me (the web's `.mention.me`:
    /// its `--panel-2`, which is the app's `Cha7Palette.panel2`).
    var mentionMeColor: Color = Cha7Palette.panel2
    /// Shared for the whole bubble: one tap reveals every spoiler in it.
    var revealed: Binding<Bool> = .constant(false)
    /// What a tap on a task box does, with the number of the box (from 0, in
    /// reading order). Nil when the boxes can not be ticked here (the web's
    /// `onTask`).
    var onTask: ((Int) -> Void)? = nil

    private var align: TextAlignment { out ? .trailing : .leading }

    var body: some View {
        let blocks = shownBlocks(text)
        BlockFlow(revealed: revealed, blocks: blocks,
                  link: link, textColor: textColor, quiet: quiet,
                  baseSize: baseSize, align: align, big: big,
                  mentions: mentions, mentionsMe: mentionsMe,
                  mentionColor: mentionColor, mentionMeColor: mentionMeColor,
                  numbers: blockBoxNumbers(blocks), onTask: onTask)
            .textSelection(.enabled)
    }
}

/// The number of each task box of a tree, in reading order: the key of the
/// box is the path that leads to it (the block's place in the tree and the
/// item's place in the list). The web's `boxesOf` walk, kept in the same
/// order: a box of a list item comes before the boxes inside that item.
func blockBoxNumbers(_ blocks: [Block]) -> [String: Int] {
    var out: [String: Int] = [:]
    var n = 0
    func walk(_ list: [Block], _ prefix: String) {
        for (i, b) in list.enumerated() {
            let key = prefix + "/" + String(i)
            switch b {
            case .quote(let inner):
                walk(inner, key)
            case .list(_, let items):
                for (j, item) in items.enumerated() {
                    let ikey = key + "/" + String(j)
                    if item.box != nil {
                        out[ikey] = n
                        n += 1
                    }
                    walk(item.blocks, ikey)
                }
            default:
                break
            }
        }
    }
    walk(blocks, "")
    return out
}

/// One block tree, drawn recursively (quotes and list items nest).
private struct BlockFlow: View {
    @Binding var revealed: Bool
    let blocks: [Block]
    let link: Color
    let textColor: Color
    let quiet: Color
    let baseSize: CGFloat
    let align: TextAlignment
    /// The message is one emoji: drawn large (the web's `.emo`).
    var big: Bool = false
    /// The names the members this message mentions may stand under (the web's
    /// `mentions`).
    var mentions: [String] = []
    /// One of the mentions is me: it stands out more (the web's `mentionsMe`).
    var mentionsMe: Bool = false
    /// The colour of a mention (the web's `.mention`).
    var mentionColor: Color = Cha7Palette.accent
    /// The colour behind the mention that names me (the web's `.mention.me`).
    var mentionMeColor: Color = Cha7Palette.panel2
    /// The number of each task box of the tree, by the path that leads to it.
    var numbers: [String: Int] = [:]
    /// What a tap on a task box does, with the number of the box.
    var onTask: ((Int) -> Void)? = nil
    /// Where this tree sits in the message's tree: the path of the block that
    /// holds it (empty for the message itself).
    var prefix: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                blockView(block, key: prefix + "/" + String(i))
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: Block, key: String) -> some View {
        switch block {
        case .p(let spans):
            // A message of one emoji is drawn 2.2 times the text, with the
            // web's line height for it (1.15): bigger reads as a sticker.
            textView(spans, size: big ? baseSize * 2.2 : baseSize,
                     weight: .regular, lineHeight: big ? 1.15 : 1.45)
        case .h(let level, let spans):
            textView(spans, size: headingSize(level), weight: .bold, lineHeight: 1.25)
        case .pre(let text, let lang):
            codeBlockView(text, lang: lang)
        case .hr:
            Rectangle()
                .fill(textColor.opacity(0.25))
                .frame(height: 1)
        case .quote(let blocks):
            quoteView(blocks, key)
        case .list(let ordered, let items):
            listView(ordered, items, key)
        case .table(let aligns, let head, let rows):
            tableView(aligns, head, rows)
        }
    }

    // ---- the spans of one block ----

    /// The web's `.fh.h1` / `.fh.h2` / the rest: 1.25 em, 1.12 em, 1 em.
    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return baseSize * 1.25
        case 2: return baseSize * 1.12
        default: return baseSize
        }
    }

    private func spansToAttributedString(_ spans: [Span], size: CGFloat,
                                         weight: Font.Weight) -> AttributedString {
        var out = AttributedString()
        for span in spans {
            let hidden = span.sp != nil && !revealed
            // A link whose text is its own address is drawn as the site's
            // label when the site is a known one (`YouTube · video`), else
            // short (no https://, no www.) and, when long, cut in the middle
            // (the web's `shownLink`). Only what is drawn: the message, the
            // copies, the quotes and the search keep the whole address, and
            // the link opens it.
            let shown: String
            if let href = span.href, !hidden,
               span.text == href || "https://" + span.text == href {
                shown = TextLinks.shownLink(span.text, href: href)
            } else {
                shown = span.text
            }
            // A mention is only drawn in plain words: a link, a code, a bold,
            // an italic, a struck or a spoiler piece is not split (the web's
            // `inl` snippet, FormattedText.svelte:103).
            let plain = span.href == nil && !span.code && !span.b && !span.i
                && !span.s && span.sp == nil
            let parts = (plain && !mentions.isEmpty)
                ? GroupFlow.mentionParts(shown, names: mentions)
                : [MentionPart(text: shown)]
            for part in parts {
                let text = hidden ? SPOILER_MASK : part.text
                var piece = AttributedString(text)
                if let href = span.href, let url = URL(string: href) {
                    // The link attribute is what makes a tap open it; the colour
                    // and the rule are what make it look like one.
                    piece.link = url
                    piece.foregroundColor = link
                    // The web draws no underline on a link (text-decoration: none).
                }
                if span.code {
                    // The web's `.fc`: monospace, 0.88 em, on a pale chip.
                    piece.font = .custom(Cha7Font.family, size: size * 0.88).monospaced()
                    piece.backgroundColor = Color.white.opacity(0.08)
                } else {
                    var font = Font.custom(Cha7Font.family, size: size)
                    if weight == .bold { font = font.bold() }
                    if span.b { font = font.bold() }
                    if span.i { font = font.italic() }
                    piece.font = font
                    if span.s { piece.strikethroughStyle = .single }
                }
                if hidden {
                    // A grey block until tapped (the spoiler's own style is not shown):
                    // the web's `.spoiler` is the muted colour on the muted colour.
                    piece.backgroundColor = quiet
                    piece.foregroundColor = quiet
                    if span.code == false {
                        piece.font = .custom(Cha7Font.family, size: size)
                    }
                } else if span.sp != nil {
                    // Tapped open: still marked as what was hidden (the web's `.shown`).
                    piece.backgroundColor = Color.white.opacity(0.1)
                }
                if part.isMention {
                    // The web's `.mention`: its green, a step heavier
                    // (font-weight: 600). The green is the app's accent: the
                    // same colour the web calls `--green`, so a mention reads
                    // the same in both clients.
                    piece.foregroundColor = mentionColor
                    piece.font = .custom(Cha7Font.family, size: size).weight(.semibold)
                    if mentionsMe {
                        // The web's `.mention.me`: the one that names me stands
                        // on the panel-2, so it is seen among the others.
                        piece.backgroundColor = mentionMeColor
                    }
                }
                if piece.foregroundColor == nil { piece.foregroundColor = textColor }
                out += piece
            }
            // A `[text](address)` link shows the host the address really has,
            // small and muted after the text (the web's `.host`): a link that
            // says one thing and points to another must not look like the
            // site it names.
            if let host = span.host, span.href != nil, !hidden {
                var piece2 = AttributedString(" (\(host))")
                piece2.font = .custom(Cha7Font.family, size: size * 0.8)
                piece2.foregroundColor = quiet
                out += piece2
            }
        }
        return out
    }

    @ViewBuilder
    private func textView(_ spans: [Span], size: CGFloat, weight: Font.Weight,
                          lineHeight: CGFloat = 1.45) -> some View {
        let hidden = spans.contains { $0.sp != nil && !revealed }
        let attr = spansToAttributedString(spans, size: size, weight: weight)
        Text(attr)
            .font(.custom(Cha7Font.family, size: size).weight(weight))
            .foregroundStyle(textColor)
            // The web's line height (1.45 for the body, 1.25 for a heading).
            .lineSpacing(size * (lineHeight - 1))
            .multilineTextAlignment(align)
            .onTapGesture { if hidden { revealed = true } }
    }

    // ---- code blocks ----

    private func codeBlockView(_ text: String, lang: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !lang.isEmpty {
                Text(lang)
                    .font(.custom(Cha7Font.family, size: baseSize * 0.82).monospaced())
                    .foregroundStyle(quiet)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .accessibilityLabel("")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.custom(Cha7Font.family, size: baseSize * 0.88).monospaced())
                    .foregroundStyle(textColor)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }
        // The web's `.fcode`: monospace, 0.88 em, on a pale chip, 4 px round.
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
    }

    // ---- quotes ----

    private func quoteView(_ blocks: [Block], _ key: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            // The web's `.fq`: a flat bar on the left, and the text 9 px in.
            Rectangle()
                .fill(textColor.opacity(0.35))
                .frame(width: 3)
                .frame(maxHeight: .infinity)
            BlockFlow(revealed: $revealed, blocks: blocks,
                      link: link, textColor: textColor, quiet: quiet,
                      baseSize: baseSize, align: align,
                      mentions: mentions, mentionsMe: mentionsMe,
                      mentionColor: mentionColor, mentionMeColor: mentionMeColor,
                      numbers: numbers, onTask: onTask, prefix: key)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 9)
        }
    }

    // ---- lists ----

    private func listView(_ ordered: Bool, _ items: [Item], _ key: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.offset) { j, item in
                listItemView(ordered, item, key + "/" + String(j))
            }
        }
    }

    private func listItemView(_ ordered: Bool, _ item: Item, _ key: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            listMarker(ordered, item, key)
            BlockFlow(revealed: $revealed, blocks: item.blocks,
                      link: link, textColor: textColor, quiet: quiet,
                      baseSize: baseSize, align: align,
                      mentions: mentions, mentionsMe: mentionsMe,
                      mentionColor: mentionColor, mentionMeColor: mentionMeColor,
                      numbers: numbers, onTask: onTask, prefix: key)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The marker hangs left of the text, so a long item wraps under its own text.
    private func listMarker(_ ordered: Bool, _ item: Item, _ key: String) -> some View {
        let base = Font.custom(Cha7Font.family, size: baseSize)
        return Group {
            if ordered, let num = item.num {
                Text("\(num).")
                    .font(base)
                    .foregroundStyle(quiet)
            }
            if let box = item.box {
                // A box that can be ticked is a button (the web's `.box.tap`):
                // one tap on it switches it, and the message is rewritten.
                let number = numbers[key]
                let label = box == .done ? "Done. Tap to untick" : "To do. Tap to tick"
                if let number, let onTask {
                    Button {
                        onTask(number)
                    } label: {
                        Text(box == .done ? BOX_DONE : BOX_OPEN)
                            .font(base)
                            .foregroundStyle(box == .done ? Cha7Palette.accent : quiet)
                    }
                    .buttonStyle(.plain)
                    .help(label)
                    .accessibilityLabel(label)
                } else {
                    Text(box == .done ? BOX_DONE : BOX_OPEN)
                        .font(base)
                        .foregroundStyle(box == .done ? Cha7Palette.accent : quiet)
                }
            }
            if !ordered && item.box == nil {
                Text("•")
                    .font(base)
                    .foregroundStyle(quiet)
            }
        }
        .fixedSize()
    }

    // ---- tables ----

    private func tableView(_ aligns: [Align], _ head: [[Span]], _ rows: [[[Span]]]) -> some View {
        let allText = ([head] + rows).map { row in
            row.map { $0.map(\.text).joined() }
        }
        let cols = max(head.count, rows.map(\.count).max() ?? 0)
        var maxChars = [Int](repeating: 1, count: cols)
        for row in allText {
            for (k, cell) in row.enumerated() where k < cols {
                maxChars[k] = max(maxChars[k], cell.count)
            }
        }
        let charWidth = (baseSize - 2) * 0.6
        let colWidths = maxChars.map { CGFloat($0) * charWidth + 12 }

        return ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                tableRowView(head, sizes: colWidths, aligns: aligns, head: true)
                Rectangle()
                    .fill(textColor.opacity(0.2))
                    .frame(height: 1)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    tableRowView(row, sizes: colWidths, aligns: aligns, head: false)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius).fill(quiet.opacity(0.16)))
        }
    }

    private func tableRowView(_ row: [[Span]], sizes: [CGFloat], aligns: [Align], head: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.offset) { k, spans in
                let width = k < sizes.count ? sizes[k] : 40
                let cell = aligns.indices.contains(k) ? aligns[k] : .none
                cellView(spans, width: width, align: cell, head: head)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func cellView(_ spans: [Span], width: CGFloat, align: Align, head: Bool) -> some View {
        let hidden = spans.contains { $0.sp != nil && !revealed }
        let alignment: TextAlignment = align == .center ? .center : (align == .right ? .trailing : .leading)
        let attr = spansToAttributedString(spans, size: baseSize - 2,
                                           weight: head ? .bold : .regular)
        Text(attr)
            .font(.custom(Cha7Font.family, size: baseSize - 2).monospaced().weight(head ? .bold : .regular))
            .frame(width: width, alignment: alignment == .leading ? .leading : alignment == .trailing ? .trailing : .center)
            .multilineTextAlignment(alignment)
            .onTapGesture { if hidden { revealed = true } }
    }
}
