// The limits and the shapes everything else in Cha7Core shares: the patterns
// a field must match, the sizes a field must fit, the string literals every
// signature and AEAD is over. Mirrors shared/src/protocol.ts, rkey.ts,
// blob.ts, groups.ts, payload.ts, membership.ts and filename.ts — one place,
// so a limit that drifts fails the `constants` vector and not five files.

import Foundation

/// `Protocol` is Foundation's own (deprecated) name, so this one is spelled out.
public enum Cha7Protocol {
    // ---------- patterns (shared/src/protocol.ts) ----------

    /// Ed25519 public key, 32 bytes as base64url (43 chars). Also the inbox id.
    public static let pubkeyPattern = "^[A-Za-z0-9_-]{43}$"
    /// Message id, 16 random bytes as base64url (22 chars). Also a group id and a blob id.
    public static let msgIdPattern = "^[A-Za-z0-9_-]{22}$"
    /// Ed25519 signature, 64 bytes as base64url (86 chars).
    public static let sigPattern = "^[A-Za-z0-9_-]{86}$"
    /// The ciphertext: at least one base64url character.
    public static let ctPattern = "^[A-Za-z0-9_-]+$"
    /// A base64url thumb (it may be empty; the length cap is checked separately).
    public static let b64LoosePattern = "^[A-Za-z0-9_-]*$"
    /// The timestamp headers (`Cha7-Ts`, the socket's `ts`): up to 16 digits.
    public static let tsPattern = "^[0-9]{1,16}$"
    /// A 16-byte nonce as base64url (22 characters).
    public static let noncePattern = "^[A-Za-z0-9_-]{22}$"
    /// A push subscription's public key (P-256, uncompressed: 65 bytes) as
    /// base64url (87 characters).
    public static let pushP256dhPattern = "^[A-Za-z0-9_-]{87}$"
    /// A push subscription's auth secret (16 bytes) as base64url (22 characters).
    public static let pushAuthPattern = "^[A-Za-z0-9_-]{22}$"

    // ---------- sizes (shared/src/protocol.ts) ----------

    /// Max UTF-8 bytes of a message's text.
    public static let maxTextBytes = 10 * 1024
    /// Max encoded payload (JSON) before encryption. JSON escaping can grow text.
    public static let maxPayloadBytes = 14 * 1024
    /// Hard cap on an HTTP body, checked before parsing.
    public static let maxBodyBytes = 24 * 1024
    /// Max length of the base64url ciphertext field (19,142: the largest
    /// padded frame and the cipher's tag, in base64url).
    public static let maxCtChars = 19142
    /// Bytes the cipher adds to what it seals (the Poly1305 tag).
    public static let aeadTagBytes = 16
    /// Bytes of the length in front of a padded payload.
    public static let padLenBytes = 4
    /// The smallest padded size.
    public static let padMinBytes = 512
    /// The largest padded size: the largest payload and its length.
    public static var maxPaddedBytes: Int { maxPayloadBytes + padLenBytes }
    /// Every size a padded payload can have, smallest first: 512, 1024, 2048,
    /// 4096, 8192, 14340 (the last one is the largest payload plus its length).
    public static let padBuckets: [Int] = [512, 1024, 2048, 4096, 8192, 14340]
    /// Every length the base64url ciphertext field can have: one per padded
    /// size (base64url of the bucket plus the tag). Anything else is refused.
    public static var ctChars: [Int] { padBuckets.map { ($0 * 4 + aeadTagBytes * 4 + 2) / 3 } }

    /// A quote's snippet, in characters.
    public static let maxSnippetChars = 200
    /// A caption, in UTF-8 bytes.
    public static let maxCaptionBytes = 2 * 1024
    /// A thumb, base64url characters.
    public static let maxThumbChars = 8 * 1024
    /// How many ids one receipt may carry.
    public static let maxReceiptIds = 100
    /// The longest SDP a p2p signal may carry, in characters.
    public static let maxSdpChars = 8000

    // ---------- blob (shared/src/blob.ts) ----------

