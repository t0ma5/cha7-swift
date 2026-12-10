// Whether this Mac has a way to reach the server.
//
// The web's lock screen says "No connection. The PIN is checked with the
// server, so it needs the internet." when the browser is offline, and the
// browser knows that on its own (`navigator.onLine`). Here the socket is
// the app's own, and it is stopped while the lock is on — so the socket's
// state says nothing about the network at the lock screen, and using it
// would show the warning on every start.
//
// The system's own path monitor is the answer: it says whether there is a
// usable route to the network, and it says it while the app is locked.
// It is a system framework (Network), not a package: the app still has no
// dependency of its own.

import Foundation
import Network

/// The network's reachability, watched.
///
/// One monitor for the app: it starts when the app starts — before the lock
/// is looked at, because the lock screen needs it — and it is never
/// stopped, because the lock screen needs it too.
final class Connectivity: @unchecked Sendable {
    /// Whether there is a usable route to the network right now.
    ///
    /// nil until the monitor answers the first time: "not known yet" and
    /// "no route" are different things, and a lock screen that says "no
    /// connection" before the monitor has spoken would be wrong.
    private(set) var isOnline: Bool?

    /// Called when the answer changes, on the main actor.
    @MainActor var onChange: (@MainActor (Bool) -> Void)?

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "cha7.connectivity")
    private let lock = NSLock()
    private var started = false

    /// Starts watching. Calling it again does nothing: the system's monitor
    /// can only be started once.
    func start() {
        lock.lock()
        let already = started
        started = true
        lock.unlock()
        guard !already else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let reachable = path.status == .satisfied
            self.lock.lock()
            let changed = self.isOnline != reachable
            self.isOnline = reachable
            self.lock.unlock()
            guard changed else { return }
            Task { @MainActor in await self.onChange?(reachable) }
        }
        monitor.start(queue: queue)
    }

    /// Stops watching.
    func stop() {
        lock.lock()
        let already = !started
        started = false
        lock.unlock()
        guard !already else { return }
        monitor.cancel()
    }
}
