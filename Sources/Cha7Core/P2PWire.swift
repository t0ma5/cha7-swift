// Frames on the data channel of a P2P chat (a nearby one).
// Mirrors web/src/lib/p2pwire.ts.
//
//   {t:'msg', id, text, ts, re?}   one text message; `re`: the id of the
//                                   message it replies to
//   {t:'ack', id}                 that message arrived
//   {t:'react', id, e}            my reaction to that message ('' takes it
//                                   back)
//   {t:'end'}                     the other side closed the chat
//
// Pure functions, so the checks can be unit-tested without WebRTC.

import Foundation

/// The most one frame may be (the web P2P_MAX_FRAME_CHARS).
public let p2pMaxFrameChars = 32 * 1024

/// One frame on the channel of a P2P chat.
public enum P2pFrame: Sendable, Equatable {
    /// A text message of the chat.
    case message(id: String, text: String, ts: Int64, re: String?)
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