// The refusals of a device the server does not accept.
//
// The port of the web client's `lib/clock.ts`'s app half: `Refusals` (in
// the core) counts the 401s of the requests this device signed, and after
// five in a row the app stops asking by itself for a quarter of an hour.
//
// A person doing something (coming back to the app, sending a message)
// makes it try again at once.

import Foundation
import Cha7Core

/// The counter of the refusals, in a box with a lock.
///
/// The requests go out from many threads and the answers come back on
/// another one, so the count is behind a lock.
public final class RefusalCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var refusals = Refusals()
    /// Whether a person asked for one more try.
    private var granted = false

    /// One refusal. Returns true when this one made the app give up.
    @discardableResult
    public func refused(now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return refusals.refused(now: now)
    }

    /// The request was accepted: the count is back to zero.
    public func accepted() {
        lock.lock()
        refusals.ok()
        granted = false
        lock.unlock()
    }

    /// Whether a request the app makes by itself may go now.
    ///
    /// False while the server keeps refusing this device and the wait is
    /// not over (the web's `gated` requests: the key lookups and the files
    /// of the outbox).
    public func mayTry(now: Double) -> Bool {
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
    public func resume(now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard refusals.resume(now: now) else { return false }
        granted = true
        return true
    }

    /// How many refusals in a row (the web's `signedRefusals.n`).
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return refusals.n
    }

    /// Whether the app has given up asking by itself.
    public var stopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return refusals.stopped
    }
}
