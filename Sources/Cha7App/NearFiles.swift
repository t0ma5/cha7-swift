// The files of a nearby chat: what the chat holds in memory, and how the
// bytes go out over the data channel.
//
// The web client own part is `web/src/lib/p2p.svelte.ts` (the flow of a
// file) and `web/src/lib/p2pwire.ts` (the frames, in the core). This is the
// app's half: the file as the screen shows it, the channel the bytes go out
// on, and the preparation of the file that was picked.
//
// A file of a nearby chat is never written to the disk and never stored: the
// bytes are in the memory of the chat, they go when the chat ends, and the
// oldest ones go before that, to make room for the new ones.

import AppKit
import AVFoundation
import Foundation
import WebRTC
import Cha7Core

// MARK: - The constants

/// Sending a file: stop handing bytes to the channel above this much waiting
/// (the web's SEND_HIGH_BYTES).
public let nearSendHighBytes: UInt64 = 1024 * 1024

/// ... and go on below this much waiting (the web's SEND_LOW_BYTES).
public let nearSendLowBytes: UInt64 = 256 * 1024

/// The files kept in memory, both ways together; past this the oldest ones
/// are let go ("no longer kept"). The web's MAX_HELD_BYTES.
public let nearMaxHeldBytes = 250 * 1024 * 1024

// MARK: - The file

/// A photo, an audio or any other file of a P2P chat (the web's P2pFile).
///
/// The same file in a nearby chat (with QR codes) and in a P2P chat (with
/// the server's envelopes): it is held in memory, never stored: the bytes go
/// when the chat ends, and the oldest ones go before that, to make room.
public struct P2PFile: Sendable, Equatable {
    /// What the file is: an image, an audio, a video or any other file.
    public var kind: MediaKind
    /// The type: one of the fixed ones of the kind, never the file's own claim.
    public var mime: String
    /// How many bytes the file has.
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
    /// The bytes that have gone (mine) or come (theirs).
    public var done: Int
    /// The whole file, when it is here: mine from the start, theirs when the
    /// last byte is in.
    public var bytes: Data?
    /// The first frame of a video, as the bytes of a picture.
    public var poster: Data?
    /// The transfer broke off.
    public var failed: Bool
    /// Dropped to make room ("no longer kept").
    public var gone: Bool

    public init(kind: MediaKind, mime: String, size: Int, name: String, w: Int? = nil, h: Int? = nil,
                dur: Int? = nil, wave: String? = nil, done: Int = 0, bytes: Data? = nil,
                poster: Data? = nil, failed: Bool = false, gone: Bool = false) {
        self.kind = kind
        self.mime = mime
        self.size = size
        self.name = name
        self.w = w
        self.h = h
        self.dur = dur
        self.wave = wave
        self.done = done
        self.bytes = bytes
        self.poster = poster
        self.failed = failed
        self.gone = gone
    }
}

/// The file of a nearby chat: the same file of a P2P chat.
public typealias NearFile = P2PFile

// MARK: - The file that is picked

/// A file that is ready to go over a nearby chat: its facts and its bytes.
struct NearPreparedFile: Sendable {
    /// What the file is.
    var kind: MediaKind
    /// The type, one of the fixed ones of the kind.
    var mime: String
    /// The name, cleaned.
    var name: String
    /// The size in px (a video always has both).
    var w: Int?
    /// The size in px (a video always has both).
    var h: Int?
    /// The length in seconds.
    var dur: Int?
    /// The bytes that go out.
    var bytes: Data
}

