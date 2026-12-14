// The account's devices, the link for another one, and the connection log:
// the web's Devices screen (web/src/components/Devices.svelte), in the app's
// own look.

import SwiftUI
import AppKit
import Combine
import Cha7Core

/// The screen: three cards, the web's three panels.
struct DevicesView: View {
    @EnvironmentObject var model: AppModel
    /// The list of the account's devices (the server's, in the hello frame).
    @ObservedObject private var state = DevicesState.shared

    /// Which device the "Forget" is waiting for an answer about.
    @State private var confirmForget: String? = nil
    /// Which idle device the "Forget" is waiting for an answer about (the
    /// question about a device that has been away for days).
    @State private var confirmIdle: String? = nil
    /// Which device's name is being typed.
    @State private var renaming: String? = nil
    /// The name being typed.
    @State private var renameText: String = ""
    /// The field of the rename has the keyboard: the web's `autofocus`.
    @FocusState private var renameFocused: Bool
    /// The link, when there is one on screen.
    @State private var link: DeviceLinkOffer? = nil
    /// The link is being made.
    @State private var busy = false
    /// What the last attempt said.
    @State private var error = ""
    /// The link was copied: the button says so for a moment.
    @State private var copied = false
    /// The log is on screen.
    @State private var logOpen = false
    /// The log, as it was when it was drawn.
    @State private var logText = ""
    /// The log was copied.
    @State private var logCopied = false
    /// The clock of the countdown.
    @State private var now: Double = Date().millisSinceEpoch
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                devicesCard
                linkCard
                logCard
            }
            .padding(16)
        }
        .background(Cha7Palette.bg)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, maxHeight: 900)
        .onReceive(tick) { _ in now = Date().millisSinceEpoch }
        .task {
            await model.refreshDevices()
            await model.startConnectionLog()
        }
        .onAppear {
            // The picture harness opens the rename of a device, so the
            // picture shows the field and the two words.
            if let id = state.snapshotRename { beginRename(id) }
        }
    }

    // ---------- the devices ----------

    /// The web's first panel: the list, and what "Forget" means.
    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("device", "Devices")
            idleNote
            if state.devices.isEmpty {
                Text("Connecting…")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(state.devices, id: \.id) { device in
                        deviceRow(device)
                    }
                }
            }
            Text("\u{201C}Forget\u{201D} removes that device: the next time it opens cha7, everything on it is wiped and it can't connect again. Only cha7 itself obeys that: every device holds the account key, so if a device is stolen, make a new account.")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cha7Card()
    }

    /// One device of the account: this one, or another one with a Forget.
    private func deviceRow(_ device: Hello.Device) -> some View {
        HStack(alignment: .center, spacing: 8) {
            FaIcon("device", size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
            VStack(alignment: .leading, spacing: 2) {
                if renaming == device.id {
                    // The name is being typed: the field, and the two words
                    // (the web's own form).
                    HStack(spacing: 8) {
                        TextField(ownName(of: device), text: $renameText)
                            .cha7Field()
                            .focused($renameFocused)
                            .onAppear { renameFocused = true }
                            .onSubmit { saveRename(device.id) }
                            .onExitCommand { renaming = nil }
                            // The web's maxlength: a name is at most 40
                            // characters.
                            .onChange(of: renameText) { _, value in
                                let scalars = value.unicodeScalars
                                if scalars.count > Cha7DeviceNames.maxNameChars {
                                    renameText = String(String.UnicodeScalarView(
                                        scalars.prefix(Cha7DeviceNames.maxNameChars)))
                                }
                            }
                        Button {
                            saveRename(device.id)
                        } label: {
                            Text("Save").cha7Button(.primary)
                        }
                        .buttonStyle(.plain)
                        Button {
                            renaming = nil
                        } label: {
                            Text("Cancel").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    // The name, and the pencil that changes it.
                    Button {
                        startRename(device)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(device.id == state.thisDeviceId
                                 ? "This device · " + model.deviceName(device.id)
                                 : model.deviceName(device.id))
                                .font(Cha7Type.bodyMedium)
                                .foregroundStyle(Cha7Palette.text)
                            // The web's pencil: 0.75em of the name's size.
                            FaIcon("edit", size: 12)
                                .foregroundStyle(Cha7Palette.muted)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Give this device a name of your own. The name is kept on your devices only, encrypted on the way between them: the server never sees one.")
                }
                Text(facts(device))
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
            }
            Spacer(minLength: 8)
            if device.id != state.thisDeviceId && renaming != device.id {
                if confirmForget == device.id {
                    Button {
                        confirmForget = nil
                        Task { await model.forgetDevice(id: device.id) }
                    } label: {
                        Text("Forget").cha7Button(.danger)
                    }
                    .buttonStyle(.plain)
                    Button {
                        confirmForget = nil
                    } label: {
                        Text("Keep").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        confirmForget = device.id
                    } label: {
                        Text("Forget").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// A device of mine that has been away for days: the owner is asked
    /// whether to forget it (the web's own question).
    ///
    /// Every message to the account waits on the server while one of its
    /// devices lacks it, until the server forgets that device (the admin's
    /// `forgetDays`). The rule is the web's `idleDevice`.
    @ViewBuilder
    private var idleNote: some View {
        if let idle = model.idleDevice() {
            VStack(alignment: .leading, spacing: 8) {
                if confirmIdle == idle.id {
                    Text("Forget " + model.deviceName(idle.id) + "? The next time it opens cha7, everything on it is wiped and it can't connect again.")
                        .font(Cha7Type.small)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button {
                            confirmIdle = nil
                            Task { await model.forgetDevice(id: idle.id) }
                        } label: {
                            Text("Forget").cha7Button(.danger)
                        }
                        .buttonStyle(.plain)
                        Button {
                            confirmIdle = nil
                        } label: {
                            Text("Keep").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text(model.deviceName(idle.id) + " last connected " + days(idle.days)
                         + " ago. Messages wait on the server for it. Forget it?")
                        .font(Cha7Type.small)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button {
                            confirmIdle = idle.id
                        } label: {
                            Text("Forget").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                        Button {
                            confirmIdle = nil
                            Task { await model.snoozeIdleDevice(idle.id) }
                        } label: {
                            Text("Not now").cha7Button(.ghost)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .cha7Note(tone: .plain)
        }
    }

    /// What the field shows while it is empty: the name the device gave
    /// itself (what an empty name falls back to).
    private func ownName(of device: Hello.Device) -> String {
        let auto = Cha7DeviceNames.clean(state.names[device.id]?.auto ?? "")
        return auto.isEmpty ? "Device " + String(device.id.prefix(4)) : auto
    }

    /// The name of a device is changed here, and the other devices of the
    /// account hear about it (the web's `startRename`).
    private func startRename(_ device: Hello.Device) {
        beginRename(device.id)
    }

    /// The field opens on this device: what I typed for it, if anything; the
    /// device's own name is the placeholder.
    private func beginRename(_ id: String) {
        renaming = id
        // The box, not the published copy: the names can arrive a moment
        // after the screen opens, and the field must show what is kept.
        renameText = cha7Devices.snapshot().names[id]?.name ?? ""
    }

    /// The new name is kept (an empty one takes mine away).
    private func saveRename(_ id: String) {
        let text = renameText
        renaming = nil
        Task { await model.renameDevice(id: id, name: text) }
    }

    /// The line under a device's name: when it was added, when it was
    /// seen, and the two notes that may come with it.
    ///
    /// Spelled out, one piece at a time: the concatenation in one line was
    /// more than the compiler could type-check in time.
    private func facts(_ device: Hello.Device) -> String {
        var out = "· added " + day(device.added) + " · seen " + day(device.seen)
        if device.on { out += " · connected now" }
        if device.push { out += " · push on" }
        return out
    }

    /// The days, as they are read: "3 days", "1 day".
    private func days(_ count: Int) -> String {
        count == 1 ? "1 day" : String(count) + " days"
    }

    /// The day, as the web writes it: the day, the short month, the year.
    private func day(_ ms: Int) -> String {
        Self.dayFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    // ---------- the link ----------

    /// The web's second panel: the link for another device, and its QR.
    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("qr", "Link a new device")
            if let link {
                linkOffer(link)
                Text("The link works for one download. If you copy it, paste it right away: the app clears the clipboard after pasting.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if link.left > 0 {
                    warn("Your history is too big for one link: the newest messages go along, "
                         + String(link.left) + " older ones stay on this device only. A backup carries all of them.")
                }
                Text("Then type this code on the new device:")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                Text(link.shownCode)
                    .font(Cha7Type.digits(29).monospaced())
                    .tracking(4)
                    .foregroundStyle(Cha7Palette.accent)
                    .frame(maxWidth: .infinity)
                    .textSelection(.enabled)
                warn("Never send the code together with the link. Expires in " + expires(link) + ".")
                Button {
                    self.link = nil
                } label: {
                    Text("Hide").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            } else {
                Text("Open the link (or scan the QR) on the new device. It gets your account, contacts and chat text. Photos and audio stay here: on the new device, tap \u{201C}Get it from my other devices\u{201D} on one to fetch it.")
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    makeLink()
                } label: {
                    Label {
                        Text(busy ? "Encrypting…" : "Show link and QR")
                    } icon: {
                        FaIcon("qr", size: 13.6)
                    }
                        .cha7Button(.primary)
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
            if !error.isEmpty {
                Text(error)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cha7Card()
    }

    /// The link itself: the QR, the link in a field, and the Copy button.
    private func linkOffer(_ offer: DeviceLinkOffer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let image = Cha7QR.image(for: offer.link) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 224, height: 224)
                    .padding(8)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                    .frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                Text(offer.link)
                    .font(Cha7Type.small)
                    .foregroundStyle(Cha7Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .frame(minHeight: Cha7Metrics.fieldHeight)
                    .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                        .fill(Cha7Palette.panel2))
                    .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
                        .strokeBorder(Cha7Palette.fieldBorder, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                Button {
                    copy(offer.link)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    Text(copied ? "Copied" : "Copy").cha7Button(.primary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// How long is left, as the web writes it: minutes and seconds.
    private func expires(_ offer: DeviceLinkOffer) -> String {
        let left = offer.secondsLeft(now: now)
        return String(left / 60) + ":" + String(format: "%02d", left % 60)
    }

    // ---------- the log ----------

    /// The web's third panel: the connection log.
    private var logCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("list.bullet.rectangle", "Connection log")
            Text("When messages arrive late, this shows why: when cha7 opened, connected, lost the connection, retried, and how long receiving took. Only times and events, no messages, names or keys; kept on this device. Send it to whoever helps you (Copy).")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if logOpen {
                ScrollView {
                    Text(logText.isEmpty ? "Nothing logged yet." : logText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Cha7Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 320)
                .padding(10)
                .background(Cha7Palette.panel2)
                .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
                HStack(spacing: 8) {
                    Button {
                        copy(model.connectionLogText())
                        logCopied = true
                    } label: {
                        Text(logCopied ? "Copied" : "Copy").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    Button {
                        logText = model.connectionLogText()
                    } label: {
                        Text("Refresh").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    Button {
                        model.clearConnectionLog()
                        logText = model.connectionLogText()
                    } label: {
                        Text("Clear").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                    Button {
                        logOpen = false
                    } label: {
                        Text("Hide").cha7Button(.ghost)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    logText = model.connectionLogText()
                    logOpen = true
                    logCopied = false
                } label: {
                    Text("Show log").cha7Button(.ghost)
                }
                .buttonStyle(.plain)
            }
        }
        .cha7Card()
    }

    // ---------- the small parts ----------

    /// The web's h2, with its icon.
    private func heading(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            FaIcon(icon, size: 13.6)
                .foregroundStyle(Cha7Palette.muted)
            Text(title)
                .font(Cha7Type.heading)
                .foregroundStyle(Cha7Palette.text)
        }
    }

    /// The web's `.note warn`: a line with a warning in front of it.
    private func warn(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            FaIcon("warn", size: 12.8)
                .foregroundStyle(Cha7Palette.yellow)
            Text(text)
                .font(Cha7Type.small)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cha7Note(tone: .warn)
    }

    /// The link is made (or it is not).
    private func makeLink() {
        busy = true
        error = ""
        Task {
            switch await model.createDeviceLink() {
            case .success(let offer): link = offer
            case .failure(let failure): error = failure.message
            }
            busy = false
        }
    }

    /// Something goes to the pasteboard.
    private func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }
}
