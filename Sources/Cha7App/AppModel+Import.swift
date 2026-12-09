// The import of a WhatsApp or Telegram export into a chat.
//
// The web client`s `lib/importer.ts` (the reader) and `chats.svelte.ts`s
// `importHistory` (the write), ported: the file is read here, on this device,
// and the messages become ordinary rows of the chat. Nothing is sent to the
// server or to the contact.
//
// The reader is the core`s (`Cha7Core/Importer.swift`), pure and tested
// there. What is here is what only an app can do: the panel, the file, the
// step "Which one is you?" and the write into the store.

import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Cha7Core

// MARK: - What an import did

/// The outcome of an import: how many rows were added, and how many were
/// already here.
struct ImportOutcome: Equatable {
    var added: Int
    var skipped: Int
    /// The line the screen shows when it is over.
    var message: String
}

// MARK: - The state of the screen

/// The state of the import screen: the file that was picked, the step
/// "Which one is you?" and the write.
///
/// It is on its own object (and not on the model) because an extension
/// cannot add a stored property to the model, and because the screen is
/// about one file at a time.
@MainActor
final class ImportModel: ObservableObject {
    /// Which export is being read.
    @Published var source: ImportSource = .whatsapp
    /// The file that was picked and read.
    @Published var picked: PickedChat?
    /// The name of the file, for the line under the buttons.
    @Published var fileName: String = ""
    /// Which sender is me: the export`s own id, not a key.
    @Published var me: String = ""
    /// While the file is read, or written.
    @Published var busy = false
    /// How many messages have been written.
    @Published var done = 0
    /// What went wrong, if anything.
    @Published var errorText: String?
    /// The line that says what the import did.
    @Published var outcome: String?

    /// How many messages the file holds.
    var count: Int { picked?.chat.msgs.count ?? 0 }

    /// The first messages of the file, for the preview.
    var preview: [ImportMsg] { Array((picked?.chat.msgs ?? []).prefix(8)) }

    /// The people who wrote, for the "Which one is you?" picker.
    var senders: [ImportSender] { picked?.chat.senders ?? [] }

    /// What the first message says, for the preview.
    func text(of m: ImportMsg) -> String {
        if !m.text.isEmpty { return m.text }
        if let media = m.media { return Importer.missingLabel(media.kind) }
        return ""
    }

    /// What the export calls a sender.
    func name(of id: String) -> String {
        senders.first(where: { $0.id == id })?.name ?? id
    }

    // MARK: The file

    /// Opens the panel and reads what was picked.
    func chooseFile() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = source == .telegram ? "Import a Telegram chat" : "Import a WhatsApp chat"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .json, .zip, .data]
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        read(url)
    }

    /// Reads the file: the bytes and the parsing off the window`s thread, so
    /// a big export does not freeze the window.
    func read(_ url: URL) {
        busy = true
        errorText = nil
        outcome = nil
        picked = nil
        done = 0
        let wanted = source
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                guard data.count <= 500 * 1024 * 1024 else { throw ImportError.tooBig }
                let bytes = [UInt8](data)
                let name = url.lastPathComponent
                // The file says what it is; what the button said is the guess.
                let use = Importer.detect(name: name, bytes: bytes) ?? wanted
                let result = try await Task.detached(priority: .userInitiated) {
                    try Importer.readExport(source: use, name: name, bytes: bytes)
                }.value
                guard !result.chat.msgs.isEmpty else { throw ImportError.noMessages }
                source = use
                fileName = name
                picked = result
                // The export says who is me when it can (a Telegram chat
                // does); otherwise the screen asks.
                me = result.chat.me ?? result.chat.senders.first?.id ?? ""
            } catch {
                errorText = (error as? ImportError)?.errorDescription ?? "Could not read that file."
            }
            busy = false
        }
    }

    /// Writes the file into the chat (the web`s `importHistory`).
    func importInto(peer: String, model: AppModel) async {
        guard let picked, !busy, !me.isEmpty else { return }
        busy = true
        errorText = nil
        outcome = nil
        done = 0
        let result = await model.importHistory(peer: peer, picked: picked, me: me) { [weak self] n in
            self?.done = n
        }
        outcome = result.message
        busy = false
    }

    /// Takes the file away: the screen is as it was before.
    func cancel() {
        picked = nil
        fileName = ""
        me = ""
        done = 0
        outcome = nil
        errorText = nil
    }
}

// MARK: - The write

