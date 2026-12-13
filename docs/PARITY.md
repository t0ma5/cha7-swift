# PARITY — the web client (the reference) against the native app, module by module

**How this was done.** Every file of the web client (`web/src/lib`,
`web/src/components`, `shared/src`) was listed, and for each one its
equivalent in the native app was looked up with a real search in `Sources`
(grep + reading). Every row names a native file that really exists; the ones
that do not say so explicitly.

**What each status means.**

- `PORTED` — the native app does the same thing.
- `ADAPTED` — it does, but with a platform difference (the note says which).
- `NOT DONE (ON PURPOSE)` — the user decided not to do it.
- `NOT APPLICABLE (WEB ONLY)` — the feature exists only in the browser.
- `PENDING` — part of it is missing and it is not decided yet.

This matrix is a snapshot of today. **[docs/ROADMAP.md](ROADMAP.md)** is the
work list (what is missing, with its size) and **[README.md](../README.md)** is
the overview per screen.

---

## 1. The web core (`web/src/lib`), from A to M

| Web file | What it does | In the native app | Status | Note |
|---|---|---|---|---|
| `api.ts` | The calls to the registry and to the server | `Cha7Core/Transport.swift`, `Cha7Core/Net.swift`, `AppModel+Admin.swift`, `AppModel+Invite.swift`, `AppModel+Passkey.swift`, `AppModel+Usage.swift` | PORTED | Every call has its `ApiRequest` with the same signed body; the TURN arrives in the `TurnAnswer` |
| `autobackup-run.ts` | The automatic backup flow | `AppModel+AutoBackup.swift`, `Cha7Core/AutoBackup.swift`, `AutoBackupView.swift` | ADAPTED | The folder is picked with `NSOpenPanel`, not with the File System Access API; the key goes to the system Keychain |
| `autobackup.ts` | The pure backup rules | `Cha7Core/AutoBackup.swift` | PORTED | `due/mayRetry/name/prune/agoText` one by one, and `scripts/autobackup-parity` compares 91 vectors |
| `backup.ts` | The encrypted backup file | `AppModel+Backup.swift`, `BackupView.swift`, `Cha7Core/PasskeyPayload.swift` | PORTED | The same scrypt (N=2^17) and the same `cha7-backup` v2 format |
| `batch.ts` | The planner for the incoming batches | `Cha7Core/Batch.swift`, `Cha7Core/GroupBatch.swift` | PORTED | `BatchPlanner` replaces `batchNeeds`/`planBatch` |
| `blobcrypt.ts` | The key, the nonce and the encryption of the chunks | `Cha7Core/MediaStore.swift`, `Cha7Core/Blob.swift`, `Cha7Core/BlobUpload.swift` | PORTED | `MediaFile.seal` and `newRef` |
| `call.svelte.ts` | The state machine of a call | `Calls.swift`, `RTC.swift`, `CallView.swift`, `CallRing.swift` | PORTED | WebRTC comes in through SPM; P2P is no longer discarded |
| `callvideo.ts` | The video frames and limits | `Cha7Core/CallVideo.swift` | PORTED | The same numbers |
| `chatfilter.ts` | The tabs of the chat list | `Cha7Core/ChatFilter.swift`, `ChatListView.swift` | PORTED | `tabMinChats = 6`, `isUnreadChat`, `inTab` |
| `chats.svelte.ts` | The whole client model | `AppModel.swift` + the twenty `AppModel+*.swift` files | ADAPTED | SQLite with rows and columns instead of IndexedDB; `setPush`/`testPush` do not exist (push dropped on purpose) |
| `clock.ts` | The clock corrected by the server | `Cha7Core/Clock.swift`, `Cha7Core/Refusals.swift` | PORTED | After five consecutive refusals your own requests wait a quarter of an hour |
| `cover.ts` | The cover in the app switcher | `AppModel+Switcher.swift` | ADAPTED | On a Mac there is no app switcher: a plain cover hides the window in the background |
| `db.ts` | The local database | `Cha7Core/Store.swift`, `Cha7Core/SQLite.swift`, `Cha7Core/Rows.swift`, `Cha7Core/DbCrypto.swift` | ADAPTED | SQLite with rows and columns instead of IndexedDB; row encryption too (`setDbKey` and `recryptAll`, with the columns the web leaves in the clear) |
| `demoflag.ts` | The browser demo flag | - | NOT APPLICABLE (WEB ONLY) | There is no demo mode |
| `diag.ts` | The connection log | `AppModel+Diag.swift`, `DevicesView.swift` | PORTED | 400 lines, with clear and copy |
| `e2e.ts` | The end-to-end cryptography | `Cha7Core/Keys.swift`, `Envelope.swift`, `Ed25519.swift`, `MLKEM.swift` | PORTED | X25519 + ML-KEM-768 |
| `expire.ts` | The disappearing messages | `Cha7Core/Expire.swift`, `AppModel+Timer.swift` | PORTED | The same four options |
| `export.ts` | Exporting a chat | `Cha7Core/ChatExport.swift`, `AppModel+Export.swift` | PORTED | `.txt` and `.json` |
| `fa.ts` | The icons | `FA.swift`, `FAIcon.swift`, `SVGPath.swift` | PORTED | The 86 icons generated from the web `fa.ts` and compared pixel by pixel |
| `focus.ts` | The browser focus lock | - | NOT APPLICABLE (WEB ONLY) | macOS provides it |
| `forward.ts` | The plan for the uploads when forwarding | `Cha7Core/Forward.swift`, `AppModel+Forward.swift`, `ForwardPickerSheet.swift` | PORTED | 3 chats and 30 messages; the blob carries the stored id and no `src` |
| `group.ts` | The grouping into rows and albums | `AlbumGrid.swift`, `ChatView.swift` | PORTED | `albumRuns` is the web `logRows`, literally |
| `groupcall.svelte.ts` | The state machine of a group call | `GroupCalls.swift`, `GroupCallView.swift` | PORTED | With the three notes of the web |
| `groupcall.ts` | The pure rules of the group call | `Cha7Core/CallRules.swift`, `GroupCalls.swift` | PORTED | The same values |
| `groups.ts` | The rules of a group | `Cha7Core/Groups.swift`, `Cha7Core/GroupFlow.swift`, `AppModel+Groups.swift` | PORTED | Members, states, mentions, invitations and system lines |
| `identity.ts` | The identity of the account | `Cha7Core/Account.swift`, `Cha7Core/Keys.swift`, `Biometrics.swift` | ADAPTED | The seed lives in the system Keychain, behind biometrics |
| `importer.ts` | Reading a WhatsApp or Telegram export | `Cha7Core/Importer.swift`, `AppModel+Import.swift`, `ImportView.swift` | PORTED | With its photos and audio files |
| `inbox.ts` | The WebSocket driver | `Cha7Core/InboxDriver.swift`, `InboxSocket.swift`, `Socket.swift` | PORTED | 50 s ping, retry backoff, HTTP fallback for the `self` frame |
| `keys.ts` | The rotating key ring | `Cha7Core/KeyRing.swift`, `Keys.swift`, `Rkey.swift` | PORTED | `KeyRing` is an actor, as in the web |
| `link.ts` | The device link | `Cha7Core/LinkBundle.swift`, `Cha7Core/Gzip.swift`, `AppModel+Link.swift` | PORTED | The scrypt was corrected to N=2^17 so that a link opens on the other side |
| `location.ts` | The device location | `AppModel+Place.swift`, `SharedCards.swift` | ADAPTED | CoreLocation instead of `geolocation`; the link always goes to Apple Maps |
| `lock.svelte.ts` | The app lock | `LockScreen.swift`, `AppModel+LockServer.swift`, `AppModel+LockBiometrics.swift`, `Cha7Core/Lock.swift` | ADAPTED | The PIN is checked on the server; the biometric unlock is the system Keychain with `LocalAuthentication` instead of the WebAuthn PRF, and the stale-copy state uses the wording of the web |
| `lockcrypto.ts` | The lock cryptography (encrypted rows) | `Cha7Core/DbCrypto.swift`, `Cha7Core/Lock.swift`, `Cha7Core/Scrypt.swift` | PORTED | `pinWrapKey`, `wrapDbKey`, `sealMessage`/`openMessage` and the rest, with the same vectors |
| `markdown.ts` | The Markdown of a message | `Cha7Core/Markdown.swift`, `Cha7Core/Checklist.swift`, `BlocksView.swift` | PORTED | With the same limits (2048 and 32768) |
| `media.ts` | Preparing the attachments and encrypting the chunks | `AppModel+Media.swift`, `MediaConvert.swift`, `Cha7Core/Id3.swift`, `Cha7Core/Gif.swift` | ADAPTED | ImageIO and AVFoundation instead of canvas; the animated GIF keeps its bytes if it fits (`Cha7Core/Gif.swift`) |
| `msgmenu.ts` | The helpers of the message menu | `MessageBubble.swift` | ADAPTED | The system `popover` handles the outside click and Escape |

