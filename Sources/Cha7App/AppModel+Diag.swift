// The connection log: what happened when, on this device only.
//
// The web keeps it in localStorage (web/src/lib/diag.ts) and shows it in
// Settings › Devices. Only events and times: no message content, no names,
// no keys — a log a person can send to whoever helps them.
//
// The events come from the driver's own actor, so they are written into a box
// with a lock (the pattern the app already uses for the media rule) and the
// screen reads them from the main thread.

import Foundation
import Cha7Core

/// The log: one line per event, with the time it happened.
final class Cha7DiagBox: @unchecked Sendable {
    /// How many lines are kept (the web's MAX_LINES).
    static let maxLines = 400

    private let lock = NSLock()
    private var lines: [String] = []
    /// Told when a line was added.
    private var onChange: (@Sendable () -> Void)?
    /// The driver the hook is on (a new driver needs a new hook).
    private var hooked: ObjectIdentifier?

    /// One event, with the time it happened: the hour, the minute, the second.
    func record(_ event: String) {
        let line = Self.time() + " " + event
        lock.lock()
        lines.append(line)
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
        let cb = onChange
        lock.unlock()
        cb?()
    }

    /// Every line, oldest first.
    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    /// The log, as the text the Copy button puts on the pasteboard.
    func text() -> String { all().joined(separator: "\n") }

    /// Nothing logged any more.
    func clear() {
        lock.lock()
        lines = []
        let cb = onChange
        lock.unlock()
        cb?()
    }

    /// Told when the log changes.
    func setOnChange(_ cb: @escaping @Sendable () -> Void) {
        lock.lock()
        onChange = cb
        lock.unlock()
    }

    /// Whether the hook still has to be put on this driver.
    func needsHook(_ driver: InboxDriver) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hooked != ObjectIdentifier(driver)
    }

    /// The hook is on this driver.
    func markHooked(_ driver: InboxDriver) {
        lock.lock()
        hooked = ObjectIdentifier(driver)
        lock.unlock()
    }

    /// The time, short: the hour, the minute, the second.
    private static func time() -> String { formatter.string(from: Date()) }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// The one log of the app.
let cha7Diag = Cha7DiagBox()

@MainActor
extension AppModel {
    /// Starts the connection log: the driver's own story becomes events.
    ///
    /// The hook is put on the driver's status hook, and the app's own hook
    /// (the one that paints the status line) is kept.
    func startConnectionLog() async {
        guard let driver else { return }
        guard cha7Diag.needsHook(driver) else { return }
        let previous = await driver.onStatus
        await driver.setOnStatus { status in
            previous?(status)
            cha7Diag.record("connection: " + status.rawValue)
        }
        cha7Diag.markHooked(driver)
        cha7Diag.record("log started")
    }

    /// The log's lines, oldest first.
    func connectionLogLines() -> [String] { cha7Diag.all() }

    /// The log, as the text the Copy button puts on the pasteboard.
    func connectionLogText() -> String { cha7Diag.text() }

    /// The log, empty.
    func clearConnectionLog() { cha7Diag.clear() }
}
