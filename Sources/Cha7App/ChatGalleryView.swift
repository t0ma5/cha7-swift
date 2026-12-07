// The gallery of one chat: "Shared in this chat".
//
// The web client has this screen (web/src/components/MediaGallery.svelte) and
// it is the reference: four tabs over the photos, the audio, the files and the
// links of ONE chat, each with its count, the rows grouped by month, and a
// "Show in chat" button on every row that brings the chat back to the message
// that row holds.
//
// The rows come from the WHOLE stored history of the chat (the model reads it
// in AppModel+Gallery.swift), not only from the page the chat window happens
// to hold: a gallery that shows only what is on screen is not a gallery.
//
// The photos are drawn by the same MediaView the chat draws its photos with,
// and a file is the same row the chat shows; only the links are drawn here.

import SwiftUI
import AppKit
import Cha7Core

/// The tabs of the gallery (the web has five: a Videos tab of its own).
enum GalleryTab: String, CaseIterable, Identifiable {
    case photos, audio, files, links

    var id: String { rawValue }

    /// The tab name, as the web writes it.
    var label: String {
        switch self {
        case .photos: return "Photos"
        case .audio: return "Audio"
        case .files: return "Files"
        case .links: return "Links"
        }
    }

    /// The tab icon (the web has one for each of its tabs).
    var icon: String {
        switch self {
        case .photos: return "photo"
        case .audio: return "music.note"
        case .files: return "doc"
        case .links: return "link"
        }
    }
}

/// The rows of one tab, grouped by month (the web groups them too).
struct GalleryMonth<Item>: Identifiable {
    /// The month, as the web writes it ("December 2025").
    var label: String
    /// The rows of that month.
    var items: [Item]
    /// The months are one after another, so the label tells them apart.
    var id: String { label }
}

