// Video in a voice call (see the web's `web/src/lib/callvideo.ts`): the
// frames on the call's data channel, how much video may be sent, and
// reading the path from the statistics. Pure functions, so they are checked
// without a camera (`macos/Tests/Cha7CoreTests/CallVideoTests.swift`).
//
// Frames on the call's data channel:
//   {t:'end'}                 the other side hung up
//   {t:'cam', on, screen?}    their camera went on or off (off: show the
//                             avatar again); `screen`: what they send is
//                             their screen, not a camera
//   {t:'mute', on}            their microphone was muted or unmuted
//   {t:'sdp', type, sdp}      an offer or answer that changes the running
//                             connection (the first camera adds a video line)

import Foundation

/// One frame on the call's data channel.
public enum CallFrame: Sendable, Equatable {
    /// The other side hung up.
    case end
    /// Their camera went on or off. `screen`: what they send is a shared
    /// screen, not a camera.
    case cam(on: Bool, screen: Bool)
    /// Their microphone was muted or unmuted.
    case mute(on: Bool)
    /// An offer or an answer that changes the running connection.
    case sdp(type: CallSdpKind, sdp: String)
}

/// Which of the two a `sdp` frame carries.
public enum CallSdpKind: String, Sendable, Equatable {
    case offer
    case answer
}

/// An SDP with audio, video and the channel is a few KB; far under what one
/// data-channel message carries.
public let callMaxSdpChars = 60_000

/// The frame as it travels, or nil when it cannot go.
public func encodeCallFrame(_ frame: CallFrame) -> String? {
    var kv: [(key: String, value: JSONValue)] = []
    switch frame {
    case .end:
        kv.append(("t", .string("end")))
    case .cam(let on, let screen):
        kv.append(("t", .string("cam")))
        kv.append(("on", .bool(on)))
        if on && screen { kv.append(("screen", .bool(true))) }
    case .mute(let on):
        kv.append(("t", .string("mute")))
        kv.append(("on", .bool(on)))
    case .sdp(let type, let sdp):
        if sdp.isEmpty || sdp.count > callMaxSdpChars { return nil }
        kv.append(("t", .string("sdp")))
        kv.append(("type", .string(type.rawValue)))
        kv.append(("sdp", .string(sdp)))
    }
    return JSONValue.stringify(JSONValue.object(kv))
}

/// The strict reading of a frame that arrived. Anything else is nil and
/// ignored.
public func parseCallFrame(_ data: String) -> CallFrame? {
    guard data.count <= callMaxSdpChars + 200 else { return nil }
    guard let root = JSONValue.tryParse(data), case .object(let kv) = root else { return nil }
    var t: String?
    var on: Bool?
    var screen: Bool?
    var kind: String?
    var sdp: String?
    for (key, value) in kv {
        switch key {
        case "t": t = value.stringValue
        case "on": on = value.boolValue
        case "screen": screen = value.boolValue
        case "type": kind = value.stringValue
        case "sdp": sdp = value.stringValue
        default: break
        }
    }
    guard let t else { return nil }
    if t == "end" { return .end }
    if t == "cam" {
        guard let on else { return nil }
        // A screen that is off is just "off".
        return .cam(on: on, screen: on && screen == true)
    }
    if t == "mute" {
        guard let on else { return nil }
        return .mute(on: on)
    }
    guard t == "sdp", let kind, let sdp else { return nil }
    guard let type = CallSdpKind(rawValue: kind) else { return nil }
    guard !sdp.isEmpty, sdp.count <= callMaxSdpChars else { return nil }
    return .sdp(type: type, sdp: sdp)
}

/// The SDP of an offer or an answer inside a running call. The path is
/// already there, so no address is needed again: every candidate line is
/// dropped and the connection addresses are blanked. Nothing new about this
/// machine's network leaves (it matters with "relay only").
public func changeSdp(_ sdp: String) -> String {
    var out: [String] = []
    // The lines: a CRLF is one character in Swift (a grapheme), so the SDP is
    // cut by the text of the break, not by the character.
    var lines: [String] = []
    for piece in sdp.components(separatedBy: "\r\n") {
        lines.append(contentsOf: piece.components(separatedBy: "\n"))
    }
    for line in lines {
        if line.isEmpty || line.hasPrefix("a=candidate:") || line == "a=end-of-candidates" { continue }
        if line.hasPrefix("c=IN IP4 ") {
            out.append("c=IN IP4 0.0.0.0")
        } else if line.hasPrefix("c=IN IP6 ") {
            out.append("c=IN IP6 ::")
        } else if line.hasPrefix("a=rtcp:") {
            out.append(blankingRtcpAddress(line))
        } else {
            out.append(line)
        }
    }
    return out.joined(separator: "\r\n") + "\r\n"
}

/// The address of the RTCP line: blanked, for the same reason.
///
/// The web's rule: the whole " IN IP4 1.2.3.4" (or IP6) at the end becomes
/// " IN IP4 0.0.0.0".
private func blankingRtcpAddress(_ line: String) -> String {
    guard let range = line.range(of: " IN IP", options: .backwards) else { return line }
    let head = String(line[line.startIndex..<range.lowerBound])
    let tail = String(line[range.upperBound...])
    let parts = tail.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else { return line }
    return head + " IN IP4 0.0.0.0"
}

