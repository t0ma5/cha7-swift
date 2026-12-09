// The P2P chat that is open: which contact it is.
//
// It is the app's own state, like the nearby chat and the safety number, so
// the chat that opens it and the picture that shows it are the same door.

import Foundation

/// The contact whose P2P chat is open.
public struct P2PPeer: Identifiable {
    /// The contact's public key.
    public let id: String

    public init(id: String) { self.id = id }
}

/// The P2P chat that is open.
final class P2PState: ObservableObject {
    /// The contact whose P2P chat is open (nil: none).
    @Published var peer: P2PPeer?
}

extension AppModel {
    /// Which P2P chat is open.
    static let p2pState = P2PState()
}
