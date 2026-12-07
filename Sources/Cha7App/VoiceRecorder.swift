// The voice note: the recorder, the draft that survives a closed chat, and
// the player that draws the waveform.
//
// The port of the web client's `lib/recorder.ts` (the recording itself),
// `lib/voicerec.svelte.ts` (the one running recording of all the chats),
// `lib/voicedraft.ts` (the draft a chat keeps when it is closed) and
// `components/AudioPlayer.svelte` (the player of a note).
//
// The microphone is AVFoundation's: a system framework, so no dependency.
// The recording is AAC in an m4a (`audio/x-m4a`), which the protocol
// carries, and the waveform is the 48 bars of `Cha7Wave`.

import Foundation
import AVFoundation
import SwiftUI
import Cha7Core

// MARK: - The recording

/// A recorded voice note, ready to be sent or to wait in a chat's player.
public struct VoiceRecording: Sendable, Equatable {
    /// The audio, as it is on this device.
    public var bytes: Data
    /// The mime the protocol carries for it.
    public var mime: String
    /// Its length, in seconds.
    public var dur: Double
    /// The waveform: 48 bars, or nil when it could not be read.
    public var wave: String?

    public init(bytes: Data, mime: String, dur: Double, wave: String?) {
        self.bytes = bytes; self.mime = mime; self.dur = dur; self.wave = wave
    }
}

// MARK: - The recorder

/// The recorder of a voice note.
///
/// One at a time, in all the chats (the web's rule: `voiceRec` is one
/// recording for the whole app, and it says which chat it belongs to).
///
/// The waveform is read from the audio itself: the samples go through
/// `Cha7Wave` exactly as the browser's do (`readWave`).
final class VoiceRecorder: NSObject, @unchecked Sendable {
    /// How long a note can be (the web's `MAX_RECORD_SECONDS`).
    static let maxSeconds: Double = 10 * 60
    /// The bitrate of a note (the web's `VOICE_BITRATE`).
    static let bitrate: Int = 24_000

    /// The recorder of AVFoundation, when it is running.
    private var recorder: AVAudioRecorder?
    /// The file it writes to.
    private var url: URL?
    /// The samples of the recording, for the waveform.
    private var samples: [Float] = []
    /// When it started.
    private var started: Date?
    /// The box with the answer, for the model's main thread.
    private let box = VoiceBox()

    /// The permission of the microphone.
    enum Permission {
        case granted
        case denied
        case unknown
    }

    /// Asks the system for the microphone.
    ///
    /// The system asks the person the first time, and only then.
    static func permission() async -> Permission {
        if #available(macOS 14.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return .granted
            case .denied: return .denied
            default: break
            }
            let ok = await withCheckedContinuation { cont in
                AVAudioApplication.requestRecordPermission { cont.resume(returning: $0) }
            }
            return ok ? .granted : .denied
        }
        return .unknown
    }

    /// Starts recording. Throws with the words the person can read.
    func start() async throws {
        let perm = await Self.permission()
        guard perm == .granted else {
            throw VoiceError.blocked
        }
        let dir = FileManager.default.temporaryDirectory
        let file = dir.appendingPathComponent("cha7-voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: Self.bitrate,
        ]
        let rec = try AVAudioRecorder(url: file, settings: settings)
        rec.isMeteringEnabled = true
        guard rec.record() else { throw VoiceError.noMicrophone }
        recorder = rec
        url = file
        samples = []
        started = Date()
    }

    /// The seconds it has been recording.
    var seconds: Double {
        guard let started else { return 0 }
        return Date().timeIntervalSince(started)
    }

    /// Stops and hands the recording over.
    ///
    /// nil when nothing was recorded (the person was too quick).
    func stop() -> VoiceRecording? {
        guard let rec = recorder, let url else { return nil }
        let dur = seconds
        rec.stop()
        recorder = nil
        self.url = nil
        let data = (try? Data(contentsOf: url)) ?? Data()
        // The waveform is read from the file, so it is read BEFORE the file
        // goes: a note whose waveform is read after its own file is deleted
        // is a note without a waveform, always.
        let wave = Self.wave(of: url, bytes: data)
        try? FileManager.default.removeItem(at: url)
        guard !data.isEmpty, dur >= 1 else { return nil }
        return VoiceRecording(bytes: data, mime: "audio/x-m4a", dur: dur, wave: wave)
    }

    /// Throws the recording away. The microphone goes off.
    func cancel() {
        recorder?.stop()
        recorder = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
        samples = []
        started = nil
    }

    /// The waveform of the recording, read from its samples.
    ///
    /// The audio is decoded with AVFoundation and cut into bars, exactly
    /// as the browser's `readWave` does. nil when it cannot be decoded:
    /// a note without a waveform is a note without a waveform.
    static func wave(of url: URL, bytes: Data) -> String? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do {
            try file.read(into: buffer) } catch { return nil }
        guard let channel = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        let data = channel[0]
        return Cha7Wave.waveform(samples: Array(UnsafeBufferPointer(start: data, count: frames)))
    }
}

/// What can go wrong with a recording.
enum VoiceError: Error {
    /// The microphone is blocked for this app.
    case blocked
    /// There is no microphone, or it could not be opened.
    case noMicrophone

    var message: String {
        switch self {
        case .blocked:
            return "Microphone blocked. Allow it for cha7 in System Settings."
        case .noMicrophone:
            return "No microphone found."
        }
    }
}

/// The answer of the recorder, in a box with a lock: the recording stops on
/// another thread and the model asks for it from the main one.
final class VoiceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _recording: VoiceRecording?
    private var _failure: String?

    func set(_ v: VoiceRecording?) {
        lock.lock(); _recording = v; lock.unlock()
    }
    func setFailure(_ v: String) {
        lock.lock(); _failure = v; lock.unlock()
    }
    var recording: VoiceRecording? {
        lock.lock(); defer { lock.unlock() }; return _recording
    }
    var failure: String? {
        lock.lock(); defer { lock.unlock() }; return _failure
    }
}