    /// The most chunks one file may be cut into: ceil(25 MB / 1.5 MB) = 17.
    /// The payload's `n` is checked against it: a file that claims more
    /// chunks than the biggest allowed file could hold is not a file.
    public static var maxChunks: Int { Blob.maxChunks }
    /// The largest file: 25 MB, the cap the protocol and the apps are built
    /// for (the admin's own limit is `maxFileMB`, 10 by default).
    public static let maxMediaBytes = 25 * 1024 * 1024
    /// Per recipient inbox: stored blob bytes per sender and in total.
    public static let maxBlobBytesPerSender = 50 * 1024 * 1024
    public static let maxBlobBytesTotal = 200 * 1024 * 1024

    // ---------- groups (shared/src/groups.ts) ----------

    /// Most members a group can ever have, owner included.
    public static let maxGroupMembers = 10
    /// People needed to make a group: the creator and two contacts.
    public static let minGroupCreate = 3
    /// Most people one message can mention.
    public static let maxMentions = 10
    /// Highest version a group state can have (2 ** 31).
    public static let maxGroupVer = 1 << 31

    // ---------- rotating keys (shared/src/rkey.ts) ----------

    /// A key is the current one for a day.
    public static let rotateMs: Double = 24 * 60 * 60 * 1000
    /// How long after its day a key may still be used by a sender who holds it: 7 days.
    public static let rkeyGraceMs: Double = 7 * rotateMs
    /// Extra time a private key is kept past the last moment a message for it can exist: 2 days.
    public static let rkeyMarginMs: Double = 2 * rotateMs
    /// Epochs published ahead, so an account that stays offline can still be written to.
    /// How long undelivered things wait on the server (the TypeScript's
    /// `RETENTION_MS`): 30 days.
    public static let retentionMs: Double = 30 * 24 * 60 * 60 * 1000

    public static let rkeyAhead = 35
    /// Published again once fewer than `rkeyAhead - rkeyTopup` epochs are left.
    public static let rkeyTopup = 7
    /// Records one `rkeys` frame may carry, and an inbox stores.
    public static let maxRkeys = 64
    /// Envelope field `k` for a key handoff between my own devices.
    public static let handoffEpoch = 0

    // ---------- names (shared/src/membership.ts, filename.ts) ----------

    /// Most characters a display name keeps.
    public static let maxNameChars = 32
    /// Most characters a file name keeps (the extension is kept inside that).
    public static let maxFileNameChars = 120

    // ---------- envelope (shared/src/protocol.ts) ----------

    /// Envelopes dated further in the future than this are rejected.
    public static let maxFutureMs: Double = 10 * 60 * 1000
    /// v5: v4 with the payload padded to a few fixed sizes before it is
    /// sealed (see "Size padding" in Padding.swift), so the size of an
    /// envelope no longer tells a receipt from a short text. v4: hybrid.
    /// Sealed with a one-time X25519 key of the sender and an ML-KEM-768
    /// encapsulation, both to the recipient's rotating keys of the epoch: an
    /// envelope recorded today stays shut for a quantum computer too. v3
    /// (X25519 only), v2 (one static key per pair) and v1 (plaintext) are
    /// rejected: the transition is over and nothing older is opened.
    public static let protocolVersion = 5

    /// An ML-KEM-768 public key, base64url characters (1184 bytes).
    public static let mkeyChars = 1579
    /// An ML-KEM-768 ciphertext, base64url characters (1088 bytes).
    public static let mctChars = 1451

    /// The biggest frame an app sends: an `rkeys` frame of up to 64 records of
    /// 1.75 KB, the ML-KEM key being most of it (the worker's cap).
    public static let maxWsFrameChars = 128 * 1024

    /// Allowed clock skew for auth tokens.
    public static let authSkewMs: Double = 2 * 60 * 1000

    /// The mime a "file" carries: never shown, only saved, so the client is
    /// told nothing about what it really is.
    public static let fileMime = "application/octet-stream"

    /// Only these types are ever turned into image views (never HTML or SVG).
    public static let imageMimes = ["image/webp", "image/jpeg", "image/png", "image/gif"]
    /// A video is only ever one of these two: what the sender's app encodes
    /// (H.264 + AAC in MP4, or VP9 / VP8 + Opus in WebM).
    public static let videoMimes = ["video/mp4", "video/webm"]
    /// A video's sides, in px: what the app encodes is at most 1280 x 720 (or
    /// 720 x 1280).
    public static let maxVideoSide = 1920

    // ---------- the disappearing messages ----------

