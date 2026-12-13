// The thirteen payload kinds, read from the wire. This is decodePayload and
// its validators, ported from shared/src/payload.ts one function at a time.
//
// The shape of the port: every TypeScript validator answers one of three
// things — "absent", "malformed", or "a clean copy" — and Swift spells that
// an optional of an optional. `nil` means malformed; a helper that answers
// `String??` here is the TypeScript `T | undefined | null`. The callees keep
// that shape so the callers read like the original, and the one place the
// double optional collapses is at the top: `decode` returns `Payload?`.
//
// One naming trap: every helper here shares its name with a Payload case's
// associated struct (textPayload, mediaPayload…), and inside these bodies the
// bare struct names (TextPayload, MediaPayload…) resolve to the *function* by
// shadowing. Construct payloads through the enum cases — `.text(TextPayload(...))` —
// never with a bare `TextPayload(...)`.

import Foundation

/// The byte size of a string's UTF-8 form: `utf8(s).length`, the measure
/// every text/caption cap uses. Characters are code points, like Names.swift.
private func utf8Len(_ s: String) -> Int { s.utf8.count }
/// `s.length` in JS: UTF-16 code units, not scalars. The caps written as
/// `x.length <= N` in the TypeScript are this, not a scalar count.
private func utf16Len(_ s: String) -> Int { s.utf16.count }

extension Payload {
    /// The result of `decodePayload`: the clean copy, or nil, with the third
    /// answer (an unknown `t`) kept alongside it.
    public static func decode(bytes: [UInt8]) -> PayloadDecoding {
        guard bytes.count <= Cha7Protocol.maxPayloadBytes else { return PayloadDecoding(payload: nil) }
        guard let text = String(bytes: bytes, encoding: .utf8), let root = JSONValue.tryParse(text) else {
            return PayloadDecoding(payload: nil)
        }
        return decode(root)
    }

    /// The same, from a JSON string (what the payload vectors carry).
    public static func decode(json text: String) -> PayloadDecoding {
        guard let root = JSONValue.tryParse(text) else { return PayloadDecoding(payload: nil) }
        return decode(root)
    }

    private static func decode(_ root: JSONValue) -> PayloadDecoding {
        guard case .object = root else { return PayloadDecoding(payload: nil) }
        let t = root["t"]?.stringValue ?? ""
        // An unknown `t` is not a broken payload: the app says "from a newer
        // cha7" instead of dropping it on the floor.
        if !knownTypes.contains(t) {
            return PayloadDecoding(unknownType: root["t"] != nil)
        }
        switch t {
        case "text": return PayloadDecoding(payload: textPayload(root))
        case "media": return PayloadDecoding(payload: mediaPayload(root))
        case "edit": return PayloadDecoding(payload: editPayload(root))
        case "delete": return PayloadDecoding(payload: deletePayload(root))
        case "react": return PayloadDecoding(payload: reactPayload(root))
        case "receipt": return PayloadDecoding(payload: receiptPayload(root))
        case "sync": return PayloadDecoding(payload: syncPayload(root))
        case "hello": return PayloadDecoding(payload: helloPayload(root))
        case "p2p": return PayloadDecoding(payload: p2pPayload(root))
        case "keys": return PayloadDecoding(payload: keysPayload(root))
        case "gstate": return PayloadDecoding(payload: groupStatePayload(root))
        case "gleave": return PayloadDecoding(payload: groupLeavePayload(root))
        case "gjoin": return PayloadDecoding(payload: groupJoinPayload(root))
        case "timer": return PayloadDecoding(payload: timerPayload(root))
        case "contact": return PayloadDecoding(payload: contactCardPayload(root))
        case "loc": return PayloadDecoding(payload: locationPayload(root))
        case "pin": return PayloadDecoding(payload: pinPayload(root))
        case "avatar": return PayloadDecoding(payload: avatarPayload(root))
        case "gcall": return PayloadDecoding(payload: groupCallPayload(root))
        default: return PayloadDecoding(payload: nil)
        }
    }

    // MARK: - The small validators

    /// `isStr`: any string up to `max` JS characters.
    private static func isStr(_ x: JSONValue?, max: Int) -> String? {
        guard case .string(let s)? = x, utf16Len(s) <= max else { return nil }
        return s
    }

    /// `isNum`: a JSON number, finite, 0…max. Swift's Double is already finite;
    /// NaN and Infinity are not JSON literals and the parser never makes them.
    private static func isNum(_ x: JSONValue?, max: Double) -> Double? {
        guard let n = x?.numberValue, n >= 0, n <= max else { return nil }
        return n
    }

    /// The optional group id of a payload: no key without one, nil if malformed.
    private static func parseG(_ x: JSONValue?) -> String?? {
        guard let x, x != .null else { return .some(nil) }
        if case .string(let s) = x, FieldPattern.isMsgId(s) { return .some(s) }
        return nil
    }

