// The device clock, and the correction that makes it agree with the server's.
//
// A device clock that is off by more than two minutes makes the server refuse
// everything this device signs (AUTH_SKEW_MS, shared/src/protocol.ts). A Mac
// whose clock was set by hand (a flight one time zone east, "automatic time"
// off) is an hour off: without help, nothing it signs is ever accepted.
//
// So the app learns the server's time from the answers it gets anyway: the
// HTTP "Date" header (whole seconds: plenty for a two minute window), the
// "Cha7-Now" header on a refused timestamp, and the "now" of the inbox's
// hello. It keeps the difference and signs with the device clock plus that.
//
// The port of shared/src/clock.ts (the estimate, the refusal counter, the
// pace: the pure half, with no network and no storage) and of the app's half
// of web/src/lib/clock.ts: the corrected clock the app signs with, and what
// it says when the clock is off.

import Foundation

/// The rules of the correction, in one place.
public enum Cha7Clock {
    /// On a 401 for a timestamp outside the window: the server's time, in ms.
    public static let header = "Cha7-Now"
    /// An answer that took longer than this says too little about the time.
    public static let maxTripMs: Double = 10_000
    /// The correction changes only when the estimate moved this far. So a
    /// clock that is right (within 5 s) is never corrected at all, and the
    /// seconds the "Date" header rounds away never make the app's time jump
    /// back and forth.
    public static let stepMs: Double = 5_000
    /// From here on the app tells the person that the clock is off.
    public static let tellMs: Double = 60_000
    /// A difference of more than this can't be a clock: the answer is ignored
    /// (10 years).
    public static let absurdMs: Double = 10 * 365 * 86_400_000

    /// The server's time in an answer's headers, in ms; nil if it has none.
    /// "Cha7-Now" is exact. "Date" is cut to the second, so half a second is
    /// added.
    public static func serverTime(date: String?, cha7Now: String?) -> Double? {
        if let exact = cha7Now,
           exact.range(of: #"^[0-9]{1,16}$"#, options: .regularExpression) != nil,
           let value = Double(exact) {
            return value
        }
        guard let date, !date.isEmpty else { return nil }
        guard let parsed = httpDate.date(from: date) else { return nil }
        return parsed.timeIntervalSince1970 * 1000 + 500
    }

    /// "about 1 hour", "12 min": how far off, for the notice.
    public static func offText(_ offset: Double) -> String {
        let min = Int(jsRound(abs(offset) / 60_000))
        if min < 90 { return "\(max(1, min)) min" }
        let hours = Int(jsRound(Double(min) / 60))
        if hours < 48 { return "\(hours) hours" }
        return "\(Int(jsRound(Double(hours) / 24))) days"
    }

    /// The HTTP date header, in the one format a server sends.
    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
}

/// JavaScript's Math.round: half up, and toward +infinity for the halves (so
/// -1.5 rounds to -1, not to -2 as Swift's own rounding would).
public func jsRound(_ x: Double) -> Double {
    guard x.isFinite else { return x }
    return (x + 0.5).rounded(.down)
}

/// How far the device clock is off, as the app learns it: the estimate, the
/// refusal counter and the pace.
///
/// The estimate: how far the device clock is behind the server's (negative:
/// ahead), from answers. One answer is enough to start. After that a new
/// value counts once two of the last three answers agree on it: a single odd
/// answer changes nothing.
public struct ClockEstimate: Sendable, Equatable {
    /// The last three answers.
    private var samples: [Double] = []
    /// The correction in use (ms to add to the device clock).
    public private(set) var offset: Double = 0
    /// An answer was read since the app started (the correction is not just
    /// the one remembered).
    public private(set) var known: Bool = false

    public init() {}

    /// Starts from the correction remembered from last time, until an answer
    /// says otherwise.
    public mutating func restore(_ offset: Double) {
        guard !known, offset.isFinite, abs(offset) < Cha7Clock.absurdMs else { return }
        self.offset = jsRound(offset)
    }

    /// One answer: the server's time `server`, the device clock when the
    /// request left (`sent`) and when the answer came (`got`). Returns true
    /// if the correction changed.
    ///
    /// `sure`: the server itself said the timestamp was wrong and gave its
    /// time, so this value replaces the others.
    @discardableResult
    public mutating func add(server: Double, sent: Double, got: Double, sure: Bool = false) -> Bool {
        let trip = got - sent
        // A trip below zero: the device clock was set while the request was out.
        guard server.isFinite, trip >= 0, trip <= Cha7Clock.maxTripMs else { return false }
        let sample = jsRound(server - (sent + got) / 2)
        guard abs(sample) <= Cha7Clock.absurdMs else { return false }
        samples = sure ? [sample] : Array((samples + [sample]).suffix(3))
        known = true
        // The first answer counts as it is. Later ones need another of the
        // last three to agree (also right after the clock was set: the second
        // answer).
        if samples.count > 1 {
            let others = Array(samples.dropLast())
            guard others.contains(where: { abs($0 - sample) < Cha7Clock.stepMs }) else { return false }
        }
        guard abs(sample - offset) >= Cha7Clock.stepMs else { return false }
        // Within the step of "right": no correction at all.
        offset = abs(sample) < Cha7Clock.stepMs ? 0 : sample
        return true
    }
}

/// Counting the answers that say "not you" (a 401 for a timestamp outside
/// the window) in a row.
///
/// After five of them the app stops trying by itself: a server that refuses
/// this device five times will refuse it the sixth time too, and every try
/// costs a request. It tries again once every fifteen minutes, and when a
/// person does something (`resume`).
public struct Refusals: Sendable, Equatable {
    /// Refusals in a row after which the app stops trying by itself.
    public static let maxRefusals = 5
    /// Then it tries once by itself this often.
    public static let giveUpMs: Double = 15 * 60_000
    /// A person coming back to the app makes it try again, if the last try is
    /// at least this old.
    public static let resumeAfterMs: Double = 60_000

