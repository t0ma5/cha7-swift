// The rules of the calls, the pure part.

// The web client has these in `web/src/lib/rtc.ts` and
// `web/src/lib/groupcall.ts`: the SDP that leaves when only a relay is
// allowed, who can call a group, which of two offers stands when both sides
// offer at once, who is speaking, and the line the chat shows afterwards.
// They are here because they must be the same as the web's, byte for byte,
// and because they can be checked without a camera: the connections
// themselves are the app's business (`Cha7App/RTC.swift`).

import Foundation

/// How the calls reach each other.
public enum CallRelay {
    /// The direct path, with the relay as a fallback.
    case direct
    /// Only through the relay: no address of this machine leaves.
    case only
}

/// The SDP that goes out, or nil when there is nothing to send.
///
/// Relay only: the browser offers relay candidates only, but this does not
/// depend on it. Every other candidate line is dropped, the related address
/// of a relay candidate (raddr, which can be my public IP) is blanked, and
/// so is the connection address. nil when no relay candidate is left: then
/// nothing goes out.
public func outgoingSdp(_ sdp: String, relay: CallRelay) -> String? {
    guard relay == .only else { return sdp }
    var relays = 0
    var out: [String] = []
    for line in sdp.components(separatedBy: "\r\n").filter({ !$0.isEmpty }) {
        if line.hasPrefix("a=candidate:") {
            // Only the relay ones, and without the address behind them.
            guard line.contains(" typ relay") || line.hasSuffix(" typ relay") else { continue }
            relays += 1
            out.append(replacingRaddr(line))
        } else if line.hasPrefix("c=IN IP4 ") {
            out.append("c=IN IP4 0.0.0.0")
        } else if line.hasPrefix("c=IN IP6 ") {
            out.append("c=IN IP6 ::")
        } else if line.hasPrefix("a=rtcp:") {
            out.append(replacingRtcpAddress(line))
        } else {
            out.append(line)
        }
    }
    guard relays > 0 else { return nil }
    return out.joined(separator: "\r\n") + "\r\n"
}

/// The related address of a relay candidate: blanked, because it can be
/// this machine's public IP.
private func replacingRaddr(_ line: String) -> String {
    // " raddr <address> rport <port>" -> " raddr 0.0.0.0 rport 0".
    guard let range = line.range(of: " raddr ", options: .backwards) else { return line }
    let head = String(line[line.startIndex..<range.lowerBound])
    let tail = String(line[range.upperBound...])
    // The port comes after the address: "<addr> rport <port>".
    let parts = tail.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts[1].hasPrefix("rport ") else { return line }
    return head + " raddr 0.0.0.0 rport 0"
}

/// The address of the RTCP line: blanked, for the same reason.
///
/// The web's rule: the whole " IN IP4 1.2.3.4" (or IP6) at the end becomes
/// " IN IP4 0.0.0.0".
private func replacingRtcpAddress(_ line: String) -> String {
    guard let range = line.range(of: " IN IP", options: .backwards) else { return line }
    let head = String(line[line.startIndex..<range.lowerBound])
    let tail = String(line[range.upperBound...])
    let parts = tail.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else { return line }
    return head + " IN IP4 0.0.0.0"
}

/// Where one connection of the mesh stands.
public enum LinkStep: String, Sendable {
    /// My offer is out.
    case offering
    /// Their offer came, my answer is being made.
    case answering
    /// The two are finding each other.
    case connecting
    /// They found each other.
    case connected
    /// They were lost and are being looked for.
    case reconnecting
}

/// Why a group cannot be called, in words for the user ("" : it can).
///
/// - Parameter listed: everyone on the group's list, the caller included.
/// - Parameter others: the members a call would go to (in the group, said
///   yes, not blocked by the caller).
public func groupCallBlock(listed: Int, others: Int) -> String {
    if listed > Cha7Protocol.groupCallMax {
        return "Group calls work with up to \(Cha7Protocol.groupCallMax) people. This group has \(listed)."
    }
    if others < 1 { return "Nobody else has joined this group yet." }
    return ""
}

/// Both sides made an offer to each other at the same moment. One has to
/// give way: the lower key's offer stands.
///
/// True if THEIR offer is the one to answer; false: mine stands and theirs
/// is dropped (they will answer mine). With no offer of mine waiting, theirs
/// always wins: they came into the call again.
public func takeTheirOffer(me: String, peer: String, mine: (out: Bool, step: LinkStep)?) -> Bool {
    guard let mine, mine.out, mine.step == .offering else { return true }
    return peer < me  // the keys are the same length, so the order is the order
}

/// A voice louder than this (0...1, as the system measures it) counts as
/// speaking.
public let speakLevel = 0.02
/// ... and for this long after the last loud moment, so the mark does not
/// flicker between words.
public let speakHoldMs: Double = 700

/// When this voice was last loud, after one more measurement.
public func loudAt(was: Double, level: Double?, now: Double) -> Double {
    guard let level, level >= speakLevel else { return was }
    return now
}

/// Whether this voice is speaking right now.
public func isSpeaking(lastLoud: Double, now: Double) -> Bool {
    lastLoud > 0 && (now - lastLoud) < speakHoldMs
}

/// How long a group call rings here: what is left of the minute since the
/// server took the ring, never under a few seconds.
public func ringLeft(age: Double) -> Double {
    max(Cha7Protocol.callMinRingMs, Cha7Protocol.callRingMs - age)
}

/// "4 min", "1 min", "40 s": how long a call was, for the line in the chat.
public func callLength(secs: Double) -> String {
    let s = max(0, (secs).rounded())
    if s < 60 { return "\(Int(s)) s" }
    return "\(Int((s / 60).rounded())) min"
}

/// "4:07", "0:42": how long a call was, the way the chat shows it after a
/// call of two people (the web's fmtDur).
public func callDuration(secs: Double) -> String {
    let s = max(0, Int(secs))
    return "\(s / 60):\(String(format: "%02d", s % 60))"
}

/// A call this device heard of is taken to be over after this long without
/// news (it can still be started anew).
public let liveMaxMs: Double = 6 * 3600_000

/// Whether a call in this group is on, as far as this device heard.
public func stillLive(since: Double?, now: Double) -> Bool {
    guard let since else { return false }
    return now - since < liveMaxMs
}
