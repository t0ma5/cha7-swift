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

    /// The light is offered only while my camera is on in a call that is
    /// going on: there has to be a face to light.
    private var lightOk: Bool {
        guard let call = model.calls.call else { return false }
        return model.calls.camOn && (call.state == .connected || call.state == .reconnecting)
    }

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
        ZStack {
            // The light: one plain colour on all four sides of the screen.
            (model.calls.lightOn && lightOk ? lightColor : Cha7Palette.bg)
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
                    // The small buttons of the corner: the light, and its
                    // settings when the light is on (the web's lightctl).
                    if lightOk {
                        if model.calls.lightOn {
                            Button {
                                model.calls.lightPanel.toggle()
                            } label: {
                                FaIcon("sliders", size: FaSize.body)
                            }
                            .buttonStyle(.plain)
                            .help("Light settings")
                        }
                        Button {
                            model.calls.lightOn.toggle()
                        } label: {
                            FaIcon("light", size: FaSize.body)
                        }
                        .buttonStyle(.plain)
                        .help("Light: a bright frame around this screen lights your face")
                    }
                }
                Spacer()
                // The video, when there is one: their camera big and mine
                // small in the corner (the web's `CallScreen.svelte`).
                if let peer = model.calls.conn,
                   peer.remoteVideoTrack != nil || peer.localVideoTrack != nil {
                    CallVideoStage(remote: peer.remoteVideoTrack,
                                   local: peer.localVideoTrack,
                                   peerScreen: model.calls.peerScreen)
                        .frame(maxWidth: 420, maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                } else {
                    FaIcon("phone", size: 34)
                        .foregroundStyle(Cha7Palette.accent)
                }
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
                if !model.calls.micNote.isEmpty {
                    Text(model.calls.micNote)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.danger)
                }
                Spacer()
                controls(call)
                if let outputLabel {
                    Text(outputLabel)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                if model.calls.lightPanel && lightOk {
                    lightSettings
                }
            }
            .padding(Cha7Metrics.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Cha7Palette.bg)
            // The frame of the light takes its width off the edges.
            .padding(model.calls.lightOn && lightOk ? CGFloat(model.calls.lightPx) : 0)
        }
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
            // The screen (the web's button, which is only on a computer:
            // this is one).
            Button {
                Task { await model.calls.toggleScreen() }
            } label: {
                Label {
                    Text(model.calls.sharing ? "Stop sharing" : "Share screen")
                } icon: {
                    FaIcon("screen", size: 13.6)
                }
            }
            .buttonStyle(.bordered)
            .disabled(!model.calls.canVideo)
            .help(model.calls.sharing
                  ? "Stop sharing this Mac's screen"
                  : "Share this Mac's screen with the other side")
            Button {
                model.calls.end()
            } label: {
                Label("End", systemImage: "phone.down.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(Cha7Palette.danger)
            speakerButton
        }
    }

    /// The name of the device the sound goes out through (the web's own
    /// line under the Speaker button). Nothing when there is only one
    /// output: then there is nothing to choose.
    private var outputLabel: String? {
        let devices = AudioOutput.devices()
        guard devices.count > 1 else { return nil }
        return devices.first { $0.isDefault }?.name
    }

    /// Where the sound goes out (the web's Speaker). It is only there when
    /// there is more than one output to choose from.
    @ViewBuilder
    private var speakerButton: some View {
        let devices = AudioOutput.devices()
        if devices.count > 1 {
            Menu {
                ForEach(devices) { device in
                    Button {
                        AudioOutput.setDefault(device.id)
                    } label: {
                        if device.isDefault {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            } label: {
                Label("Speaker", systemImage: "speaker.wave.2.fill")
            }
            .buttonStyle(.bordered)
            .help("Choose where the sound of this Mac goes out")
        }
    }

    /// What the call says about the addresses: the web says it in the same
    /// words.
    private var ipLine: String {
        model.relayOnly
            ? "Relay only is on: your IP address stays hidden from them (theirs may not)."
            : "Direct call: you'll both see each other's IP address."
    }

    /// The light's settings: how wide the frame is and how warm it is (the
    /// web's lightpanel).
    private var lightSettings: some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            HStack {
                Text("Brightness")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                Spacer()
                Text("\(Int(model.calls.lightPx)) px")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Slider(value: lightPxBinding, in: lightMinPx...lightMaxPx, step: 1)
                .onChange(of: model.calls.lightPx) { _, _ in model.calls.saveLight() }
            HStack {
                Text("Warmth")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                Spacer()
                Text("\(Int(model.calls.lightK)) K")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Slider(value: lightKBinding, in: lightMinK...lightMaxK, step: 100)
                .onChange(of: model.calls.lightK) { _, _ in model.calls.saveLight() }
            Text("Left is warm, right is white.")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
        .padding(Cha7Metrics.inset)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius).stroke(Cha7Palette.border))
    }

    /// The colour of the light, from its warmth.
    private var lightColor: Color {
        let rgb = kelvinToRgb(model.calls.lightK)
        return Color(red: rgb.r / 255, green: rgb.g / 255, blue: rgb.b / 255)
    }

    /// The brightness of the light, for the slider.
    private var lightPxBinding: Binding<Double> {
        Binding(get: { model.calls.lightPx }, set: { model.calls.lightPx = $0 })
    }

    /// The warmth of the light, for the slider.
    private var lightKBinding: Binding<Double> {
        Binding(get: { model.calls.lightK }, set: { model.calls.lightK = $0 })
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