## 2. The web core (`web/src/lib`), from N to Z, and the shared code (`shared/src`)

| Web file | What it does | In the native app | Status | Note |
|---|---|---|---|---|
| `near.ts` | Loading the list when the end is reached | `ChatView.swift` (`loadOlder`) | ADAPTED | `LazyVStack` instead of `IntersectionObserver` |
| `nearwire.ts` | The frame format of the nearby connection | `Cha7Core/Nearwire.swift`, `Nearwire.swift` | PORTED | Same format byte by byte, same prefix and same tag |
| `notify.ts` | The notification banner | `SettingsView.swift`, `AppModel+Settings.swift`, `AppModel+Notifications.swift` | ADAPTED | System local notifications; the alert opens the right chat (`AppModel+Notifications.swift`) |
| `once.ts` | The one-shot messages | `Cha7Core/Once.swift`, `AppModel+Once.swift`, `OnceViewer.swift` | ADAPTED | With the count of who opened it (`onceOpened`), as in the web |
| `outbox.ts` | The outbox queue | `AppModel+Outbox.swift`, `AppModel+ControlQueue.swift`, `Cha7Core/ControlQueue.swift` | ADAPTED | The queue carries messages and also controls (a reaction, an edit, a deletion), and it can replace what was already queued (`replacesQueued`) |
| `p2p.svelte.ts` | The state of the P2P chat | `P2PChat.swift`, `Cha7Core/P2PChat.swift`, `P2PChatView.swift` | PORTED | The same states and the same end notes |
| `p2pwire.ts` | The frame format of the P2P chat | `Cha7Core/P2PWire.swift` | PORTED | 25 MB file, 32 KB frame |
| `passkey.ts` | The passkey lifecycle | `Cha7Core/PasskeyStore.swift`, `KeychainPasskeyVault.swift`, `AppModel+Passkey.swift` | ADAPTED | The passkey is the system Keychain one, not a WebAuthn credential with PRF |
| `passkeycrypto.ts` | Encrypting the passkey backup | `Cha7Core/PasskeyPayload.swift`, `PasskeyBackup.swift` | PORTED | Same sizes and contexts |
| `paste.ts` | Turning pasted HTML into Markdown | `Cha7Core/Paste.swift`, `HTMLTree.swift`, `Pasteboard.swift` | PORTED | The HTML tree is parsed in native Swift, without a DOM |
| `photoedit.ts` | Cropping, rotating and pixelating | `Cha7Core/PhotoEdit.swift`, `Pixelate.swift`, `PhotoEditorView.swift` | ADAPTED | The editor opens inside the window |
| `pwa.ts` | Installing the PWA | - | NOT APPLICABLE (WEB ONLY) | That is up to the browser |
| `push.ts` | The browser push subscription | - | NOT DONE (ON PURPOSE) | Decided by the user |
| `qr.ts` | Generating the SVG of a QR | `Cha7QR` (`SafetyNumberView.swift`, `NearbyView.swift`, `DevicesView.swift`) | ADAPTED | `CIFilter` instead of `qrcode-generator`, and Byte mode only |
| `qrscan.ts` | Scanning a QR with the camera | `SafetyScannerView.swift`, `NearbyView.swift` | ADAPTED | Two AVFoundation scanners instead of one generic class |
| `receipts.ts` | The receipts and the ticks | `Cha7Core/Receipts.swift`, `PendingReceipts.swift`, `AppModel+Receipts.swift` | ADAPTED | Read receipts are off by default |
| `restore.ts` | Applying a restored backup | `AppModel+Passkey.swift`, `AppModel+Backup.swift` | PORTED | `restoreFromFile` and `applyRestoredPasskey` |
| `ring.ts` | The call ringtone | `CallRing.swift` | ADAPTED | A system sine, no vibration |
| `ringlight.ts` | The screen light during a call | `Cha7Core/RingLight.swift`, `CallView.swift` | ADAPTED | The light is the system one; no dimming around the pointer |
| `rtc.ts` | The RTCPeerConnection | `RTC.swift`, `Cha7Core/CallRules.swift` | ADAPTED | The same STUN, 6000 ms gather and 20000 ms connect; the ICE is the native one |
| `safety.ts` | The 60-digit safety number | `Cha7Core/Safety.swift`, `AppModel+safety.swift`, `SafetyNumberView.swift` | PORTED | Same `cha7-safety-v1` prefix |
| `safetyqr.ts` | The text of the safety QR | `SafetyScannerView.swift`, `Cha7Core/Safety.swift` | PORTED | The match/mismatch/other verdict is the same |
| `sharein.ts` | What comes in through sharing | `Cha7Core/Share.swift`, `ShareInView.swift`, `Cha7Share/ShareViewController.swift` | ADAPTED | The system share extension instead of the `?share` parameter |
| `solo.ts` | Only one sound at a time | `Solo.swift` | PORTED | The same rule |
| `swipe.ts` | The swipe and the double tap | `Cha7Core/Swipe.swift`, `MessageBubble.swift` | ADAPTED | The gesture is a trackpad one and the double click is on the row; links do not block the gesture |
| `tab.svelte.ts` | Which browser tab owns the app | - | NOT APPLICABLE (WEB ONLY) | A single process with one window |
| `text.ts` | Chunking the text and cleaning the links | `Cha7Core/Text.swift`, `TextLinks.swift`, `TextEmoji.swift` | ADAPTED | The reactions are old-school emoticons, not color emoji |
| `textsize.ts` | The text size | `TextSize.swift`, `SettingsView.swift` | PORTED | The same `cha7-text-size` key |
| `transcode-opus.ts` | Encoding audio to Opus | `MediaConvert.swift` | ADAPTED | The native side re-encodes to AAC in m4a: the audio mime changes |
| `transcode-video.ts` | Encoding video | `MediaConvert.swift`, `Cha7Core/VideoPlan.swift` | ADAPTED | AVAssetReader/Writer instead of MediaBunny; same level plan |
| `transcode.ts` | Recompressing audio and video | `MediaConvert.swift`, `AppModel+Media.swift` | ADAPTED | AVFoundation instead of WebCodecs; same "only if it does not grow" rule |
| `update.svelte.ts` | The service worker update | - | NOT APPLICABLE (WEB ONLY) | No service worker |
| `viewport.ts` | The viewport changes | - | NOT APPLICABLE (WEB ONLY) | The system handles focus and size |
| `videoplan.ts` | The encoding plan of a video | `Cha7Core/VideoPlan.swift` | PORTED | 720p/480p/360p, 30 fps, the same bitrates |
| `voicedraft.ts` | Saving the voice note of a chat | `AppModel+Voice.swift`, `VoicePlayerView.swift` | PORTED | In memory, one per chat |
| `voicerec.svelte.ts` | The only recording in progress | `VoiceRecorder.swift`, `AppModel+Voice.swift` | PORTED | The 10-minute limit and 24 kbps |
| `webauthn.ts` | The WebAuthn helpers | `KeychainPasskeyVault.swift`, `Biometrics.swift` | ADAPTED | On macOS there is no WebAuthn PRF |
| `shared/src/avatar.ts` | The profile picture | `Cha7Core/Avatar.swift`, `AvatarEncoder.swift` | ADAPTED | Same limits; the web stores it in the contact row and the native app in the chat row |
| `shared/src/blob.ts` | The attachment headers | `Cha7Core/Blob.swift`, `BlobUpload.swift` | PORTED | The `MAX_BLOB_READERS` of 9 as well |
| `shared/src/bytes.ts` | Byte utilities | `Cha7Core/Bytes.swift` | PORTED | The same helpers |
| `shared/src/clock.ts` | The server time | `Cha7Core/Clock.swift`, `Refusals.swift` | PORTED | 10 s margin and a limit of 5 refusals |
| `shared/src/config.ts` | The server configuration | `Cha7Core/Config.swift`, `AdminConfig.swift`, `Budget.swift` | PORTED | Same ranges |
| `shared/src/devices.ts` | Unlinking, linking, push headers, device names and the question about the device that has been away for days | `Cha7Core/Unlink.swift`, `LinkBundle.swift`, `Transport.swift`, `Devices.swift`, `DeviceNames.swift` | PORTED | The push and link constants live in the worker, not in the client; the question about the inactive device goes on the devices screen (the web puts it on the home screen) |
| `shared/src/devicename.ts` | The name the device gives itself | `Cha7Core/DeviceNames.swift` | ADAPTED | The browser says it ("Chrome on Windows"); the native app knows what it is ("cha7 for Mac") |
| `shared/src/filename.ts` | The name of a file | `Cha7Core/Names.swift`, `Protocol.swift` | PORTED | 120 characters and the octet-stream mime |
| `shared/src/groups.ts` | The state of a group | `Cha7Core/Groups.swift`, `GroupFlow.swift`, `Signing.swift` | PORTED | Same verdict, same limit of 10 members |
| `shared/src/index.ts` | The barrel of the modules | - | NOT APPLICABLE (WEB ONLY) | In the native app each module is its own file |
| `shared/src/lock.ts` | The lock requests | `Cha7Core/Lock.swift`, `AppModel+LockServer.swift` | PORTED | 10 attempts, 16 locks, 12 unlocks per minute |
| `shared/src/membership.ts` | Invitations and members | `Cha7Core/Signing.swift`, `ContactLink.swift`, `Transport.swift` | PORTED | Same signing contexts |
| `shared/src/passkey.ts` | The format of the passkey backup | `Cha7Core/PasskeyBackup.swift`, `Transport.swift` | PORTED | 73 bytes of wrap, 400 of metadata, 8 per account |
| `shared/src/payload.ts` | The types that travel | `Cha7Core/Payload.swift`, `PayloadDecode.swift` | PORTED | 48 waveform bars, 6 reactions, 10 album photos, and the `devname` op for a device name |
| `shared/src/prefilter.ts` | The request filter at the edge | - | NOT APPLICABLE (WEB ONLY) | It is worker code (Pages Functions), not client code |
| `shared/src/protocol.ts` | The protocol envelope | `Cha7Core/Protocol.swift`, `Envelope.swift`, `Frames.swift`, `Padding.swift` | PORTED | The routes are built and applied by `Transport.swift`; the v5 (the padding of the six sizes) lives in `Padding.swift` |
| `shared/src/rkey.ts` | The redaction keys | `Cha7Core/Rkey.swift`, `Keys.swift` | PORTED | Same epochs and same 7-day grace |
| `shared/src/stored.ts` | The quota of stored messages | `Cha7Core/Stored.swift` | PORTED | The `have` split comes from the worker |
| `shared/src/wait.ts` | The wait the server asks for | `Cha7Core/Wait.swift`, `AppModel+Wait.swift` | ADAPTED | The `Retry-After` works as a whole number and is stored in the `holds` row; the 1013 "wait N" close does not arrive on macOS (Foundation does not deliver that close, measured in the README), so the socket wait is never seen |
| `shared/src/usage.ts` | The usage queries | `Cha7Core/Usage.swift`, `UsageView.swift` | PORTED | Same queries and same limits |

