// The pop-ups: the notice that says a message arrived, and the tap that
// opens the chat it came from.
//
// The web client shows the same notice and does one more thing with it: a
// click opens the chat the notice is about (`lib/notify.ts`'s `onOpen`).
// Here the chat travels inside the notice itself — in the notice's own
// `userInfo`, under the key "pub", the name the web gives it (`data: { pub }`) —
// and the system's listener reads it back when the notice is tapped.
//
// Nothing else about the notice changes: the title, the words and the icon
// are the ones the web shows, and the text of a message is still hidden
// unless the preview is on.

import Foundation
import AppKit
import UserNotifications

/// A notice: the pop-up that says something arrived, and what it carries.
enum Notice {
    /// The key the chat's id travels under, inside the notice's `userInfo`.
    ///
    /// The web client uses the same name (`data: { pub }` in
    /// `lib/notify.ts`), so the two say the same thing about a notice.
    static let peerKey = "pub"

    /// The words of the notice.
    ///
    /// The web's rule (`Home.svelte`'s `onNotify`): a message from a
    /// stranger is a "New message request", and the text of a message is in
    /// the notice only when the preview is on — and then it is cut at 140
    /// characters, the way the web cuts it (`body.slice(0, 140)`).
    static func text(_ body: String, preview: Bool) -> String {
        if body.isEmpty { return "New message request" }
        guard preview else { return "New message" }
        let ns = body as NSString
        return ns.length <= 140 ? body : ns.substring(to: 140)
    }

    /// The notice itself: the title, the words, and the chat it is about.
    ///
    /// The chat goes into the notice's `userInfo`, so that a tap on the
    /// notice knows which chat to open.
    static func content(title: String, text: String, peer: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.userInfo = [peerKey: peer]
        return content
    }

    /// Whether a string could be the id of a chat.
    ///
    /// A chat's id is a person's public key (43 characters) or a group's id
    /// (22 characters), both in base64url — the two forms `Cha7Core` checks
    /// (`FieldPattern.isPubkey` and `isMsgId`). The listener's input
    /// comes from the system, so the id is checked before a chat is opened.
    static func isChatId(_ s: String) -> Bool {
        let allowed: Set<Character> = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard !s.isEmpty, s.allSatisfy({ allowed.contains($0) }) else { return false }
        return s.count == 43 || s.count == 22
    }

    /// The system's notification center — when there is an app bundle to ask
    /// it in.
    ///
    /// The center belongs to the app, and asking for it from a plain process
    /// (the tests, `swift run`) ends the process on the spot: there is no
    /// bundle of the running process to be asked about.
    static var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return UNUserNotificationCenter.current()
    }
}

/// The listener that turns a tapped notice into an open chat.
///
/// The system's delegate is one object, so there is one of these; it is
/// told which model it works for when the app starts.
@MainActor
final class NoticeListener: NSObject, UNUserNotificationCenterDelegate {
    /// The one listener.
    static let shared = NoticeListener()
    /// The model: the chat of a tapped notice is opened in it.
    weak var model: AppModel?

    /// Starts listening for tapped notices.
    ///
    /// The system wants its delegate before the app has finished launching:
    /// a notice that is tapped while the app is not running has to open its
    /// chat as soon as the app is up.
    ///
    /// Outside a real app bundle nothing is asked of the system: that call
    /// ends the process when there is no bundle around it.
    static func install(model: AppModel) {
        guard let center = Notice.center else { return }
        shared.model = model
        center.delegate = shared
    }

    /// A notice was tapped: the chat it is about is opened.
    ///
    /// The web client does the same (`onNotificationClick` opens the chat
    /// the notice is about). The notice that is not about a chat — one that
    /// came from somewhere else, or an old one whose chat is not a chat's
    /// id — is closed and nothing else happens.
    ///
    /// The foreground notice is left alone on purpose: this method is not
    /// implemented, and the system's own rule (no banner while the app is in
    /// front) is what the notice has always done here.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let peer = response.notification.request.content.userInfo[Notice.peerKey] as? String
        // The system is told at once that the notice was taken; what
        // happens next is the app's own business.
        completionHandler()
        guard let peer, Notice.isChatId(peer) else { return }
        Task { @MainActor in
            await NoticeListener.shared.model?.openChatFromNotice(peer)
        }
    }
}

extension AppModel {
    /// A pop-up: the app is in the background and something arrived.
    ///
    /// Off by default (the web's `{ enabled: false, preview: false }`), and
    /// the words are the web's: a stranger's message is a "New message
    /// request", and the text of a message is only in the pop-up when the
    /// preview is on — `New message` otherwise.
    ///
    /// The chat the notice is about travels with it, so a tap on the notice
    /// opens that chat (the web's `showNotification`'s `onOpen`).
    func notify(title: String, body: String, peer: String) {
        guard notifyEnabled else { return }
        let content = Notice.content(title: title,
                                     text: Notice.text(body, preview: notifyPreview),
                                     peer: peer)
        guard let center = Notice.center else { return }
        center.add(UNNotificationRequest(identifier: UUID().uuidString,
                                         content: content, trigger: nil))
    }

    /// Opens the chat a tapped notice is about.
    ///
    /// The app comes to the front first (the web's `window.focus()`), and
    /// then the chat opens (the web's `openChat`). A chat that is already
    /// open stays open: opening it again would only reload it and move the
    /// window's scroll for nothing.
    func openChatFromNotice(_ peer: String) async {
        NSApp.activate(ignoringOtherApps: true)
        guard openPeer != peer else { return }
        await openChat(peer)
    }
}
