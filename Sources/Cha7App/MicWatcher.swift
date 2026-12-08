// The microphone while a call is on.
//
// The web hears when the browser takes the microphone away: the track ends,
// and the call screen says so (the MIC_GONE of groupcall.svelte.ts). On
// macOS the system can take the permission away while the app is running
// (in the Privacy and Security settings), so this watches it and says when
// it changed.
//
// Nothing here touches the network: it only asks the system what it says.

import AVFoundation
import Foundation

/// Watches the microphone's permission while a call is on.
@MainActor
final class MicWatcher {
    /// What the call screen says ("" : nothing to say).
    var onChange: ((String) -> Void)?
    /// How often the system is asked.
    private let everyMs: Double = 1000
    private var task: Task<Void, Never>?
    /// What the system said the last time.
    private var last: AVAuthorizationStatus = .notDetermined

    /// The line for when the system takes the microphone away: the other
    /// side hears nothing at all.
    static let gone = "Your microphone was turned off in the system settings: they can't hear you. Leave the call and join again."

    /// Starts watching.
    func start() {
        stop()
        last = AVCaptureDevice.authorizationStatus(for: .audio)
        task = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(everyMs)))
                if Task.isCancelled { return }
                look()
            }
        }
    }

    /// Stops watching.
    func stop() {
        task?.cancel()
        task = nil
    }

    /// What the call screen says for what the system says about the
    /// microphone ("" : nothing to say).
    static func message(for status: AVAuthorizationStatus) -> String {
        switch status {
        case .denied, .restricted: return gone
        default: return ""
        }
    }

    /// What the system says now, against what it said before.
    private func look() {
        let now = AVCaptureDevice.authorizationStatus(for: .audio)
        guard now != last else { return }
        last = now
        onChange?(MicWatcher.message(for: now))
    }
}
