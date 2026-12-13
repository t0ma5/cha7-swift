// The server tells an app to wait, and the app does.
//
// Some refusals have an end the server knows: an inbox over its daily read
// limit works again at 00:00 UTC, a per-minute limit at the next minute. An
// app that is not told asks again every minute until then: up to 1,440
// requests a day per inbox and sender, each of them refused.
//
// So such an answer says how long: `Retry-After: <seconds>` on an HTTP
// answer, `wait <seconds>` as the reason of a WebSocket close 1013. Seconds
// from now, not a time of day: a device clock that is wrong still waits the
// right time. The server keeps nothing for this; the number comes from the
// clock alone.
//
// Here: the pure half, ported from shared/src/wait.ts. `Holds` remembers
// until when each target must be left alone. No network, no storage: the
// tests are their own (WaitTests.swift).

import Foundation

/// The numbers of a wait, and the two ways the server says one.
public enum Cha7Wait {
    /// The HTTP header with the wait, in whole seconds.
    public static let header = "Retry-After"
    /// The WebSocket close code that may carry a wait ("try again later").
    public static let close = 1013
    /// A wait is never shorter than this...
    public static let minSeconds = 1
    /// ...and never longer (a day and an hour: whatever a server says, also
    /// a wrong or hostile one).
    public static let maxSeconds = 25 * 3600
    /// Each wait gets up to this share on top, so not every app comes back in
    /// the same second (after 00:00 UTC)...
    public static let jitter = 0.05
    /// ...but never more than this.
    public static let jitterMaxMs: Double = 5 * 60_000
    /// A person who does something gets one try during a wait, if the last try
    /// is at least this old.
    public static let resumeMs: Double = 60_000
    /// Waits longer than this are worth keeping over a reload or a new run.
    public static let keepMs: Double = 2 * 60_000
    /// A bad signature or certificate will be bad the next time too: the
    /// server says to wait this long (seconds).
    public static let authSeconds = 900
    /// At most this many targets are remembered.
    public static let maxHolds = 2000

    /// What a wait is for: one inbox (`/inbox/<key>`, whatever is asked of
    /// it) or one action of the registry (`/api/<action>`). Never the whole
    /// server: one full inbox must not stop a message to another.
    /// `url`: a path or a whole address. nil: not a request the server
    /// answers with a wait.
    public static func scope(of url: String) -> String? {
        let path = path(of: url)
        // /inbox/<43 base64url characters>
        if path.hasPrefix("/inbox/") {
            let after = path.dropFirst("/inbox/".count)
            let key = after.prefix(43)
            if key.count == 43, key.utf8.allSatisfy({ FieldPattern.isBase64URLChar($0) }) {
                let rest = after.dropFirst(43)
                if rest.isEmpty || rest.first == "/" || rest.first == "?" || rest.first == "#" {
                    return "/inbox/" + key
                }
            }
            return nil
        }
        // /api/<1 to 16 lowercase letters>
        if path.hasPrefix("/api/") {
            let after = path.dropFirst("/api/".count)
            let letters = after.prefix { $0 >= "a" && $0 <= "z" }
            let action = letters.prefix(16)
            if !action.isEmpty {
                let rest = after.dropFirst(action.count)
                if rest.isEmpty || rest.first == "/" || rest.first == "?" || rest.first == "#" {
                    return "/api/" + action
                }
            }
        }
        return nil
    }

    /// The wait an HTTP answer asks for, in seconds (1 s to 25 h); nil if it
    /// asks for none.
    public static func retryAfter(_ raw: String?) -> Int? {
        clampSeconds((raw ?? "").trimmingCharacters(in: .whitespaces))
    }

    /// The wait a WebSocket close asks for, in seconds; nil if it asks for
    /// none (Cloudflare's own 1013 has no reason).
    public static func closeWait(code: Int, reason: String) -> Int? {
        guard code == close, reason.hasPrefix("wait ") else { return nil }
        return clampSeconds(String(reason.dropFirst("wait ".count)))
    }

    /// The reason of a close that asks for a wait (the server's side).
    public static func reason(_ seconds: Double) -> String {
        "wait " + String(max(minSeconds, Int(seconds.rounded(.up))))
    }

    /// Seconds until the next UTC day begins (daily limits start again then).
    /// At least 1.
    public static func untilMidnight(now: Double) -> Int {
        let rest = now.truncatingRemainder(dividingBy: 86_400_000)
        return max(minSeconds, Int(((86_400_000 - rest) / 1000).rounded(.up)))
    }

