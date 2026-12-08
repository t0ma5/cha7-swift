// Nearby: a P2P chat set up with no server at all. The two session
// descriptions travel as QR codes from screen to camera, so it works on a
// wifi or hotspot that has no internet.
//
// The web client own part is `web/src/lib/nearwire.ts`, and this is its
// port: the same compact description, the same bytes, the same tag and
// the same alphabet. A code made by the web opens in the app, and the
// other way round.
//
// A whole SDP is far too big for a QR code that scans well, so only what
// the other side can not know goes into the code: the ICE user name and
// password, the DTLS fingerprint, the DTLS role and the host
// candidates. The rest of a data-channel SDP is the same every time and
// is rebuilt here.
//
//   byte 0        version (high 4 bits), DTLS role (bits 3-2), answer (bit 0)
//   ice-ufrag     length, then 6 bits per character
//   ice-pwd       the same
//   fingerprint   32 bytes (SHA-256 of the DTLS certificate)
//   candidates    count, then per candidate: kind, address, port (2 bytes)
//   tag           16 bytes: HMAC-SHA256 under a key only the two accounts can make
//
// The tag is what makes it safe: the key comes from the two account keys
// (X25519 of mine and theirs, then HKDF), so only this contact can have
// made a code I accept, and only for me. It covers the fingerprint, so
// the channel that opens ends at that contact device and nobody else.
// An answer tag also covers the offer it answers.
//
// As text the bytes are base45 behind a prefix, all in the QR
// alphanumeric set (5.5 bits a character, where base64 in byte mode
// would take 8).
//
// Pure (no WebRTC, no DOM): the unit test runs it without a network.

import Foundation

// MARK: - The constants

/// Only this purpose uses this prefix, so no other QR code (an invite, a
/// safety number) can pass as a nearby one.
public let nearQrPrefix = "CHA7N:"

/// The version of the packed description.
private let nearVersion: UInt8 = 1

/// How many bytes the tag of a code is.
private let nearTagBytes = 16

/// More candidates would only make the code denser: one that works is
/// enough.
public let nearMaxCands = 4

/// IPv6 addresses take 16 bytes each, and a LAN nearly always has IPv4.
public let nearMaxV6 = 2

/// The label of the key the two accounts share.
private let nearKeyInfo = Data("cha7 nearby v1 key".utf8)

/// The label of the tag: the purpose is part of what is signed, so a
/// code can not be read as another kind of code.
private let nearTagInfo = Data("cha7 nearby v1 tag".utf8)

/// The characters an ICE user name or a password may hold.
private let nearIceChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

/// The alphabet of base45 (RFC 9285): digits, capitals and the few
/// punctuation marks the QR alphanumeric set allows.
private let nearBase45Chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:")

// MARK: - The description

/// One address the other side can be found at.
public struct NearCand: Sendable, Equatable {
    /// An IPv4 address, an IPv6 address, or an mDNS name ("<uuid>.local").
    public let addr: String
    public let port: Int

    public init(addr: String, port: Int) {
        self.addr = addr
        self.port = port
    }
}

/// What one side tells the other: the parts of an SDP the other side can
/// not know by itself.
public struct NearDesc: Sendable, Equatable {
    /// Whether this is an answer (and not an offer).
    public let answer: Bool
    /// The DTLS role: "actpass" in an offer, "active" or "passive" in an answer.
    public let setup: String
    /// The ICE user name.
    public let ufrag: String
    /// The ICE password.
    public let pwd: String
    /// SHA-256 of the DTLS certificate, 32 bytes.
    public let fingerprint: Data
    /// The local addresses, the ones the other side can reach.
    public let cands: [NearCand]

    public init(answer: Bool, setup: String, ufrag: String, pwd: String, fingerprint: Data, cands: [NearCand]) {
        self.answer = answer
        self.setup = setup
        self.ufrag = ufrag
        self.pwd = pwd
        self.fingerprint = fingerprint
        self.cands = cands
    }
}

/// Which of the two a code is.
public enum NearKind: String, Sendable, Equatable {
    case offer
    case answer
}

/// A code, and the bytes it is made of: an answer names the offer it
/// answers, and that offer is those bytes.
public struct NearCode: Sendable, Equatable {
    /// What the QR code holds.
    public let text: String
    /// The same as bytes: the description and the tag.
    public let bytes: Data

    public init(text: String, bytes: Data) {
        self.text = text
        self.bytes = bytes
    }
}