## 3. The web screens (`web/src/components`)

| Web component | Which screen it is | In the native app | Status | Note |
|---|---|---|---|---|
| `AddContact.svelte` | Adding a contact by pasting its link | `AddContactView.swift` | PORTED | It is a menu sheet, not a tab |
| `AudioPlayer.svelte` | The audio player | `MediaView.swift`, `VoicePlayerView.swift` | PORTED | The 1x/1.5x/2x cycle is in `MediaView` |
| `AutoBackup.svelte` | The automatic backup card | `AutoBackupView.swift`, `AppModel+AutoBackup.swift` | PORTED | The key goes to the system Keychain |
| `Avatar.svelte` | The circle with the initial or the photo | `ChatListView.swift` (`ChatAvatar`), `AppModel+Avatar.swift` | PORTED | The picture is drawn in the list row |
| `Backup.svelte` | The encrypted account backup | `BackupView.swift`, `AppModel+Backup.swift` | PORTED | The system panel already says where the file is |
| `CallScreen.svelte` | The call screen | `CallView.swift`, `CallVideoViews.swift`, `ScreenShare.swift` | ADAPTED | The speaker changes the system output |
| `ChatList.svelte` | The chat column | `ChatListView.swift`, `ChatSearchBar.swift` | PORTED | With the two marks on the row: the icon for the messages that self-destruct and the mention badge |
| `ChatView.svelte` | The chat screen | `ChatView.swift`, `Composer.swift`, `MessageBubble.swift` | ADAPTED | The web has a whole chat info page; the native app keeps its actions in the row menu |
| `DatePicker.svelte` | The date picker | `ChatView.swift`, `AppModel+DateJump.swift` | ADAPTED | The system `DatePicker` instead of three columns |
| `Devices.svelte` | My devices | `DevicesView.swift`, `AppModel+Devices.swift`, `AppModel+DeviceNames.swift`, `AppModel+Diag.swift` | PORTED | Its own sheet; the link uses the same scrypt; the name of each device is edited inline, with the pencil, as in the web |
| `FormattedText.svelte` | The text of a message | `BlocksView.swift`, `Cha7Core/Markdown.swift` | PORTED | @-mentions are highlighted, as in the web |
| `GroupCallScreen.svelte` | The group call | `GroupCallView.swift`, `GroupCalls.swift` | PORTED | Voice only, as in the web |
| `Home.svelte` | The settings panel | `SettingsView.swift`, `AdminView.swift`, `StorageView.swift` | ADAPTED | The admin is its own window; installing as a PWA does not exist |
| `Icon.svelte` | The icon drawn inline | `FAIcon.swift`, `FA.swift`, `SVGPath.swift` | PORTED | The 86 coordinates generated from `fa.ts` |
| `ImageViewer.svelte` | The photo viewer | `PhotoViewer.swift` | ADAPTED | With zoom, drag and the album arrows, inside the window |
| `LinkCard.svelte` | The card with the QR and the link | `SettingsView.swift`, `DevicesView.swift`, `NearbyView.swift` | ADAPTED | There is no reusable component: it is drawn where it is needed |
| `LockScreen.svelte` | The lock screen | `LockScreen.swift`, `AppModel+LockServer.swift`, `AppModel+LockBiometrics.swift` | ADAPTED | With the system biometric unlock and the stale-copy state, using the wording of the web |
| `LockSettings.svelte` | The lock settings | `SettingsView.swift`, `AppModel+LockServer.swift`, `AppModel+LockBiometrics.swift` | ADAPTED | With the biometric unlock switch |
| `MediaGallery.svelte` | What is shared in this chat | `ChatGalleryView.swift`, `AppModel+Gallery.swift` | ADAPTED | With the five tabs (Photos, Videos, Audio, Files, Links) and the cleanup per chat |
| `MediaView.svelte` | The media of a bubble | `MediaView.swift`, `AlbumGrid.swift`, `AppModel+Media.swift` | ADAPTED | With the removed-file state and the request to the other devices, and the mechanism that asks for it (the `sync` `want` frame) |
| `MsgMenu.svelte` | The menu of a message | `MessageBubble.swift` | ADAPTED | In a P2P chat it is the system menu |
| `NewGroup.svelte` | Creating a group | `NewGroupView.swift`, `AppModel+Groups.swift` | PORTED | Same rules (3 people, the admin cap) |
| `OnceView.svelte` | The one-shot view | `OnceViewer.swift`, `AppModel+Once.swift` | PORTED | The reply goes as a one-shot view |
| `P2PChat.svelte` | The P2P chat | `P2PChatView.swift`, `P2PChat.swift` | ADAPTED | The contact page and the chat are the same window |
| `P2PInfo.svelte` | The P2P page | `P2PChatView.swift` | ADAPTED | It is the information section of the same window |
| `P2PNear.svelte` | The Nearby page | `NearbyView.swift`, `Nearwire.swift` | PORTED | Same codes byte by byte |
| `PasskeyBackup.svelte` | The passkey backup card | `PasskeyBackupSection.swift`, `PasskeyRestoreButton.swift` | ADAPTED | The secret lives in the Keychain; it needs the profile with iCloud Keychain |
| `PhotoEditor.svelte` | The photo editor | `PhotoEditorView.swift`, `PhotoDraw.swift` | PORTED | With avatar mode and undo/redo |
| `Qr.svelte` | The QR code in SVG | `Cha7QR` (`SafetyNumberView.swift`) | ADAPTED | The system generator, Byte mode only |
| `QuoteBox.svelte` | The quote of a message | `BubbleQuote` (`MessageBubble.swift`) | PORTED | Also in the album |
| `Reacts.svelte` | The reaction pill | `reactionPill` (`MessageBubble.swift`) | PORTED | Old-school emoticons |
| `SafetyScan.svelte` | The safety QR scanner | `SafetyScannerView.swift`, `SafetyNumberView.swift` | PORTED | It opens from the number screen |
| `ShareTo.svelte` | Send to | `ShareInView.swift`, `Cha7Share` | ADAPTED | The system extension instead of the share target |
| `Usage.svelte` | Today's usage | `UsageView.swift`, `Cha7Core/Usage.swift` | PORTED | In the native app it is visible for any account |
| `Welcome.svelte` | The first screen | `WelcomeView.swift`, `PasskeyRestoreButton.swift` | ADAPTED | Restoring from a file lives in Settings > Backup |
| `web/src/main.ts` | The client bootstrap | `Cha7App.swift`, `TextSize.swift`, `Solo.swift` | ADAPTED | No PWA, no service worker reload |
| `web/src/app.css` | The theme tokens | `Theme.swift` | PORTED | The same values, plus a light variant (the app follows the system) |

