// Deleting the account: the server's half and this device's half.
//
// The port of the web client's `deleteAccount` (`lib/api.ts`) and of the
// `wipeLocal` that follows it (`Home.svelte`'s `doDelete`).
//
// The order matters: the server first (the inbox is wiped and the
// membership ends there), and only then this device (the seed, the chats
// and the files go). If the server refuses, nothing is erased here: the
// account still exists, and pretending otherwise would lose the messages
// for good.

import Foundation
import AppKit
import Cha7Core

@MainActor
extension AppModel {
    /// Deletes my account: the server's half, then this device's.
    ///
    /// The words of the failure are the server's own, the way the web's are.
    func deleteAccount() async -> String? {
        guard let identity, let net, !myPub.isEmpty else {
            return "The app is not ready yet."
        }
        let ts = Int64(DeviceClock.now())
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(identity.signature(
            for: Signing.adminBytes(action: "delete", fields: [myPub], ts: ts, nonce: nonce)))
        let request = ApiRequest.registryAction("/api/delete", by: myPub, ts: ts, nonce: nonce, sig: sig)
        let (json, status, text, held) = await net.registryCall(request)
        if held > 0 { return Cha7Wait.text(held) }
        guard (200...299).contains(status) else {
            return RegistryError.words(status: status, serverText: text)
        }
        _ = json
        // The server said yes: this device forgets everything too.
        await wipeThisDevice()
        return nil
    }

    /// Everything of this account goes: the seed, the chats, the files.
    ///
    /// It is the local half of the web's `wipeLocal`, and it is the same
    /// wipe as "forget this device" (the account is gone either way: there
    /// is no inbox to read and no key to sign with).
    private func wipeThisDevice() async {
        guard let store else { return }
        await driver?.end()
        for key in ["identity", "pendingSeed", "fs", "fsAsk"] {
            await store.del(key)
        }
        try? AppModel.seeds.clear()
        var peers: [String] = []
        peers += ((try? store.chatList()) ?? []).map(\.pub)
        peers += ((try? store.requestList()) ?? []).map(\.pub)
        for peer in peers { _ = try? store.deleteChat(peer: peer) }
        myName = ""
        myPub = ""
        openPeer = nil
        reload()
        statusText = "This account was deleted"
        let state = AppModel.settingsState
        state.forgotten = true
        state.createdMs = nil
        state.backedUpAtMs = nil
    }
}