/// What came of reading a code.
public enum NearRead: Sendable, Equatable {
    /// The code is good: it carries this compact description.
    case ok(desc: NearDesc, bytes: Data)
    /// Not a nearby code at all.
    case other
    /// A nearby code, but not one this contact made for me (or not for the
    /// offer of mine it should answer).
    case forged
}

// MARK: - The key the two accounts share

/// The key of a nearby chat: X25519 between my account key and theirs (the
/// same Ed25519 keys contacts already know, turned into X25519 as for the
/// messages), then HKDF. Nobody else can make it.
///
/// - Parameters:
///   - mySecret: my account X25519 secret (`Identity.x25519Secret`).
///   - theirEdPub: their Ed25519 public key, 32 bytes.
/// nil: not a key.
public func nearKey(mySecret: Data, theirEdPub: Data) -> Data? {
    guard let u = Montgomery.uCoordinate(ofEdwardsKey: theirEdPub),
          let shared = Montgomery.sharedSecret(secret: mySecret, u: u)
    else { return nil }
    return Kdf.hkdfSha256(ikm: shared, info: nearKeyInfo, length: 32)
}

// MARK: - The SDP and its compact form

/// The essentials of an SDP. nil when it is not the plain one-data-channel
/// kind this describes (then the code would describe a connection that can
/// not open).
public func nearDesc(from sdp: String) -> NearDesc? {
    let lines = sdp.components(separatedBy: "\r\n").flatMap { $0.components(separatedBy: "\n") }
    // Only one media line, and it the data channel one: nothing else is
    // described here.
    let media = lines.filter { $0.hasPrefix("m=") }
    guard media.count == 1,
          media[0].hasPrefix("m=application "),
          media[0].hasSuffix(" UDP/DTLS/SCTP webrtc-datachannel")
    else { return nil }
    guard nearOnly(lines, "a=mid:") == "0" else { return nil }
    guard nearOnly(lines, "a=sctp-port:") == "5000" else { return nil }
    guard let setup = nearOnly(lines, "a=setup:"),
          setup == "actpass" || setup == "active" || setup == "passive"
    else { return nil }
    guard let ufrag = nearOnly(lines, "a=ice-ufrag:"), !ufrag.isEmpty else { return nil }
    guard let pwd = nearOnly(lines, "a=ice-pwd:"), !pwd.isEmpty else { return nil }
    guard let fingerprint = nearFingerprint(lines) else { return nil }

    // The local addresses only: the reflexive ones mean nothing on a network
    // the other side is not on, and the relayed ones are not nearby at all.
    var cands: [NearCand] = []
    for line in lines where line.hasPrefix("a=candidate:") {
        guard let cand = nearCandidate(line) else { continue }
        if !cands.contains(where: { $0.addr == cand.addr && $0.port == cand.port }) {
            cands.append(cand)
        }
    }
    // The ones most likely to work on a LAN come first, and the ones that
    // are alike keep the order they came in (the web sort is a stable one).
    cands = cands.enumerated().sorted { a, b in
        let left = nearRank(a.element.addr), right = nearRank(b.element.addr)
        return left == right ? a.offset < b.offset : left < right
    }.map { $0.element }
    // At most two IPv6 addresses: they take 16 bytes each, and a LAN
    // nearly always has IPv4.
    var v6 = 0
    var kept: [NearCand] = []
    for cand in cands {
        if nearRank(cand.addr) == 3 {
            v6 += 1
            if v6 > nearMaxV6 { continue }
        }
        kept.append(cand)
        if kept.count == nearMaxCands { break }
    }
    return NearDesc(answer: setup != "actpass", setup: setup, ufrag: ufrag, pwd: pwd,
                    fingerprint: fingerprint, cands: kept)
}

/// The full SDP of a description: what every browser writes for one data
/// channel, with the addresses of the description.
public func nearFullSdp(_ d: NearDesc) -> String {
    // Any number will do as the session id: this one is stable for a description.
    let id = d.fingerprint.prefix(6).reduce(0) { $0 * 256 + Int($1) }
    var lines = [
        "v=0",
        "o=- \(id) 2 IN IP4 127.0.0.1",
        "s=-",
        "t=0 0",
        "a=group:BUNDLE 0",
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
        "c=IN IP4 0.0.0.0",
    ]
    for (i, cand) in d.cands.enumerated() {
        let priority = 126 * 16777216 + (65535 - i) * 256 + 255
        lines.append("a=candidate:\(i + 1) 1 udp \(priority) \(cand.addr) \(cand.port) typ host")
    }
    lines.append("a=ice-ufrag:\(d.ufrag)")
    lines.append("a=ice-pwd:\(d.pwd)")
    // More candidates could still come, as far as the browser knows: it then
    // keeps trying for longer.
    lines.append("a=ice-options:trickle")
    lines.append("a=fingerprint:sha-256 \(d.fingerprint.map { String(format: "%02X", $0) }.joined(separator: ":"))")
    lines.append("a=setup:\(d.setup)")
    lines.append("a=mid:0")
    lines.append("a=sctp-port:5000")
    lines.append("a=max-message-size:262144")
    return lines.joined(separator: "\r\n") + "\r\n"
}