## 4. What is actually missing (verified one by one)

Every gap in this list was checked in the code on both sides: the web line was
read and its equivalent was looked up in the native app. None of them is a
guess.

### 4.1 Features the web has and the app does not (the twelve gaps: all closed)

1. **The animated GIF.** The web sends it animated if it fits (more than one
   frame and up to 4096 px per side: `web/src/lib/media.ts:238-341`, `isGifHead`,
   `readGif`, `prepareGif`, `MAX_GIF_SIDE`). **CLOSED**: `Cha7Core/Gif.swift` (with tests)
   sends it animated when it fits (more than one frame and 4096 px per side),
   with its bytes.
2. **The profile picture in the chat list.** The web draws the picture in the
   avatar circle (`web/src/components/ChatList.svelte:83`). The app receives it
   and stores it (`AppModel+Avatar.swift`). **CLOSED**: `ChatAvatar`
   (`ChatListView.swift`) draws the picture when there is one, and the initial
   with its color when there is not.
3. **Two marks on the list row.** The web shows the icon for the messages that
   self-destruct (`timer`) and the `@` badge for the groups that mention you
   (`ChatList.svelte:116-122`). **CLOSED**: the native row carries both marks:
   the icon for the messages that self-destruct and the `@` badge for the groups
   that name you.
