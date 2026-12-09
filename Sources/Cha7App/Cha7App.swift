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
        // The web client is dark only (`app.css:2 color-scheme: dark`), and
        // the app follows the web: the appearance is set BEFORE the window
        // exists, because a window that was born light keeps its light title
        // bar and its light materials.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        // The paste of the composer: the one method where every paste of
        // the system ends, listened to from the start (Pasteboard.swift).
        Pasteboard.install()
    }

    var body: some Scene {
        WindowGroup {
            // An account that was never joined: the app asks for one (an
            // invitation) or for the account of another device (a link). Until
            // then there is nothing to show but that.
            Group {
                if model.needsFingerprint {
                    FingerprintView()
                } else if model.needsWelcome {
                    WelcomeView()
                } else {
                    RootView()
                }
            }
                // The window is not narrower than this: the chat list needs
                // its 240 px and the open chat needs room for the composer,
                // and a squeezed field writes its words one letter under
                // another. The web has the same rule from the other side: below
                // 880 px it shows one pane at a time, which a window on a
                // desktop does not need.
                .frame(minWidth: 720, minHeight: 480)
                // The text size changes every font in the app, and a font is
                // read when a view is drawn: the whole window is drawn again
                // when the size changes, so every size is the new one.
                .id(model.textSize)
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
                // The screen that makes a group: opened from the toolbar and
                // from the menu, and a sheet of the window like the settings
                // one.
                .cha7NewGroup()
                // The safety number's screen: opened from the chat's menu, and
                // a sheet of the window like the settings one.
                .cha7Safety()
                .environmentObject(model)
                // Dark, always: the web has no light appearance to fall back to.
                .preferredColorScheme(.dark)
                .task {
                    await model.start()
                    // The connection log: it is written from here on, so the
                    // devices screen can show it (the web's `diag.ts`).
                    await model.startConnectionLog()
                    // The switcher’s cover: this device’s own choice.
                    SwitcherState.shared.load()
                }
                .sheet(isPresented: $addingContact) {
                    AddContactView()
                        .environmentObject(model)
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Contact…") { addingContact = true }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Group…") { AppModel.newGroupState.shown = true }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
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
    /// The share that is waiting for a chat to be picked (the web's
    /// `ShareTo`).
    @ObservedObject private var share = AppModel.shareState

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // The call folded to a bar sits above the app (the web's
                // `--callbar`).
                CallBar()
                ZStack {
                    split
                        .environment(\.cha7WindowWidth, geo.size.width)
                    // What another app shared into cha7 waits here for a chat
                    // to be picked (the web's `ShareTo`).
                    if let shared = share.shared {
                        ShareInView(shared: shared, onPick: { peer in
                            share.shared = nil
                            Task { await model.shareTo(peer, shared: shared) }
                        }, onCancel: {
                            share.shared = nil
                        })
                    }
                    // The cover of the app switcher: while cha7 is in the
                    // background, the system keeps no picture of its chats.
                    if SwitcherState.shared.covered {
                        AppCover()
                            .transition(.opacity)
                    }
                    // The call on screen: it lives at the top of the app, not
                    // in a chat (a call rings, and goes on, whatever is open).
                    if let call = model.calls.call, !model.calls.small {
                        CallScreen()
                            .transition(.opacity)
                    }
                    // And the call of a group, which is its own screen.
                    if model.groupCalls.call != nil {
                        GroupCallView(calls: model.groupCalls,
                                      titleOf: { gid in
                                          model.chats.first { $0.pub == gid }?.displayName ?? ""
                                      },
                                      nameOf: { pub in model.contactName(pub) })
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    /// The window's own two panes.
    private var split: some View {
        NavigationSplitView {
            ChatListView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            AppModel.newGroupState.shown = true
                        } label: {
                            Label {
                                Text("New Group")
                            } icon: {
                                FaIcon("group", size: 13.6)
                            }
                        }
                        .help("Make a group with two contacts or more")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            addingContact = true
                        } label: {
                            Label {
                                Text("Add Contact")
                            } icon: {
                                FaIcon("add-user", size: 13.6)
                            }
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
            FaIcon("chats", size: 34)
                .foregroundStyle(Cha7Palette.muted.opacity(0.6))
            Text("Pick a chat")
                .font(Cha7Type.heading)
                .tracking(-0.16)
                .foregroundStyle(Cha7Palette.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Cha7Palette.bg)
    }
}