// MARK: - The small parts of the packing

/// The bytes of a description, without the tag.
private func nearPack(_ d: NearDesc) -> Data? {
    guard d.fingerprint.count == 32, d.cands.count <= nearMaxCands else { return nil }
    var cands = Data()
    for cand in d.cands {
        guard let bytes = nearCandBytes(cand) else { return nil }
        cands.append(bytes)
    }
    guard let ufrag = nearPackIce(d.ufrag), let pwd = nearPackIce(d.pwd) else { return nil }
    var out = Data()
    out.append((nearVersion << 4) | (UInt8(nearSetupIndex(d.setup)) << 2) | (d.answer ? 1 : 0))
    out.append(ufrag)
    out.append(pwd)
    out.append(d.fingerprint)
    // How many candidates there are (not how many bytes they take).
    out.append(UInt8(d.cands.count))
    out.append(cands)
    return out
}

/// The description from the bytes of a code. nil unless these are exactly
/// the bytes `nearPack` makes.
private func nearUnpack(_ data: Data) -> NearDesc? {
    let b = [UInt8](data)
    var at = 0
    func take(_ n: Int) -> Data? {
        guard at + n <= b.count else { return nil }
        let out = Data(b[at..<(at + n)])
        at += n
        return out
    }
    guard let head = take(1)?.first, head >> 4 == nearVersion, (head & 2) == 0 else { return nil }
    let setup = nearSetupName(Int((head >> 2) & 3))
    let answer = (head & 1) == 1
    guard let setup, (setup == "actpass") != answer else { return nil }
    guard let ufrag = nearUnpackIce(b, at: &at), let pwd = nearUnpackIce(b, at: &at) else { return nil }
    guard let fp = take(32), let count = take(1)?.first, count <= nearMaxCands else { return nil }
    var cands: [NearCand] = []
    for _ in 0..<count {
        guard let kind = take(1)?.first else { return nil }
        var addr = ""
        switch kind {
        case 0:
            guard let a = take(4) else { return nil }
            // The bytes as digits: the interpolation of a number is its
            // decimal form, not the character of that code point.
            addr = a.map { "\($0)" }.joined(separator: ".")
        case 1:
            guard let a = take(16) else { return nil }
            addr = nearV6Text(a)
        case 2:
            guard let a = take(16) else { return nil }
            let hex = a.map { String(format: "%02x", $0) }.joined()
            addr = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20)).local"
        case 3:
            guard let n = take(1)?.first, let a = take(Int(n)) else { return nil }
            addr = String(decoding: a, as: UTF8.self)
            guard nearNameLocal(addr), !nearUuidLocal(addr) else { return nil }
        default:
            return nil
        }
        guard let p = take(2) else { return nil }
        let port = (Int(p[p.startIndex]) << 8) | Int(p[p.index(after: p.startIndex)])
        guard port > 0 else { return nil }
        cands.append(NearCand(addr: addr, port: port))
    }
    guard at == b.count else { return nil }
    let desc = NearDesc(answer: answer, setup: setup, ufrag: ufrag, pwd: pwd,
                        fingerprint: fp, cands: cands)
    // One way to write each description: bytes that unpack but would pack
    // differently are not ours.
    guard let again = nearPack(desc), again.count == data.count,
          Array(again) == b else { return nil }
    return desc
}

/// The one line that starts with the prefix, when there is exactly one.
private func nearOnly(_ lines: [String], _ prefix: String) -> String? {
    let hits = lines.compactMap { line -> String? in
        guard line.hasPrefix(prefix) else { return nil }
        return String(line.dropFirst(prefix.count))
    }
    return hits.count == 1 ? hits[0] : nil
}

