// The waits the server asked for (the web's `holds`, shared/src/wait.ts):
// what this device must leave alone, and until when.
//
// They are kept in the kv row "holds", so a restart is not a new try and the
// app does not go on asking a server that said "later".

import Foundation
import Cha7Core

extension AppModel {
    /// The waits of last time, read when the app starts (the web's
    /// `heldRestore`), and the app listens for the new ones.
    func restoreHolds() async {
        guard let net else { return }
        if let saved = await store?.get("holds") {
            net.holds.restore(json: saved, now: Date().millisSinceEpoch)
        }
        net.holds.onChange = { [weak self] in
            Task { @MainActor in
                await self?.saveHolds()
            }
        }
    }

    /// The waits worth keeping (more than two minutes left): the kv row
    /// "holds". The last try is kept too, so a reload is not a new try: a
    /// person still gets one a minute, not one per reload.
    func saveHolds() async {
        guard let net, let store else { return }
        let dump = net.holds.dump(now: Date().millisSinceEpoch)
        if dump.isEmpty {
            await store.del("holds")
            return
        }
        let rows = dump.map { ($0.key, JSONValue.array([.number($0.value[0]), .number($0.value[1])])) }
        await store.set("holds", .object(rows))
    }

    /// A person is here: one request may go to their own inbox, if the last
    /// one is a minute old (the web's `resumeHeld`).
    func resumeHeldRequests() {
        guard let net, !myPub.isEmpty else { return }
        net.holds.resume(scope: "/inbox/\(myPub)", now: Date().millisSinceEpoch)
    }

    /// What the person is told about the wait on their own inbox (nil: there
    /// is none).
    var holdNotice: String? {
        guard let net, !myPub.isEmpty else { return nil }
        let now = Date().millisSinceEpoch
        let until = net.holds.until(scope: "/inbox/\(myPub)", now: now)
        guard until > now else { return nil }
        return Cha7Wait.text(until)
    }
}
