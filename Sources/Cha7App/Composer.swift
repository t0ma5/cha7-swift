// The composer: the box you write in, and what happens when you press Return.
//
// The web client's composer is a textarea that grows to a few lines, a send
// button that is dead until there is something to send, and three keys: Return
// sends, Shift+Return makes a line, Arrow Up in an empty box picks up my last
// message to rewrite it (`ChatView.svelte`'s `onKey`). It empties the box the
// moment it submits, before the server has answered, so the next message can be
// typed while this one is on its way — and a message that did not go is not the
// box's problem any more: it is a row in the chat, waiting, which is the
// outbox's business (`AppModel+Outbox.swift`).
//
// Attachments are NOT here: photos, audio and files are the media stage, and so
// are the web client's attach and mic buttons. That is why this row has no + on
// it, and why `placeholder` is an argument — a caption box says `Add a caption`
// — while the two states the box knows about itself say their own words:
// `Unblock to send messages` and `Edit message`. The reply and edit banners go
// above the field, which is where they would be added.

import AppKit
import SwiftUI
import Cha7Core

/// The field to write in, and the button that sends what is in it.
struct ComposerView: View {
    @EnvironmentObject private var model: AppModel

    /// The chat this box writes to: the open chat, because it is the open chat
    /// that `AppModel.send` writes to and that `queuedMessages` reads.
    let peer: String
    /// Whose draft this is. nil: the composer's own, which is the usual case; a
    /// chat that keeps a draft per peer, or one that is editing a message, hands
    /// a binding over and the box is theirs.
    private let held: Binding<String>?
    /// The placeholder, when the caller knows better than "Message" (a caption,
    /// an edit). A blocked chat still wins, as it does in the web client.
    private let placeholder: String?

    /// The words, while nobody else is holding them.
    @State private var ownDraft: String = ""
    /// The box has the cursor. Opening a chat puts it there, the way the web
    /// client focuses the textarea — and it is what makes Return ours.
    @FocusState private var focused: Bool
    /// The caption box has the cursor. It is a box of its own, and it is
    /// pasted as the `input` of the web: one line, no Markdown that does
    /// not fit in it.
    @FocusState private var captionFocused: Bool
    /// Who owns the paste of this composer: a composer that goes away does
    /// not take the paste of the one that came in its place.
    @State private var pasteOwner = UUID()
    /// The key watcher, and its reason for existing: see `handle(_:)`.
    @State private var returnWatcher: Any?

    /// The file that was picked and has not gone yet. The web client calls it
    /// `pending`, and it REPLACES the field: what is on screen then is a
    /// preview of the file, its facts, and a caption box.
    ///
    /// It lives in the model (a shared object), not in the view: a window that
    /// is rebuilt keeps the file it was about to send.
    @ObservedObject private var attachment = PendingAttachment.shared
    /// Whether the view-once hint is on screen. It is shown once, the first
    /// time the toggle is switched on.
    @State private var showHint = false
    /// The sheet that asks which contact to share as a card.
    @State private var sharingContact = false
    /// The photo open in the editor (the web's `photoInEdit`).
    @State private var photoInEdit: PhotoEditItem?
    /// The recording that runs, and the drafts of the chats (the web's
    /// `voiceRec` and `voiceDraft`).
    @ObservedObject private var voice = VoiceSession.shared
    /// The width of the window: the composer's own margin reads it.
    @Environment(\.cha7WindowWidth) private var windowWidth
    /// The "@" being typed, and the members it offers (the web's
    /// `mentionQuery` and `mentionMatches`).
    @State private var mentionQuery: MentionQuery?
    @State private var mentionCandidates: [MentionCandidate] = []

    init(peer: String, text: Binding<String>? = nil, placeholder: String? = nil) {
        self.peer = peer
        self.held = text
        self.placeholder = placeholder
    }

    /// The list of members the "@" being typed offers.
    ///
    /// Only in a group: a 1:1 chat has no members to name. The "@" has to be
    /// at the start of the words or after a space, and what was typed after it
    /// is what the list matches (the web's `mentionQuery`).
    private func updateMentions(_ text: String) {
        let members = model.members(of: peer)
        guard !members.isEmpty else {
            mentionQuery = nil
            mentionCandidates = []
            return
        }
        guard let query = GroupFlow.mentionQuery(text, caret: currentCaret()) else {
            mentionQuery = nil
            mentionCandidates = []
            return
        }
        let candidates = members.map { MentionCandidate(pub: $0.pub, name: $0.name) }
        mentionQuery = query
        mentionCandidates = GroupFlow.mentionMatches(candidates, q: query.q)
    }