    /// Refusals in a row.
    public private(set) var n = 0
    /// When the app gave up (0: it hasn't).
    private var gaveUpAt: Double = 0
    /// When the last try after giving up was let through.
    private var triedAt: Double = 0
    /// How many refusals in a row give up.
    public let max: Int

    public init(max: Int = Refusals.maxRefusals) {
        self.max = max
    }

    /// Whether the app has given up.
    public var stopped: Bool { gaveUpAt > 0 }

    /// One more refusal. Returns true if this one made the app give up.
    @discardableResult
    public mutating func refused(now: Double) -> Bool {
        n += 1
        if gaveUpAt > 0 {
            // The one try after giving up was refused too: wait the long time
            // again.
            gaveUpAt = now
            return false
        }
        if n < max { return false }
        gaveUpAt = now
        triedAt = now
        return true
    }

    /// Accepted. Returns true if the app had given up before.
    @discardableResult
    public mutating func ok() -> Bool {
        let was = gaveUpAt > 0
        n = 0
        gaveUpAt = 0
        triedAt = 0
        return was
    }

    /// How long until the app may try by itself (0: now).
    public func wait(now: Double) -> Double {
        if gaveUpAt == 0 { return 0 }
        let since = now - gaveUpAt
        if since < 0 || since >= Refusals.giveUpMs { return 0 }
        return Refusals.giveUpMs - since
    }

    /// A try goes out now (by itself after the long wait, or after a person
    /// did something): the long wait starts again.
    public mutating func trying(now: Double) {
        guard gaveUpAt > 0 else { return }
        triedAt = now
        gaveUpAt = now
    }

    /// A person is here (the app came to the front, they tapped "Try again",
    /// they sent something). True: try once now.
    public mutating func resume(now: Double) -> Bool {
        guard gaveUpAt > 0 else { return false }
        let since = now - triedAt
        if since >= 0 && since < Refusals.resumeAfterMs { return false }
        triedAt = now
        return true
    }
}

/// Lets something through at most once per `every` ms (a forced reconnect
/// when the app comes to the front: a phone can fire "visible" and "online"
/// many times in a row).
public struct Pace: Sendable, Equatable {
    /// Coming to the front or back online forces a new connect at most this
    /// often.
    public static let pokeMinMs: Double = 30_000

    private var last: Double = 0
    /// How often one may go through.
    public let every: Double

    public init(every: Double = Pace.pokeMinMs) {
        self.every = every
    }

    /// How long until the next one may go (0: now).
    public func wait(now: Double) -> Double {
        if last == 0 { return 0 }
        let since = now - last
        if since < 0 || since >= every { return 0 }
        return every - since
    }

    /// True (and counted) if one may go now.
    public mutating func go(now: Double) -> Bool {
        if wait(now: now) > 0 { return false }
        last = now
        return true
    }
}

/// The app's clock: the device clock, corrected by what the server says.
///
/// The web's `clockNow()`: everything that is compared with a time from the
/// server or from another person uses this — the timestamp in a signature, the
/// epoch of the rotating keys, a message's time, the edit and delete windows.
/// The times that are only about this device (how long a request took, the
/// backoff ladder) use the device clock itself.
///
/// A clock that is right within five seconds is not corrected at all, so on
/// almost every device both are the same number.
public enum DeviceClock {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var estimate = ClockEstimate()
    /// Called when the correction changes: the app remembers it, and tells
    /// the person that the clock is off.
    nonisolated(unsafe) public static var onChange: (@Sendable (Double) -> Void)?

    /// What is added to the device clock (ms; 0: the clock is right, or
    /// nothing is known).
    public static var offset: Double { lock.withLock { estimate.offset } }
    /// The server's time was read since the app started.
    public static var known: Bool { lock.withLock { estimate.known } }

    /// The device clock plus the correction: the time the app signs with.
    public static func now() -> Double {
        Date().millisSinceEpoch + offset
    }

    /// The correction remembered from last time (the web's kv
    /// "clockOffset"), used until an answer says otherwise.
    public static func restore(_ offset: Double) {
        lock.withLock { estimate.restore(offset) }
    }

    /// Nothing known again: what the tests need between one case and the
    /// next, since the clock is one clock for the whole app.
    internal static func reset() {
        lock.withLock { estimate = ClockEstimate() }
        onChange = nil
    }

    /// One answer: the server's time `server`, the device clock when the
    /// request left (`sent`) and when the answer came (`got`). Returns true
    /// if the correction changed.
    @discardableResult
    public static func note(server: Double?, sent: Double, got: Double, sure: Bool = false) -> Bool {
        guard let server else { return false }
        let changed = lock.withLock { estimate.add(server: server, sent: sent, got: got, sure: sure) }
        if changed { onChange?(offset) }
        return changed
    }

    /// The same, from an answer's headers: the "Cha7-Now" header, else the
    /// "Date" one. A 401 that carries the server's time is `sure`: the server
    /// itself said the timestamp was wrong.
    @discardableResult
    public static func noteAnswer(date: String?, cha7Now: String?, status: Int,
                                   sent: Double, got: Double) -> Bool {
        let server = Cha7Clock.serverTime(date: date, cha7Now: cha7Now)
        let sure = status == 401 && cha7Now != nil
        return note(server: server, sent: sent, got: got, sure: sure)
    }
}
