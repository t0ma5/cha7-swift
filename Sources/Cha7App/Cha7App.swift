// The window: the chat list on the left, the open chat on the right.
//
// `NavigationSplitView` is what a Mac app uses for this, and it gives the
// column widths, the collapse, and the toolbar for free — none of which the
// web client has.

import SwiftUI

@main
struct Cha7App: App {
    @StateObject private var model = AppModel()
    /// Whether the sheet that adds a contact is open.
    @State private var addingContact = false

    init() {
        // The web client's font, before the first window is drawn: everything
        // the app shows asks `Cha7Type` for its size, and that asks whether
        // the font is there.
        Cha7Font.register()
        // The appearance the picture is asked for (`--appearance=light`), set
        // BEFORE the window exists: a window that was born dark keeps its
        // title bar dark.
        if let want = CommandLine.arguments.first(where: { $0.hasPrefix("--appearance=") }) {
            let name = String(want.dropFirst("--appearance=".count))
            NSApplication.shared.appearance = NSAppearance(named: name == "light" ? .aqua : .darkAqua)
        }
    }

    var body: some Scene {
        WindowGroup {
            // An account that was never joined: the app asks for one (an
            // invitation) or for the account of another device (a link). Until
            // then there is nothing to show but that.
            Group {
                if model.needsWelcome {
                    WelcomeView()
                } else {
                    RootView()
                }
            }
                // The two things the browser knew by itself: which chat is on
                // screen and whether the app is in front (the lifecycle), and
                // where the account's own screen is (⌘,).
                //
                // BEFORE the environment object, and that order is not a whim:
                // these two modifiers ask for the model themselves, and an
                // `environmentObject` only flows INWARD — a modifier wrapped
                // around the injection cannot see what it injects, and the app
                // dies with "No ObservableObject of type AppModel found".
                .cha7Lifecycle()
                .cha7Settings()
                .environmentObject(model)
                .task { await model.start() }
                .sheet(isPresented: $addingContact) {
                    AddContactView()
                        .environmentObject(model)
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Contact…") { addingContact = true }
                    .keyboardShortcut("n", modifiers: .command)
            }
            // The web's `Ctrl/Cmd+F`: the search in the open chat.
            CommandGroup(after: .textEditing) {
                Button("Find in Chat") {
                    Task { @MainActor in model.openSearch() }
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.openPeer == nil)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var addingContact = false

    var body: some View {
        NavigationSplitView {
            ChatListView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            addingContact = true
                        } label: {
                            Label("Add Contact", systemImage: "person.badge.plus")
                        }
                        .help("Add a contact from their contact link")
                    }
                }
                .sheet(isPresented: $addingContact) {
                    AddContactView()
                        .environmentObject(model)
                }
        } detail: {
            if let peer = model.openPeer {
                ChatView(peer: peer)
                    .id(peer)
            } else {
                EmptyChat()
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) {
                StatusLine()
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsToolbarButton()
            }
        }
    }
}

/// Nothing is open: the window says so instead of showing an empty space.
struct EmptyChat: View {
    var body: some View {
        VStack(spacing: Cha7Metrics.gap) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34))
                .foregroundStyle(Cha7Palette.muted.opacity(0.6))
            Text("Pick a chat")
                .font(Cha7Type.heading)
                .foregroundStyle(Cha7Palette.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Cha7Palette.bg)
    }
}

/// The connection, in one line, where macOS puts such things.
struct StatusLine: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.online ? Cha7Palette.accent : Cha7Palette.muted)
                .frame(width: 7, height: 7)
            Text(model.statusText)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
        .help(model.origin)
    }
}
