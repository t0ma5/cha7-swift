// The text size: Small, Normal or Large, for this device.
//
// The web keeps it in `localStorage` and not in the database
// (`lib/textsize.ts`): it holds nothing private, and it has to be readable
// before the app (and with the app lock on, before the unlock), so the page
// is drawn in the right size from the first frame. Here that is the user's
// defaults: the same thing — this device's own settings, outside the
// database.
//
// One number does it: the web scales the root font size (16 px times the
// factor) and everything sized in rem follows it. Here the factor scales
// every font (`Cha7Type`) and the body's line height with it, which is the
// same rule read once.

import Foundation
import SwiftUI
import Cha7Core

/// The three sizes the app can be drawn at (the web's `TEXT_SIZES`).
enum Cha7TextSize: String, CaseIterable, Sendable {
    case small
    case normal
    case large

    /// The name on the button (the web's own labels).
    var label: String {
        switch self {
        case .small: return "Small"
        case .normal: return "Normal"
        case .large: return "Large"
        }
    }

    /// The factor every size is multiplied by (the web's `--text-scale`:
    /// 0.9, 1 and 1.15 — app.css:94-99).
    var factor: CGFloat {
        switch self {
        case .small: return 0.9
        case .normal: return 1
        case .large: return 1.15
        }
    }

    /// The size the button is written at: the web writes the three choices
    /// in px (14.4, 16 and 18.4) so the current choice does not change how
    /// the choices look (app.css:1646-1654).
    var buttonSize: CGFloat {
        switch self {
        case .small: return 14.4
        case .normal: return 16
        case .large: return 18.4
        }
    }

    /// Where the choice is kept (the web's `TEXT_SIZE_KEY`).
    static let key = "cha7-text-size"

    /// The size this device is drawn at. Normal when nothing says otherwise.
    static func load() -> Cha7TextSize {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let size = Cha7TextSize(rawValue: raw) else { return .normal }
        return size
    }

    /// Keeps it, and the app is drawn at it from now on.
    func save() {
        UserDefaults.standard.set(rawValue, forKey: Cha7TextSize.key)
        cha7TextScale.set(factor)
    }
}

/// Whether a received file comes down without a tap (the web's
/// §AutoDownload§): always, only the small ones, or never.
///
/// The web's own default is "always" (§chats.svelte.ts§), and its "only the
/// small ones" means up to a megabyte (§SMALL_MEDIA_BYTES§).
enum AutoDownload: String, CaseIterable, Sendable {
    case always
    case small
    case never

    /// The name of the choice, in the web's own words.
    var label: String {
        switch self {
        case .always: return "Always"
        case .small: return "Only up to 1 MB (most photos and voice notes)"
        case .never: return "Never: tap each one"
        }
    }

    /// The largest file that counts as small: a megabyte (the web's
    /// §SMALL_MEDIA_BYTES§).
    static let smallBytes = 1024 * 1024

    /// May this file come down without a tap?
    func allows(_ media: MediaMeta) -> Bool {
        switch self {
        case .always: return true
        case .small: return media.size <= AutoDownload.smallBytes
        case .never: return false
        }
    }

    /// Where the choice is kept (the web's §AUTO_DOWNLOAD_KEY§).
    static let key = "autoDownload"

    /// The choice this device made. Always when nothing says otherwise.
    static func load() -> AutoDownload {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = AutoDownload(rawValue: raw) else { return .always }
        return value
    }

    /// Keeps it.
    func save() {
        UserDefaults.standard.set(rawValue, forKey: AutoDownload.key)
    }
}
