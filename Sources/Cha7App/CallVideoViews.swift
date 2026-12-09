// The video of the call on screen.
//
// The web draws it in `web/src/components/CallScreen.svelte`: their camera
// big (the whole stage), mine small in the corner over it, and a "Screen"
// tag when what they send is a screen. Without video the call keeps the
// avatar and the icon of the phone.
//
// The tracks come from the peer connection (`RTC.swift`); this file is the
// view that draws one of them.

import SwiftUI
import WebRTC
import Cha7Core

/// A video track, drawn by the framework's own renderer.
///
/// The renderer has to be attached to the track, and taken off again when
/// the track changes: the framework sends the frames of a track to the
/// renderers attached to it.
struct TrackVideoView: NSViewRepresentable {
    /// The track to draw (nil: nothing to draw).
    let track: RTCVideoTrack?

    func makeNSView(context: Context) -> RTCMTLNSVideoView {
        let view = RTCMTLNSVideoView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func updateNSView(_ view: RTCMTLNSVideoView, context: Context) {
        if context.coordinator.track !== track {
            context.coordinator.track?.remove(view)
            context.coordinator.track = track
            track?.add(view)
        }
    }

    static func dismantleNSView(_ view: RTCMTLNSVideoView, coordinator: Coordinator) {
        coordinator.track?.remove(view)
        coordinator.track = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The track the renderer is attached to.
    final class Coordinator {
        var track: RTCVideoTrack?
    }
}

// MARK: - The stage

/// The stage of the call: their camera big, mine small in the corner (the
/// web's `CallScreen.svelte`).
///
/// Without a track there is nothing to draw, and the call screen keeps its
/// icon instead.
struct CallVideoStage: View {
    /// Their camera (the big one).
    let remote: RTCVideoTrack?
    /// My camera (the small one in the corner).
    let local: RTCVideoTrack?
    /// What they send is their screen, not a camera (the web's "Screen"
    /// tag).
    let peerScreen: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            TrackVideoView(track: remote)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // My camera, small, over theirs.
            if let local {
                TrackVideoView(track: local)
                    .frame(width: 150, height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Cha7Palette.border, lineWidth: 1))
                    .padding(8)
            }
            // What they send is a screen, not a face (the web's tag).
            if peerScreen {
                Text("Screen")
                    .font(Cha7Type.note.weight(.semibold))
                    .foregroundStyle(Cha7Palette.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Cha7Palette.panel))
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}