/// The fingerprint of the DTLS certificate, 32 bytes.
private func nearFingerprint(_ lines: [String]) -> Data? {
    let hits = lines.filter { $0.lowercased().hasPrefix("a=fingerprint:") }
    guard hits.count == 1 else { return nil }
    let parts = hits[0].split(separator: " ", maxSplits: 1)
    guard parts.count == 2, parts[0].lowercased().hasSuffix("sha-256") else { return nil }
    let hex = parts[1].replacingOccurrences(of: ":", with: "")
    guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
    var out = Data(capacity: 32)
    var at = hex.startIndex
    while at < hex.endIndex {
        let next = hex.index(at, offsetBy: 2)
        guard let byte = UInt8(hex[at..<next], radix: 16) else { return nil }
        out.append(byte)
        at = next
    }
    return out
}

/// One candidate line, when it is a host candidate this can describe.
private func nearCandidate(_ line: String) -> NearCand? {
    // a=candidate:<foundation> <component> <transport> <priority> <address> <port> typ host
    let parts = line.split(separator: " ").map(String.init)
    guard parts.count >= 8, parts[1] == "1", parts[2].lowercased() == "udp",
          parts[6].lowercased() == "typ", parts[7].lowercased() == "host"
    else { return nil }
    guard let port = Int(parts[5]), port >= 1, port <= 65535 else { return nil }
    let addr = parts[4].lowercased()
    guard nearCandBytes(NearCand(addr: addr, port: port)) != nil else { return nil }
    return NearCand(addr: addr, port: port)
}

/// Which candidates go first when there are more than fit: the ones most
/// likely to work on a LAN.
private func nearRank(_ addr: String) -> Int {
    if let v4 = nearV4Bytes(addr) {
        let a = Int(v4[0]), b = Int(v4[1])
        let lan = a == 10 || (a == 172 && b >= 16 && b < 32) || (a == 192 && b == 168) || (a == 169 && b == 254)
        return lan ? 0 : 1
    }
    return addr.hasSuffix(".local") ? 2 : 3
}

/// The bytes of one candidate: the kind, the address and the port.
private func nearCandBytes(_ cand: NearCand) -> Data? {
    let port = [UInt8(cand.port >> 8), UInt8(cand.port & 255)]
    if let v4 = nearV4Bytes(cand.addr) { return Data([0] + v4 + port) }
    if let v6 = nearV6Bytes(cand.addr) { return Data([1] + v6 + port) }
    if nearUuidLocal(cand.addr) {
        let hex = String(cand.addr.dropLast(6)).replacingOccurrences(of: "-", with: "")
        var out = Data([2])
        var at = hex.startIndex
        while at < hex.endIndex {
            let next = hex.index(at, offsetBy: 2)
            guard let byte = UInt8(hex[at..<next], radix: 16) else { return nil }
            out.append(byte)
            at = next
        }
        out.append(contentsOf: port)
        return out
    }
    if nearNameLocal(cand.addr) {
        let bytes = [UInt8](cand.addr.utf8)
        guard bytes.count <= 255 else { return nil }
        return Data([3, UInt8(bytes.count)] + bytes + port)
    }
    return nil
}

/// An IPv4 address as 4 bytes.
private func nearV4Bytes(_ addr: String) -> [UInt8]? {
    let parts = addr.split(separator: ".")
    guard parts.count == 4 else { return nil }
    var out: [UInt8] = []
    for part in parts {
        guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isNumber }),
              let n = Int(part), n <= 255
        else { return nil }
        out.append(UInt8(n))
    }
    return out
}

/// An IPv6 address as 16 bytes (with or without "::"). Not one with a zone
/// ("%wlan0"), which means nothing on another device.
private func nearV6Bytes(_ addr: String) -> [UInt8]? {
    guard !addr.contains("%"), addr.contains(":") else { return nil }
    let halves = addr.split(separator: "::", omittingEmptySubsequences: false)
    guard halves.count <= 2 else { return nil }
    let head = halves.count == 2 ? halves[0].split(separator: ":") : addr.split(separator: ":")
    let tail = halves.count == 2 ? halves[1].split(separator: ":") : []
    let gap = 8 - head.count - tail.count
    if halves.count == 2 {
        guard gap >= 1 else { return nil }
    } else {
        guard gap == 0 else { return nil }
    }
    let all = head.map(String.init) + Array(repeating: "0", count: gap) + tail.map(String.init)
    guard all.count == 8 else { return nil }
    var out = [UInt8](repeating: 0, count: 16)
    for i in 0..<8 {
        let group = all[i]
        guard !group.isEmpty, group.count <= 4, group.allSatisfy({ $0.isHexDigit }),
              let n = UInt16(group, radix: 16)
        else { return nil }
        out[2 * i] = UInt8(n >> 8)
        out[2 * i + 1] = UInt8(n & 255)
    }
    return out
}