    /// The timers a chat can have, in seconds (0 is off).
    public static let ttlOptions: [Int] = [3600, 86400, 604800]
    /// Is this one of the timers a chat can have?
    public static func isTtl(_ x: Double) -> Bool {
        guard x == x.rounded() else { return false }
        return ttlOptions.contains(Int(x))
    }
    /// At most this many photos are picked (and drawn as one album) at once.
    public static let maxAlbum = 10
    /// The largest `acc` a location may carry (metres): beyond it the fix
    /// says nothing.
    public static let maxLocAcc: Double = 10_000_000
    /// Coordinates are rounded to this many decimals before they are sent.
    public static let locDecimals = 5
    /// A coordinate as it is sent: rounded to `locDecimals` decimals.
    public static func roundCoord(_ x: Double) -> Double {
        (x * pow(10, Double(locDecimals))).rounded() / pow(10, Double(locDecimals))
    }
    public static let audioMimes = [
        "audio/webm", "audio/ogg", "audio/mp4", "audio/mpeg", "audio/aac", "audio/wav", "audio/x-m4a", "audio/flac",
    ]

    /// How long a P2P signal stays worth answering.
    public static let p2pSignalTtlMs: Double = 60_000
    // ---------- the frames (shared/src/protocol.ts, the socket's own caps) ----------
    /// Envelopes one batched POST may carry (shared/src/protocol.ts's MAX_BATCH).
    public static let maxBatch = 16
    /// Bytes one batched POST may carry: MAX_BATCH bodies of MAX_BODY_BYTES.
    public static let maxBatchBodyBytes = Cha7Protocol.maxBatch * Cha7Protocol.maxBodyBytes
    /// Ack keys one frame may carry.
    public static let maxAckKeys = 500
    /// Contacts (accepted + blocked + group) one frame may carry.
    public static let maxContacts = 1000
    /// Messages a stranger can send before being accepted (the server's default; the admin's is in `ServerConfig`).
    public static let maxStrangerMessages = 10
    /// Distinct strangers an inbox tracks.
    public static let maxStrangers = 500
    /// Per sender, per recipient inbox: messages per minute.
    public static let ratePerMinute = 60
    /// Undelivered messages an inbox holds, per sender and in total.
    public static let maxStoredPerSender = 1000
    public static let maxStoredTotal = 10_000    /// Edit and delete-for-everyone windows (WhatsApp-like). Checked by both sides.
    public static let editWindowMs: Double = 60 * 60 * 1000
    public static let deleteWindowMs: Double = 2 * 24 * 60 * 60 * 1000

    // ---------- the calls (shared/src/payload.ts) ----------

    /// A voice call's offer rings on a device until this is old, counted from
    /// when the server took it, not from when it reached the device: an app
    /// that was closed (and opened from the "Incoming call" push) rings for
    /// what is left. An older one is a missed call.
    public static let callRingMs: Double = 60_000
    /// Below this much ringing time left, an offer is not worth ringing for: a
    /// missed call.
    public static let callMinRingMs: Double = 3_000
    /// How many people a group's call holds: the web's own limit.
    public static let groupCallMax: Int = 4
    /// The caller waits this much longer than the ringing: an answer tapped at
    /// the last second still has to gather and arrive.
    public static let callAnswerGraceMs: Double = 15_000

    // ---------- time ----------

    /// The UTC day a timestamp falls in: the epoch a rotating key belongs to.
    public static func epochOf(_ ms: Double) -> Int {
        Int(floor(ms / rotateMs))
    }

    /// The expiry of a rotating key: fixed by the epoch, and the epoch is
    /// inside the signature, so nobody (the server included) can stretch it.
    public static func rkeyExpiry(_ e: Int) -> Double {
        Double(e + 1) * rotateMs + rkeyGraceMs
    }

    /// May a message be sealed to the key of epoch `e` now? Not expired, and
    /// not from the future (one epoch of clock slack).
    public static func rkeyUsable(_ e: Int, now: Double) -> Bool {
        e > handoffEpoch && e <= epochOf(now) + 1 && now < rkeyExpiry(e)
    }