/// The file that goes over a nearby chat, prepared the way the web prepares
/// it (its `prepareFile`).
///
/// A photo is shrunk and re-encoded (which drops the metadata, the GPS of a
/// phone photo), a video is re-encoded to what the other side can play, an
/// audio is re-encoded too, and anything else goes as a plain file: a picture
/// the app can not read and a video it can not re-encode are never shown as
/// such.
///
/// The reading of the file happens OFF the main thread: a big picture is a
/// second of work, and the window has to keep moving while it happens.
func nearPrepareFile(at url: URL) async throws -> NearPreparedFile {
    let size = nearFileSize(at: url)
    if size == 0 { throw NearFileError.empty }
    // The limit is the one of the protocol (the web's P2P_MAX_FILE_BYTES):
    // the file that was picked is the one that goes out, unless it is a
    // picture or a video, which are re-encoded and so get smaller.
    if size > p2pMaxFileBytes { throw NearFileError.tooBig }
    let prepared = try await Task.detached(priority: .userInitiated) {
        try await MediaPrepare.prepare(from: url, maxBytes: p2pMaxFileBytes)
    }.value
    var file = NearPreparedFile(kind: prepared.kind, mime: prepared.mime,
                                name: Names.cleanFileName(url.lastPathComponent),
                                w: prepared.w.map { Int($0) }, h: prepared.h.map { Int($0) },
                                dur: prepared.dur.map { Int($0) }, bytes: prepared.bytes)
    switch prepared.kind {
    case .image:
        // The web's name for a picture: "photo.jpg", not the name it had on
        // this device.
        file.name = "photo.\(nearImageExt(prepared.mime))"
    case .video:
        file.name = "video.mp4"
    case .audio:
        file.name = Names.cleanFileName(url.lastPathComponent)
    case .file:
        break
    }
    return file
}

/// Why a file could not go out, in the words of the web.
enum NearFileError: Error {
    /// The file has nothing in it.
    case empty
    /// The file is over the limit.
    case tooBig
    /// The file could not be read at all.
    case unreadable

    var message: String {
        switch self {
        case .empty: return "That file is empty."
        case .tooBig: return "File is over 25 MB."
        case .unreadable: return "That file cannot be sent."
        }
    }
}

/// The size of a file on this device.
private func nearFileSize(at url: URL) -> Int {
    let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs?[.size] as? NSNumber)?.intValue ?? 0
}

/// The extension of a picture, the way the web writes it ("photo.jpg").
private func nearImageExt(_ mime: String) -> String {
    guard mime.hasPrefix("image/") else { return "bin" }
    if mime == "image/jpeg" { return "jpg" }
    return String(mime.dropFirst("image/".count))
}

// MARK: - The channel

/// The data channel of a nearby chat, with what a file transfer needs that the
/// peer connection does not give: binary frames, and how much is waiting in
/// the channel.
@MainActor
final class NearChannel {
    /// The peer connection the channel belongs to.
    private let peer: RTCPeer
    /// The channel, the last one that was seen.
    private var cached: RTCDataChannel?

    init(peer: RTCPeer) {
        self.peer = peer
    }

    /// Whether the channel is open.
    var isOpen: Bool { channel?.readyState == .open }

    /// Sends a frame of text.
    func send(text: String) {
        peer.send(text)
    }

    /// Sends the bytes of a file: a binary frame.
    @discardableResult
    func send(binary data: Data) -> Bool {
        guard let channel, channel.readyState == .open else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    /// How many bytes are waiting in the channel.
    var buffered: UInt64 { channel?.bufferedAmount ?? 0 }

    /// The channel of the peer.
    ///
    /// `RTCPeer` keeps its channel to itself, and that file is not this
    /// task's to change: a private member is only visible in the file that
    /// declares it. The mirror shows the stored properties of an object, the
    /// private ones too, so the channel is reached that way.
    private var channel: RTCDataChannel? {
        if let cached, cached.readyState != .closed { return cached }
        for child in Mirror(reflecting: peer).children where child.label == "channel" {
            if let found = child.value as? RTCDataChannel {
                cached = found
                return found
            }
        }
        cached = nil
        return nil
    }
}

// MARK: - The picture of a video

/// The first frame of a video, as the bytes of a PNG.
///
/// AVFoundation has no asset made of bytes: the video is written to a
/// temporary file, its first frame is read, and the file goes away again. The
/// chat keeps the bytes in memory, never the file.
func nearVideoPoster(_ bytes: Data) async -> Data? {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("cha7-near-(UUID().uuidString).mp4")
    do {
        try bytes.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let (image, _) = try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600))
        let bitmap = NSBitmapImageRep(cgImage: image)
        return bitmap.representation(using: .png, properties: [:])
    } catch {
        return nil
    }
}

// MARK: - The sizes, as the web writes them

/// The size of a file, as the web's `fmtSize` writes it.
func nearSizeText(_ bytes: Int) -> String {
    bytes >= 1024 * 1024
        ? String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
        : "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB"
}

/// The length of a file, as the web's `fmtDur` writes it.
func nearDurText(_ seconds: Int) -> String {
    let total = max(0, seconds)
    return "\(total / 60):\(String(format: "%02d", total % 60))"
}
