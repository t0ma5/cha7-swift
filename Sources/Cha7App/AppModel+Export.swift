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
        // A group chat exports with the names of its members and its lines
        // about itself (the web's `GroupNames`); a 1:1 chat has none of that.
        let names = exportNames(for: chat)
        let content = kind == .text
            ? ChatExport.text(rows, peerName: peerName, myName: myName, names: names)
            : ChatExport.json(rows, peerName: peerName, myName: myName, names: names)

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

    /// The names a group's export needs: who each member is, and what its
    /// lines about itself say. nil for a 1:1 chat.
    private func exportNames(for chat: Contact?) -> ChatExportNames? {
        guard let group = chat?.group else { return nil }
        // The names are taken HERE, while the model is at hand: the exporter's
        // closures are not tied to the main actor and must not reach for it.
        let members = Dictionary(uniqueKeysWithValues:
            Groups.listedMembers(group).map { ($0, memberName($0, in: group)) })
        let me = myPub
        return ChatExportNames(
            member: { members[$0] ?? Groups.shortKey($0) },
            sys: { line in
                Groups.sysText(line,
                              nameOf: { members[$0] ?? Groups.shortKey($0) },
                              me: me)
            })
    }

    /// A member's name: mine for them if they are a contact, else the name they
    /// gave themselves, else a short key (the web's `memberName`).
    private func memberName(_ pub: String, in group: GroupInfo) -> String {
        let contact = chats.first { $0.pub == pub } ?? requests.first { $0.pub == pub }
        return Groups.memberName(pub: pub, alias: contact?.alias, name: contact?.name, group: group)
    }

    /// Every row of a chat, oldest first: the whole chat, not a page.
    ///
    /// The export says what the chat holds, so it says all of it, and in the
    /// order the messages were written.
    func everyMessage(peer: String) -> [Message] {
        guard let store else { return [] }
        return (try? store.allMessages(peer: peer)) ?? []
    }}