@MainActor
extension AppModel {
    /// Writes an imported export into a chat (the web`s `importHistory`).
    ///
    /// The rows are ordinary rows of the chat: the ids come from the
    /// content, so importing the same file again adds nothing twice. Nothing
    /// is sent to the server or to the contact: the export stays on this
    /// device.
    ///
    /// `me` is the export`s id of the sender that is me. The files of the
    /// export are not imported (this port does not upload blobs for an
    /// export), so what the export left out becomes a short note.
    func importHistory(peer: String, picked: PickedChat, me: String,
                       onProgress: ((Int) -> Void)? = nil) async -> ImportOutcome {
        guard let store else {
            return ImportOutcome(added: 0, skipped: 0, message: "This device has no account yet.")
        }
        let chat = picked.chat
        let ids = Importer.messageIds(peer: peer, chat: chat)
        var added = 0
        var skipped = 0
        for (i, m) in chat.msgs.enumerated() {
            onProgress?(i)
            let id = ids[i]
            if (try? store.message(peer: peer, id: id)) != nil {
                // It is already here: the same file, imported again.
                skipped += 1
                continue
            }
            let out = m.sender == me
            var text = m.text
            var media: MediaMeta? = nil
            var kind: MessageKind = .text
            if let attached = m.media {
                // The photos and the audio that are in the zip are kept: the
                // file is written in the folder of this device and the bubble
                // is a media one. The video and the rest stay a note (the
                // web's `importHistory`).
                let mime: String? = {
                    guard let file = attached.file else { return nil }
                    switch attached.kind {
                    case .image: return Importer.imageMime(file)
                    case .audio: return Importer.audioMime(file)
                    default: return nil
                    }
                }()
                let bytes: Data? = {
                    guard let file = attached.file, let mime, !mime.isEmpty else { return nil }
                    guard let data = try? picked.file(file), !data.isEmpty,
                          data.count <= Blob.maxMediaBytes else { return nil }
                    return data
                }()
                if let mime, let bytes, let ref = try? MediaFile.newRef(size: bytes.count),
                   let store = mediaStore, (try? store.store(bytes, for: ref.id)) != nil {
                    // The file is written in the folder of this device, so the
                    // row can say it is here.
                    let imported = Importer.importedMedia(kind: attached.kind, mime: mime,
                                                          size: bytes.count, ref: ref,
                                                          w: attached.w, h: attached.h,
                                                          dur: attached.dur)
                    media = imported.meta
                    kind = imported.kind
                } else {
                    // The file is not here: the row says what was left out.
                    let label = Importer.missingLabel(attached.kind)
                    text = text.isEmpty ? label : text + "\n" + label
                }
            }
            guard !text.isEmpty || media != nil else { continue }
            var row = Message(peer: peer, id: id, out: out, ts: m.ts,
                              status: out ? .sent : .seen,
                              type: kind == .text ? "text" : kind.rawValue,
                              kind: kind, text: text, media: media)
            if m.edited { row.edited = m.ts }
            // Where the message came from: the bubble says so next to its
            // time (the web's `imported`).
            row.imported = chat.source.rawValue
            // The reaction of each side, when the export has one.
            for r in m.reactions {
                if r.sender == me { row.reactMe = r.emoji } else { row.reactThem = r.emoji }
            }
            // The quote of a reply: it points at the row the message answers.
            if let at = m.replyTo, at < ids.count {
                let quoted = chat.msgs[at]
                row.reply = Quote(id: ids[at],
                                  author: quoted.sender == me ? myPub : peer,
                                  kind: .text,
                                  snippet: cut(plainText(quoted.text), Cha7Protocol.maxSnippetChars))
            }
            _ = try? store.save(row)
            added += 1
        }
        onProgress?(chat.msgs.count)
        // The chat list: the chat does not move down the list because of an
        // import, but a message newer than the last one does move it up.
        if var contact = try? store.contact(pub: peer), let newest = chat.msgs.last?.ts,
           newest > contact.lastTs {
            contact.lastTs = newest
            _ = try? store.save(contact)
        }
        refreshLast(peer)
        if openPeer == peer { loadMessages() }
        reload()
        let message = skipped > 0
            ? "Imported \(added) messages (\(skipped) were already here)."
            : "Imported \(added) messages."
        return ImportOutcome(added: added, skipped: skipped, message: message)
    }

    /// What this device calls the person of a chat.
    func contactName(_ peer: String) -> String {
        if let c = chats.first(where: { $0.pub == peer }) { return c.displayName }
        if let c = requests.first(where: { $0.pub == peer }) { return c.displayName }
        return "the contact"
    }
}