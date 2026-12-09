// The app's look, in one file: macOS's own tokens, in SwiftUI.
//
// The web client (`web/src/app.css`) was the reference until the "glass"
// revision (UI-UX.md): an app of Mac draws its type with the system's font,
// its structure with the system's colours, its surfaces with the system's
// materials and its controls with the system's own. What the web's rules
// still decide is the scale and the rhythm:
//
//   TYPE — the sizes of the web: base size 16 px with line-height 1.45; h1
//   1.75rem/700 with -0.02em tracking, h2 1rem/650 with -0.01em; buttons
//   .92rem/600; small .85rem; notes .8rem; tags .68rem/600. The font itself
//   is the system's: a Mac app does not bundle a web font.
//
//   COLOUR — the system speaks now: the words are the label colours, the
//   hairlines are the separators, the surfaces are the control backgrounds.
//   ONE green (#22b26a) is left as the brand: the action colour, the ticks
//   and "online".
//
//   METRICS — the rhythm of the web: 8 px steps, 8 px radii (6 for tags),
//   fields at least 40 px tall, rows at least 48 px, icon buttons 44×44.
//
// Nothing outside this file invents a colour, a font or a spacing: the whole
// app reads its looks from here, so a change lands everywhere at once.

import SwiftUI
import AppKit

// MARK: - The font

/// The system font, the one macOS draws everything with.
///
/// The web client bundles Inter Variable (the npm `@fontsource-variable/inter`)
/// and registers it at launch; a Mac app does not: the system's own font
/// gives the right measures, the right weights and the right rendering, and
/// it follows the appearance of the system. The name is kept because a few
/// places ask for the font by name (the code blocks, the settings' own text
/// size): it is the PostScript name of the system font, so those places draw
/// the system font too.
enum Cha7Font {
    /// The PostScript name of the system font.
    static let family = ".AppleSystemUIFont"
}

// MARK: - The text size

/// The factor every size of the app is multiplied by: the web's
/// `--text-scale` (app.css:94-99), which is 1 by default, 0.9 for "Small" and
/// 1.15 for "Large".
///
/// It is a global because the fonts are: every size the app draws asks
/// `Cha7Type` for it, and the type scale is read where the font is made —
/// the same place the web reads it, the root element's own font size.
final class Cha7TextScaleBox: @unchecked Sendable {
    /// The factor in force. Written on the main thread (the window's), read
    /// from wherever a font is made — so it needs its own lock.
    private var factor: CGFloat = 1
    private let lock = NSLock()

    /// The factor in force now.
    var current: CGFloat {
        lock.lock()
        defer { lock.unlock() }
        return factor
    }

    /// Sets it: the whole app is drawn at this size from now on.
    func set(_ value: CGFloat) {
        lock.lock()
        factor = value
        lock.unlock()
    }
}

/// The one box of the text size, and the only thing that holds it.
let cha7TextScale = Cha7TextScaleBox()

// MARK: - Type

