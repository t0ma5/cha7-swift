// The invite link: one link that creates somebody's account and connects
// the two (the web's "Me > Invite" tab, Home.svelte).
//
// The link carries a token that never leaves this device: the registry only
// gets its hash. The proof of the invite (what the hello of the new member
// carries) is kept here, so the app recognises them when they say hello —
// the same "myInvites" the web keeps (web/src/lib/api.ts).

import Foundation
import Cha7Core

/// An invite that was made: the link to send and the day it dies.
struct InviteLink: Sendable, Equatable {
    /// The link, with the fragment that carries the token and my contact.
    var link: String
    /// When the invite expires (the server's clock, in ms).
    var exp: Double
}

/// Why an invite could not be made (the server's own words).
struct InviteFailure: Error {
    var message: String
}

/// What the invite card shows: the link, the work in flight and the last
/// refusal. One shared object, like the other panels of the app.
@MainActor
final class InviteState: ObservableObject {
    /// The one invite card of the app.
    static let shared = InviteState()

    /// The link that was made, when there is one.
    @Published var link: InviteLink?
    /// The invite is being made.
    @Published var busy = false
    /// What the server said when it refused.
    @Published var error = ""

    private init() {}
}

extension AppModel {
    /// Makes an invite link (the web's `createInvite`).
    ///
    /// The token is made here and never sent: the registry gets its hash,
    /// and the proof that recognises the new member's hello is kept on this
    /// device. The link goes to one person, in private.
    func createInviteLink() async -> Result<InviteLink, InviteFailure> {
        InviteState.shared.busy = true
        InviteState.shared.error = ""
        defer { InviteState.shared.busy = false }
        guard let identity, let net else { return .failure(InviteFailure(message: "The app is not ready yet.")) }
        let token = Base64URL.encode(cha7RandomBytes(16))
        let hash = Membership.inviteHash(token)
        let ts = Int64(DeviceClock.now())
        let nonce = Base64URL.encode(cha7RandomBytes(16))
        let sig = Base64URL.encode(identity.signature(for: adminSigningBytes(action: .invite, fields: [hash], ts: ts, nonce: nonce)))
        let request = ApiRequest.createInvite(by: identity.publicKeyB64, hash: hash, ts: ts, nonce: nonce, sig: sig)
        switch await net.createInvite(request) {
        case .success(let answer):
            // The proof: the hello of the new member carries it, and this
            // app recognises them because of it. It is kept for a month
            // past the invite's own life: the hello may arrive late (an
            // inviter that was offline).
            await rememberInvite(Membership.inviteProof(token), until: Double(answer.exp) + 30 * 24 * 3600 * 1000)
            let fragment = Membership.inviteFragment(token: token, pub: identity.publicKeyB64, name: myName)
            let made = InviteLink(link: origin + "/#" + fragment, exp: Double(answer.exp))
            InviteState.shared.link = made
            return .success(made)
        case .failure(let failure):
            return .failure(InviteFailure(message: failure.message))
        }
    }

    /// Keeps the proof of an invite, and forgets the ones that are old.
    private func rememberInvite(_ proof: String, until: Double) async {
        guard let store else { return }
        let now = DeviceClock.now()
        var invites: [String: Double] = [:]
        if let value = await store.get(BatchPlanner.myInvitesKey), let pairs = value.object {
            for (key, exp) in pairs {
                guard let exp = exp.numberValue, exp > now else { continue }
                invites[key] = exp
            }
        }
        invites[proof] = until
        let pairs = invites.keys.sorted().map { (key: $0, value: JSONValue.number(invites[$0] ?? 0)) }
        await store.set(BatchPlanner.myInvitesKey, .object(pairs))
    }
}