/// The gallery of one chat.
struct ChatGalleryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The chat whose gallery this is.
    let peer: String
    /// What the reader asked for: the message to show in the chat. When it is
    /// nil the gallery closes itself after the jump (the web does the same).
    var onShow: ((String) -> Void)? = nil

    /// The tab that is open.
    @State private var tab: GalleryTab = .photos
    /// What the chat holds.
    @State private var content: GalleryContent?

    var body: some View {
        VStack(spacing: 10) {
            header
            tabBar
            list
        }
        .padding(10)
        .frame(minWidth: 560, minHeight: 420)
        .background(Cha7Palette.bg)
        .task { content = await model.galleryContent(peer: peer) }
        // ESC closes the gallery, as it does in the web.
        .onExitCommand { dismiss() }
    }

    // MARK: - The header

    /// The header: the way back, and the name of the screen.
    private var header: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
            }
            .buttonStyle(.plain)
            .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            .help("Close")
            .accessibilityLabel("Close")
            Text("Shared in this chat")
                .font(Cha7Type.body.weight(.bold))
                .tracking(-0.16)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 0)
        }
    }

    // MARK: - The tabs

    /// The four tabs with their counts (the web has a segmented bar of them).
    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(GalleryTab.allCases) { t in
                Button { tab = t } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.icon)
                            .font(Cha7Type.small)
                        Text(t.label)
                            .font(Cha7Type.smallMedium)
                        Text(String(count(of: t)))
                            .font(Cha7Type.count)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                    .foregroundStyle(tab == t ? Cha7Palette.text : Cha7Palette.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                                .fill(tab == t ? Cha7Palette.panel2 : Color.clear))
                }
                .buttonStyle(.plain)
                .help(t.label)
            }
        }
        .padding(4)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                    .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// How many rows a tab holds (the count on the tab).
    private func count(of t: GalleryTab) -> Int {
        guard let content else { return 0 }
        switch t {
        case .photos: return content.photos.count
        case .audio: return content.audio.count
        case .files: return content.files.count
        case .links: return content.links.count
        }
    }

    // MARK: - The rows

    /// The rows of the tab that is open, grouped by month.
    private var list: some View {
        ScrollView {
            if content == nil {
                Text("Loading…")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 56)
            } else {
                switch tab {
                case .photos: photoList
                case .audio: audioList
                case .files: fileList
                case .links: linkList
                }
            }
        }
    }

    /// The photos: square tiles, as the web shows them.
    @ViewBuilder
    private var photoList: some View {
        let months = galleryMonths(content?.photos ?? [], ts: { $0.message.ts })
        if months.isEmpty {
            empty("No photos in this chat yet.", icon: "photo")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(months) { month in
                    VStack(alignment: .leading, spacing: 8) {
                        monthHeader(month.label)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 190), spacing: 6)],
                                  spacing: 6) {
                            ForEach(month.items) { item in
                                photoTile(item)
                            }
                        }
                    }
                }
            }
        }
    }

    /// One photo: the picture, the date and the size, and the way back.
    private func photoTile(_ item: GalleryMedia) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MediaView(message: item.message,
                      palette: item.message.out ? .mine : .theirs,
                      folder: model.mediaFolder,
                      cornerRadius: Cha7Metrics.radius,
                      tile: true,
                      load: { Task { await fetch(item.message) } })
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    showButton(item.message.id)
                        .padding(6)
                }
            Text(dayLabel(item.message.ts) + " · " + sizeLabel(item.message.media?.size ?? 0))
                .font(Cha7Type.tileState)
                .foregroundStyle(Cha7Palette.muted)
                .lineLimit(1)
        }
    }

    /// The audio: the same row the chat shows, with its name and length.
    @ViewBuilder
    private var audioList: some View {
        let months = galleryMonths(content?.audio ?? [], ts: { $0.message.ts })
        if months.isEmpty {
            empty("No audio in this chat yet.", icon: "music.note")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(months) { month in
                    VStack(alignment: .leading, spacing: 8) {
                        monthHeader(month.label)
                        ForEach(month.items) { item in
                            audioCard(item)
                        }
                    }
                }
            }
        }
    }

    /// One audio message.
    private func audioCard(_ item: GalleryMedia) -> some View {
        HStack(alignment: .center, spacing: 12) {
            badge(icon: (item.message.media?.fname ?? "").isEmpty ? "mic" : "music.note")
            VStack(alignment: .leading, spacing: 4) {
                Text(audioName(item.message))
                    .font(Cha7Type.bodyMedium)
                    .foregroundStyle(Cha7Palette.text)
                Text(durationLabel(item.message.media?.dur) + " · " + sizeLabel(item.message.media?.size ?? 0))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                if item.message.media?.have == true {
                    MediaView(message: item.message,
                              palette: item.message.out ? .mine : .theirs,
                              folder: model.mediaFolder,
                              load: { Task { await fetch(item.message) } })
                } else {
                    Button { Task { await fetch(item.message) } } label: {
                        Text("Load audio (" + sizeLabel(item.message.media?.size ?? 0) + ")")
                            .cha7Button(.link)
                    }
                    .buttonStyle(.plain)
                }
                Text(sentBy(item.message) + " · " + dayLabel(item.message.ts))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Spacer(minLength: 0)
            showButton(item.message.id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                    .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// The files: the same row the chat shows, with its name and size.
    @ViewBuilder
    private var fileList: some View {
        let months = galleryMonths(content?.files ?? [], ts: { $0.message.ts })
        if months.isEmpty {
            empty("No files in this chat yet.", icon: "doc")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(months) { month in
                    VStack(alignment: .leading, spacing: 8) {
                        monthHeader(month.label)
                        ForEach(month.items) { item in
                            fileCard(item)
                        }
                    }
                }
            }
        }
    }

    /// One file.
    private func fileCard(_ item: GalleryMedia) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                MediaView(message: item.message,
                          palette: item.message.out ? .mine : .theirs,
                          folder: model.mediaFolder,
                          load: { Task { await fetch(item.message) } })
                Text(sentBy(item.message) + " · " + dayLabel(item.message.ts))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Spacer(minLength: 0)
            showButton(item.message.id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                    .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// The links: the host, the address and the date.
    @ViewBuilder
    private var linkList: some View {
        let months = galleryMonths(content?.links ?? [], ts: { $0.message.ts })
        if months.isEmpty {
            empty("No links in this chat yet.", icon: "link")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(months) { month in
                    VStack(alignment: .leading, spacing: 8) {
                        monthHeader(month.label)
                        ForEach(month.items) { item in
                            linkCard(item)
                        }
                    }
                }
            }
        }
    }

    /// One link.
    private func linkCard(_ item: GalleryLink) -> some View {
        HStack(alignment: .center, spacing: 12) {
            badge(icon: "link")
            VStack(alignment: .leading, spacing: 4) {
                if let url = URL(string: item.href) {
                    Link(destination: url) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hostLabel(item.href))
                                .font(Cha7Type.button)
                                .foregroundStyle(Cha7Palette.text)
                                .lineLimit(1)
                            Text(shortLink(item.href))
                                .font(Cha7Type.note)
                                .foregroundStyle(Cha7Palette.accent)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text(item.href)
                        .font(Cha7Type.button)
                        .foregroundStyle(Cha7Palette.text)
                        .lineLimit(1)
                }
                Text(sentBy(item.message) + " · " + dayLabel(item.message.ts))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Spacer(minLength: 0)
            showButton(item.message.id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                    .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    // MARK: - The pieces

    /// The button that brings the chat back to the message (the web has one
    /// on every row, and it is the only way out of the gallery).
    private func showButton(_ id: String) -> some View {
        Button {
            // The chat goes to the message, and the gallery goes away.
            model.showInChat(peer: peer, messageId: id)
            onShow?(id)
            dismiss()
        } label: {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.text)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Cha7Palette.panel2))
        }
        .buttonStyle(.plain)
        .help("Show in chat")
        .accessibilityLabel("Show in chat")
    }

    /// The little square with the icon of a row (the web has one).
    private func badge(icon: String) -> some View {
        Image(systemName: icon)
            .font(Cha7Type.body)
            .foregroundStyle(Cha7Palette.accent)
            .frame(width: 38, height: 38)
            .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                        .fill(Cha7Palette.panel2))
    }

    /// The name of the month, as the web writes it.
    private func monthHeader(_ label: String) -> some View {
        Text(label.uppercased())
            .font(Cha7Type.count)
            .tracking(0.7)
            .foregroundStyle(Cha7Palette.muted)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }

    /// What a tab with nothing in it says (the web says the same).
    private func empty(_ text: String, icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 30))
                .foregroundStyle(Cha7Palette.muted.opacity(0.5))
            Text(text)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }

    // MARK: - Loading a file

    /// Fetches a file and reads the gallery again: the row now says it is
    /// here, and the picture (or the player) is drawn.
    private func fetch(_ message: Message) async {
        await model.fetchMedia(message)
        content = await model.galleryContent(peer: peer)
    }

    // MARK: - The words

    /// Who sent it: me, or the other side (a 1:1 chat has no other names).
    private func sentBy(_ message: Message) -> String {
        message.out ? "You" : "Them"
    }

    /// The name of an audio message: its file name, or a voice note.
    private func audioName(_ message: Message) -> String {
        guard let fname = message.media?.fname, !fname.isEmpty else { return "Voice message" }
        return Names.cleanFileName(fname)
    }

    /// The size of a file, in the web words ("1.2 MB", "340 KB").
    private func sizeLabel(_ bytes: Int) -> String {
        let value = Double(bytes)
        if value > 1024 * 1024 {
            return String(format: "%.1f MB", value / 1024 / 1024)
        }
        return "\(Int(ceil(value / 1024))) KB"
    }

    /// The length of an audio, in the web words ("0:07").
    private func durationLabel(_ dur: Double?) -> String {
        let seconds = Int((dur ?? 0).rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// The day of a message, as the gallery writes it ("7 Dec").
    private func dayLabel(_ ts: Double) -> String {
        GalleryFormat.day.string(from: Date(timeIntervalSince1970: ts / 1000))
    }

    /// The host of a link, without the "www." (the web drops it too).
    private func hostLabel(_ href: String) -> String {
        guard let host = URL(string: href)?.host, !host.isEmpty else { return href }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// A link as it is shown: without "https://" and without "www.".
    private func shortLink(_ href: String) -> String {
        var text = href
        if let range = text.range(of: "^[Hh][Tt][Tt][Pp][Ss]?://", options: .regularExpression) {
            text = String(text[range.upperBound...])
        }
        if text.range(of: "^[Ww][Ww][Ww]\\.[^/?#]*\\.", options: .regularExpression) != nil {
            text = String(text.dropFirst(4))
        }
        if text.range(of: "^([^/?#]+)/$", options: .regularExpression) != nil {
            text = String(text.dropLast())
        }
        return text.isEmpty ? href : text
    }
}

// MARK: - The grouping

/// The rows of a tab, grouped by month, newest month first (the web groups
/// them the same way).
func galleryMonths<Item>(_ items: [Item], ts: (Item) -> Double) -> [GalleryMonth<Item>] {
    var months: [GalleryMonth<Item>] = []
    for item in items {
        let label = GalleryFormat.month.string(from: Date(timeIntervalSince1970: ts(item) / 1000))
        if months.last?.label != label {
            months.append(GalleryMonth(label: label, items: []))
        }
        months[months.count - 1].items.append(item)
    }
    return months
}

/// The dates of the gallery, in the web words.
enum GalleryFormat {
    /// The month, as the web writes it ("December 2025").
    static let month: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    /// The day, as the gallery writes it ("7 Dec").
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "d MMM"
        return f
    }()
}