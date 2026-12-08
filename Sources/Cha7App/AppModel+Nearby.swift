// Nearby: the key a nearby chat with a contact uses. The codes and the
// frames are in the core (Cha7Core/Nearwire.swift and P2PWire.swift); the
// screen is the app own (Cha7App/NearbyView.swift).

import Foundation
import Cha7Core

extension AppModel {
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