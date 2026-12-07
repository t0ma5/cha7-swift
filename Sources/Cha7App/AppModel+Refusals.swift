// The refusals of a device whose clock the server does not take.
//
// The port of the web client's `lib/clock.ts`'s app half: the `Refusals`
// counter is in the core (already there), and what is here is the wire: a
// request this device signed comes back with a 401 five times in a row, and
// from then on the app does not ask by itself for a quarter of an hour.
//
// A person doing something (coming back to the app, sending a message)
// makes it try again at once.

import Foundation
import Cha7Core

/// The refusals of this device, remembered between requests.
///
/// One box with a lock: the requests go out from many threads and the
/// answer comes back on another one.
final class RefusalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var refusals = Refusals()
    /// Whether a person asked for one more try.
    private var granted = false

    /// One refusal. Returns true when this one made the app give up.
    @discardableResult
    func refused(now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return refusals.refused(now: now)
    }

    /// The request was accepted: the count is back to zero.
    func accepted() {
        lock.lock()
        refusals.ok()
        granted = false
        lock.unlock()
    }

    /// Whether a request that the app makes by itself may go now.
    ///
    /// False while the server keeps refusing this device and the wait is
    /// not over (the web's `gated` requests: the key lookups and the files
    /// of the outbox).
    func mayTry(now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard refusals.stopped else { return true }
        if refusals.wait(now: now) > 0 && !granted { return false }
        granted = false
        refusals.trying(now: now)
        return true
    }

    /// A person did something: the app may try again.
    @discardableResult
    func resume(now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard refusals.resume(now: now) else { return false }
        granted = true
        return true
    }

    /// How many refusals in a row (the web's `signedRefusals.n`).
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return refusals.n
    }

    /// Whether the app has given up asking by itself.
    var stopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return refusals.stopped
    }
}
