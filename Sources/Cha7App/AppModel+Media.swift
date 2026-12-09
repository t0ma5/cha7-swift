// The files: from the server to the disk, and from the disk to the server.
//
// The planner says "fetch this row's file" (`BatchEffect.fetch`), and this is
// what happens next: the chunks come down one by one, they are opened with the
// file's own key, and the file is written whole. Then the row is told that it
// is here (`have`), and the bubble can draw it.
//
// The other way round: a file that is going out is sealed in chunks and
// uploaded to the recipient's inbox BEFORE the message that announces it goes
// out. The web client does exactly that (`payloadFor`, chats.svelte.ts:2292):
// a message that arrived before its bytes would be a message with a photo that
// never loads. The upload is idempotent (the server keeps the chunk it has),
// so a retry is free.
//
// The download is a download from MY inbox: the file of a message that was
// sent to me lies in my own inbox, and the signature that asks for it is
// mine. (A file shared with a group lives in the owner's inbox, and that one
// needs the membership certificate — the certificate stage is not here yet.)
//
// A file that is not on the server any more is not an error to shout about:
// the web client says "No longer on the server" and leaves the row as it is,
// so the message is still there and the file is simply not here.

import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import Cha7Core

// MARK: - What can go wrong with a file that is going out

/// The reasons the web client gives, in its words (`media.ts`).
enum MediaSendError: Error, Equatable {
    /// Empty or over the limit: "File is empty or over 10 MB."
    case tooBig
    /// Not something that can be sent: "Can't read that image."
    case notReadable
    /// An audio file the protocol does not carry: "That audio format is not supported."
    case notAudio
    /// The app cannot write its own folder: "The file is no longer on this device."
    case noLocalCopy

    var message: String {
        switch self {
        case .tooBig: return "File is empty or over 10 MB."
        case .notReadable: return "Can't read that image."
        case .notAudio: return "That audio format is not supported."
        case .noLocalCopy: return "The file is no longer on this device."
        }
    }
}

// MARK: - A file that is ready to go

/// The file that was picked and has not gone yet, and the caption that goes
/// with it.
///
/// A shared object, like the draft: the composer's state outlives the view
/// that draws it — a window that is rebuilt keeps the file it was about to
/// send — and an extension cannot add a stored property to the model.
@MainActor
final class PendingAttachment: ObservableObject {
    /// The file, prepared and waiting.
    @Published var media: AppModel.PreparedMedia?
    /// The photos of an album, prepared and waiting (2+, photos only).
    ///
    /// A window that is rebuilt keeps them, the way it keeps a single file.
    @Published var album: [AppModel.PreparedMedia] = []
    /// Its caption.
    @Published var caption: String = ""
    /// While the file is being read and prepared (the web's `preparing`).
    @Published var preparing = false

    /// The one the app has.
    static let shared = PendingAttachment()

    /// Nothing is waiting.
    func clear() {
        media = nil
        album = []
        caption = ""
        preparing = false
    }
}

extension AppModel {
    /// A file the person picked, ready to be sent: what it is, the facts that
    /// travel with it, and the reference the wire needs.
    struct PreparedMedia: Sendable {
        /// Image, audio, video or file — the web's four kinds.
        var kind: MediaKind
        /// One of the protocol's mimes.
        var mime: String
        /// The file's name, cleaned. A photo and a voice note have none.
        var name: String?
        /// The image's size in px.
        var w: Double?
        var h: Double?
        /// The audio's length, in seconds.
        var dur: Double?
        /// The tiny preview that travels inside the message.
        var thumb: String?
        /// A recorded voice note's waveform (48 bars). Only for an audio with
        /// no name.
        var wave: String?
        /// The blob: its id, its key, its nonce prefix and its size.
        var blob: BlobRef
        /// The file's own bytes, as they are on this device.
        var bytes: Data
    }
}

extension AppModel {
    /// The file the person picked, ready to be sent.
    ///
    /// The reading of the file — the bytes, the size of a photo, the length of
    /// an audio — happens OFF the main thread: a forty-megapixel picture is a
    /// second of work, and the window has to keep moving while it happens.
    func prepareMedia(from url: URL) async throws -> PreparedMedia {
        let maxBytes = maxFileBytes
        return try await Task.detached(priority: .userInitiated) {
            try await MediaPrepare.prepare(from: url, maxBytes: maxBytes)
        }.value
    }
}

