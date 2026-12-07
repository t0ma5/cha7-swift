// Exporting a chat: the two files the web's chat info page offers (the web's
// `exportChat`), written to a place the person chooses.
//
// The exporters themselves live in `Cha7Core` (`ChatExport.swift`), because they are
// pure: what a row says in a text file, and what it says in a JSON one, is a rule
// about rows, and a rule that can be tested is a rule that stays true. What is
// left here is the part that is a Mac and not a rule: reading the chat out of the
// store, asking where the file goes, and writing it.
//
// The web's buttons say \u{201C}Export .txt\u{201D} and \u{201C}Export .json\u{201D}, and the file is named
// `cha7-{chat}-{day}.txt` — the same name this port builds, so a file exported here
// and a file exported there are the same file.

import AppKit
import Foundation
import UniformTypeIdentifiers
import Cha7Core

@MainActor
extension AppModel {
    /// The two kinds of file a chat can be written to.
    enum ChatExportKind: String {
        case text = "txt"
        case json = "json"

        /// What the button says (the web's two buttons).
        var label: String {
            switch self {
            case .text: return "Export .txt"
            case .json: return "Export .json"
            }
        }

        /// The file's extension, and the web's `exportName`'s second half.
        var ext: String { rawValue }

        /// The kind of file the panel asks for.
        var contentType: UTType {
            self == .text ? .plainText : .json
        }
    }

    /// Writes a chat to a file the person chooses (the web's `exportChat`).
    ///
    /// Everything the chat holds is written: the rows of this device, oldest
    /// first. No file is attached to it — the web does not either, and says so
    /// under its buttons.
    func exportChat(peer: String, kind: ChatExportKind) {
        let chat = chats.first { $0.pub == peer } ?? requests.first { $0.pub == peer }
        let peerName = chat?.displayName ?? peer
        let rows = everyMessage(peer: peer)
        guard !rows.isEmpty else {
            errorText = "There is nothing to export in this chat."
            return
        }
        let content = kind == .text
            ? ChatExport.text(rows, peerName: peerName, myName: myName)
            : ChatExport.json(rows, peerName: peerName, myName: myName)

        let panel = NSSavePanel()
        panel.title = kind == .text ? "Export chat as text" : "Export chat as JSON"
        panel.nameFieldStringValue = ChatExport.fileName(peerName, ext: kind.ext)
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        panel.allowedContentTypes = [kind.contentType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            errorText = nil
        } catch {
            errorText = "The chat could not be written: \(error.localizedDescription)"
        }
    }

    /// Every row of a chat, oldest first: the whole chat, not a page.
    ///
    /// The export says what the chat holds, so it says all of it, and in the
    /// order the messages were written.
    func everyMessage(peer: String) -> [Message] {
        guard let store else { return [] }
        return (try? store.allMessages(peer: peer)) ?? []
    }}