/// The type scale, at the web's sizes.
enum Cha7Type {
    /// h1 — 1.75rem (28), 700.
    nonisolated(unsafe) static var title = font(28, .bold)
    /// h2 — 1rem (16), 650 (semibold on macOS).
    nonisolated(unsafe) static var heading = font(16, .semibold)
    /// The body — 1rem (16).
    nonisolated(unsafe) static var body = font(16, .regular)
    /// The body one step heavier: a label that has to be read.
    nonisolated(unsafe) static var bodyMedium = font(16, .medium)
    /// A button's label — .92rem (14.7), 600.
    nonisolated(unsafe) static var button = font(14.7, .semibold)
    /// Small text — .85rem (13.6).
    nonisolated(unsafe) static var small = font(13.6, .regular)
    /// Small text, one step heavier.
    nonisolated(unsafe) static var smallMedium = font(13.6, .medium)
    /// A note — .8rem (12.8).
    nonisolated(unsafe) static var note = font(12.8, .regular)
    /// A tag — .68rem (10.9), 600.
    nonisolated(unsafe) static var tag = font(10.9, .semibold)
    /// The state written in a square of an album's grid — .68rem (10.9).
    nonisolated(unsafe) static var tileState = font(10.9, .regular)
    /// The brand line — 1.2rem (19.2), 750 (bold is the nearest weight).
    nonisolated(unsafe) static var brand = font(19.2, .bold)
    /// A row's preview — .9rem (14.4).
    nonisolated(unsafe) static var last = font(14.4, .regular)
    /// A row's time — .75rem (12).
    nonisolated(unsafe) static var time = font(12, .regular)
    /// A row's badge — .75rem (12), 700.
    nonisolated(unsafe) static var badge = font(12, .bold)
    /// A section's name — .72rem (11.52), 600.
    nonisolated(unsafe) static var section = font(11.52, .semibold)
    /// A count next to a tab — .72rem (11.52), 700.
    nonisolated(unsafe) static var count = font(11.52, .bold)
    /// An avatar's letter — 1.05rem (16.8), 700.
    nonisolated(unsafe) static var avatar = font(16.8, .bold)
    /// A card's title (the settings legend) — .72rem (11.52), 700.
    nonisolated(unsafe) static var cardTitle = font(11.52, .bold)
    /// A small title — .9rem (14.4).
    nonisolated(unsafe) static var smallTitle = font(14.4, .regular)
    /// A bubble's text: the body size, the web's 1.45 line height.
    nonisolated(unsafe) static var bubble = font(16, .regular)
    /// A clock or a counter: the same size, with figures that do not dance.
    static func digits(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        font(size, weight).monospacedDigit()
    }

    /// The font of a size: the system's, at the weight asked for.
    private static func font(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        // The size the web would draw at this scale: the root font size is
        // 16 px times the scale, and every rem follows it.
        let scaled = size * cha7TextScale.current
        return .system(size: scaled, weight: weight)
    }
}

// MARK: - Colour

/// The palette: the web's, with a light counterpart for the light appearance.
enum Cha7Palette {
    /// The app's own background (the web's `--bg`): opaque, because the
    /// document never vibrates (the list does, the open chat does not).
    static let bg = dynamic(dark: 0x0B0D12, light: 0xF4F6F8)
    /// A card: the system's own control background.
    static let panel = Color(nsColor: .controlBackgroundColor)
    /// A raised surface inside a card: the system's own page background.
    static let panel2 = Color(nsColor: .underPageBackgroundColor)
    /// A hairline between things: the system's own separator.
    static let border = Color(nsColor: .separatorColor)
    /// The edge of a field: the system's own separator too.
    static let fieldBorder = Color(nsColor: .separatorColor)
    /// The words: the system's own label colour.
    static let text = Color(nsColor: .labelColor)
    /// The words that say less: the system's own secondary label.
    static let muted = Color(nsColor: .secondaryLabelColor)
    /// The brand and the action colour: ONE green (the web's `--green`).
    static let accent = dynamic(dark: 0x22B26A, light: 0x17915A)
    /// The words on an accent surface (the web's `--accent-ink`).
    static let accentInk = dynamic(dark: 0x0B0D12, light: 0x0B0D12)
    /// The blue of the logo (the web's `--blue`).
    static let blue = dynamic(dark: 0x6C8FEB, light: 0x3A67CE)
    /// The yellow of the logo, and of "attention" (the web's `--yellow`).
    static let yellow = dynamic(dark: 0xFCD116, light: 0xA97F00)
    /// Danger: destructive things and errors (the web's `--danger`).
    static let danger = dynamic(dark: 0xF0503C, light: 0xC5331F)
    /// Their bubble (the web's `--in`).
    static let bubbleIn = dynamic(dark: 0x171A23, light: 0xFFFFFF)
    /// My bubble (the web's `--out`).
    static let bubbleOut = dynamic(dark: 0x232832, light: 0xE2ECE6)
    /// The words on a yellow surface (the web's `--attn-ink`).
    static let attentionInk = dynamic(dark: 0x1A1400, light: 0x241D00)

