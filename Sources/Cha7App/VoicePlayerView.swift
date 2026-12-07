// The player of a voice note: the waveform, the button, the time.
//
// The port of the web client's `components/AudioPlayer.svelte`: the bars
// are the note's own (48 of them), the part already played is in the
// accent colour, and the time is the one that counts.

import Foundation
import AVFoundation
import SwiftUI
import Cha7Core

/// The player of a voice note (and of any audio file, which is the same
/// thing with no waveform).
struct VoicePlayerView: View {
    /// The audio, as it is on this device.
    let bytes: Data
    /// How long it is, in seconds.
    let dur: Double
    /// The waveform: 48 bars, or nil for a file that has none.
    let wave: String?

    /// The player, while the note is on screen.
    @State private var player: AVAudioPlayer?
    /// Whether it is playing.
    @State private var playing = false
    /// How far it has gone, in seconds.
    @State private var position: Double = 0
    /// The timer that moves the position along.
    @State private var ticker: Timer?

    var body: some View {
        HStack(spacing: 10) {
            playButton
            waveView
            Text(timeLabel)
                .font(Cha7Type.digits(12, .medium))
                .foregroundStyle(Cha7Palette.muted)
                .monospacedDigit()
        }
        .onDisappear { stop() }
    }

    /// The play button: a triangle, or two bars.
    private var playButton: some View {
        Button {
            if playing { pause() } else { play() }
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.custom(Cha7Font.family, size: 13))
                .foregroundStyle(Cha7Palette.accentInk)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Cha7Palette.accent))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause" : "Play")
    }

    /// The bars of the note: what was played in the accent colour, the rest
    /// in the muted one.
    private var waveView: some View {
        WaveBars(wave: wave, progress: progress)
            .frame(height: 22)
    }

    /// How much of the note has been played, from 0 to 1.
    private var progress: Double {
        guard dur > 0 else { return 0 }
        return max(0, min(1, position / dur))
    }

    /// The time: the one that counts, or the one that is left.
    private var timeLabel: String {
        let shown = playing || position > 0 ? position : dur
        return VoiceTimes.text(shown)
    }

    /// Starts (or resumes) the note.
    ///
    /// A note that starts silences the others (the web's `solo.ts`).
    private func play() {
        if let player, player.isPlaying {
            Solo.shared.started(ObjectIdentifier(player))
            player.play()
            playing = true
            startTicker()
            return
        }
        do {
            let p = try AVAudioPlayer(data: bytes)
            p.delegate = nil
            p.prepareToPlay()
            // The note is in the list of the sounds: it can stop the others,
            // and they can stop it.
            Solo.shared.join(ObjectIdentifier(p), pause: { p.pause() })
            Solo.shared.started(ObjectIdentifier(p))
            p.play()
            player = p
            playing = true
            position = 0
            startTicker()
        } catch {
            playing = false
        }
    }

    /// Stops where it is.
    private func pause() {
        player?.pause()
        playing = false
        ticker?.invalidate()
        ticker = nil
    }

    /// The player goes away with the view.
    private func stop() {
        ticker?.invalidate()
        ticker = nil
        if let player { Solo.shared.leave(ObjectIdentifier(player)) }
        player?.stop()
        player = nil
        playing = false
    }

    /// The position, four times a second.
    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                guard let player else { return }
                position = player.currentTime
                if !player.isPlaying {
                    playing = false
                    ticker?.invalidate()
                    ticker = nil
                }
            }
        }
    }
}

/// The bars of a waveform, drawn.
///
/// Without a waveform there is nothing to draw: the note shows its time
/// alone (the web's `AudioPlayer` does the same).
struct WaveBars: View {
    /// The waveform: 48 bars.
    let wave: String?
    /// How much of it has been played (0 to 1).
    let progress: Double

    var body: some View {
        if let wave, !wave.isEmpty {
            GeometryReader { geo in
                let heights = Cha7Wave.heights(wave)
                let barWidth = max(1.5, (geo.size.width - CGFloat(heights.count - 1) * 2) / CGFloat(heights.count))
                HStack(alignment: .center, spacing: 2) {
                    ForEach(Array(heights.enumerated()), id: \.offset) { index, h in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Double(index) / Double(max(1, heights.count)) <= progress ? Cha7Palette.accent : Cha7Palette.muted)
                            .frame(width: barWidth, height: max(2, CGFloat(h) * geo.size.height))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        } else {
            Color.clear
        }
    }
}

/// The times of a note, in the web's own way (`m:ss`).
enum VoiceTimes {
    /// `m:ss`, or `h:mm:ss` when the note is over an hour.
    static func text(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}