    /// Is the key an envelope names one a message may still be sealed to? The
    /// server refuses the rest (410). Epoch 0 is a key handoff between devices
    /// of one account, and only ever to one's own inbox.
    public static func envKeyOk(from: String, to: String, k: Int, now: Double) -> Bool {
        if k == handoffEpoch { return from == to }
        return k <= epochOf(now) + 1 && now < rkeyExpiry(k) + maxFutureMs
    }
}

// MARK: - Pattern matching

/// A field check: `PUBKEY_RE.test(s)` in the TypeScript. The patterns above
/// are written as plain ranges, so this is a handful of comparisons and not an
/// NSRegularExpression on the hot path of every received message.
enum FieldPattern {
    /// `[A-Za-z0-9_-]` — every base64url character, no padding, no `+/`.
    static func isBase64URLChar(_ b: UInt8) -> Bool {
        switch b {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2D: return true  // 0-9 A-Z a-z _ -
        default: return false
        }
    }

    /// The whole string is base64url characters. ASCII-only on purpose: a
    /// non-ASCII byte is not in the class, so "ó" fails the way /…/.test does.
    static func isBase64URL(_ s: String) -> Bool {
        var bytes = [UInt8]()
        bytes.reserveCapacity(s.utf8.count)
        for b in s.utf8 where !isBase64URLChar(b) { return false }
        return true
    }

    /// base64url of exactly `count` characters, nothing else.
    static func matches(_ s: String, base64Len count: Int) -> Bool {
        s.utf8.count == count && isBase64URL(s)
    }

    /// The pubkey / X25519 / hash / cert / redeem form: 43 base64url chars.
    static func isPubkey(_ s: String) -> Bool { matches(s, base64Len: 43) }
    /// An X25519 public key: the same 43 characters, a different key.
    static func isXKey(_ s: String) -> Bool { matches(s, base64Len: 43) }
    /// An ML-KEM-768 public key: 1184 bytes as base64url (1579 chars).
    static func isMKey(_ s: String) -> Bool { matches(s, base64Len: Cha7Protocol.mkeyChars) }
    /// An ML-KEM-768 ciphertext: 1088 bytes as base64url (1451 chars).
    static func isMCt(_ s: String) -> Bool { matches(s, base64Len: Cha7Protocol.mctChars) }
    /// The message id / group id / blob id / nonce / device id form: 22 chars.
    static func isMsgId(_ s: String) -> Bool { matches(s, base64Len: 22) }
    /// A device id (the server's `DEVICE_RE`): 22 base64url characters. The
    /// same form as a message id, under its own name so the reading says
    /// what it is.
    static func isDeviceId(_ s: String) -> Bool { matches(s, base64Len: 22) }
    /// An Ed25519 signature: 86 chars.
    static func isSignature(_ s: String) -> Bool { matches(s, base64Len: 86) }

    /// A blob nonce prefix: 22 chars (16 bytes, which base64url writes in 22).
    static func isBlobNoncePrefix(_ s: String) -> Bool { matches(s, base64Len: 22) }

    /// The ciphertext: exactly one of the padded sizes, as base64url
    /// characters. Anything else is refused: an envelope that is not padded is
    /// not an envelope of this version, and the server would refuse it too.
    static func isCiphertext(_ s: String) -> Bool {
        Cha7Protocol.ctChars.contains(s.utf8.count) && isBase64URL(s)
    }

    /// An SDP: `v=0` then printable ASCII lines. /^v=0\r?\n[\x20-\x7e\r\n]+$/
    /// — and that class ends every browser line with a space, so the trailing
    /// \x20 before each \r\n is in it, not decoration.
    static func isSdp(_ s: String) -> Bool {
        var bytes = Array(s.utf8)
        if bytes.starts(with: Array("v=0".utf8)) {
            bytes.removeFirst(3)
            if bytes.first == 0x0D { bytes.removeFirst() }
            guard bytes.first == 0x0A else { return false }
            bytes.removeFirst()
            guard !bytes.isEmpty else { return false }
            return bytes.allSatisfy { $0 == 0x0A || $0 == 0x0D || (0x20...0x7E).contains($0) }
        }
        return false
    }

    /// A call's SDP must have an audio line and no video line: /\nm=audio / and /\nm=video /.
    static func sdpHasAudioLine(_ s: String) -> Bool { s.contains("\nm=audio ") }
    static func sdpHasVideoLine(_ s: String) -> Bool { s.contains("\nm=video ") }
}