/// The preparation of a file that is going out: what it is, and the facts
/// that travel with it.
///
/// The web client shrinks an image to 1600 px on the long side and re-encodes
/// it — which also drops the metadata (the GPS of a phone photo) — makes a
/// 40 px preview out of it, and reads the length of an audio file. The same
/// three facts are read here, with ImageIO and AVFoundation instead of a
/// canvas: a Mac has no canvas, and the file the person picked is already on
/// the disk.
///
/// An animated GIF is the exception: it is not re-encoded (that would keep
/// one frame of it), it goes as the file it is, so that it still moves on
/// the other side — the web's `prepareGif`, and its `Gif` here.
///
/// The bytes that go on the wire are the file's own, sealed in chunks
/// (`MediaFile.seal`): the wire does not care what they are.
enum MediaPrepare {
    /// The long side the web client shrinks to.
    static let maxImageSide = 1600
    /// The long side of the preview that travels inside the message.
    static let thumbSide = 40

    /// The file, ready to be sent.
    static func prepare(from url: URL, maxBytes: Int = Blob.maxMediaBytes) async throws -> AppModel.PreparedMedia {
        let bytes = try Data(contentsOf: url)
        guard !bytes.isEmpty, bytes.count <= maxBytes else { throw MediaSendError.tooBig }
        let type = UTType(filenameExtension: url.pathExtension.lowercased())

        // An animated GIF goes as the file it is (the web's `prepareGif`):
        // it is not re-encoded, so it still moves on the other side. The
        // bytes on the wire are the file's own, with the type the protocol
        // carries for a GIF (`image/gif`).
        //
        // A GIF that is not animated, or that is too large on screen or on
        // the wire, is not one of these: it falls through to the photo below
        // and is shrunk like any photo.
        if let gif = Gif.gifDecision(bytes: bytes, maxBytes: maxBytes) {
            return AppModel.PreparedMedia(kind: .image, mime: "image/gif", name: nil,
                                           w: Double(gif.w), h: Double(gif.h), dur: nil,
                                           thumb: gifThumb(bytes: bytes),
                                           blob: try MediaFile.newRef(size: bytes.count),
                                           bytes: bytes)
        }

        // An image: its size, its preview, and a smaller copy when it is big
        // or when its type the protocol does not carry.
        if let image = imageFacts(bytes: bytes) {
            let ready = (image.longSide > maxImageSide
                         || !Cha7Protocol.imageMimes.contains(image.mime)) ? shrink(image) : image
            return AppModel.PreparedMedia(kind: .image, mime: ready.mime, name: nil,
                                           w: ready.w, h: ready.h, dur: nil, thumb: ready.thumb,
                                           blob: try MediaFile.newRef(size: ready.bytes.count),
                                           bytes: ready.bytes)
        }

        // A video: re-encoded here, always (the web's `lib/transcode.ts`):
        // smaller, and where and when it was filmed is gone. One that can't
        // be is never sent as a video: it goes as a plain file below, as in
        // the web.
        if type?.conforms(to: .movie) == true
            || VideoPlan.looksLikeVideo(type: type?.preferredMIMEType ?? "",
                                        name: url.lastPathComponent) {
            if case .success(let video) = await MediaConvert.video(from: url, maxBytes: maxBytes) {
                return AppModel.PreparedMedia(kind: .video, mime: "video/mp4", name: nil,
                                               w: Double(video.w), h: Double(video.h),
                                               dur: video.dur, thumb: video.thumb,
                                               blob: try MediaFile.newRef(size: video.bytes.count),
                                               bytes: video.bytes)
            }
        }

        // An audio file: re-encoded too, so that its tags (artist, album,
        // cover art, comments) do not travel. When it can not be re-encoded,
        // the original goes without its ID3 (the web's `stripId3`).
        if type?.conforms(to: .audio) == true {
            let mime = audioMime(for: type)
            guard Cha7Protocol.audioMimes.contains(mime) else { throw MediaSendError.notAudio }
            if let small = await MediaConvert.audio(from: url), small.bytes.count <= maxBytes {
                return AppModel.PreparedMedia(kind: .audio, mime: small.mime, name: "Audio",
                                               w: nil, h: nil, dur: small.dur,
                                               thumb: nil,
                                               blob: try MediaFile.newRef(size: small.bytes.count),
                                               bytes: small.bytes)
            }
            // The original, without its tags.
            let plain = Id3.strip(bytes, mime: mime)
            return AppModel.PreparedMedia(kind: .audio, mime: mime, name: "Audio",
                                           w: nil, h: nil, dur: await audioDuration(url: url),
                                           thumb: nil,
                                           blob: try MediaFile.newRef(size: plain.count),
                                           bytes: plain)
        }

        // Anything else: only a cleaned name and the bytes, typed so that no
        // app shows or runs it (the web's `fileAttachment`).
        return AppModel.PreparedMedia(kind: .file, mime: Cha7Protocol.fileMime,
                                      name: Names.cleanFileName(url.lastPathComponent),
                                      w: nil, h: nil, dur: nil, thumb: nil,
                                      blob: try MediaFile.newRef(size: bytes.count),
                                      bytes: bytes)
    }

