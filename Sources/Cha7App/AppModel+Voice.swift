// The voice note, from the chat's point of view: the recording that runs,
// the draft a chat keeps when it is closed, and the sending of it.
//
// The port of the web client's `lib/voicerec.svelte.ts` (the one running
// recording) and `lib/voicedraft.ts` (the draft, one per chat).

import Foundation
import SwiftUI
import Cha7Core

// MARK: - The running recording

/// The one recording that runs, in all the chats.
///
/// It lives here, not in a view, so it goes on when its chat is left: the
/// microphone stays open until the note is sent, deleted, stopped, or ended
/// by something else (the time limit, or the account going away). The web
/// does the same (`voiceRec`).
///
/// The drafts are here too: a note that was recorded and not sent waits in
/// the player of its chat, one per chat, and nothing is written to disk.
@MainActor
final class VoiceSession: ObservableObject {
    /// The one the app has.
    static let shared = VoiceSession()

    /// The chat the recording belongs to, while one runs.
    @Published var peer: String?
    /// Whether the microphone is open.
    @Published var live = false
    /// How long it has been recording.
    @Published var seconds: Double = 0
    /// The words, when something went wrong.
    @Published var error: String?

    /// The recorder underneath.
    private let recorder = VoiceRecorder()
    /// The drafts, one per chat.
    @Published private(set) var drafts: [String: VoiceRecording] = [:]
    /// The timer that counts the seconds.
    private var ticker: Timer?

    /// Starts recording for a chat.
    func start(peer: String) async {
        guard self.peer == nil else { return }
        self.peer = peer
        do {
            try await recorder.start()
            live = true
            seconds = 0
            error = nil
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.seconds = self.recorder.seconds
                    if self.seconds >= VoiceRecorder.maxSeconds {
                        self.finish(peer: peer)
                    }
                }
            }
        } catch {
            self.error = (error as? VoiceError)?.message ?? "Couldn't record."
            self.peer = nil
            live = false
        }
    }

    /// Stops the recording and keeps it as the draft of its chat.
    ///
    /// The recording that ended by itself (the time limit) goes the same way.
    func finish(peer: String) {
        guard self.peer == peer else { return }
        ticker?.invalidate()
        ticker = nil
        live = false
        self.peer = nil
        seconds = 0
        guard let rec = recorder.stop() else { return }
        drafts[peer] = rec
    }

    /// Throws the recording away. The microphone goes off.
    func cancel() {
        ticker?.invalidate()
        ticker = nil
        recorder.cancel()
        live = false
        peer = nil
        seconds = 0
    }

    /// The draft of a chat, if it has one.
    func draft(for peer: String) -> VoiceRecording? { drafts[peer] }

    /// Throws a chat's draft away.
    func discardDraft(for peer: String) {
        drafts.removeValue(forKey: peer)
    }
}

// MARK: - Sending

extension AppModel {
    /// Sends a recorded note into a chat.
    ///
    /// It goes as an audio with no name: a recorded note is not a file that
    /// happens to be audio, and that is the difference the other side draws
    /// ("Voice message" against "Audio").
    func sendVoiceNote(_ recording: VoiceRecording, peer: String) async {
        guard let driver, let store else { return }
        let blob: BlobRef
        do {
            blob = try MediaFile.newRef(size: recording.bytes.count)
        } catch {
            errorText = "That recording cannot be sent."
            return
        }
        let prepared = AppModel.PreparedMedia(
            kind: .audio,
            mime: recording.mime,
            name: nil,             // a note has no name
            w: nil, h: nil,
            dur: recording.dur,
            thumb: nil,
            // The waveform travels with the message: 48 bars, or nothing.
            wave: recording.wave,
            blob: blob,
            bytes: recording.bytes)
        await sendMedia(prepared, caption: "", al: nil)
    }
}