/// The same address as text.
private func nearV6Text(_ bytes: Data) -> String {
    (0..<8).map { i in
        let n = (Int(bytes[2 * i]) << 8) | Int(bytes[2 * i + 1])
        return String(n, radix: 16)
    }.joined(separator: ":")
}

/// The random name a browser gives a host candidate: a UUID with ".local".
private func nearUuidLocal(_ addr: String) -> Bool {
    guard addr.hasSuffix(".local") else { return false }
    let groups = addr.dropLast(6).split(separator: "-")
    guard groups.count == 5 else { return false }
    let sizes = [8, 4, 4, 4, 12]
    for (i, group) in groups.enumerated() {
        guard group.count == sizes[i], group.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return false }
    }
    return true
}

/// The name of a host candidate that is not a UUID one: a name on this network.
private func nearNameLocal(_ addr: String) -> Bool {
    guard addr.hasSuffix(".local") else { return false }
    let stem = String(addr.dropLast(6))
    guard let first = stem.first, first.isASCII, first.isLowercase || first.isNumber else { return false }
    guard stem.count <= 57 else { return false }
    return stem.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "." || $0 == "-") }
}

/// An ICE user name or password (letters, digits, + and /): its length, then
/// 6 bits a character.
private func nearPackIce(_ s: String) -> Data? {
    let chars = Array(s)
    guard chars.count >= 1, chars.count <= 255 else { return nil }
    var out = Data([UInt8(chars.count)])
    var acc = 0
    var bits = 0
    for ch in chars {
        guard let v = nearIceChars.firstIndex(of: ch) else { return nil }
        acc = (acc << 6) | v
        bits += 6
        while bits >= 8 {
            bits -= 8
            out.append(UInt8((acc >> bits) & 255))
        }
        acc &= (1 << bits) - 1
    }
    if bits > 0 { out.append(UInt8((acc << (8 - bits)) & 255)) }
    return out
}

/// The same string again, from the bytes.
private func nearUnpackIce(_ b: [UInt8], at: inout Int) -> String? {
    guard at < b.count else { return nil }
    let n = Int(b[at])
    at += 1
    guard n > 0 else { return nil }
    let need = (n * 6 + 7) / 8
    guard at + need <= b.count else { return nil }
    let raw = Array(b[at..<(at + need)])
    at += need
    var out = ""
    for i in 0..<n {
        let bit = i * 6
        let high = Int(raw[bit >> 3])
        let low = (bit >> 3) + 1 < raw.count ? Int(raw[(bit >> 3) + 1]) : 0
        out.append(nearIceChars[((high << 8 | low) >> (10 - (bit & 7))) & 63])
    }
    return out
}

// MARK: - The code

/// A code, sealed: the description of this side, for the other one.
///
/// The tag covers who made the code, who it is for, the description, and
/// (for an answer) the offer it answers.
///
/// - Parameters:
///   - desc: the description of this side.
///   - key: the key the two accounts share (32 bytes).
///   - from: my account key, 32 bytes.
///   - to: their account key, 32 bytes.
///   - offer: the bytes of the offer an answer answers. nil for an offer;
///     an answer without one is not made.
/// nil: the code could not be sealed.
public func sealNear(_ desc: NearDesc, key: Data, from: Data, to: Data, offer: Data?) -> NearCode? {
    guard key.count == 32, from.count == 32, to.count == 32 else { return nil }
    guard desc.answer == (offer != nil) else { return nil }
    guard let body = nearPack(desc) else { return nil }
    let tag = nearTag(key: key, from: from, to: to, body: body, offer: offer)
    var bytes = body
    bytes.append(tag)
    return NearCode(text: nearQrPrefix + nearBase45(bytes), bytes: bytes)
}

