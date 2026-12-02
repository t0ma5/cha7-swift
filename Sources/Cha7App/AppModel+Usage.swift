// Usage today: the admin panel of Cloudflare's own numbers for the whole
// account.
//
// The web client keeps this in the panel's own `$state` (Usage.svelte: `usage`,
// `busy`, `error`) and loads it the moment the panel opens (`void load()`), with
// the Refresh button resending with `fresh = true` — numbers not older than half
// a minute, the server's own wording. There is no timer and no background fetch:
// the panel fetches when it is on screen.
//
// The state lives here because the same pattern as the settings window's: one
// shared object (one app, one panel), the model owns the state, and the view only
// reads it and calls the one method it needs.

import SwiftUI
import Cha7Core

/// What the usage panel draws and remembers.
///
/// One shared object per app, like `SettingsState`.
@MainActor
final class UsageState: ObservableObject {
    /// The last answer the server gave, or nil while loading.
    @Published var today: Net.TodayUsage?
    /// A load in flight: the Refresh button says so and is disabled.
    @Published var busy = false
    /// The words of the failure, or "". This call has no error message of its
    /// own (a nil answer is a non-200 or a garbled body), so that nil and an
    /// unparseable answer both mean this sentence.
    @Published var error = ""
}

extension AppModel {
    /// The usage panel's state (`UsageState`).
    static let usageState = UsageState()

    /// Asks the server for today's numbers. `fresh` is the web's word for the
    /// Refresh button's flag: a load is `fresh: false`, the Refresh click is
    /// `fresh: true`.
    ///
    /// A nil answer (no connection, a non-200, a garbled body) is an error
    /// sentence, never a crash.
    func loadUsage(fresh: Bool) async {
        let state = AppModel.usageState
        guard let identity, let net else {
            state.busy = false
            state.error = "The app is not ready yet."
            return
        }
        state.busy = true
        state.error = ""
        let answer = await net.usageToday(me: identity, fresh: fresh)
        state.busy = false
        guard let answer else {
            state.error = "Could not load the usage. Try again."
            return
        }
        state.today = answer
    }

    /// The Refresh button: numbers not older than half a minute.
    func refreshUsage() async {
        await loadUsage(fresh: true)
    }
}