    /// What an image is: its size in px, its preview, and whether it has
    /// transparency. nil when the bytes are not an image at all.
    struct ImageFacts {
        var bytes: Data
        var mime: String
        var w: Double
        var h: Double
        var thumb: String
        var hasAlpha: Bool
        var longSide: Int { max(Int(w), Int(h)) }
    }

    /// The facts of an image, read with ImageIO.
    ///
    /// The type is the one ImageIO itself says the file is, not the one its
    /// name claims: a file with a lying extension is still read as what it is.
    private static func imageFacts(bytes: Data) -> ImageFacts? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        guard width > 0, height > 0 else { return nil }
        let mime = CGImageSourceGetType(source)
            .flatMap { UTType($0 as String)?.preferredMIMEType } ?? "image/jpeg"
        let alpha = CGImageSourceCreateImageAtIndex(source, 0, nil)?.alphaInfo
        let hasAlpha = alpha.map { $0 != .none && $0 != .noneSkipFirst && $0 != .noneSkipLast } ?? false
        let thumb = thumbnail(source: source) ?? ""
        return ImageFacts(bytes: bytes, mime: mime, w: Double(width), h: Double(height),
                          thumb: thumb, hasAlpha: hasAlpha)
    }

    /// The 40 px preview, as a JPEG's bytes in base64url.
    ///
    /// The web client makes it with a canvas and puts it in the message as
    /// base64url; the other side draws it as a JPEG. Here ImageIO makes the
    /// same picture and the bytes travel the same way.
    private static func thumbnail(source: CGImageSource) -> String? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard let data = encode(small, as: .jpeg, quality: 0.5) else { return nil }
        return Base64URL.encode(data)
    }

    /// The 40 px preview of a GIF: its FIRST frame, as a JPEG's bytes in
    /// base64url.
    ///
    /// The web client draws the first frame of the GIF onto a 40 px canvas;
    /// here ImageIO reads the picture at index 0 (the first frame) and makes
    /// the same thumbnail as for any photo. The preview is optional: a GIF
    /// ImageIO can not decode goes out without one.
    private static func gifThumb(bytes: Data) -> String {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return "" }
        return thumbnail(source: source) ?? ""
    }

    /// The smaller copy: 1600 px on the long side.
    ///
    /// The web client re-encodes every image (WebP, 0.82; JPEG, 0.85 if the
    /// browser has no WebP) — which also drops the metadata (the GPS of a phone
    /// photo). Here the copy is a JPEG at 0.85, or a PNG when the picture has
    /// transparency: JPEG would flatten the alpha onto black, and a sticker
    /// with a black box around it is worse than a big file.
    private static func shrink(_ image: ImageFacts) -> ImageFacts {
        guard let source = CGImageSourceCreateWithData(image.bytes as CFData, nil) else { return image }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return image }
        let type: UTType = image.hasAlpha ? .png : .jpeg
        guard let data = encode(small, as: type, quality: image.hasAlpha ? 1.0 : 0.85) else { return image }
        let shrunk = CGImageSourceCreateWithData(data as CFData, nil)
        let props = shrunk.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        let w = (props?[kCGImagePropertyPixelWidth] as? Int) ?? Int(image.w)
        let h = (props?[kCGImagePropertyPixelHeight] as? Int) ?? Int(image.h)
        return ImageFacts(bytes: data, mime: type.preferredMIMEType ?? "image/jpeg",
                          w: Double(w), h: Double(h), thumb: image.thumb, hasAlpha: image.hasAlpha)
    }

    /// A CGImage as the bytes of a file of this type.
    private static func encode(_ image: CGImage, as type: UTType, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// The mime of an audio file, in the spellings the protocol carries.
    ///
    /// The web client normalizes the type the browser reports
    /// ("audio/webm;codecs=opus" → "audio/webm", "audio/m4a" → "audio/x-m4a",
    /// "audio/mp3" → "audio/mpeg"); here the type comes from the extension, and
    /// the same three renamings are applied.
    private static func audioMime(for type: UTType?) -> String {
        switch type?.preferredFilenameExtension?.lowercased() {
        case "m4a", "mp4": return "audio/x-m4a"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "aac": return "audio/aac"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        case "webm": return "audio/webm"
        case "caf": return "audio/x-m4a"
        default: return "audio/mp4"
        }
    }

    /// The length of an audio file, in seconds, rounded (the web rounds too).
    private static func audioDuration(url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return 0 }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return seconds.rounded()
    }
}