/// Reads a code that the other side made for me. Nothing of a code is
/// trusted before its tag is checked.
///
/// - Parameters:
///   - text: the code, as it was scanned or pasted.
///   - key: the key the two accounts share (32 bytes).
///   - from: their account key, 32 bytes.
///   - to: my account key, 32 bytes.
///   - offer: the bytes of my own offer, when the code should be the
///     answer to it. nil when an offer is what is expected.
public func openNear(_ text: String, key: Data, from: Data, to: Data, offer: Data?) -> NearRead {
    guard let bytes = nearCodeBytes(text) else { return .other }
    guard bytes.count > nearTagBytes else { return .other }
    let body = Data(bytes.prefix(bytes.count - nearTagBytes))
    guard let desc = nearUnpack(body) else { return .other }
    // An answer to another offer is not the answer to this one.
    guard desc.answer == (offer != nil) else { return .forged }
    let want = nearTag(key: key, from: from, to: to, body: body, offer: offer)
    let got = Data(bytes.suffix(nearTagBytes))
    guard nearSameBytes(want, got) else { return .forged }
    return .ok(desc: desc, bytes: bytes)
}

/// Which of the two a code is, read without any key: only to choose what to
/// say about it.
public func nearKind(_ text: String) -> NearKind? {
    guard let bytes = nearCodeBytes(text), bytes.count > nearTagBytes else { return nil }
    let body = Data(bytes.prefix(bytes.count - nearTagBytes))
    guard let desc = nearUnpack(body) else { return nil }
    return desc.answer ? .answer : .offer
}

/// The bytes of a code: the description and its tag. nil when the text is
/// not a code at all.
private func nearCodeBytes(_ text: String) -> Data? {
    guard text.hasPrefix(nearQrPrefix) else { return nil }
    return nearBase45Decode(String(text.dropFirst(nearQrPrefix.count)))
}

/// The tag of a code: who made it, who it is for, the description, and (an
/// answer) the offer it answers, all under the key the two accounts share.
private func nearTag(key: Data, from: Data, to: Data, body: Data, offer: Data?) -> Data {
    var msg = Data()
    msg.append(nearTagInfo)
    msg.append(from)
    msg.append(to)
    msg.append(nearLen2(body.count))
    msg.append(body)
    if let offer {
        msg.append(nearLen2(offer.count))
        msg.append(offer)
    }
    return Data(Kdf.hmacSha256(key: key, message: msg).prefix(nearTagBytes))
}

/// A length, in two bytes, as the web writes it.
private func nearLen2(_ n: Int) -> Data {
    Data([UInt8((n >> 8) & 255), UInt8(n & 255)])
}

/// The same bytes, compared without an early exit.
private func nearSameBytes(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count { diff |= a[a.startIndex + i] ^ b[b.startIndex + i] }
    return diff == 0
}

// MARK: - base45 (RFC 9285)

/// The bytes as base45: the alphabet the QR alphanumeric set allows.
private func nearBase45(_ bytes: Data) -> String {
    let b = [UInt8](bytes)
    var out = ""
    var i = 0
    while i < b.count {
        if i + 1 < b.count {
            let v = (Int(b[i]) << 8) | Int(b[i + 1])
            out.append(nearBase45Chars[v % 45])
            out.append(nearBase45Chars[(v / 45) % 45])
            out.append(nearBase45Chars[v / 2025])
        } else {
            out.append(nearBase45Chars[Int(b[i]) % 45])
            out.append(nearBase45Chars[Int(b[i]) / 45])
        }
        i += 2
    }
    return out
}

/// The bytes of a base45 text. nil when the text is not one of ours.
private func nearBase45Decode(_ text: String) -> Data? {
    let chars = Array(text)
    guard chars.count % 3 != 1 else { return nil }
    var out = Data()
    var i = 0
    while i < chars.count {
        guard let d0 = nearBase45Chars.firstIndex(of: chars[i]),
              let d1 = nearBase45Chars.firstIndex(of: chars[i + 1])
        else { return nil }
        let d2 = i + 2 < chars.count ? nearBase45Chars.firstIndex(of: chars[i + 2]) : nil
        if let d2 {
            let v = d0 + d1 * 45 + d2 * 2025
            guard v <= 65535 else { return nil }
            out.append(UInt8((v >> 8) & 255))
            out.append(UInt8(v & 255))
        } else {
            let v = d0 + d1 * 45
            guard v <= 255 else { return nil }
            out.append(UInt8(v))
        }
        i += 3
    }
    return out
}

// MARK: - The DTLS roles

/// The DTLS roles, in the order the packed byte knows them.
private func nearSetupIndex(_ setup: String) -> Int {
    switch setup {
    case "actpass": return 0
    case "active": return 1
    case "passive": return 2
    default: return -1
    }
}

/// The role a packed byte names.
private func nearSetupName(_ index: Int) -> String? {
    switch index {
    case 0: return "actpass"
    case 1: return "active"
    case 2: return "passive"
    default: return nil
    }
}