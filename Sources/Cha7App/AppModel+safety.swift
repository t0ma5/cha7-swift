// The safety number: the sixty digits both sides must see, and the mark
// that says I compared them.
//
// The web client keeps the number on the chat's info page and the mark on
// the contact's row (chats.svelte.ts:2039). The mark is told to my other
// devices and to nobody else: the contact and the server never learn of it.

import Foundation
import SwiftUI
import Cha7Core

/// The safety-number screen's own state: which chat it is about.
///
/// It is on the model (and not in the view that opens it) because two places
/// open it — the chat's menu in the list, and the picture mode — and a sheet
/// that belongs to one view cannot be opened from the other.
final class SafetyState: ObservableObject {
    /// The chat the screen is about. nil when it is closed.
    @Published var peer: String?

    /// Whether the screen is open.
    var shown: Bool { peer != nil }
}

extension AppModel {
    /// The safety-number screen's state.
    static let safetyState = SafetyState()

    /// The sixty digits of this chat's safety number: what my key and theirs
    /// make together (the web's safetyNumber(myPub, pub)).
    ///
    /// Empty when there is no number to show: no key of my own yet, or a key
    /// that is not base64url.
    func safetyNumber(for pub: String) -> String {
        guard !myPub.isEmpty, !pub.isEmpty else { return "" }
        return Safety.number(myPub, pub)
    }

    /// Marks this contact's safety number as verified (I compared the sixty
    /// digits with them), or takes the mark away (the web's setVerified).
    ///
    /// The mark is kept on my devices only: the contact and the server never
    /// learn of it. It travels to my other devices as a sync frame.
    func setVerified(pub: String, on: Bool) {
        guard let store, var chat = try? store.contact(pub: pub) else { return }
        guard chat.verified != on else { return }
        chat.verified = on
        _ = try? store.save(chat)
        // My other devices show the tick too (the web's syncOut).
        Task { await syncToSelf(.verify(peer: pub, on: on)) }
        reload()
    }
}

/// The safety-number screen, as a sheet of the window: the same place the
/// settings sheet lives, because both are "a screen of the app" and not "a
/// screen of a chat".
private struct Cha7SafetyModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var state = AppModel.safetyState

    func body(content: Content) -> some View {
        content.sheet(isPresented: binding) {
            SafetyNumberView(peer: state.peer ?? "")
                .environmentObject(model)
        }
    }

    /// The sheet is open while there is a chat to show it for; closing it is
    /// forgetting which one it was.
    private var binding: Binding<Bool> {
        Binding(get: { state.shown }, set: { if !$0 { state.peer = nil } })
    }
}

extension View {
    /// The safety-number screen, opened from the chat's menu.
    func cha7Safety() -> some View {
        modifier(Cha7SafetyModifier())
    }
}
