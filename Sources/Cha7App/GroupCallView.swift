// The group call on screen (the web's `components/GroupCallScreen.svelte`).
//
// Voice only: no camera, no screen sharing. The same three states as the
// web: ringing (the full screen, Accept / Decline), the call running (the
// group, the state or the timer, who is in it, Mute and Leave), and the call
// folded to a bar so the chats can be used while it goes on.
//
// The wording is the web's, and so are the icons: the ones of Font Awesome,
// drawn by `FaIcon`.

import Foundation
import SwiftUI
import Combine
import Cha7Core

/// The group call of this device, as it is on screen.
struct GroupCallView: View {
    /// The group calls of this device.
    @ObservedObject var calls: GroupCalls
    /// The name of the group, when this device knows it.
    var titleOf: ((String) -> String)?
    /// The name of a member, when this device knows it.
    var nameOf: ((String) -> String)?

    /// The call screen is folded to a bar (the chats can be used).
    @State private var folded = false
    /// The clock of the timer.
    @State private var now: Double = Date().millisSinceEpoch
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack(alignment: .top) {
            if let call = calls.call {
                if folded {
                    bar(call)
                } else {
                    Cha7Palette.bg.ignoresSafeArea()
                    if call.state == .ringing {
                        ringing(call)
                    } else {
                        running(call)
                    }
                }
            }
        }
        .onReceive(tick) { _ in now = Date().millisSinceEpoch }
        // Esc folds the call screen (it never leaves the call).
        .onExitCommand { if calls.call?.state != .ringing { folded = true } }
    }

    // ---------- the call ringing here ----------

    /// The full screen of a call that rings here: Accept or Decline.
    private func ringing(_ call: GroupCallInfo) -> some View {
        VStack(spacing: 8) {
            disc
            Text(groupTitle(call))
                .font(Cha7Type.brand)
                .foregroundStyle(Cha7Palette.text)
                .lineLimit(1)
            Text("\(callerName) is calling the group")
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.muted)
            Text(ipLine)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.center)
            if !calls.error.isEmpty {
                Text(calls.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            if !calls.micNote.isEmpty {
                Text(calls.micNote)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            HStack(spacing: 10) {
                bigButton("Accept", "phone", Cha7Palette.accent, Cha7Palette.accentInk) {
                    Task { await calls.accept(group: call.group) }
                }
                bigButton("Decline", "phone-off", Cha7Palette.danger, .white) {
                    calls.decline(group: call.group)
                }
            }
            .padding(.top, 6)
            Text("Declining only stops the ringing here. You can still join from the group's chat.")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .frame(width: 420)
        .background(Cha7Palette.panel)
        .background(Cha7Palette.accent.opacity(0.14))
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.accent, lineWidth: 2))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    // ---------- the call running ----------

    /// The full screen of a call that is running.
    private func running(_ call: GroupCallInfo) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button {
                    folded = true
                } label: {
                    FaIcon("back", size: 16)
                        .foregroundStyle(Cha7Palette.text)
                        .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                }
                .buttonStyle(.plain)
                .help("Back to the chats (the call goes on)")
                Spacer()
            }
            .offset(x: -10)
            disc
            Text(groupTitle(call))
                .font(Cha7Type.brand)
                .foregroundStyle(Cha7Palette.text)
                .lineLimit(1)
            Text(status(call))
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.muted)
            people(call)
            Text(ipLine)
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .multilineTextAlignment(.center)
            if !calls.error.isEmpty {
                Text(calls.error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            if !calls.micNote.isEmpty {
                Text(calls.micNote)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
            }
            controls(call)
            if let outputLabel {
                Text(outputLabel)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 22)
        .frame(width: 420)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }

    /// Who is in the call: me first, then the ones in it, then the ones that
    /// are not (yet).
    private func people(_ call: GroupCallInfo) -> some View {
        VStack(spacing: 6) {
            ForEach(call.members.indices, id: \.self) { index in
                person(call.members[index], isMe: index == 0)
            }
            ForEach(calls.away) { member in
                person(member, isMe: false, waiting: true)
            }
        }
        .padding(.vertical, 4)
    }

    /// One person in the call: their name and what they are doing.
    private func person(_ member: GroupCallMember, isMe: Bool, waiting: Bool = false) -> some View {
        HStack(spacing: 10) {
            letter(member)
            Text(isMe ? "You" : memberName(member))
                .font(Cha7Type.smallMedium)
                .foregroundStyle(Cha7Palette.text)
                .lineLimit(1)
            Spacer(minLength: 0)
            state(member, waiting: waiting)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Cha7Palette.panel2)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(member.speaking ? Cha7Palette.accent : .clear, lineWidth: 2))
        .opacity(waiting || (!member.connected && !isMe) ? 0.6 : 1)
    }

    /// What the person is doing: connecting, reconnecting, muted or speaking.
    @ViewBuilder
    private func state(_ member: GroupCallMember, waiting: Bool) -> some View {
        if waiting {
            Text(calls.call?.state == .calling ? "Ringing…" : "Not in the call")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
        } else if !member.connected {
            Text(calls.call?.state == .reconnecting ? "Reconnecting…" : "Connecting…")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
        } else if member.muted {
            FaIcon("mic-off", size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
                .help("Muted")
        } else if member.speaking {
            FaIcon("speaker", size: 13.6)
                .foregroundStyle(Cha7Palette.accent)
                .help("Speaking")
        }
    }

    /// The letter of a member in their own colour (the web's `Avatar`).
    private func letter(_ member: GroupCallMember) -> some View {
        let name = memberName(member)
        let first = name.first.map { String($0).uppercased() } ?? "?"
        return ZStack {
            Circle().fill(Cha7Palette.member(Groups.memberColour(member.pub)))
            Text(first)
                .font(Cha7Type.avatar)
                .foregroundStyle(Cha7Palette.bg)
        }
        .frame(width: 32, height: 32)
    }

    // ---------- the buttons ----------

    /// The controls of the call: Mute and Leave.
    private func controls(_ call: GroupCallInfo) -> some View {
        HStack(alignment: .top, spacing: 22) {
            roundButton(call.muted ? "Unmute" : "Mute", call.muted ? "mic-off" : "mic",
                       pressed: call.muted) {
                calls.toggleMute(group: call.group)
            }
            roundButton("Leave", "phone-off", danger: true) {
                calls.end(group: call.group)
            }
            speakerButton
        }
        .padding(.top, 8)
    }

    /// The name of the device the sound goes out through (the web's own
    /// line under the Speaker button).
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
                VStack(spacing: 6) {
                    ZStack {
                        Circle().fill(Cha7Palette.panel2)
                        FaIcon("speaker", size: 20.8)
                            .foregroundStyle(Cha7Palette.text)
                    }
                    .frame(width: 58, height: 58)
                    .overlay(Circle().strokeBorder(Cha7Palette.border, lineWidth: 1))
                    Text("Speaker")
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.text)
                }
            }
            .buttonStyle(.plain)
            .help("Choose where the sound of this Mac goes out")
        }
    }

    /// One of the round buttons of the call card.
    private func roundButton(_ title: String, _ icon: String, pressed: Bool = false,
                             danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(danger ? Cha7Palette.danger
                                : (pressed ? Cha7Palette.text : Cha7Palette.panel2))
                    FaIcon(icon, size: 20.8)
                        .foregroundStyle(danger ? .white
                                         : (pressed ? Cha7Palette.bg : Cha7Palette.text))
                }
                .frame(width: 58, height: 58)
                .overlay(Circle().strokeBorder(Cha7Palette.border, lineWidth: 1))
                Text(title)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.text)
            }
        }
        .buttonStyle(.plain)
        .help(title)
    }

    /// One of the two big buttons of the ringing card.
    private func bigButton(_ title: String, _ icon: String, _ color: Color, _ ink: Color,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                FaIcon(icon, size: 16.8)
                Text(title)
                    .font(Cha7Type.body.weight(.bold))
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // ---------- the call folded to a bar ----------

    /// The bar of a running call that is folded: the group, the state, Mute
    /// and Leave.
    private func bar(_ call: GroupCallInfo) -> some View {
        HStack(spacing: 6) {
            Button {
                folded = false
            } label: {
                HStack(spacing: 8) {
                    FaIcon("group", size: 14.7)
                        .foregroundStyle(Cha7Palette.accent)
                    Text(groupTitle(call))
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(Cha7Palette.text)
                        .lineLimit(1)
                    Text(status(call))
                        .font(Cha7Type.small)
                        .foregroundStyle(Cha7Palette.muted)
                }
            }
            .buttonStyle(.plain)
            .help("Show the call")
            Button {
                calls.toggleMute(group: call.group)
            } label: {
                FaIcon(call.muted ? "mic-off" : "mic", size: 14.7)
                    .foregroundStyle(Cha7Palette.text)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help(call.muted ? "Unmute" : "Mute")
            Button {
                calls.end(group: call.group)
            } label: {
                Text("Leave")
                    .font(Cha7Type.smallMedium)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Cha7Palette.danger)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(Cha7Palette.panel)
        .background(Cha7Palette.accent.opacity(0.22))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Cha7Palette.accent).frame(height: 1)
        }
    }

    // ---------- the words ----------

    /// The group icon in a disc (the web's `.avatar` of the call card).
    private var disc: some View {
        ZStack {
            Circle().fill(Cha7Palette.accent.opacity(0.16))
            FaIcon("group", size: 28.8)
                .foregroundStyle(Cha7Palette.accent)
        }
        .frame(width: 72, height: 72)
    }

    /// The name of the group.
    private func groupTitle(_ call: GroupCallInfo) -> String {
        if let title = titleOf?(call.group), !title.isEmpty { return title }
        return call.title.isEmpty ? "Group" : call.title
    }

    /// The name of a member.
    private func memberName(_ member: GroupCallMember) -> String {
        if let name = nameOf?(member.pub), !name.isEmpty { return name }
        return member.name
    }

    /// Who rang.
    private var callerName: String {
        guard let by = calls.ringingBy else { return "Someone" }
        if let name = nameOf?(by), !name.isEmpty { return name }
        return Groups.shortKey(by)
    }

    /// The line under the name: the state, or how long the call has been on.
    private func status(_ call: GroupCallInfo) -> String {
        switch call.state {
        case .calling: return "Ringing…"
        case .connecting: return "Joining…"
        case .ringing: return ""
        case .connected, .reconnecting: return duration(call)
        }
    }

    /// "4:03": how long the call has been on (the web's `fmtDur`).
    private func duration(_ call: GroupCallInfo) -> String {
        let secs = Int(max(0, (now - call.since) / 1000))
        return "\(secs / 60):\(String(format: "%02d", secs % 60))"
    }

    /// The line about the addresses (the web's `ipLine`).
    private var ipLine: String {
        calls.relayOnlyOn
            ? "Relay only is on: your IP address stays hidden from the others (theirs may not)."
            : "Direct call: everyone in it sees each other's IP address."
    }
}
