// One sound at a time (the web's `lib/solo.ts`): a voice note, an audio
// file or a video that starts playing pauses any other one that is playing.
//
// Only the players that take part are in the list. The sound of a call and
// the camera of the QR scanner are not (in the web, the same: only the
// elements marked `data-solo` take part).

import Foundation

/// The list of the players that are on screen and can be paused.
@MainActor
final class Solo {
    /// The one list of the app.
    static let shared = Solo()

    /// The players that are on screen, each with the way to stop it.
    private var players: [(id: ObjectIdentifier, pause: () -> Void)] = []

    /// Joins the list: this player is on screen and may be stopped.
    func join(_ id: ObjectIdentifier, pause: @escaping () -> Void) {
        leave(id)
        players.append((id, pause))
    }

    /// Leaves the list: the screen went away, or the player is gone.
    func leave(_ id: ObjectIdentifier) {
        players.removeAll { $0.id == id }
    }

    /// A player started to play: every other one stops.
    ///
    /// The web listens to the `play` event of the media elements and pauses
    /// the others that were not paused.
    func started(_ id: ObjectIdentifier) {
        for player in players where player.id != id {
            player.pause()
        }
    }
}