    /// Seconds until the next minute begins (per-minute limits count in whole
    /// minutes). At least 1.
    public static func untilNextMinute(now: Double) -> Int {
        let rest = now.truncatingRemainder(dividingBy: 60_000)
        return max(minSeconds, Int(((60_000 - rest) / 1000).rounded(.up)))
    }

    /// "14:32" on this device's clock (with the day, if that is not today).
    public static func time(_ until: Double) -> String {
        let d = Date(timeIntervalSince1970: until / 1000)
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = .current
        f.dateFormat = DateFormatter.dateFormat(fromTemplate: "jm", options: 0, locale: .current) ?? "HH:mm"
        let clock = f.string(from: d)
        if cal.isDateInToday(d) { return clock }
        let day = DateFormatter().shortWeekdaySymbols[cal.component(.weekday, from: d) - 1] ?? ""
        return "\(clock) (\(day))"
    }

    /// What the person is told about a wait (the web's `heldText`).
    public static func text(_ until: Double) -> String {
        "The server asked this device to wait until \(time(until))."
    }

    /// Seconds within what an app accepts; nil if it is not a number of seconds.
    private static func clampSeconds(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.count <= 9, raw.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        guard let n = Int(raw) else { return nil }
        return min(maxSeconds, max(minSeconds, n))
    }

    /// The path of an address: the scheme and the host go away. A path is
    /// already a path and stays one.
    private static func path(of url: String) -> String {
        guard let range = url.range(of: "://", options: .caseInsensitive) else { return url }
        let rest = String(url[range.upperBound...])
        guard let slash = rest.firstIndex(of: "/") else { return "" }
        return String(rest[slash...])
    }
}

/// Until when each target must be left alone. A request for a held target is
/// not sent at all: that is the point. Three things end a wait: its time, an
/// answer without a wait (a person's try that worked), and a clock that makes
/// no sense any more.
///
/// Times are the device clock: only how long matters. A clock set back in
/// between, or a wait that is further away than any server may ask for,
/// counts as over: never "wait a week".
///
/// The port of the TypeScript's `Holds` class, with the lock the rest of the
/// core uses for shared state (see RefusalCounter).
public final class Holds: @unchecked Sendable {
    /// One target: left alone until `until`, and when the last try was.
    private struct Hold {
        /// Left alone until then.
        var until: Double
        /// When the wait was noted, or the last try a person got.
        var tried: Double
        /// A person asked for one try: the next request goes.
        var open: Bool
    }

    private let lock = NSLock()
    private var map: [String: Hold] = [:]
    /// The extra seconds' source: 0 to 1. The tests give it a fixed one.
    private let rand: @Sendable () -> Double

    /// Called when the waits change (one was set, renewed or ended), so the
    /// app can keep them (the web's kv "holds"). It is called with no lock
    /// held: it may ask anything of this class.
    public var onChange: (@Sendable () -> Void)?