    /// Mentions: only in a group message, a few different keys.
    /// nil: malformed. `.some(nil)`: none. `.some([...])`: these.
    private static func parseMentions(_ x: JSONValue?, inGroup: Bool) -> [String]?? {
        guard let x, x != .null else { return .some(nil) }
        guard inGroup, case .array(let items) = x, !items.isEmpty, items.count <= Cha7Protocol.maxMentions else { return nil }
        var keys = [String]()
        for item in items {
            guard case .string(let s) = item, FieldPattern.isPubkey(s) else { return nil }
            keys.append(s)
        }
        guard Set(keys).count == keys.count else { return nil }
        return .some(keys)
    }

    /// View once: nil if it is anything but `true`, or comes with `fwd` (a
    /// view-once message is never a forward).
    private static func parseOnce(_ x: JSONValue?, fwd: JSONValue?) -> Bool?? {
        guard let x, x != .null else { return .some(nil) }
        if x == .bool(true), fwd == nil || fwd == .null { return .some(true) }
        return nil
    }

    /// Disappearing message: nil if it is not one of the timers a chat can
    /// have. `.some(nil)`: no timer.
    private static func parseTtl(_ x: JSONValue?) -> Int?? {
        guard let x, x != .null else { return .some(nil) }
        guard let n = x.numberValue, Cha7Protocol.isTtl(n) else { return nil }
        return .some(Int(n))
    }

    /// The album id of a photo: nil if malformed, on anything but a photo, or
    /// on a view-once message. `.some(nil)`: no album.
    private static func parseAl(_ x: JSONValue?, kind: Payload.MediaOrTextKind, once: Bool) -> String?? {
        guard let x, x != .null else { return .some(nil) }
        guard case .string(let s) = x, FieldPattern.isMsgId(s), kind == .image, !once else { return nil }
        return .some(s)
    }

    /// A shared contact: a key and a clean name (the sender's app cleans it;
    /// one that is not clean did not come from it).
    static func parseCard(pub: JSONValue?, name: JSONValue?) -> CardInfo? {
        guard let pub = pub?.stringValue, FieldPattern.isPubkey(pub) else { return nil }
        guard let name = name?.stringValue, utf16Len(name) <= Cha7Protocol.maxNameChars * 4 else { return nil }
        guard Names.cleanName(name) == name else { return nil }
        return CardInfo(pub: pub, name: name)
    }

    /// A shared place: real coordinates, rounded as the app sends them, and a
    /// whole number of metres.
    static func parseLoc(lat: JSONValue?, lon: JSONValue?, acc: JSONValue?) -> LocInfo? {
        guard let lat = lat?.numberValue, lat >= -90, lat <= 90,
              Cha7Protocol.roundCoord(lat) == lat else { return nil }
        guard let lon = lon?.numberValue, lon >= -180, lon <= 180,
              Cha7Protocol.roundCoord(lon) == lon else { return nil }
        guard let acc = acc?.numberValue, acc == acc.rounded(), acc >= 0,
              acc <= Cha7Protocol.maxLocAcc else { return nil }
        return LocInfo(lat: lat == 0 ? 0 : lat, lon: lon == 0 ? 0 : lon, acc: acc)
    }