    /// The veil over a material: the thin wash that keeps the words on top
    /// readable, whatever is behind the window.
    ///
    /// The system does the same with its own vibrancy: a material alone can
    /// leave the text on it unreadable, so a veil of the background's own
    /// colour goes over it — dark in the dark appearance, light in the
    /// light one.
    static let veil = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark ? NSColor(hex: 0x000000, alpha: 0.16) : NSColor(hex: 0xFFFFFF, alpha: 0.28)
    })

    /// The colour of a member's name (the web's `.mc0`..`.mc7`): one per
    /// member, the same wherever their name shows.
    static func member(_ n: Int) -> Color {
        switch n % 8 {
        case 0: return blue
        case 1: return Color(nsColor: NSColor(hex: 0xFF8A80))
        case 2: return accent
        case 3: return yellow
        case 4: return Color(nsColor: NSColor(hex: 0xC792EA))
        case 5: return Color(nsColor: NSColor(hex: 0x4DD0E1))
        case 6: return Color(nsColor: NSColor(hex: 0xFFB074))
        default: return Color(nsColor: NSColor(hex: 0xF48FB1))
        }
    }

    /// A colour that follows the system's appearance.
    static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    /// A colour from its hex, with an alpha.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}

// MARK: - The glass

/// The window's own background: the material of macOS, with the desktop
/// behind it.
///
/// "Vibrating" is what an app of Mac does: the window is not opaque, so what
/// is behind the window (the desktop) shows through the material. The
/// material is the window's own (`underWindowBackground`), blended behind
/// the window.
struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        // The window is not painted over: it is transparent, and the
        // material is what shows the desktop through it.
        DispatchQueue.main.async {
            view.window?.isOpaque = false
            view.window?.backgroundColor = .clear
        }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.window?.isOpaque = false
        view.window?.backgroundColor = .clear
    }
}

/// A translucent surface: the material of macOS with the thin veil over it
/// that keeps the words on top readable.
///
/// The rules of a good glass: the background vibrates, the content does not;
/// and the material never leaves the text unreadable, which is why the veil
/// goes over it.
struct Cha7Glass: View {
    /// The material under the veil.
    var material: Material = .ultraThinMaterial

    var body: some View {
        ZStack {
            Rectangle().fill(material)
            Rectangle().fill(Cha7Palette.veil)
        }
    }
}

// MARK: - Metrics

/// The rhythm: the web's steps, its radii and its targets.
enum Cha7Metrics {
    /// The radius of everything (the web's `--radius`).
    static let radius: CGFloat = 8
    /// The radius of a tag (the web's `.tag`).
    static let tagRadius: CGFloat = 6
    /// The gap inside a card (the web's `.panel`).
    static let gap: CGFloat = 8
    /// The padding inside a card (the web's `.panel`).
    static let panelPadding: CGFloat = 14
    /// The padding inside a bubble: the web's `padding: 6px 10px`.
    static let bubblePaddingV: CGFloat = 6
    static let bubblePaddingH: CGFloat = 10
    /// The body's line height: the web's `line-height: 1.45` on 16 px
    /// (the extra space between two lines is 0.45 of the size).
    nonisolated(unsafe) static var lineSpacing: CGFloat { 7.2 * cha7TextScale.current }
    /// The chat log's left and right margin.
    static let inset: CGFloat = 12
    /// A field's height (the web's `min-height: 40px`).
    static let fieldHeight: CGFloat = 40
    /// A settings row's height (the web's `label.check`).
    static let rowHeight: CGFloat = 48
    /// An icon button's target (the web's `.icon-btn`).
    static let tapTarget: CGFloat = 44
    /// A button's height: the web's `min-height: 40px` (app.css:432).
    static let controlHeight: CGFloat = 40
    /// A button's height when it is the system's own button: the height of a
    /// control of macOS, not the 40 px of the web.
    static let systemControlHeight: CGFloat = 28
    /// The radius of a system button: the system's own, for a small surface.
    static let systemControlRadius: CGFloat = 6
}