    /// The caret of the field, in UTF-16 units: the offsets the mentions use
    /// are the ones of the web client, which are UTF-16 too.
    private func currentCaret() -> Int {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return 0 }
        return editor.selectedRange.location
    }

    /// The members the "@" being typed offers.
    private var mentionPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(mentionCandidates, id: \.pub) { member in
                Button {
                    pickMention(member)
                } label: {
                    Text(member.name)
                        .font(Cha7Type.small)
                        .foregroundStyle(model.memberColour(member.pub))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .fill(Cha7Palette.panel2))
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.border, lineWidth: 1))
    }

    /// The chosen member goes into the words as "@Name ", and the caret waits
    /// after it (the web's `insertMention`).
    private func pickMention(_ member: MentionCandidate) {
        guard let query = mentionQuery else { return }
        let text = draft.wrappedValue
        let insertion = GroupFlow.insertMention(text, start: query.start, caret: currentCaret(),
                                                name: member.name)
        draft.wrappedValue = insertion.text
        mentionQuery = nil
        mentionCandidates = []
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            editor.selectedRange = NSRange(location: insertion.caret, length: 0)
        }
    }

    /// The draft, whoever's it is.
    ///
    /// The words belong to the chat, not to this box: the model keeps one
    /// draft per chat (the web's `draft:<pub>` rows), so switching chats
    /// and coming back keeps what was being written.
    private var draft: Binding<String> {
        held ?? Binding(get: { ownDraft },
                       set: { newValue in
                           ownDraft = newValue
                           // While a message is being rewritten the words
                           // belong to that message, not to the chat's draft.
                           guard model.draft.editing == nil else { return }
                           model.setDraft(newValue, for: peer)
                           // An "@" being typed offers the members of the group.
                           updateMentions(newValue)
                       })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            statusNote
            onceHint
            if voice.live, voice.peer == peer {
                recordingPanel
            } else if let draft = voice.draft(for: peer) {
                voiceDraftPanel(draft)
            } else if !attachment.album.isEmpty {
                albumPanel
            } else if attachment.media != nil {
                pendingPanel
            } else {
                // The members the "@" being typed offers (the web's `.mpick`).
                if !mentionCandidates.isEmpty {
                    mentionPicker
                }
                composerRow
            }
        }
        .padding(.horizontal, windowWidth >= 880 ? 24 : Cha7Metrics.inset)
        .padding(.vertical, Cha7Metrics.gap)
        .onAppear {
            focused = true
            registerPaste()
            watchReturn()
            // The rows that were already waiting when this run started.
            Task { await model.resumeOutbox() }
        }
        // The draft of this chat (the web reads its row when the chat opens),
        // so switching chats and coming back keeps the words.
        .task {
            await model.loadDraft(for: peer)
            ownDraft = model.draft(for: peer)
        }
        .onDisappear {
            stopWatchingReturn()
            // The paste of this box goes with it: the next composer takes
            // the paste when it says which of its boxes has the focus.
            Pasteboard.release(pasteOwner)
        }
        // The paste follows the focus: the message box and the caption are
        // pasted differently (the web's `onPaste` and `pasteClean`).
        .onChange(of: focused) { _, _ in registerPaste() }
        .onChange(of: captionFocused) { _, _ in registerPaste() }
        // The photo being edited before it goes (the web's editor).
        .sheet(item: $photoInEdit) { item in
            PhotoEditorView(source: item.data,
                           onDone: { data, steps in
                               photoInEdit = nil
                               applyEdit(data, steps: steps, of: item)
                           },
                           onCancel: { photoInEdit = nil })
        }
        // The contact to share as a card (the web's "Contact" item).
        .sheet(isPresented: $sharingContact) {
            ShareContactSheet(peer: peer)
                .environmentObject(model)
        }
        // Picking Edit puts that message's own words in the box, the way the web
        // client fills its textarea; picking Reply leaves the box as it is.
        .onChange(of: model.draft.editing?.id) { _, id in
            guard let id, let message = model.messages.first(where: { $0.id == id }) else { return }
            draft.wrappedValue = message.text
            focused = true
            // The caret lands at the end of the words (the web's rule).
            moveCaretToEnd()
        }
        // A reply (from the menu, or from the double click on the bubble) takes
        // the keyboard: the web client puts the caret in the box, and a reply
        // that does not take the caret feels like nothing happened.
        .onChange(of: model.draft.reply?.id) { _, _ in
            focused = true
        }
        // The same for the line: the web client flushes its queue the moment the
        // connection comes back (`onOpen` → `flushOutbox`), so a message that
        // waited while the app was offline does not wait for the next ladder
        // step, let alone for a tap.
        .onChange(of: model.online) { _, up in
            guard up else { return }
            Task { await model.resendAllFailed() }
        }
        // The caption is the web's 1000 characters, and no more.
        .onChange(of: attachment.caption) { _, text in
            if text.count > 1000 { attachment.caption = String(text.prefix(1000)) }
        }
    }

    // ---------- the parts ----------

    /// The row of the composer: the buttons of the web on the left, and the
    /// capsule on the right.
    ///
    /// A Mac's composer is a translucent capsule stuck at the bottom of the
    /// window: the material of the system with the veil over it (the
    /// `Cha7Glass` of the theme), the field written on it and the send button
    /// inside it. The hairline of the capsule is the system's, and it turns
    /// green while the field has the cursor — the web's focus ring
    /// (app.css:124), on the surface that now carries it.
    private var composerRow: some View {
        HStack(alignment: .bottom, spacing: 6) {
            // While a message is being rewritten the attach and the
            // view-once buttons go away: only the field and the check
            // are left (the web's rule).
            if !words.editing {
                attachButton
                micButton
                if canOnce {
                    onceButton
                }
                // My notes: where other chats have "View once", the
                // "Todo list" switch: on send, every line typed becomes
                // a task (the web's `todoOn`).
                if canTodo {
                    todoButton
                }
            }
            field
            sendButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // The capsule: the material of macOS with the veil over it (the
        // theme's own glass), separated from what is behind it by a shadow
        // and a 0.5 px hairline, not by a border of its own.
        .background {
            Cha7Glass(material: .regularMaterial)
                .clipShape(Capsule())
        }
        .overlay {
            // The web's focus ring (app.css:124): a clear 1 px green ring
            // around the field, now around the capsule that carries it.
            Capsule().strokeBorder(focused ? Cha7Palette.accent : Cha7Palette.border,
                                   lineWidth: focused ? 1 : 0.5)
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    /// The growing field. `axis: .vertical` plus `lineLimit(1...6)` is the
    /// textarea that grows to a few lines and then scrolls, which is what the
    /// web client's `rows="1"` textarea does.
    ///
    /// It has no surface of its own any more: it is written on the capsule,
    /// and the capsule is what the eye reads as the field.
    private var field: some View {
        TextField(words.placeholder, text: draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            .disabled(frozen)
            .focused($focused)
            .onSubmit(sendNow)
            .tint(Cha7Palette.accent)
            .font(Cha7Type.body)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            // The field never gets so narrow that the words go one under the
            // other: a field of a line is a line, not a column of letters.
            .frame(minWidth: 120, minHeight: Cha7Metrics.fieldHeight - 12)
            .accessibilityLabel("Message")   // the web's aria-label, whatever the placeholder says
    }

    /// The attach button: the web's `+`, which opens the file picker. It is
    /// dead in a blocked chat (nothing can be sent there) and says `…` while
    /// the file is being read, which is the web's own way of saying so.
    ///
    /// It is a menu, like the web's: a file, a place, a contact.
    private var attachButton: some View {
        Menu {
            // The web's own words for these two (ChatView.svelte:3934 and
            // :3939): "File" and "Location".
            Button("File") { pickFile() }
            Button("Location") { model.sendLocation() }
            Button("Contact") { sharingContact = true }
        } label: {
            if attachment.preparing {
                Text("…")
                    .font(Cha7Type.smallMedium)
                    .foregroundStyle(Cha7Palette.muted)
            } else {
                FaIcon("attach", size: 16.8)
                    .foregroundStyle(Cha7Palette.text)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(frozen || attachment.preparing)
        .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        .contentShape(Circle())
        .accessibilityLabel("Attach photo, audio or file")
        .help("Attach photo, audio or file")
    }

    /// The microphone: the button that records a voice note.
    ///
    /// It is the web's own mic button (`ChatView.svelte`'s `micbtn`): the
    /// same glyph, and the same rule — while a note is being recorded the
    /// box is replaced by the recorder.
    private var micButton: some View {
        Button {
            Task { await voice.start(peer: peer) }
        } label: {
            FaIcon("mic", size: 16.8)
                .foregroundStyle(Cha7Palette.text)
        }
        .buttonStyle(.plain)
        .disabled(frozen)
        .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        .contentShape(Circle())
        .accessibilityLabel("Record a voice note")
        .help("Record a voice note")
    }

    /// The recorder: the time, the stop button, and the way out.
    ///
    /// The web shows the time and a stop button while it records.
    private var recordingPanel: some View {
        HStack(spacing: Cha7Metrics.gap) {
            Circle()
                .fill(Cha7Palette.danger)
                .frame(width: 10, height: 10)
            Text(VoiceTimes.text(voice.seconds))
                .font(Cha7Type.digits(13.6, .medium))
                .foregroundStyle(Cha7Palette.text)
                .monospacedDigit()
            Spacer(minLength: 8)
            Button {
                voice.finish(peer: peer)
            } label: {
                FaIcon("stop", size: 15)
                    .foregroundStyle(Cha7Palette.accentInk)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Cha7Palette.accent))
            }
            .buttonStyle(.plain)
            .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            .contentShape(Circle())
            .accessibilityLabel("Stop recording")
            .help("Stop recording")
            Button {
                voice.cancel()
            } label: {
                FaIcon("close", size: 18)
                    .foregroundStyle(Cha7Palette.muted)
            }
            .buttonStyle(.plain)
            .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
            .contentShape(Circle())
            .accessibilityLabel("Cancel recording")
            .help("Cancel")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Capsule().fill(Cha7Palette.panel2))
        .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
    }

    /// The note that was recorded and not sent: it waits in the player of
    /// this chat, with Send and Delete (the web's `voicedraft` panel).
    private func voiceDraftPanel(_ draft: VoiceRecording) -> some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            HStack(spacing: Cha7Metrics.gap) {
                VoicePlayerView(bytes: draft.bytes, dur: draft.dur, wave: draft.wave)
                Spacer(minLength: 8)
            }
            HStack(spacing: Cha7Metrics.gap) {
                Spacer(minLength: 0)
                Button {
                    voice.discardDraft(for: peer)
                } label: {
                    Text("Delete")
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete the voice note")
                Button {
                    voice.discardDraft(for: peer)
                    Task { await model.sendVoiceNote(draft, peer: peer) }
                } label: {
                    Text("Send")
                        .font(Cha7Type.smallMedium)
                        .foregroundStyle(Cha7Palette.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send the voice note")
            }
        }
        .padding(Cha7Metrics.gap)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
    }
    /// The photo waiting in the editor.
    ///
    /// The picture as it was picked, and the steps done so far: a second
    /// visit goes on from there (the web's `photoInEdit`).
    struct PhotoEditItem: Identifiable {
        let id: String = UUID().uuidString
        /// The picture as it is now.
        var data: Data
        /// The steps done so far.
        var steps: [EditStep]
        /// Which photo of the album it is (nil: the single one).
        var index: Int?
    }

    /// Opens the editor with the photo that is waiting.
    private func editPending() {
        guard let pending = attachment.media, pending.kind == .image else { return }
        photoInEdit = PhotoEditItem(data: pending.bytes, steps: [], index: nil)
    }

    /// The edited photo goes back where it was.
    private func applyEdit(_ data: Data, steps: [EditStep], of item: PhotoEditItem) {
        // The edited picture is prepared again, exactly as a picked one:
        // it is shrunk, its preview is made, and it is what goes out.
        Task {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cha7-edit-\(UUID().uuidString).jpg")
            do {
                try data.write(to: url)
                let prepared = try await model.prepareMedia(from: url)
                try? FileManager.default.removeItem(at: url)
                if let index = item.index {
                    if index < attachment.album.count {
                        attachment.album[index] = prepared
                    }
                } else {
                    attachment.media = prepared
                }
            } catch {
                model.errorText = (error as? MediaSendError)?.message
                    ?? "That photo cannot be sent."
            }
        }
    }
    /// The view-once toggle: the eye.
    ///
    /// It applies to the NEXT message only, and then switches itself off (the
    /// web's `onceOn`). The first time it is switched on, the hint is shown:
    /// what the app promises, and what it cannot promise.
    private var onceButton: some View {
        Button {
            model.draft.onceArmed.toggle()
            if model.draft.onceArmed {
                Task { if await model.showOnceHint() { showHint = true } }
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                FaIcon("eye", size: 18)
                    .foregroundStyle(model.draft.onceArmed ? Cha7Palette.accentInk : Cha7Palette.muted)
                    .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                    .background(Circle().fill(model.draft.onceArmed ? Cha7Palette.accent : .clear))
                if model.draft.onceArmed {
                    // The web's `.oncebtn .one`: the mark that says "once".
                    Text("1")
                        .font(Cha7Type.digits(9.92).bold())
                        .foregroundStyle(Cha7Palette.accent)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Cha7Palette.accentInk))
                        .offset(x: 5, y: 5)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(frozen)
        .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        .contentShape(Circle())
        .help(model.draft.onceArmed
              ? "View once: the next message is shown one time, then deleted"
              : "View once is on for the next message")
    }

    /// The hint, while it is on screen.
    @ViewBuilder
    private var onceHint: some View {
        if showHint {
            Text(Once.hint)
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        }
    }

    /// The pending attachment: what is going to be sent, and the caption that
    /// goes with it (the web's `preview` panel).
    ///
    /// The facts line is the web's `previewInfo`: `Photo · 1024 × 768 · 1.2 MB`,
    /// `Audio · 0:12 · 12 KB`, `File · 1.2 MB`.
    private var pendingPanel: some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            HStack(alignment: .center, spacing: Cha7Metrics.gap) {
                pendingPreview
                VStack(alignment: .leading, spacing: 1) {
                    Text(pendingName)
                        .font(Cha7Type.bodyMedium)
                    Text(pendingInfo)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                Spacer(minLength: 8)
            }
            .accessibilityLabel(pendingTitle)
            HStack(spacing: Cha7Metrics.gap) {
                captionField()
                if attachment.media?.kind == .image {
                    Button { editPending() } label: {
                        Label {
                            Text("Edit")
                        } icon: {
                            FaIcon("crop", size: 13.6)
                        }
                            .font(Cha7Type.smallMedium)
                            .foregroundStyle(Cha7Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Edit the photo")
                }
                Button(action: cancelPending) {
                    FaIcon("close", size: 18)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                .contentShape(Circle())
                .help("Cancel")
                Button(action: sendPending) {
                    FaIcon("send", size: 18)
                        .foregroundStyle(Cha7Palette.accentInk)
                }
                .buttonStyle(.plain)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                .background(Circle().fill(Cha7Palette.accent))
                .contentShape(Circle())
                .help("Send")
            }
        }
        .padding(Cha7Metrics.gap)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        .onAppear { focused = true }
    }

    /// The file the person picked, prepared and waiting.
    ///
    /// The panel is a sheet of the window that asked for it, the way every Mac
    /// file panel is; the reading of the file happens off the main thread, so
    /// the window keeps moving while a big picture is prepared. A multi-pick
    /// only lets photos through: audio and files are left behind, at most
    /// `maxAlbum` photos wait, and the pick is one album — or the single-file
    /// path, when only one photo went through.
    private func pickFile() {
        guard !frozen else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            attach(urls: panel.urls)
        }
    }

    /// The files go to the box: the ones picked, or the ones pasted.
    ///
    /// One file is the single-file path; several are an album, and only the
    /// photos of them (the web's `takeFiles`).
    private func attach(urls: [URL]) {
        guard !frozen else { return }
        attachment.preparing = true
        Task {
            defer { attachment.preparing = false }
            // One file: the single-file path, unchanged.
            if urls.count == 1, let url = urls.first {
                do {
                    let prepared = try await model.prepareMedia(from: url)
                    attachment.album = []
                    attachment.media = prepared
                    attachment.caption = ""
                    captionFocused = true
                } catch {
                    model.errorText = (error as? MediaSendError)?.message
                        ?? "That file cannot be sent."
                }
                return
            }
            // Several: only photos pass through.
            var photos: [AppModel.PreparedMedia] = []
            for url in urls {
                guard let prepared = try? await model.prepareMedia(from: url),
                      prepared.kind == .image else { continue }
                photos.append(prepared)
            }
            if photos.count > Cha7Protocol.maxAlbum {
                model.errorText = "Only the first \(Cha7Protocol.maxAlbum) photos were taken."
                photos.removeLast(photos.count - Cha7Protocol.maxAlbum)
            }
            if photos.count >= 2 {
                attachment.media = nil
                attachment.album = photos
                attachment.caption = ""
                captionFocused = true
            } else if photos.count == 1 {
                attachment.album = []
                attachment.media = photos[0]
                attachment.caption = ""
                captionFocused = true
            } else {
                model.errorText = "Can't use those files."
            }
        }
    }

    /// A picture pasted from the clipboard goes where a picked picture goes.
    ///
    /// The bytes are written to a file first, because that is what the
    /// preparation reads: the picture of the clipboard has no name, and the
    /// photos of the protocol travel without one.
    private func attachImage(_ data: Data, _ ext: String) {
        Task {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cha7-paste-\(UUID().uuidString).\(ext)")
            do {
                try data.write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                let prepared = try await model.prepareMedia(from: url)
                attachment.album = []
                attachment.media = prepared
                attachment.caption = ""
                captionFocused = true
            } catch {
                model.errorText = (error as? MediaSendError)?.message
                    ?? "That picture cannot be sent."
            }
        }
    }

    /// The paste of this box: the web's `onPaste`, in the composer.
    ///
    /// The composer says which of its boxes has the focus, and the paste
    /// follows the web's rules: the message box takes the Markdown of a
    /// copied page and the files of the clipboard; the caption takes only
    /// what fits in one line.
    private func registerPaste() {
        if captionFocused {
            Pasteboard.take(.caption, owner: pasteOwner, files: attachFiles, image: attachImage)
        } else if focused {
            Pasteboard.take(.message, owner: pasteOwner, files: attachFiles, image: attachImage)
        } else {
            Pasteboard.release(pasteOwner)
        }
    }

    /// The files of a paste go where the picked files go.
    private func attachFiles(_ urls: [URL]) {
        attach(urls: urls)
    }

    /// The pick goes, with its caption.
    private func sendPending() {
        if !attachment.album.isEmpty {
            let photos = attachment.album
            let text = attachment.caption
            attachment.clear()
            Task { await model.sendAlbum(photos, caption: text) }
            return
        }
        guard let pending = attachment.media else { return }
        let text = attachment.caption
        attachment.clear()
        Task { await model.sendMedia(pending, caption: text) }
    }

    /// The file does not go: the panel goes away and the box is the box again.
    private func cancelPending() {
        attachment.clear()
    }

    /// The pending album: the photos picked together, one one's worth of what
    /// is going to be sent, with the caption that goes on the first, and the
    /// size the whole thing adds up to (the web's `albumInfo`).
    private var albumPanel: some View {
        VStack(alignment: .leading, spacing: Cha7Metrics.gap) {
            HStack(alignment: .center, spacing: Cha7Metrics.gap) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Cha7Metrics.gap) {
                        ForEach(attachment.album, id: \.blob.id) { photo in
                            if let image = NSImage(data: photo.bytes) {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
                .frame(height: 64)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(attachment.album.count) photos")
                        .font(Cha7Type.bodyMedium)
                    Text(albumInfo)
                        .font(Cha7Type.note)
                        .foregroundStyle(Cha7Palette.muted)
                }
                Spacer(minLength: 8)
            }
            .accessibilityLabel("Photos to send")
            HStack(spacing: Cha7Metrics.gap) {
                captionField()
                Button(action: cancelPending) {
                    FaIcon("close", size: 18)
                        .foregroundStyle(Cha7Palette.muted)
                }
                .buttonStyle(.plain)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                .contentShape(Circle())
                .help("Cancel")
                Button(action: sendPending) {
                    FaIcon("send", size: 18)
                        .foregroundStyle(Cha7Palette.accentInk)
                }
                .buttonStyle(.plain)
                .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                .background(Circle().fill(Cha7Palette.accent))
                .contentShape(Circle())
                .help("Send")
            }
        }
        .padding(Cha7Metrics.gap)
        .background(Cha7Palette.panel)
        .overlay(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous)
            .strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.radius, style: .continuous))
        .onAppear { focused = true }
    }

    /// The caption box, shared by the pending and album panels: the same
    /// field as the composer's, in the same size.
    private func captionField() -> some View {
        HStack(spacing: 4) {
            TextField("Add a caption", text: $attachment.caption)
                .textFieldStyle(.plain)
                .onSubmit(sendPending)
                .focused($captionFocused)
                .tint(Cha7Palette.accent)
                .font(Cha7Type.body)
                .foregroundStyle(Cha7Palette.text)
                .padding(.vertical, 8)
        }
        .padding(.leading, 14)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(Capsule().fill(Cha7Palette.bg))
        .overlay(Capsule().strokeBorder(Cha7Palette.border, lineWidth: 1))
        .clipShape(Capsule())
        .accessibilityLabel("Caption")
    }

    /// "4 photos · 1.3 MB" — the total size of the album, the way the web's
    /// `albumInfo` writes it.
    private var albumInfo: String {
        let bytes = attachment.album.reduce(0) { $0 + $1.bytes.count }
        let size = bytes >= 1024 * 1024
            ? String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
            : "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB"
        return size
    }

    /// The picture of the pending file: the photo itself when it is a photo
    /// (the web draws it), an icon and the name when it is not.
    @ViewBuilder
    private var pendingPreview: some View {
        if let pending = attachment.media, pending.kind == .image,
           let image = NSImage(data: pending.bytes) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: Cha7Metrics.tagRadius))
        } else {
            FaIcon(pendingIcon, size: 24)
                .foregroundStyle(Cha7Palette.muted)
                .frame(width: 64, height: 64)
        }
    }

    /// The name of the pending file: what the web's preview panel says it
    /// is - "Photo to send", "Audio to send", "File to send" - and the
    /// words are on the screen, not only in the accessibility label.
    private var pendingName: String { pendingTitle }

    /// What the pending panel says it is: the web's three names.
    private var pendingTitle: String {
        switch attachment.media?.kind {
        case .image: return "Photo to send"
        case .audio: return "Audio to send"
        case .video: return "Video to send"
        case .file: return "File to send"
        case nil: return ""
        }
    }

    /// The icon of the pending file, as the web's `Icon` would draw it.
    private var pendingIcon: String {
        switch attachment.media?.kind {
        case .image: return "image"
        case .audio: return "music"
        case .video: return "video"
        case .file: return "file"
        case nil: return "file"
        }
    }

    /// The facts of the pending file, in the web's own line.
    private var pendingInfo: String {
        guard let pending = attachment.media else { return "" }
        let bytes = pending.bytes.count
        let size = bytes >= 1024 * 1024
            ? String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
            : "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB"
        switch pending.kind {
        case .image:
            let pixels = (pending.w != nil && pending.h != nil)
                ? "\(Int(pending.w ?? 0)) × \(Int(pending.h ?? 0))" : ""
            return ["Photo", pixels, size].filter { !$0.isEmpty }.joined(separator: " · ")
        case .audio:
            let length = pending.dur.map { ComposerView.fmtDur($0) } ?? ""
            return ["Audio", length, size].filter { !$0.isEmpty }.joined(separator: " · ")
        case .video:
            let pixels = (pending.w != nil && pending.h != nil)
                ? "\(Int(pending.w ?? 0)) × \(Int(pending.h ?? 0))" : ""
            let length = pending.dur.map { ComposerView.fmtDur($0) } ?? ""
            return ["Video", pixels, length, size].filter { !$0.isEmpty }.joined(separator: " · ")
        case .file:
            // The web's line, with the file's own name in it when it has one.
            let name = attachment.media?.name ?? ""
            return name.isEmpty ? "File · \(size)" : "File · \(name) · \(size)"
        }
    }

    /// `m:ss`, the way the web writes a length (`fmtDur`).
    static func fmtDur(_ seconds: Double) -> String {
        let total = Int(seconds)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// The send button. It is enabled by the draft alone: a message on its way
    /// does not stop the next one, because the queue keeps the order (the web
    /// client's button stays live through a slow send for the same reason).
    private var sendButton: some View {
        Button(action: sendNow) {
            FaIcon(words.icon, size: 18)
                .foregroundStyle(Cha7Palette.accentInk)
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .opacity(canSend ? 1 : 0.4)
        .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        .background(Circle().fill(Cha7Palette.accent))
        .contentShape(Circle())
        .accessibilityLabel(words.send)
    }

    /// The one line the web client puts under the log when something of mine is
    /// still waiting, in its own words: `Offline · {n} waiting to send` while
    /// the line is down, and the `Not sent · retry` note when a message stopped
    /// and needs the tap. The per-bubble version of that note is `RetryButton`.
    @ViewBuilder
    private var statusNote: some View {
        let waiting = model.queuedMessages
        if waiting.isEmpty {
            EmptyView()
        } else if !model.online {
            Label {
                Text("Offline · \(waiting.count) waiting to send")
            } icon: {
                FaIcon("warn", size: 12.8)
            }
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        } else if waiting.contains(where: { $0.status == .sending }) {
            Label {
                Text("Sending…")
            } icon: {
                FaIcon("clock", size: 12.8)
            }
                .font(Cha7Type.note)
                .foregroundStyle(Cha7Palette.muted)
        } else {
            Button {
                Task { await model.resendFailed(peer: peer) }
            } label: {
                Label {
                    Text(waiting.count == 1 ? "Not sent · retry" : "\(waiting.count) not sent · retry")
                } icon: {
                    FaIcon("warn", size: 13.6)
                }
                    .font(Cha7Type.smallMedium)
                    .foregroundStyle(Cha7Palette.accent)
            }
            .buttonStyle(.plain)
        }
    }

    // ---------- sending ----------

    /// Return, and the send button.
    ///
    /// The box is emptied BEFORE the send, not after it: the web client does the
    /// same, so a slow line does not hold the box shut. What the bubble then
    /// shows is the row, not this call — `sendFromComposer` writes the row
    /// first, and the outbox marks it sent or failed afterwards.
    private func sendNow() {
        let text = draft.wrappedValue
        guard canSend else { return }
        draft.wrappedValue = ""
        // Tapping Send must not take the cursor out of the box.
        focused = true
        Task { await model.sendFromComposer(text) }
    }

    /// Enabled only when there is something to send, which is the web's
    /// `draft.trim() === ''` rule, and a blocked chat's box is not sendable at
    /// all whatever is in it.
    private var canSend: Bool {
        guard !frozen else { return false }
        return !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Nothing can be sent here: a blocked contact, an account that is gone,
    /// or a group I am out of (the web's `frozen`).
    ///
    /// The composer is not even drawn in the last two cases (the web's
    /// lines 3839-3847 put a line where it is), but the rule is here too so
    /// that nothing goes out by another way.
    private var frozen: Bool {
        words.blocked || model.chatBlock(for: peer) != nil
    }

    /// What the box and its button say, worked out in the web client's own
    /// priority (WEB-UI-SPEC `4): a blocked chat beats everything, rewriting a
    /// message beats a caption, and only then the caller's placeholder or the
    /// plain `Message`.
    private var words: Words {
        let contact = model.chats.first { $0.pub == peer } ?? model.requests.first { $0.pub == peer }
        let blocked = contact?.status == .blocked
        let editing = model.draft.editing != nil
        let said: String = if blocked { "Unblock to send messages" }
        else if editing { "Edit message" }
        else if model.draft.onceArmed { "View once message" }
        else { placeholder ?? "Message" }
        // The web's edit button is a plain check; a Mac expects the same round
        // button it already has, so the check comes in the same circle.
        return Words(placeholder: said, send: editing ? "Save edit" : "Send",
                     icon: editing ? "check" : "send",
                     blocked: blocked, editing: editing)
    }

    private struct Words {
        var placeholder: String
        var send: String
        var icon: String
        var blocked: Bool
        var editing: Bool
    }

    /// Whether the view-once toggle may be shown at all (the web's `canOnce`):
    /// the chat is not frozen and my account is not gone. The notes chat has no
    /// view once (the web's rule: a view-once message is for someone else).
    private var canOnce: Bool {
        !model.isFrozen(peer) && !AppModel.settingsState.forgotten && !model.isNotes(peer)
    }

    /// Whether the todo switch may be shown: only in the chat with myself (the
    /// web's `todoOn`, which is a switch of the notes chat alone).
    private var canTodo: Bool {
        model.isNotes(peer) && !model.isFrozen(peer) && !AppModel.settingsState.forgotten
    }

    /// The todo switch: a box with a check, and the switch's own state.
    private var todoButton: some View {
        Button {
            model.draft.todoArmed.toggle()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                FaIcon("box-done", size: 18)
                    .foregroundStyle(model.draft.todoArmed ? Cha7Palette.accentInk : Cha7Palette.muted)
                    .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
                    .background(Circle().fill(model.draft.todoArmed ? Cha7Palette.accent : .clear))
            }
        }
        .buttonStyle(.plain)
        .frame(width: Cha7Metrics.tapTarget, height: Cha7Metrics.tapTarget)
        .contentShape(Circle())
        .help(model.draft.todoArmed
              ? "Todo list: every line typed becomes a task"
              : "Todo list is on for the next message")
    }

    // ---------- the keys ----------

    /// The web client's keys, because SwiftUI answers only one of them.
    ///
    /// A plain Return is the submit that `onSubmit` already answers, and
    /// SwiftUI's own line break on macOS is Option+Return, so Shift+Return —
    /// the web's line break, and the one a Mac user learns here — needs this
    /// watcher. A local monitor sees the key before the field editor does, so
    /// returning nil is what stops the submit, and the box keeps the key.
    /// Option+Return is left to SwiftUI, because a Mac expects it.
    private func watchReturn() {
        guard returnWatcher == nil else { return }
        returnWatcher = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    private func stopWatchingReturn() {
        if let returnWatcher { NSEvent.removeMonitor(returnWatcher) }
        self.returnWatcher = nil
    }

    /// true: this box took the key, and nothing else may see it.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case Self.returnKey, Self.enterKeyPad: return handleReturn(event)
        case Self.upArrow: return handleUpArrow()
        case Self.escapeKey: return handleEscape()
        default: return false
        }
    }

    /// Escape unwinds exactly ONE layer, in the web's order (the layers this
    /// app has): search, selection, media preview, edit, reply - and the
    /// pending file, which the web's own panel cancels.
    private func handleEscape() -> Bool {
        if model.chatSearchVisible {
            model.closeSearch()
            return true
        }
        if model.selecting {
            model.endSelect()
            return true
        }
        if Cha7Layers.shared.mediaPreviewOpen {
            Cha7Layers.shared.mediaPreviewOpen = false
            return true
        }
        if model.draft.editing != nil {
            model.draft.clear()
            return true
        }
        if model.draft.reply != nil {
            model.draft.clear()
            return true
        }
        if attachment.media != nil || !attachment.album.isEmpty {
            cancelPending()
            return true
        }
        return false
    }

    /// The caret at the end of the field: the words that are being rewritten
    /// are shown from the start, and the cursor waits after the last one.
    private func moveCaretToEnd() {
        Task { @MainActor in
            // The field's editor is only the first responder once the field
            // has the focus, and that is a turn of the run loop away.
            try? await Task.sleep(for: .milliseconds(60))
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
        }
    }

    /// Return: send, unless Shift asks for a line.
    private func handleReturn(_ event: NSEvent) -> Bool {
        guard focused, !frozen else { return false }
        // Return in the middle of Chinese/Japanese/Korean input confirms a word,
        // it does not send — the web client's `!e.isComposing`.
        guard !isComposing else { return false }
        if event.modifierFlags.contains(.shift) {
            insertLineBreak()
            return true
        }
        // Option, Command or Control means somebody meant something else.
        guard event.modifierFlags.isDisjoint(with: [.option, .command, .control]) else { return false }
        sendNow()
        return true
    }

    /// Arrow Up in an EMPTY box picks up my last message to rewrite it, which is
    /// the web client's shortcut and the only one this box has. It takes the key
    /// only when there really is something to rewrite — the same window, mine,
    /// not deleted, not view-once, still inside an hour — so in a chat with
    /// nothing of mine left the arrow still moves the cursor as a Mac expects.
    private func handleUpArrow() -> Bool {
        guard focused, !frozen, !words.editing, !isComposing else { return false }
        guard draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let last = model.messages.reversed().first(where: { $0.peer == peer && model.canEdit($0) })
        else { return false }
        model.beginEdit(last)   // `onChange` puts its words in the box
        return true
    }

    /// Whether an input method is mid-word (the web's `e.isComposing`). The
    /// field editor is the one that knows, because it is the input client.
    private var isComposing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    /// A line break AT THE CARET, not one appended to the box: while the field
    /// has the cursor its editor is an NSTextView, and typing into it that way
    /// is the same path the keys take, so the draft follows and the caret ends
    /// up after the break.
    private func insertLineBreak() {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else {
            draft.wrappedValue.append("\n")   // no editor to type into
            return
        }
        editor.insertText("\n", replacementRange: editor.selectedRange())
    }

    /// Return, the keypad's Enter, and Arrow Up.
    // `UInt16`, because that is the type `NSEvent.keyCode` has and a bare
    // integer literal in a `case` is an `Int`, which will not match it.
    static let returnKey: UInt16 = 36
    static let enterKeyPad: UInt16 = 76
    static let upArrow: UInt16 = 126
    static let escapeKey: UInt16 = 53
}

/// The note a message of mine shows when it did not go: the web client's
/// `Not sent · retry`, a warn icon and the words, as a link under the bubble.
///
/// It is its own view so the chat window can put it wherever the bubble's time
/// line goes — the web client puts it there, and nothing else (WEB-UI-SPEC `3).
/// It says nothing for a message that is not a failed one of mine, and for
/// `.sending` the clock glyph is already there, so it is inert by design: a
/// caller can lay it down beside the ticks and it disappears when it has
/// nothing to say.
struct RetryButton: View {
    @EnvironmentObject private var model: AppModel

    /// The row that stopped.
    let message: Message

    var body: some View {
        if message.out, message.status == .failed {
            Button {
                Task { await model.retry(message: message, person: true) }
            } label: {
                Label {
                    Text("Not sent · retry")
                } icon: {
                    FaIcon("warn", size: 12.8)
                }
                    .font(Cha7Type.note)
                    .foregroundStyle(Cha7Palette.danger)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Not sent. Retry sending this message.")
        }
    }
}

#Preview("composer") {
    ComposerView(peer: "previewpeer")
        .environmentObject(AppModel())
        .frame(width: 460)
}

