// Frames on the data channel of a P2P chat (a nearby one).
// Mirrors web/src/lib/p2pwire.ts.
//
//   {t:'msg', id, text, ts, re?}   one text message; `re`: the id of the
//                                   message it replies to
//   {t:'file', id, kind, mime, size, name, w?, h?, dur?, wave?, re?}
//                                   a file starts (kind: image, audio, video
//                                   or file); its bytes follow as binary
//                                   frames. `wave`: a recorded voice note's
//                                   waveform
//   <binary, up to 16 KB>          the next bytes of that file
//   {t:'ack', id}                 that message arrived (a file: all of it)
//   {t:'react', id, e}            my reaction to that message ('' takes it
//                                   back)
//   {t:'end'}                     the other side closed the chat
//
// One file at a time per side, so the binary frames always belong to the last
// `file` frame. Pure functions, so the checks can be unit-tested without
// WebRTC.

import Foundation

/// The most one frame may be (the web P2P_MAX_FRAME_CHARS).
public let p2pMaxFrameChars = 32 * 1024

/// The most one file may be (the web P2P_MAX_FILE_BYTES).
public let p2pMaxFileBytes = 25 * 1024 * 1024

/// One binary frame of a file (the web P2P_CHUNK_BYTES): small enough for
/// every browser's data channel.
public let p2pChunkBytes = 16 * 1024

/// One frame on the channel of a P2P chat.
public enum P2pFrame: Sendable, Equatable {
    /// A text message of the chat.
    case message(id: String, text: String, ts: Int64, re: String?)
    /// A file starts: its bytes follow as binary frames.
    case file(P2pFileHead)
    /// That message arrived.
    case ack(id: String)
    /// My reaction to a message (an empty one takes it back).
    case react(id: String, e: String)
    /// The chat is over.
    case end
    /// The other side is typing (or stopped). This frame is the app own: the
    /// web has no typing frame, and ignores this one.
    case typing(Bool)
}

/// What a file frame announces (the web's P2pFileHead).
///
/// The mime is one of a fixed list per kind, never the file's own claim, and
/// the name comes back cleaned: the same name on both sides.
public struct P2pFileHead: Sendable, Equatable {
    /// The id of the message the file is in.
    public var id: String
    /// What the file is: an image, an audio, a video or any other file.
    public var kind: MediaKind
    /// The type, one of the ones of that kind.
    public var mime: String
    /// The bytes that follow.
    public var size: Int
    /// The name, cleaned.
    public var name: String
    /// The size in px (a video always has both).
    public var w: Int?
    /// The size in px (a video always has both).
    public var h: Int?
    /// The length in seconds (an audio or a video).
    public var dur: Int?
    /// A recorded voice note's waveform (an audio only).
    public var wave: String?
    /// The id of the message this one replies to.
    public var re: String?

    public init(id: String, kind: MediaKind, mime: String, size: Int, name: String,
                w: Int? = nil, h: Int? = nil, dur: Int? = nil, wave: String? = nil, re: String? = nil) {
        self.id = id
        self.kind = kind
        self.mime = mime
        self.size = size
        self.name = name
        self.w = w
        self.h = h
        self.dur = dur
        self.wave = wave
        self.re = re
    }
}

/// The types a kind may carry (the web's lists: one per kind, and the
/// "other file" one for a file).
public func p2pMimes(for kind: MediaKind) -> [String] {
    switch kind {
    case .image: return Cha7Protocol.imageMimes
    case .audio: return Cha7Protocol.audioMimes
    case .video: return Cha7Protocol.videoMimes
    case .file: return [Cha7Protocol.fileMime]
    }
}

