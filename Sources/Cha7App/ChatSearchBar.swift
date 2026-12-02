// The search over the open chat (the web's `Ctrl/Cmd+F`).
//
// The web client puts a bar over the log: a field, a counter that says which
// hit you are on, and two buttons that walk through the hits. Same here, with
// the web's names: `Search this chat`, `Previous match`, `Next match`,
// `Close search`, and the counter `{n} / {total}` (or `None` when the words
// are not in the chat).

import SwiftUI

struct ChatSearchBar: View {
    @EnvironmentObject private var model: AppModel
    /// The field takes the keyboard when the bar appears, so the words can be
    /// typed right away.
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(Cha7Type.small)
                .foregroundStyle(Cha7Palette.muted)

            TextField("Search this chat", text: Binding(
                get: { model.chatSearchText },
                set: { model.searchFor($0) }))
                .textFieldStyle(.plain)
                .font(Cha7Type.body)
                .focused($focused)

            if let counter = model.searchCounter {
                Text(counter)
                    .font(Cha7Type.digits(13.6))
                    .foregroundStyle(Cha7Palette.muted)
                    .monospacedDigit()
            }

            Button { model.searchPrevious() } label: {
                Image(systemName: "chevron.up")
            }
            .help("Previous match")
            .disabled(model.chatSearchHits.isEmpty)

            Button { model.searchNext() } label: {
                Image(systemName: "chevron.down")
            }
            .help("Next match")
            .disabled(model.chatSearchHits.isEmpty)

            Button { model.closeSearch() } label: {
                Image(systemName: "xmark")
            }
            .help("Close search")
        }
        .padding(.horizontal, Cha7Metrics.inset)
        .padding(.vertical, 6)
        .background(Cha7Palette.panel)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Cha7Palette.border).frame(height: 1)
        }
        .onAppear { focused = true }
        // Esc closes the search (the web's rule: one layer at a time).
        .onExitCommand { model.closeSearch() }
    }
}
