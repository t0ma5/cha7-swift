// The forward picker: which chats a copy goes to.
//
// The web client's panel (ChatView.svelte:389-470) is a dialog over the
// chat: up to three chats are ticked, and the button says how many are
// ticked. Here it is a sheet — the app's way of asking for a list of
// things — with the same rules and the same words.
//
// Three places open it: a bubble's menu, the selection bar of the log, and
// an album's menu. They share one state, so the panel is the same one
// whichever of them opened it.

import SwiftUI
import Cha7Core

/// The forward picker, shared by the three places that open it.
///
/// A shared object, like the draft and the pending attachment: the state
/// outlives the view that opens it, and an extension cannot add a stored
/// property to the model.
@MainActor
final class ForwardPicker: ObservableObject {
    /// The one picker: there is one chat window, and one panel over it.
    static let shared = ForwardPicker()

    /// The messages being forwarded, in the order they stand in the chat.
    @Published var messages: [Message] = []
    /// The chats that are ticked, in the picker's order.
    @Published var picked: [String] = []
    /// While the copies are going out.
    @Published var busy = false
    /// What happened, in words (the web's `say`).
    @Published var result: String?

    /// Whether the panel is open.
    var open: Bool { !messages.isEmpty }

    /// Too many messages to forward at once (the web's `openForward`).
    var tooMany: Bool { messages.count > ForwardLimits.maxMessages }

    /// Opens the picker for these messages.
    func begin(_ messages: [Message]) {
        self.messages = messages
        self.picked = []
        self.result = nil
        self.busy = false
    }

    /// Ticks a chat, or unticks it. At most three are ticked (the web's
    /// `toggleFwd`).
    func toggle(_ pub: String) {
        if let at = picked.firstIndex(of: pub) {
            picked.remove(at: at)
        } else if picked.count < ForwardLimits.maxChats {
            picked.append(pub)
        }
    }

    /// Closes the picker and forgets what was in it.
    func close() {
        messages = []
        picked = []
        result = nil
        busy = false
    }
}

/// The panel: the chats a copy could go to, and the button that sends it.
struct ForwardPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    /// The picker this panel is the face of.
    @ObservedObject var picker: ForwardPicker
    /// The panel goes away.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let note {
                Text(note)
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .padding(.horizontal, Cha7Metrics.inset)
                    .padding(.vertical, Cha7Metrics.gap)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            ScrollView {
                chats
            }
            .frame(minHeight: 120, maxHeight: 320)
            Divider()
            footer
        }
        .frame(width: 360)
        .background(Cha7Palette.bg)
    }

    // ---------- the head ----------

    /// What is being forwarded, and the way out.
    private var header: some View {
        HStack(spacing: Cha7Metrics.gap) {
            Text(picker.messages.count == 1
                 ? "Forward to"
                 : "Forward \(picker.messages.count) messages to")
                .font(Cha7Type.bodyMedium)
                .foregroundStyle(Cha7Palette.text)
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                FaIcon("close", size: 13)
                    .foregroundStyle(Cha7Palette.muted)
                    .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            }
            .buttonStyle(.plain)
            .disabled(picker.busy)
            .help("Cancel")
            .accessibilityLabel("Cancel")
        }
        .padding(.horizontal, Cha7Metrics.inset)
        .padding(.vertical, Cha7Metrics.gap)
    }

    /// The line over the list: what happened, or why it can not happen yet.
    private var note: String? {
        if picker.tooMany { return ForwardWords.tooManyMessages(picker.messages.count) }
        return picker.result
    }

    // ---------- the chats ----------

    /// The chats a copy could go to, one tick each.
    ///
    /// The web's list: my accepted chats, the ones I am not out of, in the
    /// order the chat list shows them — pinned first, then by what arrived
    /// last. The chat the messages come from is in the list too (the web
    /// says "this chat" next to it): forwarding a message back into its own
    /// chat is a copy, and a copy is allowed.
    private var targets: [Contact] {
        model.chats.filter { $0.status == .accepted && $0.group?.out == nil }
    }

    @ViewBuilder
    private var chats: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(targets) { chat in
                let on = picker.picked.contains(chat.pub)
                Toggle(isOn: Binding(
                    get: { on },
                    set: { _ in picker.toggle(chat.pub) })) {
                    HStack(spacing: Cha7Metrics.gap) {
                        Text(chat.displayName)
                            .font(Cha7Type.body)
                            .foregroundStyle(Cha7Palette.text)
                        if chat.pub == model.openPeer {
                            Text("this chat")
                                .font(Cha7Type.note)
                                .foregroundStyle(Cha7Palette.muted)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .padding(.horizontal, Cha7Metrics.inset)
                .padding(.vertical, 6)
                .disabled(picker.busy || (!on && picker.picked.count >= ForwardLimits.maxChats))
                Divider()
            }
            if targets.isEmpty {
                Text("No chats to forward to.")
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.muted)
                    .padding(Cha7Metrics.inset)
            }
        }
    }

    // ---------- the foot ----------

    /// The button that sends the copies, and what it says.
    private var footer: some View {
        HStack(spacing: Cha7Metrics.gap) {
            Text(picker.picked.count >= ForwardLimits.maxChats
                 ? "Up to \(ForwardLimits.maxChats) chats"
                 : "")
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
            Spacer(minLength: 8)
            Button {
                Task { await go() }
            } label: {
                HStack(spacing: 6) {
                    FaIcon("forward", size: 12)
                    Text(picker.busy ? "Forwarding…" : buttonTitle)
                }
                .cha7Button()
            }
            .buttonStyle(.plain)
            .disabled(picker.busy || picker.picked.isEmpty || picker.tooMany)
        }
        .padding(.horizontal, Cha7Metrics.inset)
        .padding(.vertical, Cha7Metrics.gap)
    }

    /// What the button says (the web's "Forward (n)").
    private var buttonTitle: String {
        picker.picked.isEmpty ? "Forward" : "Forward (\(picker.picked.count))"
    }

    // ---------- the forward itself ----------

    /// Sends the copies, and says what happened.
    ///
    /// The words are the web's: what went, where, and how many did not go
    /// (and why, when nothing went at all).
    private func go() async {
        guard !picker.busy, !picker.picked.isEmpty, !picker.tooMany else { return }
        picker.busy = true
        let messages = picker.messages
        let pubs = picker.picked
        let outcome = await model.forwardMany(messages, to: pubs)
        picker.busy = false
        if outcome.sent == 0 {
            picker.result = ForwardWords.nothing(messages)
            return
        }
        // The copies are sent: the selection ends (the web's `endSelect`).
        if model.selecting { model.endSelect() }
        picker.result = ForwardWords.done(sent: outcome.sent, skipped: outcome.skipped,
                                          names: pubs.map { name(of: $0) })
    }

    /// The name a chat is called, for the line that says where it went.
    private func name(of pub: String) -> String {
        model.chats.first { $0.pub == pub }?.displayName
            ?? model.requests.first { $0.pub == pub }?.displayName
            ?? "this chat"
    }
}