// MARK: - The clock and the day

/// The web's time(ts): 24-hour, HH:mm, no AM/PM - on every Mac, whatever
/// the locale's habit with AM and PM is (the chat list's own "when" is the
/// same rule, in ChatListView.swift).
///
/// The CLOCK itself is not here: it is the core's (Cha7Core/Clock.swift), the
/// device clock corrected by what the server says.
enum Cha7Time {
    static func time(_ ms: Double) -> String {
        formatter.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// The web's day(ts): Today, Yesterday, and otherwise the short weekday,
/// the day and the short month - with the year only when it is not the
/// current one (Fri, 21 Nov; Fri, 21 Nov 2025).
enum Cha7Day {
    static func label(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        var text = dayAndMonth.string(from: date)
        if calendar.component(.year, from: date) != calendar.component(.year, from: Date()) {
            text += " " + year.string(from: date)
        }
        return text
    }

    private static let dayAndMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "EEE, d MMM"
        return f
    }()

    private static let year: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy"
        return f
    }()
}

// MARK: - The parts that are already made

/// A card: a translucent surface, a soft shadow and a hairline.
///
/// The card is not a panel of paint any more: it is the material of macOS
/// with the veil over it, and it is separated from what is behind it by a
/// shadow and a 0.5 px hairline, not by a 1 px border of its own.
struct Cha7Card: ViewModifier {
    var padding: CGFloat = Cha7Metrics.panelPadding

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Cha7Glass())
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                .strokeBorder(Cha7Palette.border, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

/// A note: the web's `.note` — one line, quiet, with a hairline.
struct Cha7Note: ViewModifier {
    enum Tone { case plain, warn, danger }
    var tone: Tone = .plain

    func body(content: Content) -> some View {
        content
            .font(Cha7Type.note.weight(tone == .danger ? .semibold : .regular))
            .lineSpacing(3.84)
            .foregroundStyle(textColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Cha7Palette.panel)
            // The web mixes the attention colour into the panel (6%), and the
            // danger colour into it (12%): the note is tinted, not just edged.
            .background(tint)
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// The note's own colour: the danger one says so in the words too.
    private var textColor: Color {
        tone == .danger ? Cha7Palette.danger : Cha7Palette.text
    }

    /// The tint over the panel: `color-mix(in srgb, var(--attn) 6%, var(--panel))`
    /// and the same with the danger colour at 12%.
    private var tint: Color {
        switch tone {
        case .plain: return .clear
        case .warn: return Cha7Palette.yellow.opacity(0.06)
        case .danger: return Cha7Palette.danger.opacity(0.12)
        }
    }

    private var borderColor: Color {
        switch tone {
        case .plain: return Cha7Palette.border
        case .warn: return Cha7Palette.yellow.opacity(0.45)
        case .danger: return Cha7Palette.danger.opacity(0.55)
        }
    }
}

/// A tag: the web's `.tag` — small, quiet, with a hairline.
struct Cha7Tag: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(Cha7Type.tag)
            .foregroundStyle(Cha7Palette.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous)
                .strokeBorder(Cha7Palette.border, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius, style: .continuous))
    }
}

/// A button's label: the system button.
///
/// The web's button was a green rectangle drawn by hand. The system draws
/// its own buttons (`Button(…).buttonStyle(.borderedProminent)`), and this
/// is what they look like: the accent fill of a prominent button, the
/// hairline of a bordered one, and the soft shadow that separates a button
/// from the surface it sits on.
///
/// The style itself cannot be set from here: the buttons of the app are
/// written with the plain style, and the style of a button is the style of
/// the button, not of its label. What is left is the look of it — and the
/// green of the brand, which is the accent of the system too.
struct Cha7ButtonLabel: ViewModifier {
    enum Kind { case primary, ghost, link, danger }
    var kind: Kind = .primary
    @Environment(\.isEnabled) private var enabled
    /// The pointer is over the button: the system button is a little brighter.
    @State private var hovering = false