4. **Highlighted mentions in the text.** The web marks `@Ann Lee` inside the text
   (`FormattedText.svelte:103`, with `mentionParts` from `lib/groups.ts`). **CLOSED**: the app
   computes them (`Cha7Core/GroupFlow.swift`) and draws them (`BlocksView.swift`),
   with the green and panel-2 of the web.
5. **The photo viewer.** The web has zoom, drag and the album arrows
   (`ImageViewer.svelte`). **CLOSED**: `PhotoViewer.swift` has zoom, drag and the
   album arrows ("2 / 5").
6. **The chat gallery.** The web has five tabs (Photos, Videos, Audio, Files,
   Links) and a Clean up per chat (`MediaGallery.svelte:55-58`). **CLOSED**: the app has
   the five tabs (Photos, Videos, Audio, Files, Links) and the cleanup is per
   chat (`ChatGalleryView.swift`).
7. **Two file states.** The web says "Removed from this device" and "Asked your
   other devices..." (`MediaView.svelte:257`). **CLOSED**: both states are there,
   and so is the mechanism that asks the other devices for the file (the `sync`
   `want` frame, `AppModel+Media.swift`).
8. **Who opened a one-shot view in a group.** The web counts the members that
   opened it (`web/src/lib/once.ts:78`, `onceOpened`, used at `:95`). **CLOSED**:
   `Cha7Core/Once.swift` counts who opened it ("Opened 2/4").
