// Linking this device to an account.
//
// The other device makes a link (a URL with an id and a secret) and shows a
// code next to it. This device pastes the link, types the code, and the
// account comes over: its seed (which IS the account), its name, its
// rotating keys, its contacts.
//
// After the account is in, the app starts again with it: the socket, the
// keyring and the database's identity are all made of the seed, and a device
// that keeps the old ones would be talking to the wrong inbox.
//
// The web client's own words are the ones here (the Welcome screen): the
// code is "the 8-character code shown on your other device", and a wrong one
// says "Wrong code (or the link was changed). Check the code on your other
// device and type it again."

import Foundation
import Cha7Core

@MainActor
extension AppModel {
    /// What the person pasted: the link of another device, an invitation, or
    /// the bootstrap secret.
    enum LinkInput: Equatable {
        /// `#link=<id>.<secret>`: another device of the same account.
        case device(id: String, secret: String)
        /// `#invite=<token>`: a new member of somebody's account.
        case invite(token: String)
        /// `#admin=<secret>`: the first account of a new server.
        case bootstrap(secret: String)
    }

    /// What the person pasted, read.
    static func readLink(_ pasted: String) -> LinkInput? {
        guard let fragment = ContactLink.parse(pasted) else { return nil }
        switch fragment {
        case .link(let id, let key): return .device(id: id, secret: key)
        case .invite(let token, _, _): return .invite(token: token)
        case .bootstrap(let secret): return .bootstrap(secret: secret)
        case .contact: return nil     // a contact is not a way in
        }
    }

    /// The link, from the command line: the same flow the first screen does,
    /// for a machine with no screen (or for a test).
    ///
    ///   cha7 --link=https://host/#link=<id>.<secret> --code=XXXXXXXX
    func linkFromCommandLine(pasted: String, code: String) async -> String? {
        guard let input = Self.readLink(pasted) else { return "That is not a link." }
        switch input {
        case .device(let id, let secret):
            return await linkDevice(id: id, secret: secret, code: code)
        case .invite(let token):
            return await joinAccount(kind: "invite", secret: token, name: "")
        case .bootstrap(let secret):
            return await joinAccount(kind: "bootstrap", secret: secret, name: "")
        }
    }

    /// Links this device to the account of the other one.
    ///
    /// nil when it worked, the words of the failure when it did not.
    func linkDevice(id: String, secret: String, code: String) async -> String? {
        guard let net else { return "The app is not ready yet." }
        // The parts: the first one says how many there are.
        var parts: [Data] = []
        var total = 1
        for part in 0..<8 {
            let answer = await net.linkGet(id: id, part: part)
            if answer.status == 404 {
                // The web client's own words: the first part is one-shot, so a
                // 404 on it means the link was used (or it expired) — and the
                // later parts expire on their own.
                return part == 0
                    ? "This link was already used or has expired. Make a new one on your other device."
                    : "This link expired before the download finished. Make a new one on your other device."
            }
            guard answer.status == 200, let data = answer.data else {
                return "No connection. Check it and try again."
            }
            if part == 0 { total = answer.total }
            parts.append(data)
            if part + 1 >= total { break }
        }
        let bundle = DeviceLink.open(id: id, secret: secret, code: code, download: parts.reduce(into: Data(), { $0.append($1) }))
        guard let bundle else {
            return "Wrong code (or the link was changed). Check the code on your other device and type it again."
        }
        return await adopt(bundle)
    }

    /// A new account, with the name the contacts will see.
    func joinAccount(kind: String, secret: String, name: String) async -> String? {
        if !name.isEmpty { await rename(name) }
        let failure = await join(kind: kind, secret: secret)
        if failure == nil {
            needsWelcome = false
            await restart()
        }
        return failure
    }

    /// Joins a new account with an invitation (or the bootstrap secret).
    func join(kind: String, secret: String) async -> String? {
        guard let identity, let net else { return "The app is not ready yet." }
        let ts = Int64(Date().millisSinceEpoch)
        let sig = Base64URL.encode(identity.signature(for: Signing.joinBytes(kind: kind, secret: secret,
                                                                            pub: identity.publicKeyB64, ts: ts)))
        let request = ApiRequest.join(kind: kind, secret: secret, pub: identity.publicKeyB64, ts: ts, sig: sig)
        switch await net.join(request) {
        case .success(let answer):
            // The certificate is what says this device is a member.
            await storeCert(answer.cert, admin: answer.admin)
            return nil
        case .failure(let failure):
            return failure.message
        }
    }

    /// The bundle becomes this device's account, and the app starts again
    /// with it.
    private func adopt(_ bundle: LinkBundle) async -> String? {
        guard let store else { return "The app is not ready yet." }
        // The identity: the seed IS the account.
        await store.set("identity", .object([
            ("v", .number(1)),
            ("seed", .string(Base64URL.encode(bundle.seed))),
            ("name", .string(bundle.name)),
            ("cert", .string(bundle.cert)),
            ("admin", .bool(bundle.admin)),
            ("created", .number(bundle.created ?? Date().millisSinceEpoch)),
            ("backedUpAt", .null),
        ]))
        // The chain of rotating keys: without it this device cannot read or
        // rotate anything.
        await store.set("fs", .object([
            ("e", .number(Double(bundle.chain.epoch))),
            ("ck", .string(Base64URL.encode(bundle.chain.chainKey))),
            ("ok", .bool(true)),
        ]))
        // The contacts of the account are NOT imported here: the server sends
        // the whole contact list when the socket opens (the driver's opening
        // move), so they arrive on their own — and a copy that is older than
        // the server's would be worse than none.
        needsWelcome = false
        await restart()
        return nil
    }

    /// The certificate of this account, in the identity row.
    private func storeCert(_ cert: String, admin: Bool) async {
        guard let store else { return }
        var row = await store.get("identity") ?? .object([])
        if var pairs = row.object {
            pairs.removeAll { $0.key == "cert" || $0.key == "admin" }
            pairs.append(("cert", .string(cert)))
            pairs.append(("admin", .bool(admin)))
            row = .object(pairs)
        }
        await store.set("identity", row)
    }

}
