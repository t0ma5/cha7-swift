// What another app shares into cha7 (the web's `lib/sharein.ts`).
//
// On the web the manifest's `share_target` takes the POST of the other app
// and the service worker keeps the files and the text in a cache of its own
// on this device, then opens the app; the app reads that cache, empties it,
// and asks which chat it is for. On a Mac the share extension is the one
// that receives them, and it leaves them in the folder both know.
//
// What waits there is as the other app gave it (not sealed by the app lock:
// the extension has no key). It is gone once taken, and after SHARE_KEEP_MS
// if it never is.

import Foundation

/// Shared and not taken (the app was closed again, or never unlocked):
/// dropped after this long (the web's SHARE_KEEP_MS).
public let shareKeepMs: Double = 15 * 60_000

/// The folder where a share waits for the app.
public enum ShareFolder {
    /// The group the app and the extension share, when the signature carries
    /// the entitlement for it.
    public static let group = "group.com.cha7.shared"

    /// Where the share waits.
    ///
    /// The group of the two when there is one; the app's own folder
    /// otherwise (the extension runs as the same person, so it can write
    /// there too).
    public static func url(fileManager: FileManager = .default) -> URL? {
        if let group = fileManager.containerURL(forSecurityApplicationGroupIdentifier: group) {
            return group.appendingPathComponent("share", isDirectory: true)
        }
        guard let dir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return dir.appendingPathComponent("cha7", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
    }
}
/// One file of a share: what it is and where its bytes are on this device.
public struct SharedFile: Sendable, Equatable {
    /// The name it had in the other app.
    public var name: String
    /// The type it had (a mime, or the system's own name of the type).
    public var mime: String
    /// Where the bytes are, on this device.
    public var path: String

    public init(name: String, mime: String, path: String) {
        self.name = name
        self.mime = mime
        self.path = path
    }
}

/// What another app shared: the files (as picked ones would be) and a text
/// for the message box (the web's `SharedIn`).
public struct SharedIn: Sendable, Equatable {
    /// The files that came in.
    public var files: [SharedFile]
    /// The text of the message.
    public var text: String
    /// Files beyond what is kept at once: left out.
    public var more: Int

    public init(files: [SharedFile], text: String, more: Int = 0) {
        self.files = files
        self.text = text
        self.more = more
    }
}

/// What the extension wrote down about one share (the web's `ShareMeta`).
public struct ShareMeta: Sendable, Equatable {
    /// When the share happened (this device's clock).
    public var at: Double
    /// The title the other app gave.
    public var title: String
    /// The text the other app gave.
    public var text: String
    /// The address the other app gave.
    public var url: String
    /// Files beyond what is kept at once: left out.
    public var more: Int
    /// The files, with the name they had and where they are.
    public var files: [SharedFile]

    public init(at: Double, title: String, text: String, url: String, more: Int,
                files: [SharedFile]) {
        self.at = at
        self.title = title
        self.text = text
        self.url = url
        self.more = more
        self.files = files
    }
}

/// The message text of a share: title, text and link, each once, one per
/// line (the web's `shareText`).
///
/// Apps fill the three fields as they like (one puts a page's address into
/// `text`, with or without its title), so a part that is already inside
/// another one is left out.
public func shareText(title: String, text: String, url: String) -> String {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
    let h = title.trimmingCharacters(in: .whitespacesAndNewlines)
    var parts: [String] = []
    if !h.isEmpty, !t.contains(h), h != u { parts.append(h) }
    if !t.isEmpty { parts.append(t) }
    if !u.isEmpty, !t.contains(u) { parts.append(u) }
    return parts.joined(separator: "\n")
}

/// The note of a share, checked: nil if it is not one, or too old (the web's
/// `parseShareMeta`).
///
/// - Parameters:
///   - json: what the extension wrote down.
///   - now: this device's clock, in milliseconds.
public func parseShareMeta(_ json: String, now: Double) -> ShareMeta? {
    guard let root = JSONValue.tryParse(json), case .object(let kv) = root else { return nil }
    var o: [String: JSONValue] = [:]
    for (key, value) in kv { o[key] = value }
    guard let at = o["at"]?.numberValue else { return nil }
    guard at <= now + 60_000, now - at <= shareKeepMs else { return nil }
    var files: [SharedFile] = []
    if case .array(let list)? = o["files"] {
        for item in list {
            guard case .object(let fields) = item else { continue }
            var f: [String: JSONValue] = [:]
            for (key, value) in fields { f[key] = value }
            files.append(SharedFile(name: f["name"]?.stringValue ?? "",
                                    mime: f["mime"]?.stringValue ?? "",
                                    path: f["path"]?.stringValue ?? ""))
        }
    }
    return ShareMeta(at: at,
                     title: o["title"]?.stringValue ?? "",
                     text: o["text"]?.stringValue ?? "",
                     url: o["url"]?.stringValue ?? "",
                     more: max(0, Int(o["more"]?.numberValue ?? 0)),
                     files: files)
}