    public init(rand: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }) {
        self.rand = rand
    }

    /// The hold of a target, or nil: over, the clock was set back (the try is
    /// in the future), or forward by more than any wait may ask for.
    /// The caller holds the lock.
    private func getUnlocked(_ scope: String, now: Double) -> Hold? {
        guard let h = map[scope] else { return nil }
        if h.until <= now || h.tried > now
            || h.until - now > Double(Cha7Wait.maxSeconds) * 1000 + Cha7Wait.jitterMaxMs {
            map.removeValue(forKey: scope)
            return nil
        }
        return h
    }

    /// The server asked to wait `seconds` for this target. Returns until
    /// when (device clock).
    @discardableResult
    public func hold(scope: String, seconds: Double, now: Double) -> Double {
        lock.lock()
        let until = holdUnlocked(scope: scope, seconds: seconds, now: now)
        lock.unlock()
        onChange?()
        return until
    }

    /// An HTTP answer for this target: with a wait, it is held; without one,
    /// a wait there was is over. Returns until when it is held now (0: it
    /// isn't).
    @discardableResult
    public func note(scope: String, retryAfter seconds: Int?, now: Double) -> Double {
        lock.lock()
        let until: Double
        if let seconds {
            until = holdUnlocked(scope: scope, seconds: Double(seconds), now: now)
        } else {
            map.removeValue(forKey: scope)
            until = 0
        }
        lock.unlock()
        onChange?()
        return until
    }

    /// The wait is over (the server took a request, or said hello). True if
    /// there was one.
    @discardableResult
    public func clear(scope: String) -> Bool {
        lock.lock()
        let had = map.removeValue(forKey: scope) != nil
        lock.unlock()
        if had { onChange?() }
        return had
    }

    /// Until when this target is held (0: it isn't).
    public func until(scope: String, now: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return getUnlocked(scope, now: now)?.until ?? 0
    }

    /// How long until a request may go by itself (0: now). A person's try
    /// that is open counts as "now": see `pass`.
    public func wait(scope: String, now: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard let h = getUnlocked(scope, now: now), !h.open else { return 0 }
        return h.until - now
    }

    /// A person is here (they sent something, tapped "Try again", came back
    /// to the app). True: the next request for this target goes, once. False:
    /// the last try was a moment ago, or nothing is held.
    @discardableResult
    public func resume(scope: String, now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var h = getUnlocked(scope, now: now) else { return false }
        if h.open { return true }
        if now - h.tried < Cha7Wait.resumeMs { return false }
        h.tried = now
        h.open = true
        map[scope] = h
        return true
    }

    /// A request is about to go. True: send it (nothing is held, or this is
    /// the one try a person got, which is used up now). False: don't.
    public func pass(scope: String, now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var h = getUnlocked(scope, now: now) else { return true }
        guard h.open else { return false }
        h.open = false
        map[scope] = h
        return true
    }

    /// The waits worth keeping (more than 2 minutes left): target -> [until,
    /// last try]. The last try is kept too, so a reload is not a new try: a
    /// person still gets one a minute, not one per reload.
    public func dump(now: Double) -> [String: [Double]] {
        lock.lock()
        defer { lock.unlock() }
        var out: [String: [Double]] = [:]
        for key in Array(map.keys) {
            guard let h = getUnlocked(key, now: now), h.until - now > Cha7Wait.keepMs else { continue }
            out[key] = [h.until, h.tried]
        }
        return out
    }

    /// Takes back what `dump` gave, after a reload. Whatever is over,
    /// further away than 25 hours (the clock was changed meanwhile), or not a
    /// wait at all is dropped. A wait noted since the start stays as it is.
    /// A last try in the future (the clock was set back) counts as long ago.
    public func restore(_ saved: [String: [Double]], now: Double) {
        lock.lock()
        var restored = false
        for (scope, v) in saved {
            if map.count >= Cha7Wait.maxHolds { break }
            guard v.count == 2, Cha7Wait.scope(of: scope) == scope, map[scope] == nil else { continue }
            let until = v[0], tried = v[1]
            guard until.isFinite, tried.isFinite else { continue }
            guard until > now, until - now <= Double(Cha7Wait.maxSeconds) * 1000 else { continue }
            map[scope] = Hold(until: until, tried: tried > now ? 0 : tried, open: false)
            restored = true
        }
        lock.unlock()
        if restored { onChange?() }
    }

    /// Takes back what was saved, from the JSON it was kept as. Anything
    /// that is not a wait is ignored: the store can hold junk, and a wait
    /// that is not one (a plain file, a half-written row) is not a wait.
    public func restore(json: JSONValue, now: Double) {
        guard case .object(let kv) = json else { return }
        lock.lock()
        var restored = false
        for (scope, value) in kv {
            if map.count >= Cha7Wait.maxHolds { break }
            guard case .array(let items) = value, items.count == 2 else { continue }
            guard Cha7Wait.scope(of: scope) == scope, map[scope] == nil else { continue }
            guard case .number(let until) = items[0], case .number(let tried) = items[1] else { continue }
            guard until.isFinite, tried.isFinite else { continue }
            guard until > now, until - now <= Double(Cha7Wait.maxSeconds) * 1000 else { continue }
            map[scope] = Hold(until: until, tried: tried > now ? 0 : tried, open: false)
            restored = true
        }
        lock.unlock()
        if restored { onChange?() }
    }

    /// How many targets are held right now.
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return map.count
    }

    /// The body of `hold`, for the callers that already hold the lock.
    private func holdUnlocked(scope: String, seconds: Double, now: Double) -> Double {
        let s = min(Double(Cha7Wait.maxSeconds),
                    max(Double(Cha7Wait.minSeconds), seconds.isFinite ? seconds : Double(Cha7Wait.minSeconds)))
        let ms = s * 1000
        let until = (now + ms + min(Cha7Wait.jitterMaxMs, ms * Cha7Wait.jitter) * rand()).rounded()
        if map.count >= Cha7Wait.maxHolds, map[scope] == nil {
            for key in Array(map.keys) { _ = getUnlocked(key, now: now) }
            if map.count >= Cha7Wait.maxHolds { map.removeAll() }
        }
        map[scope] = Hold(until: until, tried: now, open: false)
        return until
    }
}
