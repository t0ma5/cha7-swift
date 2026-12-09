// The profile photo, from this device to the others.
//
// The photo is a small square that travels inside one sealed envelope
// (the `avatar` payload): to every accepted contact, and to my other
// devices. It is never stored as a message and the server never sees it.
//
// The rules are the web's (`shared/src/avatar.ts`, already in the core as
// `Avatar`); the encoder is the app's (`AvatarEncoder.swift`).

import AppKit
import Cha7Core

@MainActor
extension AppModel {
    /// Sets my profile photo (the web's `setAvatar`).
    ///
    /// The picture is encoded, checked, and sent to everyone who should
    /// see it: every accepted contact, and my other devices.
    public func setAvatar(from url: URL) async {
        guard let image = AvatarEncoder.image(at: url) else {
            errorText = "That file is not a picture this app can use."
            return
        }
        guard let encoded = AvatarEncoder.encode(image) else {
            errorText = "That picture could not be made small enough to send."
            return
        }
        await sendAvatar(encoded.img)
    }

    /// Sets my profile photo out of the editor: the square the person chose,
    /// already encoded and checked.
    public func setAvatar(_ encoded: EncodedAvatar) async {
        await sendAvatar(encoded.img)
    }

    /// Sets my profile photo to nothing (the web's `setAvatar('')`):
    /// the photo goes and everybody is told.
    public func removeAvatar() async {
        await sendAvatar("")
    }

    /// The photo, and the hour it changed, go out to everyone who should
    /// see them.
    ///
    /// The newest change wins: the `at` is this device's clock, and the
    /// other side keeps the newest one it has seen.
    private func sendAvatar(_ img: String) async {
        guard let driver, !myPub.isEmpty else { return }
        let at = Int(DeviceClock.now())
        let payload = Payload.avatar(.init(at: at, img: img))
        // My other devices: they show the photo too.
        let id = Base64URL.encode(cha7RandomBytes(16))
        _ = await driver.send(to: myPub, id: id, ts: DeviceClock.now(), payload: payload)
        // And every accepted contact: one envelope each.
        for chat in chats where chat.status == .accepted {
            let cid = Base64URL.encode(cha7RandomBytes(16))
            // The receipts waiting for this person ride along with it (the
            // web's `queueControl`).
            _ = await sendWithReceipts(to: chat.pub, id: cid, ts: DeviceClock.now(), payload: payload)
        }
        // This device keeps its own copy on the row of the chat with
        // itself, like the web does.
        if let store {
            try? store.setChatState(myPub, [
                ("avAt", .number(Double(at))),
                ("avImg", .string(img)),
            ])
        }
        avatarChanged = true
        objectWillChange.send()
    }

    /// My own profile photo, as this device has it (the web's
    /// `c.av.img` of the chat with myself).
    var myAvatar: String? {
        guard let store else { return nil }
        let img = store.chatState(myPub)["avImg"]?.stringValue ?? ""
        return img.isEmpty ? nil : img
    }

    /// The photo of a contact, as this device has it.
    func avatar(of peer: String) -> String? {
        guard let store else { return nil }
        let img = store.chatState(peer)["avImg"]?.stringValue ?? ""
        return img.isEmpty ? nil : img
    }

    /// The photo of a chat, as it travels (base64url), when this device has
    /// one to draw.
    ///
    /// The web's rule (Avatar.svelte:33 and its `avatarUrl`): a photo is
    /// drawn for a contact of mine — not for a group, not for someone I
    /// blocked, not for a request that is not accepted yet, and not for my
    /// own notes chat, which shows its initial.
    func avatarSource(for chat: Contact) -> String? {
        guard chat.group == nil, chat.status == .accepted, !isNotes(chat.pub) else { return nil }
        return avatar(of: chat.pub)
    }
}

// MARK: - The photos of the chat list

/// The profile photos the chat list draws.
///
/// A photo is a small square that travels base64url: it is decoded away
/// from the list, and the same photo is decoded once (the web's `avUrls`).
@MainActor
final class AvatarPhotos {
    /// The pictures, by the account key.
    private var images: [String: NSImage] = [:]
    /// The photo each picture came from: a photo that changed is drawn again.
    private var sources: [String: String] = [:]

    /// The picture of a chat, or nil: no photo here, or one this device
    /// cannot read.
    ///
    /// The bytes are decoded off the main thread, so a long list is not
    /// stopped by a picture.
    func photo(of pub: String, source: String?) async -> NSImage? {
        guard let source, !source.isEmpty else { return nil }
        if sources[pub] == source, let known = images[pub] { return known }
        guard let data = await Task.detached(priority: .utility) { Base64URL.decode(source) }.value,
              let image = NSImage(data: data) else { return nil }
        sources[pub] = source
        images[pub] = image
        return image
    }
}

extension AppModel {
    /// The photos of the chat list (the web's `avUrls`): one box for the
    /// app, like the other shared states.
    static let avatarPhotos = AvatarPhotos()
}
