// The finger: the gate in front of the seed.

// The Keychain has two ways of saying this is the person: the password of
// the Mac (cha7 wants to use your confidential information), and the finger.
// The second one needs no account of any kind: it is LocalAuthentication,
// the system asks for the finger and tells the Keychain who answered.

// This is that gate. It asks for the finger (or the face, or the password
// of the Mac when there is no finger), and what it gets back travels to the
// Keychain as the answer to the question the Keychain was going to ask. So
// the person never types the password of the Mac for cha7.

import Foundation
import LocalAuthentication
import Security
import Cha7Core

/// The finger, as a gate for the seed.
///
/// The system asks; the app waits. The answer is what the Keychain gets
/// instead of a password, so the item opens without the person typing
/// anything.
public struct BiometricGate: SeedGate {
    /// Whether this Mac has a finger (or a face) to ask, and a person to
    /// answer for it.
    public var available: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// Asks the person, and gives the answer to the Keychain.
    ///
    /// Throws SeedNotOpened when the person said no: the account is not
    /// lost, and asking again is all it takes.
    public func open() async throws -> SeedGrant {
        let context = LAContext()
        context.localizedFallbackTitle = "Use the password"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No finger and no password on this Mac: nothing to ask, and
            // the Keychain's own password is what is left.
            return SeedGrant()
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock cha7 on this Mac")
            guard ok else { throw SeedNotOpened() }
        } catch let failure as LAError where failure.code == .userCancel
            || failure.code == .appCancel || failure.code == .systemCancel
            || failure.code == .authenticationFailed {
            // The person said no. The account is NOT lost.
            throw SeedNotOpened()
        }
        // The context now holds the answer: the Keychain reads the item
        // with it, and asks nobody for a password.
        return SeedGrant(query: [kSecUseAuthenticationContext as String: context])
    }
}
