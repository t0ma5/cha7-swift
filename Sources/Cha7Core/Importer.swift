// The importer: a WhatsApp or Telegram export, read into a chat.
//
// The port of the web client`s `web/src/lib/importer.ts`, as pure logic: no
// database, no window, no network. What is read (a .txt, a .md, a .json, a
// .zip) becomes a list of messages and a list of who wrote them, and the
// caller decides what to do with them.
//
// Everything happens on the device that reads the file: the bytes are never
// sent to the server or to the contact.
//
// The zip is read here, by hand: the format is small (the central directory
// at the end, and the system`s zlib for the deflate), and there is no libzip
// to depend on.

import Foundation
import CryptoKit
import zlib

// MARK: - What an export says

/// Where an export comes from.
public enum ImportSource: String, Sendable, CaseIterable {
    case whatsapp
    case telegram
}

/// The file a message carries, as the export names it.
public struct ImportMedia: Sendable, Equatable {
    /// What the bubble would be.
    public enum Kind: String, Sendable {
        case image, video, audio, file
    }
    public var kind: Kind
    /// The file`s name, when the export gives one (the path inside the zip).
    public var file: String?
    /// The picture`s size, in px.
    public var w: Double?
    public var h: Double?
    /// The recording`s length, in seconds.
    public var dur: Double?

    public init(kind: Kind, file: String? = nil, w: Double? = nil, h: Double? = nil, dur: Double? = nil) {
        self.kind = kind; self.file = file; self.w = w; self.h = h; self.dur = dur
    }
}

/// One reaction, by the person who made it.
public struct ImportReaction: Sendable, Equatable {
    public var sender: String
    public var emoji: String
    public init(sender: String, emoji: String) { self.sender = sender; self.emoji = emoji }
}

/// One message, as the export gives it, before it becomes a row of a chat.
public struct ImportMsg: Sendable, Equatable {
    /// When it was said (epoch ms).
    public var ts: Double
    /// Who said it, as the export names them: WhatsApp gives the name,
    /// Telegram the from_id.
    public var sender: String
    /// What was said. Empty when the message was only a file.
    public var text: String
    /// The file the message carries, if any.
    public var media: ImportMedia?
    /// It was edited after it was sent.
    public var edited: Bool
    /// The index (in the chat`s messages) of the message this one answers.
    public var replyTo: Int?
    /// The reactions, by the person who made them.
    public var reactions: [ImportReaction]

    public init(ts: Double, sender: String, text: String, media: ImportMedia? = nil,
                edited: Bool = false, replyTo: Int? = nil, reactions: [ImportReaction] = []) {
        self.ts = ts; self.sender = sender; self.text = text; self.media = media
        self.edited = edited; self.replyTo = replyTo; self.reactions = reactions
    }
}

/// Someone who wrote in the export.
public struct ImportSender: Sendable, Equatable {
    /// How the export names them (the id the messages carry).
    public var id: String
    /// What they are called.
    public var name: String
    /// How many messages they wrote.
    public var count: Int
    public init(id: String, name: String, count: Int) { self.id = id; self.name = name; self.count = count }
}

/// A chat, as an export gives it.
public struct ImportChat: Sendable, Equatable {
    public var source: ImportSource
    /// Everyone who wrote, the most active first.
    public var senders: [ImportSender]
    /// Who is me, as the export says it. nil when it does not say (a WhatsApp
    /// export never does): the screen asks then.
    public var me: String?
    /// The messages, oldest first.
    public var msgs: [ImportMsg]

    public init(source: ImportSource, senders: [ImportSender], me: String?, msgs: [ImportMsg]) {
        self.source = source; self.senders = senders; self.me = me; self.msgs = msgs
    }
}

/// A file that was picked, and what it says.
public struct PickedChat: Sendable {
    /// The chat the file holds.
    public var chat: ImportChat
    /// The zip`s files, when the file was a zip (the photos come along).
    public var entries: [ImportZipEntry]

    public init(chat: ImportChat, entries: [ImportZipEntry] = []) {
        self.chat = chat; self.entries = entries
    }

    /// A file of the zip, by the path the export uses.
    public func file(_ name: String) throws -> Data? {
        for e in entries where e.name == name { return try e.read() }
        // The export may name it without the folder it is in.
        for e in entries where e.name.hasSuffix("/" + name) { return try e.read() }
        return nil
    }
}

// MARK: - The mistakes, with a name

/// What can be wrong with an export (the web throws the same words).
public enum ImportError: Error, Equatable, LocalizedError {
    /// The zip is damaged.
    case damagedZip
    /// A zip that claims to be bigger than this app reads.
    case zipTooBig
    /// A zip compressed with something this app does not read.
    case unsupportedCompression
    /// A file of the zip that unpacks to more than the cap.
    case entryTooBig
    /// A zip with no result.json in it.
    case noResultJSON
    /// A zip with no .txt and no .md in it.
    case noChatFile
    /// A file that is not a Telegram export.
    case notTelegram
    /// A Telegram export of a group or of a channel.
    case notPersonalChat
    /// An export with nothing in it.
    case noMessages
    /// A file bigger than the cap.
    case tooBig