    func body(content: Content) -> some View {
        switch kind {
        case .primary:
            button(content,
                   fill: enabled ? Cha7Palette.accent : Cha7Palette.panel2,
                   ink: enabled ? Cha7Palette.accentInk : Cha7Palette.muted)
        case .danger:
            button(content,
                   fill: enabled ? Cha7Palette.danger : Cha7Palette.panel2,
                   ink: enabled ? Color.white : Cha7Palette.muted)
        case .ghost:
            button(content,
                   fill: enabled ? Color(nsColor: .controlBackgroundColor) : Color.clear,
                   ink: enabled ? Cha7Palette.text : Cha7Palette.muted,
                   hairline: Cha7Palette.border)
        case .link:
            content
                .font(Cha7Type.smallMedium)
                .foregroundStyle(enabled ? Cha7Palette.accent : Cha7Palette.muted)
        }
    }

    /// The button itself: the fill, the words, the hairline and the shadow of
    /// a button of the system.
    ///
    /// A button that cannot be pressed says so: the web fades it to 40 %, but
    /// a pale green with pale letters cannot be read, so the disabled button
    /// is quiet instead of pale.
    private func button<C: View>(_ content: C, fill: Color, ink: Color,
                                 hairline: Color = .clear) -> some View {
        content
            .font(Cha7Type.button)
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(minHeight: Cha7Metrics.systemControlHeight)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: Cha7Metrics.systemControlRadius, style: .continuous)
                        .fill(fill)
                    // The pointer is over it: the button is a little brighter,
                    // under the words and not over them.
                    RoundedRectangle(cornerRadius: Cha7Metrics.systemControlRadius, style: .continuous)
                        .fill(Color.white.opacity(hovering && enabled ? 0.12 : 0))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.systemControlRadius, style: .continuous)
                .strokeBorder(hairline, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.systemControlRadius, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .onHover { hovering = $0 }
    }
}

// MARK: - The parts the web draws with CSS

/// A field: the system's own rounded field.
///
/// The web's `input` was a flat panel-2 rectangle with a 1 px edge of its
/// own; on a Mac the field is the system's: it draws its own rounded border,
/// its own background and its own focus, and it is the same field in every
/// app of the system.
struct Cha7Field: ViewModifier {
    /// A field that shows digits (a PIN, a code) and keeps them still.
    var monospaced: Bool = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.roundedBorder)
            .font(monospaced ? Cha7Type.digits(16).monospaced() : Cha7Type.body)
            .frame(minHeight: Cha7Metrics.fieldHeight)
    }
}

/// The logo: the web's `.logo` (app.css:386-410) — a disc with the brand's
/// stripes inside it and the blue/red ring around it.
///
/// The stripes are the web's own gradient: nothing from 0 to 36%, the green
/// from 36 to 50%, the yellow from 50 to 64%, nothing from 64 to 100%. The ring
/// is 2 px (a twelfth of the disc) and is blue on the left, red on the right.
struct Cha7Logo: View {
    /// The disc's diameter: 22 px in the app (the web's `.logo`).
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().fill(stripes)
            Circle().strokeBorder(ring, lineWidth: ringWidth)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The stripes inside the disc.
    private var stripes: LinearGradient {
        LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.36),
            .init(color: Cha7Palette.accent, location: 0.36),
            .init(color: Cha7Palette.accent, location: 0.5),
            .init(color: Cha7Palette.yellow, location: 0.5),
            .init(color: Cha7Palette.yellow, location: 0.64),
            .init(color: .clear, location: 0.64),
            .init(color: .clear, location: 1),
        ], startPoint: .leading, endPoint: .trailing)
    }

    /// The ring: the logo's blue on the left, its red on the right.
    private var ring: LinearGradient {
        LinearGradient(colors: [Cha7Palette.blue, Cha7Logo.red],
                       startPoint: .leading, endPoint: .trailing)
    }

    /// A twelfth of the diameter, as the web's `--ring`.
    private var ringWidth: CGFloat { max(1, size / 11) }

    /// The web's `--red`: the right half of the logo's ring.
    static let red = Color(red: 0xd8 / 255, green: 0x1e / 255, blue: 0x05 / 255)
}

