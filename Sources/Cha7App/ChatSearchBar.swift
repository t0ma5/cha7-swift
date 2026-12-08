// The search over the open chat (the web's `Ctrl/Cmd+F`).
//
// The web client puts a bar over the log: a field, a counter that says which
// hit you are on, and two buttons that walk through the hits. Same here, with
// the web's names: `Search this chat`, `Clear search`, `Previous match`,
// `Next match`, `Close search`, and the counter `{n}/{total}` (or `None` when
// the words are not in the chat). The web has no magnifier in this bar: the
// field, the clear button and the counter are all there is.

import SwiftUI

struct ChatSearchBar: View {
    @EnvironmentObject private var model: AppModel
    /// The field takes the keyboard when the bar appears, so the words can be
    /// typed right away.
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Search this chat", text: Binding(
                get: { model.chatSearchText },
                set: { model.searchFor($0) }))
                .textFieldStyle(.plain)
                .font(Cha7Type.body)
                .focused($focused)

            // Our own clear button, next to the field (the web's `sclear`):
            // the text never runs under it.
            if !model.chatSearchText.isEmpty {
                Button { model.searchFor("") } label: {
                    FaIcon("close", size: 13.6)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }

            if let counter = model.searchCounter {
                Text(counter)
                    .font(Cha7Type.digits(13.6))
                    .foregroundStyle(Cha7Palette.muted)
                    .monospacedDigit()
            }

            Button { model.searchPrevious() } label: {
                FaIcon("up", size: 16)
            }
            .help("Previous match")
            .disabled(model.chatSearchHits.isEmpty)

            Button { model.searchNext() } label: {
                FaIcon("down", size: 16)
            }
            .help("Next match")
            .disabled(model.chatSearchHits.isEmpty)

            Button { model.closeSearch() } label: {
                FaIcon("close", size: 16)
            }
            .help("Close search")
        }
        .padding(.horizontal, Cha7Metrics.inset)
        .padding(.vertical, 6)
        .background(Cha7Palette.panel)
        .overlay(alignment: .bottom) {
            // The whole bar shows that it has the focus (the web's
            // focus-within).
            Rectangle().fill(focused ? Cha7Palette.accent : Cha7Palette.border).frame(height: 1)
        }
        .onAppear { focused = true }
        // Esc closes the search (the web's rule: one layer at a time).
        .onExitCommand { model.closeSearch() }
    }
}