    public var errorDescription: String? {
        switch self {
        case .damagedZip: return "That zip file is damaged."
        case .zipTooBig: return "That zip file is too big to read here."
        case .unsupportedCompression: return "That zip file uses a compression this app can\u{2019}t read."
        case .entryTooBig: return "A file in that zip is too big to unpack here."
        case .noResultJSON: return "No result.json in that zip. Zip the whole Telegram export folder, or pick result.json."
        case .noChatFile: return "No chat (.txt or .md) in that zip."
        case .notTelegram: return "That is not a Telegram chat export (result.json)."
        case .notPersonalChat: return "Only 1:1 Telegram chats can be imported (this is a group or channel)."
        case .noMessages: return "No messages found in that file."
        case .tooBig: return "That file is too big to import (over 500 MB)."
        }
    }
}

// MARK: - The zip


/// How much a zip may unpack to, in all: the bytes are counted as they come
/// out, and the sizes the zip states are not trusted.
final class ImportBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    private let maxTotal: Int

    init(maxTotal: Int) { self.maxTotal = maxTotal }

    /// Counts the bytes that came out. false when the budget is spent.
    func take(_ n: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        total += n
        return total <= maxTotal
    }
}

/// A file inside a zip, as the zip names it.
public struct ImportZipEntry: Sendable {
    public var name: String
    /// 0: stored as it is. 8: deflated.
    public var method: UInt16
    /// How many bytes the file takes in the zip.
    public var size: Int
    private var payload: Data
    private var budget: ImportBudget?
    private var maxEntry: Int

    init(name: String, method: UInt16, payload: Data, size: Int,
         budget: ImportBudget?, maxEntry: Int) {
        self.name = name; self.method = method; self.payload = payload; self.size = size
        self.budget = budget; self.maxEntry = maxEntry
    }

    /// The file`s bytes, uncompressed.
    public func read() throws -> Data {
        if method == 0 {
            if let budget, !budget.take(payload.count) { throw ImportError.entryTooBig }
            return payload
        }
        guard method == 8 else { throw ImportError.unsupportedCompression }
        let out = try Importer.inflate(payload, limit: maxEntry)
        if let budget, !budget.take(out.count) { throw ImportError.entryTooBig }
        return out
    }
}

// MARK: - The reader

/// The reader of an export: WhatsApp`s .txt and .md, Telegram`s .json, and
/// the zip either of them comes in.
public enum Importer {
    /// How much one file of a zip may unpack to (the web`s MAX_ZIP_ENTRY).
    public static let maxZipEntry = 256 * 1024 * 1024
    /// How much all the files read from one zip may unpack to, together.
    public static let maxZipTotal = 2 * 1024 * 1024 * 1024

    // MARK: - The patterns

