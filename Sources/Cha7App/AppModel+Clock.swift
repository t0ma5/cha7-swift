// The app's clock: the device clock, corrected by what the server says.
//
// The web's web/src/lib/clock.ts, the app's half: the correction remembered
// from last time (the kv row "clockOffset"), the row saved again when it
// changes, and the notice that tells the person that their clock is off.
//
// The correction itself is the core's (Cha7Core/Clock.swift): the estimate,
// the refusal counter and the pace, ported from shared/src/clock.ts. Here it
// is remembered, and the person is told.

import Foundation
import Cha7Core

extension AppModel {
    /// The correction remembered from last time, read when the app starts:
    /// until an answer says otherwise, the app signs with it (the web's
    /// clockRestore).
    ///
    /// And from now on every answer may move it, so the app listens.
    func restoreClockCorrection() async {
        guard let store else { return }
        if let saved = (await store.get("clockOffset"))?.numberValue {
            DeviceClock.restore(saved)
        }
        clockOff = DeviceClock.offset
        DeviceClock.onChange = { [weak self] offset in
            Task { @MainActor in
                await self?.clockCorrectionChanged(offset)
            }
        }
    }

    /// The correction changed: the app remembers it (so a device whose clock
    /// was wrong starts right) and shows it when it is worth showing.
    func clockCorrectionChanged(_ offset: Double) async {
        clockOff = offset
        await saveSetting("clockOffset", .number(offset))
    }

    /// A person did something: the app may try again the requests the server
    /// keeps refusing (the web’s `resumeSigned`).
    ///
    /// It is called when the app comes back to the front and when a message
    /// goes out: a request that a person caused is never the one that waits.
    func resumeSignedRequests() {
        guard let net else { return }
        if net.refusals.resume(now: DeviceClock.now()) {
            Task { await net.syncClock() }
        }
        // The same for the waits the server asked for: one request may go,
        // if the last one is a minute old.
        resumeHeldRequests()
    }

    /// The words when the server keeps refusing this device.
    ///
    /// nil when it does not: the notice is the web’s own, and it is worth
    /// saying only when the app has really given up asking.
    var refusalNotice: String? {
        guard let net, net.refusals.stopped else { return nil }
        return "The server keeps refusing this device. cha7 tries again by itself later."
    }

    /// What the person is told about their clock: nil when it is right (or
    /// when nothing is known yet), the web's own words otherwise.
    ///
    /// A clock more than a minute off is worth saying: the times in the chats
    /// are the server's, so a message sent "now" looks an hour old.
    var clockNotice: String? {
        let offset = clockOff
        guard abs(offset) >= Cha7Clock.tellMs else { return nil }
        return "This device's clock is \(Cha7Clock.offText(offset)) "
            + "\(offset > 0 ? "slow" : "fast"). cha7 corrects for it; "
            + "setting the time automatically is better."
    }
}