    /// A quoted message (reply). The snippet travels along, so it shows even
    /// if the original is gone. Internal because a stored row's `reply` column
    /// is read back through this same parser (`Rows.swift`), so the row and the
    /// wire cannot disagree about what a quote is.
    static func parseQuote(_ x: JSONValue?) -> Quote?? {
        guard let x, x != .null else { return .some(nil) }
        guard case .object = x else { return nil }
        guard let id = x["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard let author = x["author"]?.stringValue, FieldPattern.isPubkey(author) else { return nil }
        let kindRaw = x["kind"]?.stringValue
        let kind: Quote.MediaKindLike
        switch kindRaw {
        case "text": kind = .text
        case "image", "audio", "file": kind = Quote.MediaKindLike(rawValue: kindRaw!)!
        default: return nil
        }
        guard let snippet = isStr(x["snippet"], max: Cha7Protocol.maxSnippetChars) else { return nil }
        // A quote of a view-once message carries none of its content.
        let onceVal = x["once"]
        if onceVal != nil, onceVal != .null {
            guard onceVal == .bool(true), snippet.isEmpty else { return nil }
        }
        // Nor does a quote of a disappearing message.
        let expVal = x["exp"]
        if expVal != nil, expVal != .null {
            guard expVal == .bool(true), snippet.isEmpty else { return nil }
        }
        return .some(Quote(id: id, author: author, kind: kind, snippet: snippet,
                           once: onceVal == .bool(true) ? true : nil,
                           exp: expVal == .bool(true) ? true : nil))
    }

    /// Encrypted file stored in an inbox, in chunks. The key travels only here.
    private static func parseBlob(_ x: JSONValue?) -> BlobRef? {
        guard case .object? = x else { return nil }
        guard let id = x?["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard let key = x?["key"]?.stringValue, FieldPattern.isPubkey(key) else { return nil }
        guard let nb = x?["nb"]?.stringValue, FieldPattern.isBlobNoncePrefix(nb) else { return nil }
        guard let n = x?["n"]?.intValue, n >= 1, n <= Int64(Cha7Protocol.maxChunks) else { return nil }
        guard let size = x?["size"]?.intValue, size >= 1, size <= Int64(Cha7Protocol.maxMediaBytes) else { return nil }
        var at: String?
        if let raw = x?["at"], raw != .null {
            guard let s = raw.stringValue, FieldPattern.isPubkey(s) else { return nil }
            at = s
        }
        // Stored under another id: only a shared upload (which says whose
        // inbox), and really another id.
        var src: String?
        if let raw = x?["src"], raw != .null {
            guard let s = raw.stringValue, FieldPattern.isMsgId(s), s != id, at != nil else { return nil }
            src = s
        }
        return BlobRef(id: id, key: key, nb: nb, n: Int(n), size: Int(size), at: at, src: src)
    }

    /// The strict group state (shared/src/groups.ts): an unclean name, a
    /// duplicate member, or an owner who isn't a member is not a state.
    private static func parseGroupState(_ x: JSONValue?) -> GroupState? {
        guard case .object? = x else { return nil }
        guard let id = x?["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard case .string(let name)? = x?["name"], !name.isEmpty, utf16Len(name) <= 200, Names.cleanName(name) == name else { return nil }
        guard case .array(let members)? = x?["members"], !members.isEmpty, members.count <= Cha7Protocol.maxGroupMembers else { return nil }
        var memberKeys = [String]()
        for m in members {
            guard case .string(let s) = m, FieldPattern.isPubkey(s) else { return nil }
            memberKeys.append(s)
        }
        guard Set(memberKeys).count == memberKeys.count else { return nil }
        guard let owner = x?["owner"]?.stringValue, memberKeys.contains(owner) else { return nil }
        guard let ver = x?["ver"]?.intValue, ver >= 1, ver <= Int64(Cha7Protocol.maxGroupVer) else { return nil }
        guard let sig = x?["sig"]?.stringValue, FieldPattern.isSignature(sig) else { return nil }
        return GroupState(id: id, name: name, members: memberKeys, owner: owner, ver: Int(ver), sig: sig)
    }

    /// Members who haven't said yes yet, as a group state's owner tells it.
    private static func parsePending(_ x: JSONValue?) -> [String]?? {
        guard let x, x != .null else { return .some(nil) }
        guard case .array(let items) = x, items.count <= Cha7Protocol.maxGroupMembers else { return nil }
        var keys = [String]()
        for item in items {
            guard case .string(let s) = item, FieldPattern.isPubkey(s) else { return nil }
            keys.append(s)
        }
        guard Set(keys).count == keys.count else { return nil }
        return .some(keys)
    }

    /// Names that come with a group state: member key -> cleaned name. Order
    /// is kept: this dict is on the wire, and JSON.stringify prints it as it
    /// was parsed.
    private static func parseNames(_ x: JSONValue?) -> [(key: String, value: String)]?? {
        guard let x, x != .null else { return .some(nil) }
        guard case .object(let entries) = x, entries.count <= Cha7Protocol.maxGroupMembers else { return nil }
        var out = [(key: String, value: String)]()
        for pair in entries {
            guard FieldPattern.isPubkey(pair.key) else { return nil }
            guard case .string(let v) = pair.value, utf16Len(v) <= Cha7Protocol.maxNameChars * 4 else { return nil }
            let name = Names.cleanName(v)
            if !name.isEmpty { out.append((pair.key, name)) }
        }
        return .some(out)
    }

    // MARK: - The thirteen kinds

    private static func textPayload(_ o: JSONValue) -> Payload? {
        guard let text = o["text"]?.stringValue, !text.isEmpty, utf8Len(text) <= Cha7Protocol.maxTextBytes else { return nil }
        guard let name = o["name"]?.stringValue, utf16Len(name) <= Cha7Protocol.maxNameChars * 4 else { return nil }
        guard let reply = parseQuote(o["reply"]) else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        guard let mentions = parseMentions(o["mentions"], inGroup: g != nil) else { return nil }
        guard let once = parseOnce(o["once"], fwd: o["fwd"]) else { return nil }
        guard let ttl = parseTtl(o["ttl"]) else { return nil }
        return Payload.text(Payload.TextPayload(
            text: text,
            name: Names.cleanName(name),
            reply: reply,
            fwd: o["fwd"] == .bool(true) ? true : nil,
            g: g,
            mentions: mentions,
            once: once,
            ttl: ttl
        ))
    }

    private static func mediaPayload(_ o: JSONValue) -> Payload? {
        let kindRaw = o["kind"]?.stringValue
        guard let kind = kindRaw.flatMap({ MediaKind(rawValue: $0) }) else { return nil }
        guard case .string(let name)? = o["name"], utf16Len(name) <= Cha7Protocol.maxNameChars * 4 else { return nil }
        guard let blob = parseBlob(o["blob"]) else { return nil }
        let mimes: [String] = kind == .image ? Cha7Protocol.imageMimes : kind == .audio ? Cha7Protocol.audioMimes : kind == .video ? Cha7Protocol.videoMimes : [Cha7Protocol.fileMime]
        guard let mime = o["mime"]?.stringValue, mimes.contains(mime) else { return nil }
        if kind == .video {
            // A video says how large it is on screen (whole pixels, within
            // what the app encodes) and has no name.
            guard let w = o["w"]?.intValue, let h = o["h"]?.intValue,
                  w >= 2, h >= 2, w <= Cha7Protocol.maxVideoSide, h <= Cha7Protocol.maxVideoSide else { return nil }
            if o["fname"] != nil, o["fname"] != .null { return nil }
        }
        if kind == .file {
            // Only a name and a size: nothing that would make an app show or play it.
            if o["w"] != nil || o["h"] != nil || o["dur"] != nil || o["thumb"] != nil { return nil }
            // The sender's app cleans the name; one that isn't clean didn't come from it.
            guard case .string(let fname)? = o["fname"], !fname.isEmpty, utf16Len(fname) <= 1000, Names.cleanFileName(fname) == fname else { return nil }
        }
        if let w = o["w"], w != .null, isNum(w, max: 20_000) == nil { return nil }
        if let h = o["h"], h != .null, isNum(h, max: 20_000) == nil { return nil }
        if let dur = o["dur"], dur != .null, isNum(dur, max: 24 * 3600) == nil { return nil }
        // A waveform belongs to a recorded note: an audio with no name.
        var wave: String?
        if let w = o["wave"], w != .null {
            guard kind == .audio, o["fname"] == nil,
                  case .string(let s) = w, Cha7Wave.isWellFormed(s) else { return nil }
            wave = s
        }
        if let thumb = o["thumb"], thumb != .null {
            guard let s = isStr(thumb, max: Cha7Protocol.maxThumbChars), FieldPattern.isBase64URL(s) else { return nil }
        }
        if let fname = o["fname"], fname != .null, isStr(fname, max: 200) == nil { return nil }
        if let caption = o["caption"], caption != .null {
            guard case .string(let c) = caption, utf8Len(c) <= Cha7Protocol.maxCaptionBytes else { return nil }
        }
        guard let reply = parseQuote(o["reply"]) else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        guard let mentions = parseMentions(o["mentions"], inGroup: g != nil) else { return nil }
        guard let once = parseOnce(o["once"], fwd: o["fwd"]) else { return nil }
        guard let ttl = parseTtl(o["ttl"]) else { return nil }
        guard let al = parseAl(o["al"], kind: Payload.MediaOrTextKind(rawValue: kind.rawValue)!, once: once == true) else { return nil }
        // View once: no preview picture and no waveform travel with it.
        if once == true, o["thumb"] != nil { return nil }
        if once == true, wave != nil { return nil }

        let fname: String? = o["fname"].flatMap { $0 == .null ? nil : $0.stringValue }.map { stripInvisible($0) }
        let caption: String? = o["caption"].flatMap { $0 == .null ? nil : $0.stringValue }
        return Payload.media(Payload.MediaPayload(
            kind: kind,
            name: Names.cleanName(name),
            blob: blob,
            mime: mime,
            w: jsNumberIfPresent(o["w"]),
            h: jsNumberIfPresent(o["h"]),
            dur: jsNumberIfPresent(o["dur"]),
            thumb: o["thumb"].flatMap { $0 == .null ? nil : $0.stringValue },
            fname: fname,
            caption: caption,
            reply: reply,
            fwd: o["fwd"] == .bool(true) ? true : nil,
            g: g,
            mentions: mentions,
            once: once,
            ttl: ttl,
            al: al,
            wave: wave
        ))
    }

    /// The disappearing-messages timer of a chat was changed.
    private static func timerPayload(_ o: JSONValue) -> Payload? {
        guard let ttl = o["ttl"]?.numberValue, ttl == 0 || Cha7Protocol.isTtl(ttl) else { return nil }
        guard let at = o["at"]?.numberValue, at == at.rounded(), at > 0 else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        return Payload.timer(Payload.TimerPayload(ttl: Int(ttl), at: Int(at), g: g))
    }

    /// A contact shared in a chat.
    private static func contactCardPayload(_ o: JSONValue) -> Payload? {
        // A message like a text: never view once, no mentions, no text of its own.
        guard case .string(let name)? = o["name"], utf16Len(name) <= Cha7Protocol.maxNameChars * 4 else { return nil }
        if o["once"] != nil || o["mentions"] != nil || o["text"] != nil { return nil }
        guard let reply = parseQuote(o["reply"]) else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        guard let ttl = parseTtl(o["ttl"]) else { return nil }
        guard let card = parseCard(pub: o["pub"], name: o["cname"]) else { return nil }
        if let fwd = o["fwd"], fwd != .null, fwd != .bool(true) { return nil }
        return Payload.contactCard(Payload.ContactCardPayload(
            pub: card.pub,
            cname: card.name,
            name: Names.cleanName(name),
            reply: reply,
            fwd: o["fwd"] == .bool(true) ? true : nil,
            g: g,
            ttl: ttl
        ))
    }

    /// A place, sent once (never a live location).
    private static func locationPayload(_ o: JSONValue) -> Payload? {
        guard case .string(let name)? = o["name"], utf16Len(name) <= Cha7Protocol.maxNameChars * 4 else { return nil }
        if o["once"] != nil || o["mentions"] != nil || o["text"] != nil { return nil }
        guard let reply = parseQuote(o["reply"]) else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        guard let ttl = parseTtl(o["ttl"]) else { return nil }
        guard let loc = parseLoc(lat: o["lat"], lon: o["lon"], acc: o["acc"]) else { return nil }
        if o["fwd"] != nil { return nil }   // a place is never a forward
        return Payload.location(Payload.LocationPayload(
            lat: loc.lat, lon: loc.lon, acc: loc.acc,
            name: Names.cleanName(name),
            reply: reply,
            g: g,
            ttl: ttl
        ))
    }

    /// The pinned message of a chat was changed.
    private static func pinPayload(_ o: JSONValue) -> Payload? {
        if let id = o["id"], id != .null {
            guard case .string(let s) = id, FieldPattern.isMsgId(s) else { return nil }
        }
        guard let at = o["at"]?.numberValue, at == at.rounded(), at > 0 else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        return Payload.pin(Payload.PinPayload(
            id: o["id"].flatMap { $0 == .null ? nil : $0.stringValue },
            at: Int(at),
            g: g
        ))
    }

    /// A profile photo: changed (`at`, the sender's clock) to a small still
    /// WebP or JPEG (`img`, base64url); an empty `img` is the photo removed.
    private static func avatarPayload(_ o: JSONValue) -> Payload? {
        guard let at = o["at"]?.numberValue, at == at.rounded(), at > 0,
              at <= 9_007_199_254_740_991 else { return nil }
        guard case .string(let img)? = o["img"] else { return nil }
        guard img.isEmpty || Avatar.isAvatar(img) else { return nil }
        return Payload.avatar(Payload.AvatarPayload(at: Int(at), img: img))
    }

    /// A voice call in a group chat: the signalling between its members.
    private static func groupCallPayload(_ o: JSONValue) -> Payload? {
        guard case .string(let g)? = o["g"], FieldPattern.isMsgId(g) else { return nil }
        guard case .string(let sid)? = o["sid"], FieldPattern.isMsgId(sid) else { return nil }
        switch o["kind"]?.stringValue {
        case "ring": return .groupCall(.init(g: g, kind: .ring, sid: sid))
        case "join": return .groupCall(.init(g: g, kind: .join, sid: sid))
        case "leave": return .groupCall(.init(g: g, kind: .leave, sid: sid))
        case "end": return .groupCall(.init(g: g, kind: .end, sid: sid))
        case "offer", "answer":
            guard case .string(let sdp)? = o["sdp"], utf16Len(sdp) <= Cha7Protocol.maxSdpChars,
                  FieldPattern.isSdp(sdp) else { return nil }
            // Voice only, like a 1:1 call's first offer.
            if !FieldPattern.sdpHasAudioLine(sdp) || FieldPattern.sdpHasVideoLine(sdp) { return nil }
            let kind: Payload.GroupCallPayload.Kind = o["kind"]?.stringValue == "offer" ? .offer : .answer
            return .groupCall(.init(g: g, kind: kind, sid: sid, sdp: sdp))
        default: return nil
        }
    }

    /// A number that was there, kept as the JS double it is.
    private static func jsNumberIfPresent(_ x: JSONValue?) -> Double? {
        guard let x, x != .null else { return nil }
        return x.numberValue
    }

    /// `fname.replace(/[\p{Cc}\p{Cf}]/gu, '')` — the one field the receiver
    /// sanitises without rejecting. (Names.cleanName strips more: this one
    /// keeps spaces and does not NFC or trim, exactly like the web client.)
    private static func stripInvisible(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format: continue
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    private static func editPayload(_ o: JSONValue) -> Payload? {
        guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard case .string(let text)? = o["text"], utf8Len(text) <= Cha7Protocol.maxTextBytes else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        return .edit(EditPayload(id: id, text: text, g: g))
    }

    private static func deletePayload(_ o: JSONValue) -> Payload? {
        guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        return .delete(DeletePayload(id: id, g: g))
    }

    private static func reactPayload(_ o: JSONValue) -> Payload? {
        guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard case .string(let e)? = o["e"], e.isEmpty || reactions.contains(e) else { return nil }
        guard let g = parseG(o["g"]) else { return nil }
        return .react(ReactPayload(id: id, e: e, g: g))
    }

    private static func receiptPayload(_ o: JSONValue) -> Payload? {
        guard let kindRaw = o["kind"]?.stringValue, let kind = ReceiptKind(rawValue: kindRaw) else { return nil }
        guard case .array(let ids)? = o["ids"], !ids.isEmpty, ids.count <= Cha7Protocol.maxReceiptIds else { return nil }
        var messageIds = [String]()
        for id in ids {
            guard case .string(let s) = id, FieldPattern.isMsgId(s) else { return nil }
            messageIds.append(s)
        }
        guard let g = parseG(o["g"]) else { return nil }
        return .receipt(ReceiptPayload(kind: kind, ids: messageIds, g: g))
    }

    private static func helloPayload(_ o: JSONValue) -> Payload? {
        guard case .string(let name)? = o["name"], utf16Len(name) <= Cha7Protocol.maxNameChars * 4 else { return nil }
        guard let inv = o["inv"]?.stringValue, FieldPattern.isPubkey(inv) else { return nil }
        return .hello(HelloPayload(name: Names.cleanName(name), inv: inv))
    }

    private static func p2pPayload(_ o: JSONValue) -> Payload? {
        guard let sid = o["sid"]?.stringValue, FieldPattern.isMsgId(sid) else { return nil }
        switch o["kind"]?.stringValue {
        case "decline": return .p2p(.decline(sid: sid))
        case "end": return .p2p(.end(sid: sid))
        case "taken": return .p2p(.taken(sid: sid))
        default: break
        }
        guard let kind = o["kind"]?.stringValue, ["offer", "answer", "call", "callanswer"].contains(kind) else { return nil }
        guard case .string(let sdp)? = o["sdp"], utf16Len(sdp) <= Cha7Protocol.maxSdpChars, FieldPattern.isSdp(sdp) else { return nil }
        // A call is audio only: one without an audio line, or with video, is not one this app made.
        if (kind == "call" || kind == "callanswer"), !FieldPattern.sdpHasAudioLine(sdp) || FieldPattern.sdpHasVideoLine(sdp) { return nil }
        switch kind {
        case "offer": return .p2p(.offer(sid: sid, sdp: sdp))
        case "answer": return .p2p(.answer(sid: sid, sdp: sdp))
        case "call": return .p2p(.call(sid: sid, sdp: sdp))
        default: return .p2p(.callAnswer(sid: sid, sdp: sdp))
        }
    }

    private static func keysPayload(_ o: JSONValue) -> Payload? {
        if o["op"]?.stringValue == "ask" {
            // A one-time X25519 key and a one-time ML-KEM-768 key, made for this by the asking device.
            guard let hx = o["hx"]?.stringValue, FieldPattern.isPubkey(hx),
                  let hm = o["hm"]?.stringValue, FieldPattern.isMKey(hm) else { return nil }
            return .keys(.ask(hx: hx, hm: hm))
        }
        guard o["op"]?.stringValue == "give" else { return nil }
        guard let e = o["e"]?.intValue, e > Int64(Cha7Protocol.handoffEpoch) else { return nil }
        guard let ck = o["ck"]?.stringValue, FieldPattern.isPubkey(ck) else { return nil }
        return .keys(.give(e: Int(e), ck: ck))
    }

    private static func groupStatePayload(_ o: JSONValue) -> Payload? {
        guard let state = parseGroupState(o["state"]) else { return nil }
        // `via` answers three ways, and only the "malformed" one rejects.
        let via: GroupState?
        if o["via"] == nil || o["via"] == .null { via = nil }
        else if let v = parseGroupState(o["via"]) { via = v }
        else { return nil }
        guard let names = parseNames(o["names"]) else { return nil }
        guard let pending = parsePending(o["pending"]) else { return nil }
        // Only members of this state can be waiting to join it, never its owner.
        if let pending {
            for p in pending where !state.members.contains(p) || p == state.owner { return nil }
        }
        return .groupState(GroupStatePayload(state: state, via: via, names: names, pending: pending?.isEmpty == true ? nil : pending))
    }

    private static func groupLeavePayload(_ o: JSONValue) -> Payload? {
        guard let g = o["g"]?.stringValue, FieldPattern.isMsgId(g) else { return nil }
        return .groupLeave(GroupLeavePayload(g: g))
    }

    private static func groupJoinPayload(_ o: JSONValue) -> Payload? {
        guard let g = o["g"]?.stringValue, FieldPattern.isMsgId(g) else { return nil }
        guard let ver = o["ver"]?.intValue, ver >= 1, ver <= Int64(Cha7Protocol.maxGroupVer) else { return nil }
        return .groupJoin(GroupJoinPayload(g: g, ver: Int(ver)))
    }

    // MARK: - sync

    /// Self-sync between my own devices: eleven ops, one switch, the chat the
    /// `peer` that says which (a contact's key, or a group id).
    private static func syncPayload(_ o: JSONValue) -> Payload? {
        guard case .string(let peer)? = o["peer"], FieldPattern.isPubkey(peer) || FieldPattern.isMsgId(peer) else { return nil }
        let inGroup = FieldPattern.isMsgId(peer)
        switch o["op"]?.stringValue {
        case "msg":
            guard case .object? = o["msg"] else { return nil }
            let m = o["msg"]!
            guard let id = m["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard let ts = m["ts"]?.intValue else { return nil }
            guard let kindRaw = m["kind"]?.stringValue else { return nil }
            let kind: MediaOrTextKind
            switch kindRaw {
            case "text": kind = .text
            case "image", "audio", "file": kind = MediaOrTextKind(rawValue: kindRaw)!
            default: return nil
            }
            guard case .string(let text)? = m["text"], utf8Len(text) <= Cha7Protocol.maxTextBytes else { return nil }
            guard let reply = parseQuote(m["reply"]) else { return nil }
            guard let mentions = parseMentions(m["mentions"], inGroup: inGroup) else { return nil }
            guard let ttl = parseTtl(m["ttl"]) else { return nil }
            if m["card"] != nil || m["loc"] != nil {
                // A contact or a place I shared: a row without text or file,
                // never view once, never both.
                guard kind == .text, text.isEmpty, m["media"] == nil || m["media"] == .null,
                      m["once"] == nil || m["once"] == .null, m["blob"] == nil || m["blob"] == .null,
                      m["al"] == nil || m["al"] == .null else { return nil }
                guard !(m["card"] != nil && m["loc"] != nil) else { return nil }
                var card: CardInfo?
                var loc: LocInfo?
                if let c = m["card"], c != .null {
                    guard case .object = c else { return nil }
                    guard let parsed = parseCard(pub: c["pub"], name: c["name"]) else { return nil }
                    card = parsed
                }
                if let l = m["loc"], l != .null {
                    guard case .object = l else { return nil }
                    guard let parsed = parseLoc(lat: l["lat"], lon: l["lon"], acc: l["acc"]) else { return nil }
                    loc = parsed
                }
                if let fwd = m["fwd"], fwd != .null, fwd != .bool(true) { return nil }
                if loc != nil, m["fwd"] != nil, m["fwd"] != .null { return nil }
                return .sync(.msg(peer: peer, msg: SyncMessage(
                    id: id, ts: Int(ts), kind: kind, text: "", reply: reply,
                    fwd: m["fwd"] == .bool(true) ? true : nil,
                    ttl: ttl, card: card, loc: loc
                )))
            }
            if m["once"] != nil, m["once"] != .null {
                // A view-once message I sent: what kind it was, and nothing of its content.
                guard case .string(let onceRaw)? = m["once"], let once = OnceKind(rawValue: onceRaw), once.fits(kind: kind) else { return nil }
                guard text.isEmpty, m["media"] == nil || m["media"] == .null, m["fwd"] == nil || m["fwd"] == .null else { return nil }
                guard m["al"] == nil || m["al"] == .null else { return nil }
                var blob: String?
                if m["blob"] != nil, m["blob"] != .null {
                    guard let b = m["blob"]?.stringValue, FieldPattern.isMsgId(b), kind != .text else { return nil }
                    blob = b
                }
                return .sync(.msg(peer: peer, msg: SyncPayload.SyncMessage(
                    id: id, ts: Int(ts), kind: kind, text: "", reply: reply, mentions: mentions,
                    once: once, blob: blob, ttl: ttl
                )))
            }
            if m["blob"] != nil, m["blob"] != .null { return nil }
            var media: SyncMedia?
            if kind != .text {
                // Reuse the media validator with dummy name fields, exactly as
                // the TypeScript does: re-encode the media object with t/kind/name
                // bolted on and run the whole media path through it.
                guard case .object(let inner) = (m["media"] ?? .null) else { return nil }
                var kv: [(key: String, value: JSONValue)] = inner
                kv.insert(("t", .string("media")), at: 0)
                kv.insert(("name", .string("")), at: 1)
                // kind goes before name in the TS spread order; the validator
                // reads by key, so the order only has to be deterministic.
                if let at = kv.firstIndex(where: { $0.key == "kind" }) {
                    let k = kv.remove(at: at)
                    kv.insert(k, at: 1)
                } else {
                    kv.insert(("kind", .string(kindRaw)), at: 1)
                }
                let wrapped = JSONValue.object(kv)
                guard case .media(let mp)? = mediaPayload(wrapped) else { return nil }
                if mp.once == true { return nil } // the copy of a view-once message has no media at all
                media = SyncMedia(kind: mp.kind, blob: mp.blob, mime: mp.mime, w: mp.w, h: mp.h, dur: mp.dur, thumb: mp.thumb, fname: mp.fname, wave: mp.wave)
            }
            guard let al = parseAl(m["al"], kind: kind, once: false) else { return nil }
            return .sync(.msg(peer: peer, msg: SyncMessage(
                id: id, ts: Int(ts), kind: kind, text: text, reply: reply,
                fwd: m["fwd"] == .bool(true) ? true : nil, mentions: mentions, media: media,
                ttl: ttl, al: al
            )))
        case "edit":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard case .string(let text)? = o["text"], utf8Len(text) <= Cha7Protocol.maxTextBytes else { return nil }
            return .sync(.edit(peer: peer, id: id, text: text))
        case "delete":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            return .sync(.delete(peer: peer, id: id))
        case "react":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard case .string(let e)? = o["e"], e.isEmpty || reactions.contains(e) else { return nil }
            return .sync(.react(peer: peer, id: id, e: e))
        case "read":
            return .sync(.read(peer: peer))
        case "unread":
            return .sync(.unread(peer: peer))
        case "contact":
            if inGroup { return nil } // a group is no contact
            guard let statusRaw = o["status"]?.stringValue, let status = SyncPayload.Status(rawValue: statusRaw) else { return nil }
            guard case .string? = o["name"], case .string? = o["alias"] else { return nil }
            return .sync(.contact(
                peer: peer, status: status,
                name: Names.cleanName(o["name"]!.stringValue!),
                alias: Names.cleanName(o["alias"]!.stringValue!)
            ))
        case "remove":
            return .sync(.remove(peer: peer))
        case "want", "ready", "opened":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            switch o["op"]!.stringValue! {
            case "want": return .sync(.want(peer: peer, id: id))
            case "ready": return .sync(.ready(peer: peer, id: id))
            default: return .sync(.opened(peer: peer, id: id))
            }
        case "gignore":
            guard inGroup else { return nil }
            guard let ver = o["ver"]?.intValue, ver >= 1, ver <= Int64(Cha7Protocol.maxGroupVer) else { return nil }
            return .sync(.groupIgnore(peer: peer, ver: Int(ver)))
        case "timer":
            guard let ttl = o["ttl"]?.numberValue, ttl == 0 || Cha7Protocol.isTtl(ttl) else { return nil }
            guard let at = o["at"]?.numberValue, at == at.rounded(), at > 0 else { return nil }
            return .sync(.timer(peer: peer, ttl: Int(ttl), at: Int(at)))
        case "pinmsg":
            if let id = o["id"], id != .null {
                guard case .string(let s) = id, FieldPattern.isMsgId(s) else { return nil }
            }
            guard let at = o["at"]?.numberValue, at == at.rounded(), at > 0 else { return nil }
            return .sync(.pinMessage(peer: peer, id: o["id"].flatMap { $0 == .null ? nil : $0.stringValue }, at: Int(at)))
        case "verify":
            guard !inGroup else { return nil }   // only a person's key can be verified
            guard let on = o["on"]?.boolValue else { return nil }
            return .sync(.verify(peer: peer, on: on))
        case "chat":
            guard let pin = o["pin"]?.boolValue, let arch = o["arch"]?.boolValue else { return nil }
            return .sync(.chat(peer: peer, pin: pin, arch: arch))
        case "devname":
            // The name of one of my devices: it is filed under my own key,
            // never under a group.
            if inGroup { return nil }
            guard let dev = o["dev"]?.stringValue, FieldPattern.isDeviceId(dev) else { return nil }
            // The name may be longer than it will be kept (the sender cleans
            // it); one that is longer than that is refused outright.
            guard case .string(let raw)? = o["name"], utf16Len(raw) <= Cha7DeviceNames.maxNameChars * 4 else { return nil }
            guard let auto = o["auto"]?.boolValue else { return nil }
            guard let at = o["at"]?.intValue, at > 0 else { return nil }
            let name = Cha7DeviceNames.clean(raw)
            // A device always has a name for itself.
            if auto && name.isEmpty { return nil }
            return .sync(.devName(peer: peer, dev: dev, name: name, auto: auto, at: Int(at)))
        default:
            return nil
        }
    }

    /// The one spelling of the sync message struct used by both arms of the
    /// `msg` case above.
    private typealias SyncMessage = Payload.SyncPayload.SyncMessage
}
