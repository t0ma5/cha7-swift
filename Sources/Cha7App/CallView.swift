// The call on screen (the web's `web/src/components/CallScreen.svelte`).

// It lives at the top of the app, not in a chat: a call rings, and goes on,
// whatever is open.
//   ringing        full screen: "NAME is calling", Accept / Decline
//   calling ... on full screen: the name, the state or the timer, Mute,
//                 Camera, End; the back arrow folds it to a bar above the app
// The folded bar shows no video.

import SwiftUI
import Cha7Core

/// The call, full screen.
struct CallScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let call = model.calls.call {
            if call.state == .ringing {
                ringing(call)
            } else {
                running(call)
            }
        }
    }

    /// The call that comes in: who, and the two answers.
    private func ringing(_ call: CallInfo) -> some View {
        VStack(spacing: Cha7Metrics.gap) {
            FaIcon("phone", size: 34)
                .foregroundStyle(Cha7Palette.accent)
            Text(model.contactName(call.peer))
                .font(Cha7Type.title)
                .foregroundStyle(Cha7Palette.text)
            Text("is calling")
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.muted)
            Text(ipLine)
                .font(Cha7Type.note)
                .multilineTextAlignment(.center)
                .foregroundStyle(Cha7Palette.muted)
                .frame(maxWidth: 380)
            if !model.calls.error.isEmpty {
                Text(model.calls.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            HStack(spacing: Cha7Metrics.gap) {
                Button {
                    Task { await model.calls.accept() }
                } label: {
                    Label("Accept", systemImage: "phone.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Cha7Palette.accent)
                Button {
                    model.calls.decline()
                } label: {
                    Label("Decline", systemImage: "phone.down.fill")
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, Cha7Metrics.gap)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Cha7Palette.bg)
    }

    /// The call that is going on.
    private func running(_ call: CallInfo) -> some View {
        VStack(spacing: Cha7Metrics.gap) {
            HStack {
                Button {
                    model.calls.small = true
                } label: {
                    FaIcon("back", size: FaSize.body)
                }
                .buttonStyle(.plain)
                .help("Back to the chats (the call goes on)")
                Spacer()
            }
            Spacer()
            FaIcon("phone", size: 34)
                .foregroundStyle(Cha7Palette.accent)
            Text(model.contactName(call.peer))
                .font(Cha7Type.title)
                .foregroundStyle(Cha7Palette.text)
            status(call)
            Text(ipLine)
                .font(Cha7Type.note)
                .multilineTextAlignment(.center)
                .foregroundStyle(Cha7Palette.muted)
                .frame(maxWidth: 380)
            if !model.calls.error.isEmpty {
                Text(model.calls.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            if !model.calls.camNote.isEmpty {
                Text(model.calls.camNote)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Spacer()
            controls(call)
        }
        .padding(Cha7Metrics.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Cha7Palette.bg)
    }

    /// What the call says: the state, or the time it has been going.
    private func status(_ call: CallInfo) -> some View {
        Group {
            if call.since > 0 {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(callLength(secs: Double(context.date.millisSinceEpoch - call.since) / 1000))
                        .font(Cha7Type.digits(28))
                        .foregroundStyle(Cha7Palette.text)
                }
            } else {
                Text(call.state == .calling ? "Calling..."
                     : call.state == .connecting ? "Connecting..."
                     : "Reconnecting...")
                    .font(Cha7Type.heading)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
    }

    /// The row of buttons: Mute, Camera, End.
    private func controls(_ call: CallInfo) -> some View {
        HStack(spacing: Cha7Metrics.gap) {
            Button {
                model.calls.toggleMute()
            } label: {
                Label(call.muted ? "Unmute" : "Mute",
                      systemImage: call.muted ? "mic.slash.fill" : "mic.fill")
            }
            .buttonStyle(.bordered)
            .help(call.muted ? "Unmute" : "Mute")
            Button {
                Task { await model.calls.toggleCam() }
            } label: {
                Label("Camera", systemImage: "video.fill")
            }
            .buttonStyle(.bordered)
            .disabled(!model.calls.canVideo)
            .help("Turn the camera on or off")
            Button {
                model.calls.end()
            } label: {
                Label("End", systemImage: "phone.down.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(Cha7Palette.danger)
        }
    }

    /// What the call says about the addresses: the web says it in the same
    /// words.
    private var ipLine: String {
        model.relayOnly
            ? "Relay only is on: your IP address stays hidden from them (theirs may not)."
            : "Direct call: you'll both see each other's IP address."
    }
}

/// The call folded to a bar, above the app.
struct CallBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let call = model.calls.call, model.calls.small {
            HStack(spacing: Cha7Metrics.gap) {
                FaIcon("phone", size: FaSize.small)
                    .foregroundStyle(Cha7Palette.accent)
                Button {
                    model.calls.small = false
                } label: {
                    HStack(spacing: 4) {
                        Text(model.contactName(call.peer))
                            .font(Cha7Type.smallMedium)
                        Text(call.since > 0 ? callLength(secs: Double(Date().millisSinceEpoch - call.since) / 1000) : call.state.rawValue)
                            .font(Cha7Type.small)
                            .foregroundStyle(Cha7Palette.muted)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    model.calls.toggleMute()
                } label: {
                    FaIcon(call.muted ? "mic-off" : "mic", size: FaSize.small)
                }
                .buttonStyle(.plain)
                .help(call.muted ? "Unmute" : "Mute")
                Button {
                    model.calls.end()
                } label: {
                    FaIcon("phone-off", size: FaSize.small)
                }
                .buttonStyle(.plain)
                .help("End the call")
            }
            .padding(.horizontal, Cha7Metrics.inset)
            .padding(.vertical, Cha7Metrics.gap)
            .background(Cha7Palette.panel2)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Cha7Palette.border)
                    .frame(height: 1)
            }
        }
    }
}