/// The strict check of a file header (sent or received); the name comes back
/// cleaned. nil if anything is off (the web's fileHead).
public func p2pFileHead(_ o: JSONValue) -> P2pFileHead? {
    guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
    guard let kindText = o["kind"]?.stringValue, let kind = MediaKind(rawValue: kindText) else { return nil }
    guard let mime = o["mime"]?.stringValue, p2pMimes(for: kind).contains(mime) else { return nil }
    guard let size = o["size"]?.intValue, size >= 1, size <= p2pMaxFileBytes else { return nil }
    guard let rawName = o["name"]?.stringValue, rawName.utf16.count <= 1000 else { return nil }
    let image = kind == .image
    let video = kind == .video
    // A video (re-encoded by the sender's app) says its size on screen,
    // within what the app encodes.
    if video {
        guard let w = o["w"]?.intValue, w >= 2, w <= Cha7Protocol.maxVideoSide else { return nil }
        guard let h = o["h"]?.intValue, h >= 2, h <= Cha7Protocol.maxVideoSide else { return nil }
    }
    var w: Int?
    if o["w"] != nil {
        guard (image || video), let value = o["w"]?.intValue, value >= 1, value <= 20000 else { return nil }
        w = Int(value)
    }
    var h: Int?
    if o["h"] != nil {
        guard (image || video), let value = o["h"]?.intValue, value >= 1, value <= 20000 else { return nil }
        h = Int(value)
    }
    var dur: Int?
    if o["dur"] != nil {
        guard (kind == .audio || video), let value = o["dur"]?.intValue, value >= 0, value <= 24 * 3600 else { return nil }
        dur = Int(value)
    }
    var wave: String?
    if o["wave"] != nil {
        guard kind == .audio, let value = o["wave"]?.stringValue, Cha7Wave.isWellFormed(value) else { return nil }
        wave = value
    }
    var re: String?
    if o["re"] != nil {
        guard let value = o["re"]?.stringValue, FieldPattern.isMsgId(value), value != id else { return nil }
        re = value
    }
    return P2pFileHead(id: id, kind: kind, mime: mime, size: Int(size), name: Names.cleanFileName(rawName),
                       w: w, h: h, dur: dur, wave: wave, re: re)
}

/// The head as the object the check reads (the web's `{...f}`).
private func p2pFileObject(_ head: P2pFileHead) -> JSONValue {
    var kv: [(key: String, value: JSONValue)] = []
    kv.append(("id", .string(head.id)))
    kv.append(("kind", .string(head.kind.rawValue)))
    kv.append(("mime", .string(head.mime)))
    kv.append(("size", .number(Double(head.size))))
    kv.append(("name", .string(head.name)))
    if let w = head.w { kv.append(("w", .number(Double(w)))) }
    if let h = head.h { kv.append(("h", .number(Double(h)))) }
    if let dur = head.dur { kv.append(("dur", .number(Double(dur)))) }
    if let wave = head.wave { kv.append(("wave", .string(wave))) }
    if let re = head.re { kv.append(("re", .string(re))) }
    return .object(kv)
}

/// The frame as it travels. nil when it can not go (empty, over a limit,
/// a type not allowed, or too big once escaped).
public func p2pEncodeFrame(_ frame: P2pFrame) -> String? {
    var kv: [(key: String, value: JSONValue)] = []
    switch frame {
    case .message(let id, let text, let ts, let re):
        guard FieldPattern.isMsgId(id) else { return nil }
        let n = text.utf8.count
        guard n > 0, n <= Cha7Protocol.maxTextBytes else { return nil }
        guard ts > 0 else { return nil }
        if let re {
            guard FieldPattern.isMsgId(re), re != id else { return nil }
        }
        kv.append(("t", .string("msg")))
        kv.append(("id", .string(id)))
        kv.append(("text", .string(text)))
        kv.append(("ts", .number(Double(ts))))
        if let re { kv.append(("re", .string(re))) }
    case .file(let head):
        // The same strict check as the one that reads a header, so what goes
        // out is what the other side will accept.
        guard let checked = p2pFileHead(p2pFileObject(head)) else { return nil }
        kv.append(("t", .string("file")))
        kv.append(("id", .string(checked.id)))
        kv.append(("kind", .string(checked.kind.rawValue)))
        kv.append(("mime", .string(checked.mime)))
        kv.append(("size", .number(Double(checked.size))))
        kv.append(("name", .string(checked.name)))
        if let w = checked.w { kv.append(("w", .number(Double(w)))) }
        if let h = checked.h { kv.append(("h", .number(Double(h)))) }
        if let dur = checked.dur { kv.append(("dur", .number(Double(dur)))) }
        if let wave = checked.wave { kv.append(("wave", .string(wave))) }
        if let re = checked.re { kv.append(("re", .string(re))) }
    case .ack(let id):
        guard FieldPattern.isMsgId(id) else { return nil }
        kv.append(("t", .string("ack")))
        kv.append(("id", .string(id)))
    case .react(let id, let e):
        guard FieldPattern.isMsgId(id) else { return nil }
        guard e.isEmpty || reactions.contains(e) else { return nil }
        kv.append(("t", .string("react")))
        kv.append(("id", .string(id)))
        kv.append(("e", .string(e)))
    case .end:
        kv.append(("t", .string("end")))
    case .typing(let on):
        kv.append(("t", .string("typing")))
        kv.append(("on", .bool(on)))
    }
    let text = JSONValue.stringify(JSONValue.object(kv))
    guard text.utf16.count <= p2pMaxFrameChars else { return nil }
    return text
}

