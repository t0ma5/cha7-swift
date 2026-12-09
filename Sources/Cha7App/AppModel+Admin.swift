// The admin panel: the server settings, the members of the account and the
// invites nobody has used yet (the web's "Me > Admin" tab, Home.svelte).
//
// The web keeps it in the panel's own state and calls the registry from
// there; here the state is one shared object (like the settings window's)
// and the calls go through the app's network. The names the admin gives the
// members live in this device's store, under the same key the web uses
// ("memberLabels"), and never go to the server.

import Foundation
import SwiftUI
import Cha7Core

/// What the admin panel draws and remembers.
@MainActor
final class AdminState: ObservableObject {
    /// The one panel of the app.
    static let shared = AdminState()

    /// The members of the account (nil while they are not loaded).
    @Published var members: [MemberRow]?
    /// The open invites (nil while they are not loaded).
    @Published var invites: [InviteRow]?
    /// The settings as they are now.
    @Published var config: ServerConfig?
    /// What a reset would set them to.
    @Published var defaults: ServerConfig?
    /// The names the admin gave the members (this device only).
    @Published var labels: [String: String] = [:]
    /// What the last call said.
    @Published var membersError = ""
    @Published var invitesError = ""
    @Published var configMessage = ""
    /// A call in flight: the buttons that would change something say so.
    @Published var busy = false
    /// The panel is on screen.
    @Published var shown = false

    private init() {}
}

extension AppModel {
    // MARK: - The panel

    /// The members of the account, and the names the admin gave them.
    func loadAdminMembers() async {
        let state = AdminState.shared
        guard let identity, let net else {
            state.membersError = "The app is not ready yet."
            return
        }
        let ts = Int64(DeviceClock.now())
        let request = ApiRequest.admin(.members, fields: [], me: identity, ts: ts)
        switch await net.members(request) {
        case .success(let rows):
            state.members = rows
            state.membersError = ""
            await loadMemberLabels()
        case .failure(let failure):
            state.membersError = failure.message
        }
    }

    /// The invites nobody has used yet.
    func loadAdminInvites() async {
        let state = AdminState.shared
        guard let identity, let net else {
            state.invitesError = "The app is not ready yet."
            return
        }
        let ts = Int64(DeviceClock.now())
        let request = ApiRequest.admin(.invites, fields: [], me: identity, ts: ts)
        switch await net.invites(request) {
        case .success(let rows):
            state.invites = rows
            state.invitesError = ""
        case .failure(let failure):
            state.invitesError = failure.message
        }
    }

    /// The server settings, and what a reset would set them to. With a
    /// `set`, they are changed first and the answer is what the server
    /// kept (the web's `loadCfg`).
    func loadAdminConfig(set: ServerConfig?) async {
        let state = AdminState.shared
        guard let identity, let net else {
            state.configMessage = "The app is not ready yet."
            return
        }
        state.busy = true
        let ts = Int64(DeviceClock.now())
        let json = set?.jsonString() ?? ""
        let request = ApiRequest.serverConfig(set: json, me: identity, ts: ts)
        let answer = await net.serverConfig(request)
        state.busy = false
        switch answer {
        case .success(let config):
            state.config = config.config
            state.defaults = config.defaults
            state.configMessage = set == nil ? "" : "Saved. Inboxes pick it up within a few minutes."
        case .failure(let failure):
            state.configMessage = failure.message.isEmpty ? "Could not load the settings." : failure.message
        }
    }

    /// Removes a member: the server wipes their inbox and stops their
    /// messages.
    @discardableResult
    func removeAdminMember(pub: String) async -> Bool {
        let state = AdminState.shared
        guard let identity, let net else {
            state.membersError = "The app is not ready yet."
            return false
        }
        state.busy = true
        let ts = Int64(DeviceClock.now())
        let request = ApiRequest.removeMember(target: pub, me: identity, ts: ts)
        let answer = await net.registryNoContent(request)
        state.busy = false
        switch answer {
        case .success:
            state.membersError = ""
            await loadAdminMembers()
            return true
        case .failure(let failure):
            state.membersError = failure.message
            return false
        }
    }

    /// Deletes an open invite: its link stops working at once.
    @discardableResult
    func deleteAdminInvite(id: String) async -> Bool {
        let state = AdminState.shared
        guard let identity, let net else {
            state.invitesError = "The app is not ready yet."
            return false
        }
        state.busy = true
        let ts = Int64(DeviceClock.now())
        let request = ApiRequest.deleteInvite(id: id, me: identity, ts: ts)
        let answer = await net.registryNoContent(request)
        state.busy = false
        switch answer {
        case .success:
            state.invitesError = ""
            state.invites = (state.invites ?? []).filter { $0.id != id }
            return true
        case .failure(let failure):
            state.invitesError = failure.message
            return false
        }
    }

    // MARK: - The names of the members

    /// The names the admin gave the members, from this device's store.
    private func loadMemberLabels() async {
        guard let store else { return }
        guard let value = await store.get(AdminState.memberLabelsKey) else { return }
        var out: [String: String] = [:]
        for (key, name) in value.object ?? [] {
            guard let name = name.stringValue, !name.isEmpty else { continue }
            out[key] = name
        }
        AdminState.shared.labels = out
    }

    /// The name the admin gave one member. An empty name takes the name
    /// away: the contact's own name comes back (the web's `saveLabel`).
    func saveMemberLabel(pub: String, name: String) async {
        guard let store else { return }
        var labels = AdminState.shared.labels
        let clean = Names.cleanName(name)
        if clean.isEmpty {
            labels.removeValue(forKey: pub)
        } else {
            labels[pub] = clean
        }
        let pairs = labels.keys.sorted().map { (key: $0, value: JSONValue.string(labels[$0] ?? "")) }
        await store.set(AdminState.memberLabelsKey, .object(pairs))
        AdminState.shared.labels = labels
    }

    /// The name of a member, as the panel shows it: my own name with
    /// "(you)", the name I gave them, the name they call themselves, or
    /// their key (the web's `memberName`).
    func adminMemberName(_ pub: String) -> String {
        if pub == myPub { return myName.isEmpty ? "You" : myName + " (you)" }
        if let label = AdminState.shared.labels[pub], !label.isEmpty { return label }
        if let contact = chats.first(where: { $0.pub == pub }) {
            let name = contact.alias.isEmpty ? contact.name : contact.alias
            if !name.isEmpty { return name }
        }
        return AppModel.shortKey(pub)
    }

    /// A key, cut: the first eight and the last four (the web's
    /// `shortKey`).
    static func shortKey(_ pub: String) -> String {
        guard pub.count > 12 else { return pub }
        return String(pub.prefix(8)) + "\u{2026}" + String(pub.suffix(4))
    }
}

extension AdminState {
    /// Where the names of the members are kept (the web's
    /// MEMBER_LABELS_KEY).
    static let memberLabelsKey = "memberLabels"
}