    // [11/16/26, 9:22:21 AM] Name: text        (iPhone, WhatsApp Web)
    // 16/11/2026, 09:22 - Name: text           (Android)
    nonisolated(unsafe) private static let waLine = try! NSRegularExpression(
        pattern: #"^\[?(\d{1,4})[./-](\d{1,2})[./-](\d{1,4}),?\s+(\d{1,2})[:.](\d{2})(?:[:.](\d{2}))?\s*([AaPp]\.?\s?[Mm]\.?)?\]?\s*(?:-\s+)?([^:]{1,80}?):\s?(.*)$"#)

    /// The lines WhatsApp writes itself, not messages.
    nonisolated(unsafe) private static let waSystem = try! NSRegularExpression(
        pattern: #"end-to-end encrypted|security code (?:changed|with)|^this message was deleted\.?$|^you deleted this message\.?$|disappearing messages|^missed (?:voice|video) call"#,
        options: [.caseInsensitive])

    /// The media a message carries, by the words WhatsApp leaves behind.
    nonisolated(unsafe) private static let waMediaKinds: [(NSRegularExpression, ImportMedia.Kind)] = [
        (try! NSRegularExpression(pattern: #"^<?(?:image|photo) omitted>?$|^\[image\]$"#, options: [.caseInsensitive]), .image),
        (try! NSRegularExpression(pattern: #"^<?(?:video|gif) omitted>?$|^\[(?:video|gif)\]$"#, options: [.caseInsensitive]), .video),
        (try! NSRegularExpression(pattern: #"^<?audio omitted>?$|^\[(?:audio|voice message)\]$"#, options: [.caseInsensitive]), .audio),
        (try! NSRegularExpression(pattern: #"^<?(?:sticker|document|media|contact card) omitted>?$|^\[(?:sticker|document|file)\]$"#, options: [.caseInsensitive]), .file),
    ]

    /// The mark of a message that was edited after it was sent.
    nonisolated(unsafe) private static let waEdited = try! NSRegularExpression(
        pattern: #"\s*<This message was edited>$"#, options: [.caseInsensitive])

    /// The iPhone`s way of naming an attached file.
    nonisolated(unsafe) private static let waAttached = try! NSRegularExpression(
        pattern: #"^<attached:\s*(.+?)>$"#, options: [.caseInsensitive])

    /// The Android`s way of naming an attached file.
    nonisolated(unsafe) private static let waFileAttached = try! NSRegularExpression(
        pattern: #"^(\S.*?\.[a-z0-9]{2,5}) [(]file attached[)]$"#, options: [.caseInsensitive])

    /// The heading of a day in a WhatsApp .md.
    nonisolated(unsafe) private static let mdDay = try! NSRegularExpression(pattern: #"^##\s+(.+)$"#)

    /// A message in a WhatsApp .md.
    nonisolated(unsafe) private static let mdMsg = try! NSRegularExpression(
        pattern: #"^\[(\d{1,2})[:.](\d{2})(?:\s*([AaPp])\.?\s?[Mm]\.?)?\]\s*\*\*(.+?):\*\*\s?(.*)$"#)

    /// The quote of a message in a WhatsApp .md.
    nonisolated(unsafe) private static let mdQuote = try! NSRegularExpression(pattern: #"^>\s*_(.+?):\s(.*)_\s*$"#)

    /// The days a WhatsApp .md names, in the words it uses.
    nonisolated(unsafe) private static let dayFormatters: [DateFormatter] = [
        "MMMM d, yyyy", "MMMM d yyyy", "MMMM d, yyyy h:mm a", "d MMMM yyyy",
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = format
        return f
    }

    /// The dates a Telegram export writes.
    nonisolated(unsafe) private static let telegramDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd&apos;T&apos;HH:mm:ss"
        return f
    }()

    nonisolated(unsafe) private static let telegramMillis: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd&apos;T&apos;HH:mm:ss.SSS"
        return f
    }()

    nonisolated(unsafe) private static let telegramISO: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    // MARK: - The file that was picked

    /// Whether the bytes are a zip (the web`s `isZip`).
    public static func isZip(_ bytes: [UInt8]) -> Bool {
        bytes.count > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04
    }

    /// What an export is, by its name and its bytes: the web asks, here the
    /// file says.
    public static func detect(name: String, bytes: [UInt8]) -> ImportSource? {
        if isZip(bytes) {
            guard let entries = try? readZip(bytes) else { return nil }
            if entries.contains(where: { isResultJSON($0.name) }) { return .telegram }
            if entries.contains(where: { isChatFile($0.name) }) { return .whatsapp }
            return nil
        }
        let lower = name.lowercased()
        if lower.hasSuffix(".json") { return .telegram }
        if isChatFile(name) { return .whatsapp }
        // By the content: a Telegram export is a JSON object with messages.
        if let json = JSONValue.tryParse(decodeText(Data(bytes))), json["messages"]?.arrayValue != nil {
            return .telegram
        }
        return nil
    }

    /// Reads what the person picked: a WhatsApp .txt / .md / .zip, or a
    /// Telegram .json / .zip (the web`s `readExport`).
    public static func readExport(source: ImportSource, name: String, bytes: [UInt8]) throws -> PickedChat {
        if isZip(bytes) {
            let entries = try readZip(bytes)
            if source == .telegram {
                guard let json = entries.first(where: { isResultJSON($0.name) }) else {
                    throw ImportError.noResultJSON
                }
                let text = decodeText(try json.read())
                guard let parsed = JSONValue.tryParse(text) else { throw ImportError.notTelegram }
                return PickedChat(chat: try parseTelegram(parsed), entries: entries)
            }
            let txt = entries.first(where: { $0.name.lowercased().hasSuffix(".txt") })
            let md = entries.first(where: { $0.name.lowercased().hasSuffix(".md") })
            guard txt != nil || md != nil else { throw ImportError.noChatFile }
            let txtText = try txt.map { decodeText(try $0.read()) }
            let mdText = try md.map { decodeText(try $0.read()) }
            return PickedChat(chat: parseWhatsApp(txt: txtText, md: mdText), entries: entries)
        }
        let text = decodeText(Data(bytes))
        if source == .telegram {
            guard let parsed = JSONValue.tryParse(text) else { throw ImportError.notTelegram }
            return PickedChat(chat: try parseTelegram(parsed))
        }
        if name.lowercased().hasSuffix(".md") {
            return PickedChat(chat: parseWhatsApp(txt: nil, md: text))
        }
        return PickedChat(chat: parseWhatsApp(txt: text, md: nil))
    }

    /// The text of a file, without the byte order mark the exports carry.
    public static func decodeText(_ data: Data) -> String {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    /// The ids the imported messages get (the web`s `importHistory`).
    ///
    /// They come from the content, so importing the same file again adds
    /// nothing twice. Two identical messages in the same second stay two.
    public static func messageIds(peer: String, chat: ImportChat) -> [String] {
        var seen: [String: Int] = [:]
        var out: [String] = []
        out.reserveCapacity(chat.msgs.count)
        for m in chat.msgs {
            let base = importBase(peer: peer, chat: chat, msg: m)
            let n = seen[base] ?? 0
            seen[base] = n + 1
            out.append(importId(base: base, occurrence: n))
        }
        return out
    }

    /// What one message says, in the words the id is made of.
    public static func importBase(peer: String, chat: ImportChat, msg: ImportMsg) -> String {
        "\(chat.source.rawValue)|\(peer)|\(Int64(msg.ts))|\(msg.sender)|\(msg.text)|\(msg.media?.kind.rawValue ?? "")|\(msg.media?.file ?? "")"
    }

    /// The id of one message: the first 16 bytes of the hash of what it says.
    public static func importId(base: String, occurrence: Int) -> String {
        let digest = SHA256.hash(data: Data("cha7-import-v1|\(base)|\(occurrence)".utf8))
        return Base64URL.encode(Data(digest.prefix(16)))
    }

    /// The text of a file the export left out (the web`s `missingLabel`).
    public static func missingLabel(_ kind: ImportMedia.Kind) -> String {
        let what: String
        switch kind {
        case .image: what = "Photo"
        case .video: what = "Video"
        case .audio: what = "Audio"
        case .file: what = "File"
        }
        return "_\(what) not in the export_"
    }

    /// The media of an imported message (the web's `importHistory`).
    ///
    /// The file is one of the export's own, so it is never uploaded: the row
    /// says the file is here and it never goes to the server.
    public struct ImportedMedia: Sendable, Equatable {
        /// The media of the row.
        public var meta: MediaMeta
        /// The kind of the row (a media one).
        public var kind: MessageKind

        public init(meta: MediaMeta, kind: MessageKind) {
            self.meta = meta
            self.kind = kind
        }
    }

    /// The media of an imported message (the web's `importHistory`).
    ///
    /// - Parameters:
    ///   - kind: what the attachment is: an image or an audio (the web
    ///     keeps only those two; the rest stays a note).
    ///   - mime: the type of the file, one of the ones of that kind.
    ///   - size: how many bytes the file has.
    ///   - ref: the reference the file is stored under.
    ///   - w: the width in px (an image).
    ///   - h: the height in px (an image).
    ///   - dur: the length in seconds (an audio).
    public static func importedMedia(kind: ImportMedia.Kind, mime: String, size: Int,
                                     ref: BlobRef, w: Double?, h: Double?,
                                     dur: Double?) -> ImportedMedia {
        let mediaKind: MediaKind = kind == .image ? .image : .audio
        var meta = MediaMeta(id: ref.id, key: ref.key, nb: ref.nb, n: ref.n,
                             size: size, kind: mediaKind, mime: mime,
                             have: true, uploaded: true)
        if mediaKind == .image, let w, let h { meta.w = w; meta.h = h }
        if mediaKind == .audio, let dur { meta.dur = dur }
        // A voice note (.opus / .ogg) shows as a voice message; any other
        // audio file as "Audio".
        if mediaKind == .audio, mime != "audio/ogg" { meta.fname = "Audio" }
        return ImportedMedia(meta: meta, kind: MessageKind(rawValue: mediaKind.rawValue) ?? .text)
    }

    /// The image types cha7 can show, by file name.
    public static func imageMime(_ file: String) -> String? {
        let f = file.lowercased()
        if f.hasSuffix(".jpg") || f.hasSuffix(".jpeg") { return "image/jpeg" }
        if f.hasSuffix(".png") { return "image/png" }
        if f.hasSuffix(".webp") { return "image/webp" }
        if f.hasSuffix(".gif") { return "image/gif" }
        return nil
    }

    /// The audio types cha7 can play, by file name.
    public static func audioMime(_ file: String) -> String? {
        let f = file.lowercased()
        if f.hasSuffix(".opus") || f.hasSuffix(".ogg") || f.hasSuffix(".oga") { return "audio/ogg" }
        if f.hasSuffix(".m4a") { return "audio/x-m4a" }
        if f.hasSuffix(".mp3") { return "audio/mpeg" }
        if f.hasSuffix(".aac") { return "audio/aac" }
        if f.hasSuffix(".wav") { return "audio/wav" }
        return nil
    }

    // MARK: - The zip

    /// The files of a zip (the web`s `readZip`).
    ///
    /// What a file unpacks to is capped, each (`maxEntry`) and all that are
    /// read together (`maxTotal`): the sizes the zip states are not trusted,
    /// the bytes are counted as they come out.
    public static func readZip(_ bytes: [UInt8], maxEntry: Int = maxZipEntry,
                               maxTotal: Int = maxZipTotal) throws -> [ImportZipEntry] {
        let budget = ImportBudget(maxTotal: maxTotal)
        // The end of the central directory: the last 0x06054b50 within the last 64 KB.
        var eocd = -1
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 65_557)
        while i >= floor {
            if u32(bytes, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ImportError.damagedZip }
        let count = Int(u16(bytes, eocd + 10))
        let offset = u32(bytes, eocd + 16)
        guard offset != 0xFFFF_FFFF, count != 0xFFFF else { throw ImportError.zipTooBig }
        var p = Int(offset)
        var out: [ImportZipEntry] = []
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(bytes, p) == 0x02014b50 else { throw ImportError.damagedZip }
            let method = u16(bytes, p + 10)
            let size = Int(u32(bytes, p + 20))
            let nameLen = Int(u16(bytes, p + 28))
            let extraLen = Int(u16(bytes, p + 30))
            let commentLen = Int(u16(bytes, p + 32))
            let local = Int(u32(bytes, p + 42))
            guard p + 46 + nameLen <= bytes.count else { throw ImportError.damagedZip }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue }   // a folder
            guard local + 30 <= bytes.count, u32(bytes, local) == 0x04034b50 else { throw ImportError.damagedZip }
            let start = local + 30 + Int(u16(bytes, local + 26)) + Int(u16(bytes, local + 28))
            guard start >= 0, start + size <= bytes.count else { throw ImportError.damagedZip }
            let payload = Data(bytes[start..<(start + size)])
            out.append(ImportZipEntry(name: name, method: method, payload: payload, size: size,
                                      budget: budget, maxEntry: maxEntry))
        }
        return out
    }

    /// The bytes of a deflate stream, uncompressed (the system`s zlib, raw).
    static func inflate(_ data: Data, limit: Int) throws -> Data {
        var stream = z_stream()
        // -15: the raw deflate, with no zlib wrapper around it.
        let started = ZLIB_VERSION.withCString { version in
            inflateInit2_(&stream, -15, version, Int32(MemoryLayout<z_stream>.size))
        }
        guard started == Z_OK else { throw ImportError.damagedZip }
        defer { inflateEnd(&stream) }

        var out = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)

        let ok: Bool = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(raw.count)
            repeat {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { bp -> Int32 in
                    stream.next_out = bp.baseAddress
                    stream.avail_out = uInt(chunk)
                    let s = zlib.inflate(&stream, Z_NO_FLUSH)
                    if s == Z_OK || s == Z_STREAM_END {
                        out.append(contentsOf: bp[0..<(chunk - Int(stream.avail_out))])
                    }
                    return s
                }
                if out.count > limit { return false }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return false }
            } while stream.avail_in > 0
            return true
        }
        guard ok else { throw ImportError.damagedZip }
        return out
    }

    private static func u16(_ b: [UInt8], _ o: Int) -> UInt16 {
        guard o >= 0, o + 2 <= b.count else { return 0 }
        return UInt16(b[o]) | UInt16(b[o + 1]) << 8
    }

    private static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }

    /// Whether the name is the result.json of a Telegram export.
    static func isResultJSON(_ name: String) -> Bool {
        let n = name.lowercased()
        guard n.hasSuffix("result.json") else { return false }
        let before = n.dropLast("result.json".count)
        return before.isEmpty || before.hasSuffix("/")
    }

    /// Whether the name is a chat file of a WhatsApp export.
    static func isChatFile(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasSuffix(".txt") || n.hasSuffix(".md")
    }

    // MARK: - WhatsApp

    /// A row of a WhatsApp .txt, before the order of the dates is decided.
    private struct WaRow {
        var a = 0, b = 0, c = 0
        var h = 0, m = 0, s = 0
        var ampm = ""
        var sender = ""
        var text = ""
    }

    /// The day / month / year order of a WhatsApp export.
    private enum DateOrder { case dmy, mdy, ymd }

    /// The invisible marks WhatsApp puts around names and times, and the
    /// spaces it writes that are not spaces.
    private static func clean(_ s: String) -> String {
        var out = String()
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
                continue
            case 0x00A0, 0x202F:
                out.append(" ")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// The day / month / year order, decided from the whole file.
    private static func dateOrder(_ rows: [WaRow]) -> DateOrder {
        if rows.contains(where: { $0.a > 31 }) { return .ymd }
        if rows.contains(where: { $0.a > 12 }) { return .dmy }
        if rows.contains(where: { $0.b > 12 }) { return .mdy }
        return rows.contains(where: { !$0.ampm.isEmpty }) ? .mdy : .dmy
    }

    /// The moment a row says, in the local time.
    private static func waTime(_ r: WaRow, _ order: DateOrder) -> Double {
        var y = 0, mo = 0, d = 0
        switch order {
        case .dmy: y = r.c; mo = r.b; d = r.a
        case .mdy: y = r.c; mo = r.a; d = r.b
        case .ymd: y = r.a; mo = r.b; d = r.c
        }
        if y < 100 { y += 2000 }
        var h = r.h
        if !r.ampm.isEmpty {
            let pm = r.ampm.lowercased().hasPrefix("p")
            h = (h % 12) + (pm ? 12 : 0)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        var comps = DateComponents()
        comps.year = y; comps.month = mo; comps.day = d
        comps.hour = h; comps.minute = r.m; comps.second = r.s
        guard let date = cal.date(from: comps) else { return 0 }
        return date.millisSinceEpoch
    }

    /// The kind of a file, by its name.
    private static func fileKind(_ file: String) -> ImportMedia.Kind {
        let f = file.lowercased()
        if f.hasSuffix(".jpg") || f.hasSuffix(".jpeg") || f.hasSuffix(".png")
            || f.hasSuffix(".webp") || f.hasSuffix(".heic") { return .image }
        if f.hasSuffix(".mp4") || f.hasSuffix(".mov") || f.hasSuffix(".3gp") { return .video }
        if f.hasSuffix(".opus") || f.hasSuffix(".ogg") || f.hasSuffix(".m4a")
            || f.hasSuffix(".mp3") || f.hasSuffix(".aac") || f.hasSuffix(".wav") { return .audio }
        return .file
    }

    /// The media of a WhatsApp message, and the text that is left.
    ///
    /// The iPhone writes `<attached: 00000012-PHOTO-....jpg>`, the Android
    /// `IMG-20261116-WA0003.jpg (file attached)`. A caption may follow on the
    /// next lines: it stays the text of the message.
    private static func waMedia(_ text: String) -> (ImportMedia, String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = t.components(separatedBy: "\n")
        let head = (lines.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let g = firstMatch(waAttached, head), let file = g.at(1) {
            return (ImportMedia(kind: fileKind(file), file: file), rest)
        }
        if let g = firstMatch(waFileAttached, head), let file = g.at(1) {
            return (ImportMedia(kind: fileKind(file), file: file), rest)
        }
        for (re, kind) in waMediaKinds where matches(re, t) {
            return (ImportMedia(kind: kind), "")
        }
        return nil
    }

    /// The messages of a WhatsApp .txt (the web`s `parseWhatsAppTxt`).
    public static func parseWhatsAppTxt(_ input: String) -> [ImportMsg] {
        var rows: [WaRow] = []
        for raw in Importer.lines(of: input) {
            let line = clean(raw)
            if let g = firstMatch(waLine, line), let a = g.int(1), let b = g.int(2),
               let c = g.int(3), let h = g.int(4), let mi = g.int(5) {
                var row = WaRow()
                row.a = a; row.b = b; row.c = c; row.h = h; row.m = mi
                row.s = g.int(6) ?? 0
                row.ampm = (g.at(7) ?? "").replacingOccurrences(of: ".", with: "")
                    .replacingOccurrences(of: " ", with: "")
                row.sender = (g.at(8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                row.text = g.at(9) ?? ""
                rows.append(row)
            } else if !rows.isEmpty {
                // A message over several lines.
                rows[rows.count - 1].text += "\n" + line
            }
            // The lines before the first message (WhatsApp`s own header) are skipped.
        }
        let order = dateOrder(rows)
        var out: [ImportMsg] = []
        for r in rows {
            var text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || matches(waSystem, text) { continue }
            var edited = false
            if let g = firstMatch(waEdited, text) {
                edited = true
                text = text.replacingOccurrences(of: g.at(0) ?? "", with: "")
            }
            var media: ImportMedia? = nil
            if let (m, rest) = waMedia(text) { media = m; text = rest }
            out.append(ImportMsg(ts: waTime(r, order), sender: r.sender, text: text,
                                 media: media, edited: edited))
        }
        return out
    }

    /// The message one quotes (the web's quote of a WhatsApp .md).
    public struct ImportQuote: Sendable, Equatable {
        /// Who wrote the quoted message.
        public var sender: String
        /// What it said.
        public var text: String
        public init(sender: String, text: String) { self.sender = sender; self.text = text }
    }

    /// A message of a WhatsApp .md.
    public struct ImportMdMsg: Sendable, Equatable {
        /// The day (from the heading) plus the minute.
        public var ts: Double = 0
        public var sender: String = ""
        public var text: String = ""
        public var media: ImportMedia?
        /// The message this one quotes.
        public var quote: ImportQuote?
    }

    /// The messages of a WhatsApp .md (WhatsApp Web`s export).
    public static func parseWhatsAppMd(_ input: String) -> [ImportMdMsg] {
        var out: [ImportMdMsg] = []
        var day: Double = 0
        var cur: ImportMdMsg? = nil
        func flush() {
            guard var c = cur else { return }
            c.text = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let (m, rest) = waMedia(c.text) { c.media = m; c.text = rest }
            if !c.text.isEmpty || c.media != nil { out.append(c) }
            cur = nil
        }
        for raw in Importer.lines(of: input) {
            let line = clean(raw)
            if let g = firstMatch(mdDay, line), let text = g.at(1) {
                flush()
                day = dayStart(text) ?? 0
                continue
            }
            if let g = firstMatch(mdMsg, line), day != 0, let h = g.int(1), let mi = g.int(2) {
                flush()
                var hour = h
                if let ap = g.at(3) {
                    hour = (hour % 12) + (ap.lowercased().hasPrefix("p") ? 12 : 0)
                }
                var c = ImportMdMsg()
                c.ts = day + Double(hour) * 3_600_000 + Double(mi) * 60_000
                c.sender = (g.at(4) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                c.text = g.at(5) ?? ""
                cur = c
                continue
            }
            guard var c = cur else { continue }
            if line == "---" {
                flush()
                continue
            }
            if let g = firstMatch(mdQuote, line), c.quote == nil,
               c.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                c.quote = ImportQuote(sender: (g.at(1) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                    text: (g.at(2) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                cur = c
                continue
            }
            c.text += (c.text.isEmpty ? "" : "\n") + line
            cur = c
        }
        flush()
        return out
    }

    /// The midnight of a day the export names ("November 16, 2026").
    private static func dayStart(_ text: String) -> Double? {
        for f in dayFormatters {
            guard let d = f.date(from: text) else { continue }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            return cal.startOfDay(for: d).millisSinceEpoch
        }
        return nil
    }

    /// The chat of a WhatsApp export (the web`s `parseWhatsApp`).
    ///
    /// The .txt (if any) with the replies the .md (if any) adds.
    public static func parseWhatsApp(txt: String?, md: String?) -> ImportChat {
        let mdMsgs = md.map { parseWhatsAppMd($0) } ?? []
        var msgs: [ImportMsg]
        if let txt {
            msgs = parseWhatsAppTxt(txt)
            // The .md`s quotes: the same sender, the same minute, the same text.
            var from = 0
            for q in mdMsgs {
                guard let quote = q.quote else { continue }
                var i = from
                while i < msgs.count {
                    let m = msgs[i]
                    let sameMinute = Int(m.ts / 60_000) == Int(q.ts / 60_000)
                    if sameMinute && m.sender == q.sender
                        && (m.text.trimmingCharacters(in: .whitespacesAndNewlines) == q.text
                            || (m.media != nil && q.media != nil)) {
                        if let at = findQuoted(msgs, i, quote) { msgs[i].replyTo = at }
                        from = i + 1
                        break
                    }
                    i += 1
                }
            }
        } else {
            // Only the .md: minutes, so the file`s order inside a minute is kept.
            msgs = mdMsgs.enumerated().map { i, m in
                ImportMsg(ts: m.ts + Double(i % 60_000), sender: m.sender, text: m.text, media: m.media)
            }
            for (i, m) in mdMsgs.enumerated() {
                guard let quote = m.quote else { continue }
                if let at = findQuoted(msgs, i, quote) { msgs[i].replyTo = at }
            }
        }
        return finish(.whatsapp, msgs, name: { $0 }, isMe: { $0.lowercased() == "you" })
    }

    /// The message a quote points to: the latest earlier one by that sender
    /// whose text starts with the quote.
    private static func findQuoted(_ msgs: [ImportMsg], _ before: Int,
                                   _ quote: ImportQuote) -> Int? {
        var t = quote.text
        if t.hasSuffix("…") { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        let mediaWords = ["image", "photo", "video", "audio", "sticker", "gif", "document"]
        let isMedia = mediaWords.contains(t.lowercased())
        var i = before - 1
        while i >= 0 {
            let m = msgs[i]
            if m.sender == quote.sender {
                if isMedia {
                    if m.media != nil { return i }
                } else if !m.text.isEmpty && (m.text.hasPrefix(t) || t.hasPrefix(m.text)) {
                    return i
                }
            }
            i -= 1
        }
        return nil
    }

    // MARK: - Telegram

    /// Telegram`s text pieces, as the chat shows them (the web`s `tgText`).
    ///
    /// The export keeps the pieces of a message apart (the bold, the code,
    /// the link); this puts them back together, with the markers the chat
    /// understands.
    static func telegramText(_ m: JSONValue) -> String {
        var parts: [(type: String, text: String)] = []
        if let ents = m["text_entities"]?.arrayValue {
            for e in ents {
                parts.append((e["type"]?.stringValue ?? "plain", e["text"]?.stringValue ?? ""))
            }
        } else if let arr = m["text"]?.arrayValue {
            for p in arr {
                if let s = p.stringValue {
                    parts.append(("plain", s))
                } else {
                    parts.append((p["type"]?.stringValue ?? "plain", p["text"]?.stringValue ?? ""))
                }
            }
        } else {
            parts.append(("plain", m["text"]?.stringValue ?? ""))
        }
        var out = ""
        for p in parts {
            let t = p.text
            if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out += t
                continue
            }
            switch p.type {
            case "bold": out += "**" + t + "**"
            case "italic": out += "_" + t + "_"
            case "strikethrough": out += "~~" + t + "~~"
            case "code", "pre":
                if t.contains("\n") {
                    out += "\n```\n" + Importer.trimNewlines(t) + "\n```\n"
                } else {
                    out += "`" + t + "`"
                }
            default: out += t
            }
        }
        return out
    }

    /// The chat of a Telegram export (the web`s `parseTelegram`).
    public static func parseTelegram(_ json: JSONValue) throws -> ImportChat {
        guard let messages = json["messages"]?.arrayValue else { throw ImportError.notTelegram }
        guard json["type"]?.stringValue == "personal_chat" else { throw ImportError.notPersonalChat }
        let them = "user" + (json["id"]?.stringValue ?? (json["id"]?.intValue.map { String($0) } ?? ""))
        var names: [String: String] = [:]
        var byTgId: [Int: Int] = [:]
        var msgs: [ImportMsg] = []
        var replies: [(at: Int, tgId: Int)] = []
        for m in messages {
            guard m["type"]?.stringValue == "message", let fromId = m["from_id"]?.stringValue else { continue }
            guard let ts = telegramTime(m) else { continue }
            if let from = m["from"]?.stringValue, names[fromId] == nil { names[fromId] = from }
            let text = telegramText(m)
            var media: ImportMedia?
            if let photo = m["photo"]?.stringValue {
                media = ImportMedia(kind: .image,
                                    file: photo.hasPrefix("(") ? nil : photo,
                                    w: m["width"]?.numberValue, h: m["height"]?.numberValue)
            } else if m["file"]?.stringValue != nil || m["media_type"]?.stringValue != nil {
                let mt = m["media_type"]?.stringValue ?? m["mime_type"]?.stringValue ?? ""
                let kind: ImportMedia.Kind
                if mt.contains("video") || mt.contains("animation") { kind = .video }
                else if mt.contains("audio") || mt.contains("voice") { kind = .audio }
                else if mt.hasPrefix("image/") { kind = .image }
                else { kind = .file }
                var file: String? = nil
                if let f = m["file"]?.stringValue, !f.hasPrefix("(") { file = f }
                media = ImportMedia(kind: kind, file: file, dur: m["duration_seconds"]?.numberValue)
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && media == nil { continue }
            var reacts: [ImportReaction] = []
            for r in m["reactions"]?.arrayValue ?? [] {
                let e = (r["emoji"]?.stringValue ?? "").replacingOccurrences(of: "\u{FE0F}", with: "")
                guard let known = reactions.first(where: {
                    $0.replacingOccurrences(of: "\u{FE0F}", with: "") == e
                }) else { continue }
                for who in r["recent"]?.arrayValue ?? [] {
                    if let whoId = who["from_id"]?.stringValue {
                        reacts.append(ImportReaction(sender: whoId, emoji: known))
                    }
                }
            }
            if let tgId = m["id"]?.intValue { byTgId[Int(tgId)] = msgs.count }
            if let replied = m["reply_to_message_id"]?.intValue { replies.append((msgs.count, Int(replied))) }
            msgs.append(ImportMsg(ts: ts, sender: fromId, text: text, media: media,
                                   edited: m["edited"] != nil, reactions: reacts))
        }
        for (at, tgId) in replies {
            if let to = byTgId[tgId], to < at { msgs[at].replyTo = to }
        }
        var chat = finish(.telegram, msgs, name: { names[$0] ?? $0 }, isMe: { _ in false })
        // In a 1:1 export the other side`s id is the chat`s id: I am the other one.
        chat.me = chat.senders.first(where: { $0.id != them })?.id
        return chat
    }

    /// When a Telegram message was sent (epoch ms).
    private static func telegramTime(_ m: JSONValue) -> Double? {
        if let uni = m["date_unixtime"]?.numberValue, uni > 0 { return uni * 1000 }
        if let uni = m["date_unixtime"]?.stringValue, let d = Double(uni), d > 0 { return d * 1000 }
        guard let date = m["date"]?.stringValue else { return nil }
        return telegramDate(date)
    }

    /// The moment a Telegram date says (local time, like the web`s Date.parse).
    static func telegramDate(_ text: String) -> Double? {
        if let d = telegramDay.date(from: text) { return d.millisSinceEpoch }
        if let d = telegramMillis.date(from: text) { return d.millisSinceEpoch }
        if let d = telegramISO.date(from: text) { return d.millisSinceEpoch }
        return nil
    }

    // MARK: - What the messages make

    /// The chat the messages make: the senders with their counts, and who is
    /// me (the web`s `finish`).
    private static func finish(_ source: ImportSource, _ msgs: [ImportMsg],
                               name: (String) -> String, isMe: (String) -> Bool) -> ImportChat {
        // Sorted by the moment, and the ones that share it keep their order.
        let ordered = msgs.enumerated().sorted { a, b in
            if a.element.ts != b.element.ts { return a.element.ts < b.element.ts }
            return a.offset < b.offset
        }.map { $0.element }
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        for (i, m) in ordered.enumerated() {
            counts[m.sender, default: 0] += 1
            if firstSeen[m.sender] == nil { firstSeen[m.sender] = i }
        }
        let senders = counts.map { ImportSender(id: $0.key, name: name($0.key), count: $0.value) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return (firstSeen[a.id] ?? 0) < (firstSeen[b.id] ?? 0)
            }
        let me = senders.first(where: { isMe($0.name) })?.id
        return ImportChat(source: source, senders: senders, me: me, msgs: ordered)
    }

    // MARK: - The small helpers

    /// The lines of a text, with the line endings of every system.
    static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    /// A text without the newlines at its ends.
    static func trimNewlines(_ s: String) -> String {
        var out = s
        while out.hasPrefix("\n") { out.removeFirst() }
        while out.hasSuffix("\n") { out.removeLast() }
        return out
    }
}

// MARK: - The matches

/// One match of a pattern, with its groups.
private struct MatchGroups {
    let text: [String?]
    func at(_ i: Int) -> String? {
        guard i >= 0, i < text.count else { return nil }
        return text[i]
    }
    func int(_ i: Int) -> Int? { at(i).flatMap { Int($0) } }
}

/// The first match of a pattern in a line, or nil.
private func firstMatch(_ re: NSRegularExpression, _ line: String) -> MatchGroups? {
    let ns = line as NSString
    guard let m = re.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else {
        return nil
    }
    var out: [String?] = []
    for i in 0..<m.numberOfRanges {
        let r = m.range(at: i)
        out.append(r.location == NSNotFound ? nil : ns.substring(with: r))
    }
    return MatchGroups(text: out)
}

/// Whether a pattern matches somewhere in a line.
private func matches(_ re: NSRegularExpression, _ line: String) -> Bool {
    let ns = line as NSString
    return re.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) != nil
}