// MARK: - How much video

/// The most one side sends. `short` and `long`: the picture's sides in px.
public struct VideoCap: Sendable, Equatable {
    public var short: Int
    public var long: Int
    /// Bits per second.
    public var maxBitrate: Int
    public var maxFramerate: Int
    public init(short: Int, long: Int, maxBitrate: Int, maxFramerate: Int) {
        self.short = short; self.long = long
        self.maxBitrate = maxBitrate; self.maxFramerate = maxFramerate
    }
}

/// A direct path costs nothing: up to 720p at 1.5 Mbps. Never more.
public let capDirect = VideoCap(short: 720, long: 1280, maxBitrate: 1_500_000, maxFramerate: 30)
/// Through the relay (it is billed by the GB): 360p.
public let capRelayed = VideoCap(short: 360, long: 640, maxBitrate: 400_000, maxFramerate: 24)

/// A shared screen: the text has to stay readable, so more pixels and fewer
/// pictures a second than a camera, within the same bits a second.
public let screenCapDirect = VideoCap(short: 1080, long: 1920, maxBitrate: capDirect.maxBitrate, maxFramerate: 15)
/// Through the relay: 720p at 5 a second, in the camera's relay budget.
public let screenCapRelayed = VideoCap(short: 720, long: 1280, maxBitrate: capRelayed.maxBitrate, maxFramerate: 5)

/// `relayed` nil (the path is not known): the lower cap. `screen`: a shared
/// screen, not a camera.
public func videoCap(relayed: Bool?, screen: Bool = false) -> VideoCap {
    if screen { return relayed == false ? screenCapDirect : screenCapRelayed }
    return relayed == false ? capDirect : capRelayed
}

/// How much the camera's picture is shrunk before it is sent (the browser's
/// `scaleResolutionDownBy`): 1 when it fits the cap, else just enough that
/// both sides fit. A camera that did not say its size: 1.
public func scaleDown(width: Int?, height: Int?, cap: VideoCap) -> Double {
    guard let width, let height, width > 0, height > 0 else { return 1 }
    let shortSide = Double(min(width, height))
    let longSide = Double(max(width, height))
    return max(1, shortSide / Double(cap.short), longSide / Double(cap.long))
}

/// What the sender is told: how much of the picture, how many pictures a
/// second and how many bits a second.
public struct VideoEncoding: Sendable, Equatable {
    public var maxBitrate: Int
    public var maxFramerate: Int
    public var scaleResolutionDownBy: Double
    public init(maxBitrate: Int, maxFramerate: Int, scaleResolutionDownBy: Double) {
        self.maxBitrate = maxBitrate
        self.maxFramerate = maxFramerate
        self.scaleResolutionDownBy = scaleResolutionDownBy
    }
}

/// The sender settings for a camera (or a shared screen) of this size on
/// this path.
public func videoEncoding(width: Int?, height: Int?, relayed: Bool?, screen: Bool = false) -> VideoEncoding {
    let cap = videoCap(relayed: relayed, screen: screen)
    return VideoEncoding(maxBitrate: cap.maxBitrate,
                         maxFramerate: cap.maxFramerate,
                         scaleResolutionDownBy: scaleDown(width: width, height: height, cap: cap))
}

// MARK: - The path

/// Is the call going through a TURN relay? From the entries of the peer
/// connection's statistics: the candidate pair in use, and whether this
/// side or theirs is a relay address. nil: no pair in use, or the
/// statistics do not say.
///
/// - Parameter stats: the entries of `getStats()`, as they come (an object
///   per entry, with `id`, `type` and the rest).
public func pathRelayed(_ stats: [JSONValue]) -> Bool? {
    var byId: [String: JSONValue] = [:]
    for entry in stats {
        if let id = entry["id"]?.stringValue { byId[id] = entry }
    }
    var transport: JSONValue?
    var pairs: [JSONValue] = []
    for entry in stats {
        let type = entry["type"]?.stringValue
        if type == "transport", transport == nil { transport = entry }
        if type == "candidate-pair" { pairs.append(entry) }
    }
    var pair: JSONValue?
    if let transport, let pairId = transport["selectedCandidatePairId"]?.stringValue {
        pair = byId[pairId]
    }
    if pair == nil {
        pair = pairs.first { $0["selected"]?.boolValue == true }
    }
    if pair == nil {
        pair = pairs.first { $0["nominated"]?.boolValue == true && $0["state"]?.stringValue == "succeeded" }
    }
    guard let pair else { return nil }
    guard let localId = pair["localCandidateId"]?.stringValue,
          let remoteId = pair["remoteCandidateId"]?.stringValue,
          let local = byId[localId], let remote = byId[remoteId],
          let localType = local["candidateType"]?.stringValue,
          let remoteType = remote["candidateType"]?.stringValue else { return nil }
    return localType == "relay" || remoteType == "relay"
}

/// May video be sent? Not through the relay once the server's free
/// allowance for the month is used up (`relayFull`); a path that is not
/// known counts as relayed then. Direct calls always may.
public func videoAllowed(relayed: Bool?, relayFull: Bool) -> Bool {
    !relayFull || relayed == false
}