9. **The control queue.** The web queues the reaction, the edit and the deletion,
   and it can replace what was already queued (`lib/outbox.ts`, `mayReplaceQueued`).
   **CLOSED**: the queue also carries the controls (`Cha7Core/ControlQueue.swift`,
   `AppModel+ControlQueue.swift`) and can replace what was already queued.
10. **The local notification does not open the chat.** The web has the click
    handler (`lib/notify.ts`). **CLOSED**: `AppModel+Notifications.swift` opens the
    right chat when the alert is clicked.
11. **The biometric unlock of the app.** The web opens with biometrics (the PRF
    of WebAuthn). **CLOSED**: the lock screen offers unlock with the system
    biometrics (`AppModel+LockBiometrics.swift`: the secret in the Keychain, behind
    the finger) and the stale-copy state, with the wording of the web.
12. **The unencrypted local database.** The web encrypts the rows
    (`lib/lockcrypto.ts`, `pinWrapKey`, `wrapDbKey`, `sealMessage`, and the
    `setDbKey`/`recryptAll` of `lib/db.ts`). **CLOSED**: `Cha7Core/DbCrypto.swift` and
    `Store.setDbKey`/`recryptAll` seal the rows with XChaCha20-Poly1305 when the
    lock is on, with the same vectors as the web. And also the **media files**
    (the photos and videos in this machine's folder): `MediaStore.setDbKey` and
    `MediaStore.recryptAll` seal them with the same key and open them again
    when the lock is removed, as the web does with `sealMedia`. A sealed file
    carries the `cha7m1` mark and does not open without the key. The case of
    removing the lock is wired like the web too (`mig: 'off'`: the log first
    says that it is being removed, and a lock that is half removed is finished
    by the next unlock, notifying the server and leaving no sealed rows).

### 4.1 bis Screen features that were missing (closed in this round)

A second audit compared the 35 web components (`web/src/components/*.svelte`)
with the native views and found 25 real differences. All of them are closed:

| What was missing | Where it is now |
|---|---|
| `Reply privately` in the menu of a message from another member of a group (`ChatView.svelte:3191`) | `AppModel+MessageActions.swift` (the quote waits and the 1:1 opens) and `MessageBubble.swift` |
| The `Add` / `Open chat` buttons of the shared contact card (`ChatView.svelte:3526-3528`) | `SharedCards.swift`, with the `You`, `Blocked` and `Contact` labels |
| `Copy coordinates` (`ChatView.svelte:3198` and `:3539`) | `SharedCards.swift` and `MessageBubble.swift`, with the format of the web (`%.5f, %.5f`) |
| The `Message` button and the `Add contact` button of each group member (`ChatView.svelte:2884-2886`) | `GroupPanelView.swift` |
| The two-step confirmation of `Make owner`, `Remove` and `Leave group` (`ChatView.svelte:2878-2879` and `:2942-2946`) | `AppModel+GroupPanel.swift` (`Yes, make owner`, `Yes, remove`, `Keep`, `Yes, leave group`, `Stay`) |
| The owner's notice (`You own this group: make another member the owner before you leave.`) | `GroupPanelView.swift` |
| The search button in the chat header | `ChatView.swift` (the same search as the ⌘F) |
| The three chips and the motto of the welcome screen (`Welcome.svelte:269-273`) | `WelcomeView.swift` |
| The read-only state in a group you left (`You left this group.`, `You were removed from this group.`, `You are not in this group.`) | `AppModel+ChatStates.swift` and `Composer.swift` |
| The group subtitle (`{n} members · encrypted`) and the `you left` / `you were removed` / `invited` states | `AppModel+ChatStates.swift` |
| The deleted-account notice (`Account removed, sorry.`) | `AppModel+ChatStates.swift` |
| The `How it works` panel of the P2P and the full privacy text | `P2PChatView.swift` |
| The empty states of the list per tab (`No unread chats.`, `No group chats yet.`) | `ChatListView.swift` |
| The connection warning on the lock screen | `LockScreen.swift`, with the system monitor (`Connectivity.swift`) |
| The lock migration state (`Encrypting…`, `Removing the lock…`, the bar and the `Try again`) | `AppModel+DbKey.swift` (`LockMigration`) and `LockScreen.swift`, and the Settings row (`SettingsView.swift`) |
| The lock wording for a log that is gone (`The PIN can't open this device any more...`) and the final warning about a wrong PIN | `LockScreen.swift` |
| `Forward` (not `Forward to…`), `File` and `Location` (not `Photo, audio or file` and `Place`), `Editing` with the preview on its own | `MessageBubble.swift`, `AlbumGrid.swift`, `Composer.swift` |
| `P2P chat and calls: relay only` in Settings, `Photos, videos, audio and files` | `SettingsView.swift` |

### 4.2 What is deliberately not done

- **Push notifications** (`lib/push.ts`): decided against.
- **PWA installation and service worker reload** (`lib/pwa.ts`,
  `lib/update.svelte.ts`): browser only.
- **Focus lock, viewport, tab arbitration and the demo flag**
  (`lib/focus.ts`, `lib/viewport.ts`, `lib/tab.svelte.ts`, `lib/demoflag.ts`): browser
  only.
- **The worker code that is not client code** (`shared/src/prefilter.ts`, and the
  push and link constants of `shared/src/devices.ts`): it lives in `worker/src`.

### 4.3 Platform differences (adaptations, not gaps)

The iCloud Keychain and the system biometrics instead of WebAuthn with PRF; the
photo viewer and the one-shot viewer inside the window; the share extension as a
system destination instead of the share target; the contact page and the P2P chat
in the same window; the admin panel as its own window; the invitation link
pointing at the configured server; the time and the ticks at the end of the
bubble; the server name as a setting; the reactions as old-school emoticons; the
audio in m4a (AAC) instead of webm (Opus); the QR with the system generator and
Byte mode only; the double click on the row instead of the double tap; the plain
cover instead of the app switcher; the audio in CoreLocation instead of
`geolocation`; the content in SQLite with rows and columns instead of
IndexedDB; the encryption of the local rows with the lock key (in the browser it
is encrypted in the `IndexedDB`, here the rows are sealed by functions of the
SQLite engine itself); and the interface icons are the system ones (SF Symbols)
instead of the web ones (Font Awesome), which is the deliberate deviation of the
glass refactor.

---

## 5. The summary

| | How many |
|---|---|
| Web modules reviewed | 126 (76 from `lib`, 34 components, 16 from `shared`), plus `main.ts` and `app.css`: 128 rows |
| `PORTED` | 72 |
| `ADAPTED` | 47 |
| `PENDING` | 0 |
| `NOT APPLICABLE (WEB ONLY)` | 8 |
| `NOT DONE (ON PURPOSE)` | 1 (push) |

**The twelve gaps are closed.** Five of them are screen details (the avatar
picture, the two marks on the row, the highlighted mentions, the viewer zoom, the
Videos tab and the per-chat cleanup of the gallery), one is a whole file (the
animated GIF), three are about state (who opened the one-shot view, the two file
states and the notification that does not open the chat), one is the control
queue, one is the biometric unlock of the app and one is the encryption of the
local database (which the Settings text already promised was missing).

Multiple forwarding, which was the last big gap, is already ported (see
**[docs/ROADMAP.md](ROADMAP.md)** section 2).