// MARK: - The album id a row was sent with

/// The album id of a row this device sent, kept out of the row itself:
/// `Message` (Cha7Core, read-only here) carries no `al`, so the id lives in a
/// side map keyed by "peer | id", remembered from the moment the row is made
/// until the end of the process. Received rows read theirs back from the
/// payload body the store keeps.
@MainActor private var albumIdsKey: UInt8 = 0

extension AppModel {
    /// The `al` of a row: sent by this device from a pick (the map), or a row
    /// that arrived with one (the stored payload, opened by the store).
    func albumId(for row: Message) -> String? {
        let key = row.peer + "|" + row.id
        if let cached = objc_getAssociatedObject(self, &albumIdsKey) as? [String: String?],
           cached.keys.contains(key) {
            return cached[key] ?? nil
        }
        // A sent row: the map is its only record. A received row: the stored
        // payload is its only record.
        let found: String? = if row.out {
            nil
        } else if let store,
                  let payload = try? store.payload(peer: row.peer, id: row.id),
                  case .media(let m) = payload {
            m.al
        } else {
            nil
        }
        var cached = objc_getAssociatedObject(self, &albumIdsKey) as? [String: String?] ?? [:]
        cached[key] = found
        objc_setAssociatedObject(self, &albumIdsKey, cached, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return found
    }

    /// Remembers the album id of a row the moment it is made: `payload(for:)`
    /// rebuilds a sent row's payload from its columns, and the replayed wire
    /// has to carry the same id the original did.
    func rememberAlbumId(_ al: String?, peer: String, id: String) {
        let key = peer + "|" + id
        var cached = objc_getAssociatedObject(self, &albumIdsKey) as? [String: String?] ?? [:]
        cached[key] = al
        objc_setAssociatedObject(self, &albumIdsKey, cached, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

// MARK: - The upload

extension AppModel {
    /// A file to the open chat, with its caption.
    ///
    /// The web's `sendMedia` (chats.svelte.ts:2096): the row goes in first as
    /// "sending" — so the bubble is there before the server has heard of it —
    /// the file is uploaded, and only then does the message that announces it
    /// go out. A message that arrived before its bytes would be a message with
    /// a photo that never loads.
    ///
    /// `al` — the album id this photo was sent with, if the pick carried more
    /// than one photo. It passes only for a photo and never a view-once
    /// message, and anything else gets it dropped here (the web's own guard).
    func sendMedia(_ prepared: PreparedMedia, caption: String, al: String? = nil, once onceOverride: Bool? = nil) async {
        guard let peer = openPeer, let store else { return }
        // The links lose their trackers and their AMP wrappers before the
        // caption is sealed (the web client's `sendMedia` does `cleanLinks`).
        let body = LinkClean.cleanLinks(caption.trimmingCharacters(in: .whitespacesAndNewlines))
        // Checked here, as the web checks it: an over-long caption would be
        // refused by the other app after "sent".
        guard body.utf8.count <= Cha7Protocol.maxCaptionBytes else {
            errorText = "Caption is over 2 KB."
            return
        }
        // The file is on this device already, under the blob's own name: that
        // is what a retry reads, and what the bubble draws while the upload
        // goes. It is written BEFORE the row, because the row says it is here.
        if let mediaStore {
            try? mediaStore.store(prepared.bytes, for: prepared.blob.id)
        }
        // View once: the toggle is for the NEXT message only. An album passes
        // its own once down to every photo instead of consuming it here.
        let once = onceOverride ?? draft.onceArmed
        if onceOverride == nil { draft.onceArmed = false }
        // The album id rides only on a photo, never a view-once message.
        let al = (al != nil && prepared.kind == .image && !once) ? al : nil
        let id = Base64URL.encode(cha7RandomBytes(16))
        // The album id is remembered before the row goes anywhere: the replay
        // path rebuilds its payload from the columns, and the row has no al.
        rememberAlbumId(al, peer: peer, id: id)
        let ts = DeviceClock.now()
        let media = MediaMeta(id: prepared.blob.id, key: prepared.blob.key, nb: prepared.blob.nb,
                              n: prepared.blob.n, size: prepared.blob.size,
                              kind: prepared.kind, mime: prepared.mime,
                              w: prepared.w, h: prepared.h, dur: prepared.dur,
                              thumb: prepared.thumb, fname: prepared.name, wave: prepared.wave,
                              have: true, uploaded: false)
        // A chat with a disappearing-messages timer: the file goes out
        // under it, like every other message of that chat.
        let ttl = timer(of: peer)
        let exp = ttl > 0 ? Cha7Expire.expiry(sent: ts, ttl: ttl, now: DeviceClock.now()) : nil
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: prepared.kind.rawValue,
                          kind: MessageKind(rawValue: prepared.kind.rawValue),
                          text: body, media: media,
                          once: once ? OnceInfo(st: .out, k: Once.kind(of: MessageKind(rawValue: prepared.kind.rawValue) ?? .text, fname: prepared.name)) : nil,
                          ttl: ttl > 0 ? ttl : nil, exp: exp)
        // A group: the file goes to my own inbox (the upload below) and the
        // payload says so, so the members know where to fetch it from.
        let group = groupInfo(of: peer)
        if let group, var groupMedia = row.media {
            groupMedia.at = myPub
            row.media = groupMedia
        }
        _ = try? store.save(row)
        loadMessages()
        // The bytes go up before the message that announces them.
        if let error = await uploadMedia(for: row, group: group) {
            errorText = error.message
            row.status = error.retry ? .sending : .failed
            _ = try? store.save(row)
            loadMessages()
            return
        }
        guard let payload = payload(for: row) else {
            row.status = .failed
            _ = try? store.save(row)
            loadMessages()
            errorText = "This message is no longer on this device. Delete it and send it again."
            return
        }
        // A message of mine in a group goes out once per member.
        if let group {
            await deliverToGroup(row, payload: payload, group: group)
            return
        }
        // The receipts waiting for this person ride along with the message:
        // one request for both (the web's `queueReceipts`).
        let error = await sendWithReceipts(to: peer, id: id, ts: ts, payload: payload)
        row.status = error == nil ? .sent : .failed
        _ = try? store.save(row)
        loadMessages()
        if let error {
            errorText = error.message
        } else {
            // The message left: this device drops its own copy of the content.
            dropOnceContent(peer: peer, id: id)
            // My other devices learn the outbound message from the sync copy.
            await syncOutgoing(row: row, text: body, al: al)
        }
    }
}


extension AppModel {
    /// The web's `sendAlbum` (chats.svelte.ts:2753): photos picked together at
    /// once, sent as one album.
    ///
    /// Each photo is its own message with its own file and key, in the order
    /// given; all of them carry the same album id, so every app draws them as
    /// one grid. The caption goes on the first photo only. Photos beyond the
    /// protocol's maximum are dropped. View once: each photo is its own
    /// view-once message instead — no album id, no shared caption — the web's
    /// own rule. The sends go one after the other; the upload of the next one
    /// does not start until the previous one finished, like the web's loop.
    func sendAlbum(_ photos: [PreparedMedia], caption: String) async {
        guard openPeer != nil else { return }
        let list = photos.filter { $0.kind == .image }.prefix(Cha7Protocol.maxAlbum)
        guard !list.isEmpty else { return }
        // The toggle is for the next messages only, and an album's photos are
        // all of them that next message: it is consumed once, here.
        let once = draft.onceArmed
        draft.onceArmed = false
        // No album id when it is a view-once pick — each photo is its own
        // message, and the web sends no album id in that case either.
        let al: String? = list.count > 1 && !once ? Base64URL.encode(cha7RandomBytes(16)) : nil
        for (i, photo) in list.enumerated() {
            await sendMedia(photo, caption: i == 0 ? caption : "", al: al, once: once)
        }
    }
}

extension AppModel {
    /// A file dropped on the chat (the web's `Drop a file to send`).
    ///
    /// It is the same road a picked file travels: one file becomes the pending
    /// attachment, several photos become an album, and anything else is
    /// refused with the reason the picker would give.
    func stageDropped(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        if urls.count == 1, let url = urls.first {
            do {
                let prepared = try await prepareMedia(from: url)
                PendingAttachment.shared.album = []
                PendingAttachment.shared.media = prepared
                PendingAttachment.shared.caption = ""
            } catch {
                errorText = (error as? MediaSendError)?.message ?? "That file cannot be sent."
            }
            return
        }
        var photos: [PreparedMedia] = []
        for url in urls {
            guard let prepared = try? await prepareMedia(from: url), prepared.kind == .image else { continue }
            photos.append(prepared)
        }
        if photos.count > Cha7Protocol.maxAlbum {
            errorText = "Only the first \(Cha7Protocol.maxAlbum) photos were taken."
            photos.removeLast(photos.count - Cha7Protocol.maxAlbum)
        }
        if photos.count >= 2 {
            PendingAttachment.shared.media = nil
            PendingAttachment.shared.album = photos
            PendingAttachment.shared.caption = ""
        } else if photos.count == 1 {
            PendingAttachment.shared.album = []
            PendingAttachment.shared.media = photos.first
            PendingAttachment.shared.caption = ""
        } else {
            errorText = "Only photos can be dropped as an album."
        }
    }
}

extension AppModel {
    /// The file of a row goes to the recipient's inbox.
    ///
    /// This is the web's `payloadFor` half (`chats.svelte.ts:2292`): the file
    /// is read from this device, sealed in chunks, and every chunk is PUT to
    /// the recipient's inbox, signed the way the server checks it. When all of
    /// them are there the row is told so (`uploaded`), and only then does the
    /// message that announces the file go out.
    ///
    /// The upload is idempotent — the server keeps the chunk it has — so a
    /// retry after a crash is free.
    ///
    /// A file that is not on this device any more is not a failure to retry:
    /// it will never be there again, so the message waits for a tap and says
    /// so (the web's "The file is no longer on this device.").
    func uploadMedia(for row: Message, group: GroupInfo? = nil) async -> SendError? {
        guard let media = row.media else { return nil }
        guard media.uploaded != true else { return nil }
        // A file that several chats share is uploaded ONCE: the first of its
        // rows uploads it, and the others find it done (the web's
        // `sharedUploaded`).
        if let src = media.src, await sharedUploaded(src) {
            markUploaded(row)
            return nil
        }
        guard let identity, let net, let mediaStore else {
            return SendError(MediaSendError.noLocalCopy.message, retry: false)
        }
        // The membership certificate the upload carries (the web's member
        // header): the server refuses an upload without it.
        let cert = await store?.get("identity")?["cert"]?.stringValue ?? ""
        guard let bytes = try? mediaStore.load(media.id) else {
            return SendError(MediaSendError.noLocalCopy.message, retry: false)
        }
        let chunks: [Data]
        do {
            chunks = try MediaFile.seal(bytes: bytes, ref: media.blob)
        } catch {
            return SendError(MediaSendError.noLocalCopy.message, retry: false)
        }
        // Where the file goes, and who reads it there.
        //
        // The inbox is decided by the file's own `at`: a file that says it
        // lives in my own inbox is a shared file (a group's, or one forwarded
        // to several chats), and it is uploaded once, to my own inbox, for
        // everybody who is to read it. A file that does not goes to the
        // recipient's own inbox, and nobody else reads it.
        let destination = ForwardRules.destination(peer: row.peer, at: media.at, myPub: myPub,
                                                   readers: media.rd, group: group, me: myPub)
        // Every chunk, oldest first, and the first refusal stops it: the
        // server keeps the chunks it has, so the retry continues where this
        // one stopped.
        let error = await BlobUpload.upload(chunks: chunks) { index, chunk, hash in
            await net.blobPut(to: destination.to, from: identity, cert: cert, id: media.storedId,
                              index: index, total: chunks.count, readers: destination.readers,
                              body: chunk, bodyHash: hash)
        }
        if let error { return error }
        // The file is in my own inbox: the server may stop holding the chunks
        // (the web's `blobdone`), and a shared upload is remembered so the
        // other chats do not upload it again.
        if destination.to == myPub {
            await driver?.send(.blobdone(id: media.storedId))
            if let src = media.src { await noteSharedUpload(src) }
        }
        // And now the row says the file is there.
        markUploaded(row)
        return nil
    }

    /// The row is told that its file is on the server.
    ///
    /// A whole-row write, with the row read again first: the flag lives
    /// inside the media record, and a copy of the row from before the upload
    /// would put it back. The readers go with it: they were only needed for
    /// the upload itself.
    private func markUploaded(_ row: Message) {
        guard let store, var fresh = try? store.message(peer: row.peer, id: row.id),
              var meta = fresh.media else { return }
        meta.uploaded = true
        meta.rd = nil
        fresh.media = meta
        _ = try? store.save(fresh)
        if openPeer == fresh.peer,
           let n = messages.firstIndex(where: { $0.id == fresh.id }) {
            messages[n] = fresh
        }
    }

    // ---------- the shared uploads ----------

    /// The key the finished shared uploads are remembered under (the web's
    /// `SHARED_UPLOADS_KEY`).
    static let sharedUploadsKey = "sharedUploads"
    /// How many of them are remembered (the web's `SHARED_UPLOADS_KEPT`).
    static let sharedUploadsKept = 100

    /// Was this shared upload (of a forwarded file, by its id on the server)
    /// already finished on this device?
    ///
    /// A file that goes to several chats is uploaded ONCE, for all of them:
    /// the first of its rows uploads it, and the others find it done here.
    func sharedUploaded(_ src: String) async -> Bool {
        guard let store else { return false }
        guard let value = await store.get(Self.sharedUploadsKey) else { return false }
        let list = value.arrayValue?.compactMap { $0.stringValue } ?? []
        return list.contains(src)
    }

    /// Remembers a finished shared upload, so the messages for the other chats
    /// do not upload it again — also after a restart.
    func noteSharedUpload(_ src: String) async {
        guard let store else { return }
        let current = (await store.get(Self.sharedUploadsKey))?.arrayValue?.compactMap { $0.stringValue } ?? []
        guard !current.contains(src) else { return }
        var list = current + [src]
        if list.count > Self.sharedUploadsKept {
            list = Array(list.suffix(Self.sharedUploadsKept))
        }
        await store.set(Self.sharedUploadsKey, .array(list.map { .string($0) }))
    }
}

// MARK: - Asking the other devices for a file

extension AppModel {
    /// Whether this account has another device (the web's `chats.multi`).
    ///
    /// The list of the account's devices comes with the hello frame; without
    /// it there is no answer, and the offer is not made.
    var otherDevices: Bool {
        let state = AppModel.devicesState
        guard state.loaded, !state.devices.isEmpty else { return false }
        return state.devices.contains { $0.id != state.thisDeviceId }
    }

    /// Ask my other devices for a file that is not here (the web's
    /// `askDevices`, chats.svelte.ts:1346).
    ///
    /// The row is marked as asked — so the screen says so and waits — and a
    /// `want` goes to my own inbox: the other devices of the account read it
    /// there, and one that still has the file answers with `ready`.
    ///
    /// Nothing happens when the file is here, when the message is gone, or
    /// when this account has no other device: there is nobody to ask.
    func askDevices(_ message: Message) async {
        guard driver != nil, let store,
              var row = try? store.message(peer: message.peer, id: message.id),
              var media = row.media, !media.have, !row.deleted, otherDevices else { return }
        // The asking replaces the error: the file is not broken, it is
        // somewhere else (the web stores the row the same way).
        media.error = nil
        media.asked = DeviceClock.now()
        row.media = media
        put(row)
        await syncWant(peer: message.peer, id: message.id)
    }

    /// Another device of mine wants this message's file: my copy goes to my
    /// own inbox again — the same key, the same chunks — and the device that
    /// asked is told that it is there (the web's `shareFile`,
    /// chats.svelte.ts:1354).
    ///
    /// The file of a view-once message is never shared: each device has its
    /// own copy until one of them opens it.
    func shareFile(peer: String, id: String) async {
        guard let store, let row = try? store.message(peer: peer, id: id),
              let media = row.media, media.have, !row.deleted, row.once == nil,
              let identity, let net, let mediaStore, let driver else { return }
        // My copy, and it has to be the file the message names.
        guard let bytes = try? mediaStore.load(media.id), bytes.count == media.size else { return }
        guard let chunks = try? MediaFile.seal(bytes: bytes, ref: media.blob) else { return }
        let cert = await store.get("identity")?["cert"]?.stringValue ?? ""
        // The same upload as the one that sent it, to my own inbox: the
        // device that asked reads it from there.
        let error = await BlobUpload.upload(chunks: chunks) { index, chunk, hash in
            await net.blobPut(to: identity.publicKeyB64, from: identity, cert: cert,
                              id: media.storedId, index: index, total: chunks.count,
                              readers: nil, body: chunk, bodyHash: hash)
        }
        // The server is full or busy: the device that asked can ask again.
        if error != nil { return }
        // This device has it: only the devices without it hold the server copy.
        await driver.send(.blobdone(id: media.storedId))
        // And the device that asked is told that the file is there.
        await syncReady(peer: peer, id: id)
    }
}

// MARK: - Coming down

extension AppModel {
    /// The file of a message: fetched, opened and written.
    ///
    /// The row is updated at the end, and only if the file is really here: a
    /// row that says it has a file it does not have is worse than a row that
    /// says it does not.
    func fetchMedia(_ message: Message) async {
        guard let media = message.media, !media.have else { return }
        guard let identity, let net, let mediaStore else { return }
        // The file is in my own inbox: the message was sent to me. A file that
        // lives in somebody else's inbox (a group's) is there instead.
        let own = identity.publicKeyB64
        let at = media.at ?? own
        var chunks = await downloadChunks(media: media, at: at, net: net, identity: identity)
        if chunks == nil, media.asked != nil, at != own {
            // It is gone from the inbox it was in, and I asked my other
            // devices for it: one of them put its copy in my own inbox (the
            // web's `fetchMedia`).
            chunks = await downloadChunks(media: media, at: own, net: net, identity: identity)
        }
        guard let chunks else { return }
        let bytes: Data
        do {
            bytes = try MediaFile.open(chunks: chunks, ref: media.blob)
        } catch {
            return
        }
        do {
            try mediaStore.store(bytes, for: media.id)
        } catch {
            return
        }
        // And now the row says so.
        if let store, var row = try? store.message(peer: message.peer, id: message.id), var m = row.media {
            m.have = true
            // The file is here: there is nothing left to ask for, and nothing
            // left to fail (the web's `fetchMedia` writes the same three).
            m.error = nil
            m.asked = nil
            m.removed = nil
            row.media = m
            _ = try? store.save(row)
        }
        reload()
    }

    /// The chunks of a file, from the inbox they are in.
    ///
    /// nil when they are not there: the server does not have them any more, or
    /// the answer was a refusal. The row is left as it is in that case — the
    /// screen says that the file is not here.
    private func downloadChunks(media: MediaMeta, at: String, net: Net, identity: Identity) async -> [Data]? {
        var chunks: [Data] = []
        for index in 0..<media.n {
            let answer = await net.blobGet(me: identity, cert: "", at: at, id: media.storedId, index: index)
            switch answer {
            case .chunk(let data):
                chunks.append(data)
            case .gone:
                // It is gone from the server: the row keeps saying that it has
                // a file, and the screen says it is not here.
                return nil
            case .error:
                return nil
            }
        }
        return chunks
    }
}
