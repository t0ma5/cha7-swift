// Nearby: the key a nearby chat with a contact uses. The codes and the
// frames are in the core (Cha7Core/Nearwire.swift and P2PWire.swift); the
// screen is the app own (Cha7App/NearbyView.swift).

import Foundation
import Cha7Core

/// The contact of a nearby chat.
public struct NearbyPeer: Identifiable {
    /// The contact's public key.
    public let id: String

    public init(id: String) { self.id = id }
}

/// The nearby chat that is open: which contact it is.
///
/// It is the app's own state, like the settings screen and the safety
/// number, so the chat that opens it and the picture that shows it are the
/// same door.
final class NearbyState: ObservableObject {
    /// The contact whose nearby chat is open (nil: none).
    @Published var peer: NearbyPeer?
}

extension AppModel {
    /// Which nearby chat is open.
    static let nearbyState = NearbyState()


    /// The key a nearby chat with this contact uses: the key the two
    /// accounts share (X25519 of mine and theirs, then HKDF).
    ///
    /// nil when there is no key to talk to.
    func nearbyKey(with peer: String) -> Data? {
        guard let identity, let secret = identity.x25519Secret,
              let theirEd = Base64URL.decode(peer), theirEd.count == 32
        else { return nil }
        return nearKey(mySecret: secret, theirEdPub: theirEd)
    }
}