/// A switch: the system's own, the one the admin panel already uses.
///
/// The web's checkbox was drawn by hand (a 42×26 pill with an 18 px knob);
/// the system's switch is drawn by the system, with the system's animation,
/// the system's shadow and the system's own look in both appearances. The
/// brand's green is the accent of it, as it is of every switch of the app.
struct Cha7Switch: View {
    @Binding var isOn: Bool
    /// The web's `disabled` checkbox: the switch cannot be turned on while
    /// the one above it is off.
    var disabled: Bool = false

    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(Cha7Palette.accent)
            .disabled(disabled)
            .accessibilityValue(isOn ? "On" : "Off")
    }
}

// MARK: - The runs of a chat

/// Where a bubble sits in a run of messages from one side (the web's
/// `g-first` / `g-mid` / `g-last`).
///
/// A run is a stretch of messages from the same side, sent within three
/// minutes of each other, on the same day (the web's `lib/group.ts`). The
/// corners that join the run are smaller, so a run reads as one block.
enum BubbleRun: Equatable {
    case alone
    case first
    case middle
    case last

    /// The bubble's four corners: the joining ones are 4 px, the rest are the
    /// full radius. The web's own rules, read once.
    func corners(mine: Bool) -> (topLeading: CGFloat, topTrailing: CGFloat,
                                 bottomLeading: CGFloat, bottomTrailing: CGFloat) {
        let r = Cha7Metrics.radius
        let joined: CGFloat = 4
        switch self {
        case .alone:
            return (r, r, r, r)
        case .first:
            return mine ? (r, r, r, joined) : (r, r, joined, r)
        case .last:
            return mine ? (r, joined, r, r) : (joined, r, r, r)
        case .middle:
            return mine ? (r, joined, r, joined) : (joined, r, joined, r)
        }
    }
}

// MARK: - The window's own facts

/// The width of the window, in points.
///
/// The chat log's own inset reads it, because the web's log has one inset on
/// a narrow screen and another on a wide one (Home.svelte:1366, a media query
/// on the viewport), and a Mac window is the same thing as a viewport.
private struct Cha7WindowWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// The width of the window the view is in.
    var cha7WindowWidth: CGFloat {
        get { self[Cha7WindowWidthKey.self] }
        set { self[Cha7WindowWidthKey.self] = newValue }
    }
}

// MARK: - How a view asks for them

extension View {
    /// A card (the web's `.panel`).
    func cha7Card(padding: CGFloat = Cha7Metrics.panelPadding) -> some View {
        modifier(Cha7Card(padding: padding))
    }

    /// A note line (the web's `.note`).
    func cha7Note(tone: Cha7Note.Tone = .plain) -> some View {
        modifier(Cha7Note(tone: tone))
    }

    /// A tag chip (the web's `.tag`).
    func cha7Tag() -> some View {
        modifier(Cha7Tag())
    }

    /// A field (the web's `input`): panel-2, a hairline, the web's padding.
    func cha7Field(monospaced: Bool = false) -> some View {
        modifier(Cha7Field(monospaced: monospaced))
    }

    /// A button's label: `.primary`, `.ghost`, `.link` or `.danger`.
    func cha7Button(_ kind: Cha7ButtonLabel.Kind = .primary) -> some View {
        modifier(Cha7ButtonLabel(kind: kind))
    }
}