/// The strict reading of a frame that arrived. Anything else is nil and
/// ignored.
public func p2pParseFrame(_ text: String) -> P2pFrame? {
    guard text.utf16.count <= p2pMaxFrameChars else { return nil }
    guard let root = JSONValue.tryParse(text), case .object(let kv) = root else { return nil }
    var t: String?
    var id: String?
    var body: String?
    var ts: Int64?
    var re: String?
    var e: String?
    var on: Bool?
    for (key, value) in kv {
        switch key {
        case "t": t = value.stringValue
        case "id": id = value.stringValue
        case "text": body = value.stringValue
        case "ts": ts = value.intValue
        case "re": re = value.stringValue
        case "e": e = value.stringValue
        case "on": on = value.boolValue
        default: break
        }
    }
    guard let t else { return nil }
    if t == "end" { return .end }
    if t == "typing" { return .typing(on ?? false) }
    if t == "file" {
        guard let head = p2pFileHead(root) else { return nil }
        return .file(head)
    }
    if t == "ack" {
        guard let id, FieldPattern.isMsgId(id) else { return nil }
        return .ack(id: id)
    }
    if t == "react" {
        guard let id, FieldPattern.isMsgId(id), let e else { return nil }
        guard e.isEmpty || reactions.contains(e) else { return nil }
        return .react(id: id, e: e)
    }
    guard t == "msg", let id, let body, let ts else { return nil }
    guard FieldPattern.isMsgId(id) else { return nil }
    let n = body.utf8.count
    guard n > 0, n <= Cha7Protocol.maxTextBytes else { return nil }
    guard ts > 0 else { return nil }
    if let re {
        guard FieldPattern.isMsgId(re), re != id else { return nil }
    }
    return .message(id: id, text: body, ts: ts, re: re)
}

// MARK: - The file that comes in

/// What came of a chunk of the file that is coming in.
public enum P2pFileAdd: Sendable, Equatable {
    /// More of the file is coming.
    case more
    /// The whole file is here.
    case done
    /// The chunk does not fit: the file is dropped.
    case bad
}

/// Puts a received file together: the announced size is set aside once, the
/// binary frames fill it in order (the web's FileAssembler).
///
/// A frame that is empty, over 16 KB or past the announced size is 'bad':
/// the file is dropped.
public final class P2pFileAssembler {
    /// The header that announced the file.
    public let head: P2pFileHead
    /// How many bytes are here.
    public private(set) var got = 0
    /// The bytes of the file, in the order they came.
    private var bytes: [UInt8]

    /// nil when the announced size is not one that can be held.
    public init?(head: P2pFileHead) {
        guard head.size > 0, head.size <= p2pMaxFileBytes else { return nil }
        self.head = head
        self.bytes = [UInt8](repeating: 0, count: head.size)
    }

    /// One binary frame of the file.
    @discardableResult
    public func add(_ chunk: Data) -> P2pFileAdd {
        let n = chunk.count
        if n == 0 || n > p2pChunkBytes || got + n > head.size { return .bad }
        bytes.replaceSubrange(got..<(got + n), with: chunk)
        got += n
        return got == head.size ? .done : .more
    }

    /// The whole file, when it is here.
    public var data: Data { Data(bytes) }
}
