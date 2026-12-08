// The ring of a call (the web's `web/src/lib/ring.ts`).

// The web makes it with WebAudio and no sound files: two notes every three
// seconds for the call that comes in, and one quiet tone every four seconds
// for the caller, who hears that it is ringing there. Here the notes are
// made with the system's own audio: a sine wave of the right frequency,
// put together by hand.

import Foundation
import AVFoundation

/// Which ring it is.
public enum CallRingKind: Sendable {
    /// A call comes in.
    case incoming
    /// My call is out.
    case outgoing
}

/// The ring of the calls, and of nothing else.
@MainActor
final class CallRing {
    /// The one ring of the app.
    static let shared = CallRing()

    /// The sound engine, made when the first ring starts.
    private var engine: AVAudioEngine?
    /// The player of the notes.
    private var player: AVAudioPlayerNode?
    /// The task that repeats the ring.
    private var repeater: Task<Void, Never>?
    /// Which ring is going.
    private var kind: CallRingKind?

    /// The ring starts.
    func start(_ kind: CallRingKind) {
        stop()
        self.kind = kind
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            // No sound: the screen is the ring.
            return
        }
        self.engine = engine
        self.player = player
        playRound()
    }

    /// The ring stops.
    func stop() {
        repeater?.cancel()
        repeater = nil
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        kind = nil
    }

    /// One round of notes, and the wait for the next one.
    private func playRound() {
        guard let kind, let player, let format = engine?.mainMixerNode.outputFormat(forBus: 0) else { return }
        let notes: [(Double, Double)] = kind == .incoming
            ? [(784, 0), (988, 0.4), (784, 0.8), (988, 1.2)]
            : [(440, 0)]
        let volume: Float = kind == .incoming ? 0.2 : 0.05
        player.volume = volume
        for (frequency, at) in notes {
            let buffer = tone(frequency: frequency, seconds: 0.35, format: format)
            player.scheduleBuffer(buffer, at: nil, options: [])
        }
        player.play()
        let every = kind == .incoming ? 3.0 : 4.0
        repeater = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(every * 1000)))
            guard !Task.isCancelled else { return }
            self?.playRound()
        }
    }

    /// A note: a sine wave of that frequency, that long.
    private func tone(frequency: Double, seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(format.sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        guard let data = buffer.floatChannelData?[0] else { return buffer }
        for i in 0..<Int(frames) {
            let t = Double(i) / format.sampleRate
            data[i] = Float(sin(2 * .pi * frequency * t))
        }
        return buffer
    }
}
