# TODO — the native macOS client, and what is left to be 1:1

The web client is the reference. Everything here is something the web does that
this app does not do yet, or does differently. Ordered from small to large:
the first group is a matter of days, the last one is a stage of its own.

Each item says where the web keeps it (the file to read), what this port
already has, and what is left. Nothing here is invented: every "in the web"
line points at a file that exists in `web/` or `shared/`.

Mark a box when it is done, and delete the line when it is. The README's
"Where the 1:1 stands" section is the summary of this file, and
**[PARITY.md](PARITY.md)** is the matrix of every module of the web against its
counterpart in the app, con lo que falta escrito.

**State: 2026-12-09.** The web client is the upstream commit `ba6e956`,
merged into this branch: the list below is measured against it, and every
line points at a file that is really there. Everything in sections 1, 2 and 3
is done, and the debts of section 4 are settled. Section 5 is the list of the
twelve gaps that the matrix of parity found: they are closed too. The only
line still open is the push notifications, and it is open on purpose: the user
decided against them. The handover note is **[HANDOVER.md](HANDOVER.md)**.

**The one difference with the web, on purpose: the emoji are old school.** The
app never draws a colour emoji in a reaction: a reaction is drawn as its text
emoticon (`:)`, `<3`, `:D`, `:P`, `o_O`, `:'(`) and that is all six of them, so
no reaction is ever left as a picture. The conversion happens only where the
user picks one (the pill under a message and the menu that opens when a
message is selected). The text of a message is drawn as it was typed, emoji
included, exactly as the web draws it: a message that is only one emoji is
drawn large and without a bubble, as a picture, because that is the web's
`bigEmoji` and not a reaction. On the wire nothing changes: the emoji of the
web are the ones that travel, so the other app sees the same thing it would
see from the web. The table is in `Cha7Core/TextEmoji.swift`.

## 1. Small — a screen or a setting

- [x] **The text of the chat, as the web of today draws it.**
  - Web: `lib/text.ts` (`shortLink`, `cutLink`, `siteLabel`, `shownLink`,
    `bigEmoji`), `lib/markdown.ts` (`tidyBlocks`, `shownBlocks`).
  - Native: `Cha7Core/TextLinks.swift` (the label of a known site, the link
    cut in the middle), `Cha7Core/TextEmoji.swift` (the message of one emoji,
    and the table of emoticons), `Cha7Core/Markdown.swift` (`shownBlocks`,
    the white space nobody meant left out), and the drawing in
    `BlocksView.swift` and `MessageBubble.swift`.
  - Note: the link cleaner trusts Google and Amazon only on their real
    country domains now (`google.de`, `amazon.co.uk`), never on a look-alike
    like `google.scam.com`.

- [x] **Text size.** Small / Normal / Large, for this device.
  - Web: `lib/textsize.ts`, `app.css` (`--text-scale`: 0.9 / 1 / 1.15).
  - Native: `TextSize.swift` (`Cha7TextSize`), `Cha7Type` reads the scale,
    `SettingsView.swift` has the three buttons, and the choice is kept in
    `UserDefaults` (`cha7-text-scale`).

- [x] **The QR of my contact link.**
  - Web: `components/LinkCard.svelte` (`components/Qr.svelte`).
  - Native: `SettingsView.swift` draws it with `Cha7QR`, under the link.

- [x] **Export a chat** as `.txt` and as `.json`.
  - Web: `lib/export.ts`, the two buttons in the chat's info page.
  - Native: `Cha7Core/ChatExport.swift` (pure, with tests), the
    `NSSavePanel` in `AppModel+Export.swift`, and the two items in the chat's
    menu (`ChatListView.swift`).
  - Note: the native rows carry `card`, `loc`, `exp` and `ttl` too now, so
    the export says what it has and what it does not.

- [x] **Automatic download of files.**
  - Web: `lib/chats.svelte.ts` (`autoOk`, `AUTO_DOWNLOAD_KEY`).
  - Native: `cha7AutoDownload` (a box with a lock, the driver reads it), the
    three choices in `SettingsView.swift` and the rule in `setBatchInputs`.

- [x] **The disappearing-messages timer.**
  - Web: `lib/expire.ts`, the timer segment in the chat's info page, the
    "Disappearing messages" card in Settings.
  - Native: `Cha7Core/Expire.swift` (the four choices, with tests), the menu
    of the chat's toolbar (`ChatView.swift`), the default for new chats in
    `SettingsView.swift` and `AppModel+Timer.swift`, and the sweep that
    deletes what is due every minute.
  - Note: the web's line in the chat saying who changed the timer is now
    written too (`Groups.SysLine.timer` and `.pin`, and the row that carries
    them).

- [x] **The account's devices.**
  - Web: `components/Devices.svelte`.
  - Native: `AppModel+Devices.swift` (the list, the "forget", the link with
    its code and QR) and `DevicesView.swift`, reached from Settings.
  - The list says which device is connected right now (`on` in the hello,
    and the `devseen` frame when another device of the account connects), and
    it asks about a device that has been away for three days or more
    (`Cha7Core/Devices.swift`, the web's `idleDevice`; the question is in the
    devices screen here, and on the home screen in the web).
  - Each device has a name ("cha7 for Mac"): the names travel encrypted
    between my own devices as a `sync` item of op `devname` and never reach
    the server (`Cha7Core/DeviceNames.swift`, `AppModel+DeviceNames.swift`).
    The list shows the name the user typed, else the one the device gave
    itself, else "Device ab12".
  - The name of a device is changed with the pencil next to it, as in the
    web: the field, Save and Cancel, and the name travels to my other
    devices as the same `devname` sync (`AppModel+DeviceNames.swift`,
    `DevicesView.swift`). An empty name takes mine away and the device's own
    shows again.

- [x] **A link for another device, with its QR.**
  - Web: `components/Devices.svelte` ("Show link and QR"), `lib/link.ts`.
  - Native: `AppModel+Devices.swift` makes the link (`linkput`), the code
    ("XXXX-XXXX") and the QR, and `DevicesView.swift` shows them.
  - The bundle's key is scrypt with **N = 2^17**, the parameters of the web
    since its commit `a56a896`. The core was still at `N = 2^15`, so a link
    made in one side did not open in the other. Fixed in
    `Cha7Core/LinkBundle.swift` (`DeviceLink.key`), and the fixture of
    `LinkBundleTests` was regenerated with `macos/scripts/regen-link-fixture.py`.

- [x] **Archive a chat.**
  - Web: `lib/chatfilter.ts`, the "Archived" entry under the chat list.
  - Native: the `archived` column of the contact's row (schema step 6), the
    menu item in `ChatListView.swift`, the "Archived" entry with its unread
    count, and the sync frame that carries it to my other devices.

- [x] **The tabs above the chat list** (All / Unread / Groups).
  - Web: `lib/chatfilter.ts` (the rules), the pills in `components/ChatList.svelte`.
  - Native: `Cha7Core/ChatFilter.swift` (the rules, with tests) and the three
    pills in `ChatListView.swift`. La pestaña se recuerda (la fila `chatTab`
    de la base), las pestanas salen a partir de seis chats (los archivados
    cuentan), "Unread" se queda con el chat abierto mientras lo esta, y en
    "Groups" solo hay grupos.

- [x] **Send a location.**
  - Web: `lib/location.ts`, the "Place" item of the attach menu.
  - Native: `AppModel+Place.swift` (CoreLocation, a system framework), the
    permission in `Info.plist`, and the "Place" item of the attach menu.

- [x] **Share a contact card.**
  - Web: the "Contact" item of the attach menu.
  - Native: `AppModel+Place.swift` and `ShareContactSheet.swift` — the web's
    rule is that a card is one of MY contacts (a key and a name), not a
    contact of the address book.

- [x] **A date picker in the chat.**
  - Web: the "Calendar" tool of the header (`components/ChatView.svelte`).
  - Native: `AppModel+DateJump.swift` and the calendar button of the chat's
    toolbar.

- [x] **The connection log.**
  - Web: `lib/diag.ts`, the "Connection log" panel of the devices page.
  - Native: `AppModel+Diag.swift` writes the times and the events (no
    messages, names or keys) and `DevicesView.swift` shows them with a Copy
    button.

- [x] **Hide cha7 in the app switcher.**
  - Web: `lib/cover.ts`, the switch of the home page (`HIDE_SWITCHER_KEY`).
  - Native: `AppModel+Switcher.swift` — while the app is in the background a
    plain cover lies over everything, so the system keeps no picture of the
    chats. The switch is in Settings > Privacy.

- [x] **A gallery of one chat** ("Shared in this chat").
  - Web: `components/MediaGallery.svelte`, the "Media" button of the header.
  - Native: `AppModel+Gallery.swift` and `ChatGalleryView.swift` — the four
    tabs (Photos / Audio / Files / Links), the counts, the grouping by month
    and "Show in chat".

## 2. Medium — a feature of its own

- [x] **The profile photo.**
  - Web: `components/Avatar.svelte`, `shared/src/avatar.ts`,
    `lib/photoedit.ts`, `components/PhotoEditor.svelte`.
  - Native: `AvatarEncoder.swift` (256 px, WebP or JPEG, under 10 KB), the
    `avatar` payload going out to every accepted contact and to my other
    devices (`AppModel+Avatar.swift`), and the photo in Settings.
  - Note: the web keeps a photo on the *contact's* row; this port keeps it
    on the chat's row. That is a deliberate difference (the port has no chat
    with itself), and the photo another of my own devices changed is dropped
    for the same reason.

- [x] **Edit a photo before sending it.**
  - Web: `lib/photoedit.ts`, `components/PhotoEditor.svelte`.
  - Native: `Cha7Core/PhotoEdit.swift` (the geometry, pure) and
    `Cha7Core/Pixelate.swift` (the blocks, pure), drawn with ImageIO in
    `PhotoDraw.swift`, and the editor on screen in `PhotoEditorView.swift`
    (crop, rotate, hide in black or pixelated, undo, reset).

- [x] **Delete my account.**
  - Web: the home page ("Delete my account", typing DELETE to confirm).
  - Native: `AppModel+DeleteAccount.swift` (the `delete` action signed like
    the web's, and the wipe of this device) and the card in Settings.

- [x] **Import a WhatsApp or Telegram chat.**
  - Web: `lib/importer.ts`, the two buttons in the chat's info page.
  - Native: `Cha7Core/Importer.swift` (the reader, with tests),
    `AppModel+Import.swift` (the write) and `ImportView.swift` (the screen,
    with the "Which one is you?" step).
  - Left: the media of an export is not attached (the port has no path to
    upload the files of a zip), and an imported message has no `imported`
    field, so editing or deleting one of mine would reach the server for a
    message it never saw.

- [x] **Voice notes.**
  - Web: `lib/recorder.ts`, `lib/voicerec.svelte.ts`, `lib/voicedraft.ts`,
    the mic button of the composer, the wave of 48 bars in the media
    payload, and the player.
  - Native: `Cha7Core/Cha7Wave.swift` (the 48 bars, with tests) and the
    `wave` field of the media payload, `VoiceRecorder.swift` (AVFoundation,
    AAC in an m4a), `AppModel+Voice.swift` (the one running recording, the
    draft per chat), `VoicePlayerView.swift` (the player, the bars in the
    accent colour) and the mic button of the composer.
- [x] **Automatic backup to a folder.** — DONE.
  - Web: `lib/autobackup.ts` and `components/AutoBackup.svelte`: a copy of
    the account is written into a folder of the person's own, every day or
    every week, without being asked, keeping the last four files and
    touching nothing else in the folder.
  - Native: `Cha7Core/AutoBackup.swift` (the rules: when one is due, when a
    failed try may be repeated, the name of the file, which files go, the
    words of the status line), `AppModel+AutoBackup.swift` (the run: the
    file is written, the old ones go, the row remembers when it was the
    last time) and `AutoBackupView.swift` (the rows of the settings and the
    sheet that turns it on). The run happens when the app comes back to the
    front, like the web; the first copy is written the moment it is turned on,
    and stopping is asked for twice, as in the web.
  - The key that opens the files is kept in the system's Keychain, not in
    the database: the rows of this app are sealed with the database key while
    the app lock is on, and plain when it is off (the web seals that row only
    while the app lock is on). The passphrase is asked once and never kept, as
    in the web.
  - Checked: `scripts/autobackup-parity` runs the web's own `autobackup.ts`
    inside node and compares it with this port, case by case, over 91 cases
    frozen in `AutoBackupVectors.json`. And the file itself: the app's own
    test seals a file with the key and opens it again with the passphrase.

- [x] **One sound at a time.** — DONE.
  - Web: `lib/solo.ts`: a voice note, an audio file or a video that starts
    playing pauses any other one that is playing.
  - Native: `Cha7App/Solo.swift` is the list of the players that are on
    screen: a voice note, an audio file, a video and the media of a
    view-once are in it, and the one that starts stops the others. The sound
    of a call and the camera of the QR reader are not in it, as in the web
    (only the elements marked `data-solo` take part there).

- [x] **The tags of the attached files.** — DONE.
  - Web: `lib/transcode.ts` and `lib/transcode-video.ts`: every attached
    audio file and every clip is re-encoded before it is sealed, which drops
    the tags (artist, album, cover, comments) and the metadata (where and
    when it was filmed, the camera).
  - Native: `Cha7Core/VideoPlan.swift` (the rules of the web's
    `lib/videoplan.ts`: the size on screen, the bitrate and the frames a
    second) and `Cha7App/MediaConvert.swift` (the re-encoding itself, with
    AVFoundation: the reader reads the file and the writer writes a new one
    with only the picture and the sound, so nothing else travels). A video
    goes out as a video (H.264 + AAC in an MP4, at most 720p and 30 frames a
    second) and an audio as an audio (AAC in an m4a, without its tags).
  - The audio that can not be re-encoded goes without its ID3
    (`Cha7Core/Id3.swift`, the port of the web's `stripId3`).
  - Checked: `scripts/videoplan-parity` runs the web's own `videoplan.ts`
    inside node and compares it with this port, case by case, over 4768
    cases frozen in `VideoPlanVectors.json`; `scripts/id3-parity` does the
    same with the web's `stripId3`, over 340 cases frozen in
    `Id3Vectors.json`. And the files themselves: the app's own test makes a
    video and an audio with a title and an artist in them, and checks that
    the ones that go out have no metadata at all.
  - Note: the composition of AVFoundation (`AVMutableVideoComposition`) is
    deprecated in macOS 26 (the new one is `AVVideoComposition.Configuration`),
    and this uses the old one: it works, and it says exactly what is needed
    (the rotation baked into the frames and the size of the plan).

- [x] **The icons.** — DONE.
  - Web: `lib/fa.ts`, a generated subset of Font Awesome (the paths are
    drawn as SVG), and `components/Icon.svelte`: an svg with the box of
    the icon, its path, `fill="currentColor"`, the height at 1em and the
    width following the box.
  - Native: the same drawings. `Cha7App/SVGPath.swift` is the reader of the
    language of the paths (the whole grammar, the arcs turned into cubics
    the way the browser turns them), `Cha7App/FA.swift` is the table of the
    86 icons (generated by `scripts/fa-gen/gen.mjs` from the web's own
    `fa.ts`, so not one coordinate is retyped by hand) and
    `Cha7App/FAIcon.swift` draws them: the height is the size of the text
    (and it grows with the app's text size), the width is what the box of
    the icon asks for, and the color is the one of the environment (the
    `currentColor` of the web).
  - The radio and the checkbox are native controls in the web, so they are
    not icons there: here they are drawn the same way (`FaRadio` and
    `FaCheck`). Three drawings are still the system's, because the web
    has no page for them: the wave of a voice note, the thumbs up of the
    reaction and the list of the connection log.
  - Checked: `scripts/fa-parity` draws the 86 icons twice, once with the
    browser (the web's own `fa.ts`, in the same svg the web uses) and once
    with the app, and compares the two pictures pixel by pixel: the ink of
    every icon has to be in the same place. The reader has its own tests
    (`FAIconTests`).

- [x] **The paste that keeps the formatting.** — DONE.
  - Web: `lib/paste.ts`: the text copied from a web page is pasted as
    Markdown, so its bold and its lists stay in the message. And
    `ChatView.svelte`'s `onPaste`: a file or a picture on the clipboard goes
    out as an attachment.
  - Native: `Cha7Core/Paste.swift` (the web's rules) and
    `Cha7Core/HTMLTree.swift` (the reader of the HTML of the clipboard, with
    no dependencies), the rule of the box in `Paste.pasteText`, and
    `Cha7App/Pasteboard.swift`, which listens to the one method where every
    paste of the system ends (`NSTextView.paste:`) while the composer has
    the focus. The box of the web is a textarea, so it always takes plain
    words; here the text view would paste the rich text of the clipboard, and
    the words are put in by hand.
  - Checked: `scripts/paste-parity` runs the web's own `paste.ts` inside a
    WebKit (with the browser's DOMParser) and compares it with this port,
    case by case, over 105 vectors; `scripts/paste-field` runs the app's own
    code against real text views, the editor of a one-line field included.

- [x] **The swipe on a bubble.** — DONE.
  - Web: `lib/swipe.ts`: a horizontal drag on a bubble offers reply, edit
    and delete. It is the gesture of a phone.
  - Native: `Cha7Core/Swipe.swift` (the slop, the distances and the decision
    table, the port of `lib/swipe.ts`) and the gesture in `MessageBubble.swift`:
    the bubble travels with the drag, the hint says what the drag would do,
    and letting go does it when the bubble went far enough (deleting needs
    the longer pull, and a message that cannot be taken back opens the menu
    instead, as in the web).
  - The one difference, and it is a platform one: the web only swipes with
    a finger, because with the mouse the drag selects the text. Here the
    drag is the trackpad's, so the drag swipes; what it used to do (select
    the text of the bubble) is now the double click.
  - The double click also moved where the web has it: on the row, next to
    the bubble, and never on the bubble itself (`rowDblClick` returns as soon
    as the click is inside the bubble, where the double click selects the
    word).
  - Checked: `scripts/swipe-parity` runs the web's own `swipe.ts` inside
    node and compares it with this port, case by case, over 849 cases frozen
    in `SwipeVectors.json`.
  - What is left: the web does not let a swipe start on a link (a link has a
    drag of its own). Here the links are part of the drawn text, so a drag
    that starts on one moves the bubble too. The double click is not affected
    (it is on the row, never on the bubble, so the links of the bubble are
    out of it, as in the web).

- [x] **Reenviar a varios chats, con una sola subida del fichero.** — DONE.
  - Web: `lib/forward.ts` (`planUploads`) y `chats.svelte.ts`
    (`forwardMany`, `fileReaders`, `sharedUploaded`), con los limites
    `MAX_FORWARD_CHATS = 3` y `MAX_FORWARD_MESSAGES = 30`, y el panel de
    casillas de `ChatView.svelte`.
  - Native: `Cha7Core/Forward.swift` (`ForwardPlanner`, los limites y las
    dos reglas: quien lee un fichero en un chat y donde va una subida),
    `AppModel+Forward.swift` (`forwardMany`: el filtro de lo que no puede
    reenviarse, los albunes con id nuevo por chat, la subida compartida) y
    `ForwardPickerSheet.swift` (el panel con las casillas, el boton
    "Forward (n)" y las palabras del web). Con tests.
  - Lo que cambia en el cable: el blob que va al otro lado lleva el id
    guardado (`src ?? id`) y **sin** `src`; los lectores (`rd`) son de este
    dispositivo y no viajan; el destino de una subida lo decide `at`
    (mi propia bandeja) y no el tipo de chat; y la subida compartida se
    hace **una vez** para todos los chats del plan (el frame `blobdone`
    va detras, como en el web).
- [ ] **Push notifications.** — NOT DONE, ON PURPOSE.
  - The user decided against it: the app shows local notifications and the
    server does not push. Nothing in the native touches APNs.

## 3. Large — a stage of its own

### The upstream moved (ba6e956)

The upstream changed since this list was measured against 4ec0556: the chat
was redrawn (5a06913), the account can now be saved in a passkey
(46ba224), the inbox keeps a waiting envelope in two rows instead of six
(`shared/src/stored.ts`: `have` says who has it, the hold says who is waited
for), and the usage card grew a breakdown of today's rows
(ba6e956, 74da58d, bdb9cdc, d9a591b). What that adds:

- [x] **La tarjeta de uso (admin): el reparto de las filas escritas.**
  - Web: `web/src/components/Usage.svelte` (las barras por hora, las tres
    bandejas mas ocupadas con su nombre, la hora mas ocupada, la nota de
    "other") y `shared/src/usage.ts` (`UsageRows`, `parseRowsBy`,
    `MAX_USAGE_INBOXES`).
  - Native: hecho. `Cha7Core/Usage.swift` tiene `UsageRows` (el reparto
    registro/buzones/otros, las tres bandejas mas ocupadas y las barras por
    hora), `MAX_USAGE_INBOXES` y `UsageQuery.rowsBy` (la consulta del
    web). `Net.TodayUsage.rows` lo lee de la respuesta del servidor, y
    `UsageView.swift` lo dibuja con las palabras del web ("Registry N ·
    inboxes N · other N", "Busiest hour 09–10 (your time)", la nota de
    "other"). Con tests.

- [x] **La nota de lo que espera: los dias de olvido reales.**
  - Web: `web/src/components/Usage.svelte` ("until the server forgets it
    after N days", con `usage.own.deviceForgetDays`) y
    `shared/src/usage.ts` (`UsageOwn.deviceForgetDays`).
  - Native: hecho. `UsageOwn.deviceForgetDays` se lee de la respuesta y la
    nota dice "...or the server forgets it after N days (Server settings,
    below)", con N de verdad.

- [x] **Los textos de Ajustes (d9a591b).**
  - Web: `web/src/components/Home.svelte` (la tarjeta de respaldo abre con
    por que importa un respaldo: "Save one, ideally both: a passkey in your
    password manager, and a file"; la foto de perfil y las notificaciones
    con su nota mas corta) y `web/src/components/Backup.svelte` (la tarjeta
    del archivo se titula "File backup", con la linea de la passphrase
    arriba y sin el boton "Later").
  - Native: hecho. La tarjeta de respaldo abre con por que importa un
    respaldo ("Save one, ideally both: a passkey in your password manager,
    and a file"), la del archivo se titula "File backup" con la linea de la
    passphrase arriba y sin "Later", y las notas de la foto y de las
    notificaciones son mas cortas. El boton "Later" se quita.

- [x] **El chat de Notes (lo que era "Saved Messages").**
  - Web: `web/src/lib/chats.svelte.ts` (`NOTES_NAME`, `isNotes`, `ensureNotes`) y
    `web/src/components/ChatView.svelte` (las reglas de editar y de borrar).
  - Native: hecho. `Cha7Core/Notes.swift` (el nombre, el cambio del nombre
    viejo, el orden: primero entre los fijados) y `AppModel+Notes.swift` (el
    chat consigo mismo, que se crea al arrancar; se edita para siempre; el
    borrado va a los otros dispositivos; las casillas de las listas se
    tocan). El menu del mensaje dice "Copy" y un solo "Delete" en las
    notas, y la barra de lo borrado dice "Deleted".

- [x] **Las listas de tareas (el interruptor "Todo list").**
  - Web: `web/src/lib/markdown.ts` (`todoText`, `toggleTask`, `taskSummary`), `web/src/components/ChatView.svelte` (el
    interruptor y el "Todo list: one item per line") y
    `web/src/components/FormattedText.svelte` (las casillas que se tocan).
  - Native: hecho. `Cha7Core/Checklist.swift` es el port de `todoText`,
    `toggleTask` y `taskSummary` (con tests); el compositor tiene el
    interruptor "Todo list" (solo en las notas) y el mensaje sale con cada
    linea como una tarea; las casillas se tocan (el mensaje mio de las
    notas se reescribe, y el cambio va a mis otros dispositivos); y la
    lista de chats lleva el "✓ 3/5 · ..." (`Cha7Core/Batch.swift`).

- [x] **El chat dibujado de otra manera (5a06913, 9d03312 y ad3ac04).**
  - Web: `web/src/components/ChatView.svelte` (la burbuja y el menu),
    `web/src/components/MsgMenu.svelte` (el menu de dos columnas), `web/src/components/Reacts.svelte` (las
    reacciones) y `web/src/lib/chats.svelte.ts` (los recibos).
  - Native: hecho. La hora y los ticks van **dentro** de la burbuja, con un
    lapiz para lo editado (el tiempo de la edicion, al puntero), y un "!"
    rojo cuando el mensaje no fue. Las fotos y los videos que van solos
    se dibujan **sin burbuja ni hora**, con el reloj mientras se mandan y
    el "!" si fallan; y la hora y los ticks de un foto salen en el visor
    (`PhotoViewer.swift`, que es el `ImageViewer` del web). El menu es de
    **dos columnas**, del ancho de sus entradas, con "42 min" en Edit;
    "Copy" en vez de "Copy text"; sin la nota de "Su app lo oculta" ni los
    tiempos de su mensaje. Las reacciones van abajo a la **izquierda** en
    los dos lados. Los recibos de lectura estan **apagados de fabrica**. Y
    los enlaces cortos (`TextLinks.shortLinks`, con tests) salen en las
    citas y en la lista de chats.
  - Lo que es adaptacion de plataforma y no cambio:
    - La hora y los ticks son una linea propia al final de la burbuja, no
      el final de la ultima linea del texto: el texto lo dibuja el motor
      del nucleo (el mismo `MessageBlocks` de siempre) y no admite que se
      le meta un=inline una pieza al final.
    - El menu del album sigue siendo el menu del sistema (no un panel de
      dos columnas), como lo era antes.
- [x] **El respaldo de la cuenta en una passkey.**
  - Web: `web/src/lib/passkey.ts` (el flujo), `web/src/lib/passkeycrypto.ts` (la
    criptografia), `web/src/lib/webauthn.ts` (las partes de PRF),
    `web/src/lib/restore.ts` (`applyRestored`), `shared/src/passkey.ts` (los limites y
    lo que se firma), `web/src/components/PasskeyBackup.svelte` (la tarjeta) y
    `worker/src/registry.ts` (los `pk*` del servidor).
  - Como funciona: la semilla de la cuenta (32 bytes) se sella con
    XChaCha20-Poly1305 bajo una clave que sale del secreto PRF de la
    passkey (`HKDF(PRF, "wrap")`), y ese `wrap` (73 bytes) va al servidor con
    un id que tambien sale del PRF (`HKDF(PRF, "id")`, 16 bytes). Los datos de la
    cuenta (contactos, grupos, cadena de claves, invitaciones; **no**
    mensajes ni fotos) se sellan bajo `HKDF(seed, "data")` y van al servidor
    como una blob de 256 KB. En un dispositivo nuevo el dedo (la
    verificacion de usuario) da el secreto PRF, y con el id se pide
    `/api/pkget` sin firma: vuelven el `wrap` y la blob, y la cuenta
    vuelve.
  - Native: portado. `Cha7Core/PasskeyBackup.swift` (la criptografia;
    la paridad probada en las dos direcciones con vectores fijos: el nativo
    abre lo que escribe el web y el web abre lo que escribe el nativo),
    `Cha7Core/PasskeyPayload.swift` (el payload y las reglas de limpieza del
    web), `Cha7Core/PasskeyState.swift` (el estado que recuerda el
    dispositivo), `Cha7Core/PasskeyStore.swift` (el vault y las lineas de la
    pantalla), `Cha7App/KeychainPasskeyVault.swift` (el llavero),
    `Cha7Core/Transport.swift` y `Cha7Core/Net.swift` (los cinco `pk*` del
    servidor) y `Cha7App/AppModel+Passkey.swift` (los seis flujos: guardar,
    listar, comprobar, borrar, restaurar y refrescar).
  - Los datos se mantienen frescos: al arrancar y al volver al frente se
    sube lo que haya cambiado, como mucho una vez al dia (el web's `pkTick`),
    y cuando la cadena de claves rota el respaldo queda marcado como viejo
    para que suba en la siguiente vuelta (el web's `passkeyStale`).
  - La passkey nativa: en un Mac la extension PRF de WebAuthn no existe en
    las APIs del sistema, asi que el equivalente propio es el llavero del
    sistema: el secreto (32 bytes) se guarda ahi, detras de la huella, y la
    credencial es un item del llavero.
  - MEDIDO en esta Mac, con la firma que la app tiene hoy: un item
    sincronizable del llavero (iCloud Keychain) falla con -34018
    (`errSecMissingEntitlement`), y lo mismo un item con ACL de biometria
    (el data protection keychain). Sin `Resources/cha7.provisionprofile` la
    app no tiene ni el grupo del llavero ni el entitlement de iCloud. Por eso
    hoy la passkey nativa se queda en este equipo, que segun la propia regla
    del upstream no es un respaldo: la app lo dice con la misma linea del
    web ("This passkey stays on this device only, so it is no backup.") y
    ofrece el archivo de respaldo. Con el perfil (keychain-access-groups +
    iCloud Keychain) el codigo ya esta preparado y se enciende solo.
  - Lo que el payload nativo no puede llevar (tambien falta en el archivo de
    respaldo): la fila de contacto del web lleva `ttl`, `ttlAt`, `pinMsg`,
    `pinMsgAt`, `avSent`, `avWait`, `marked` y `ttlTell`, y el tipo `Contact`
    del nativo no tiene esos campos: el temporizador de mensajes que se
    borran, el mensaje fijado y el estado de la foto no sobreviven al
    respaldo con passkey.
  - Privacidad: el servidor solo guarda cifrado (el `wrap` y la blob), y la
    passkey es de un solo gestor de contrasenas: quien entre en el
    gestor puede restaurar la cuenta. Por eso es opt-in.

- [x] **Restaurar la cuenta con una passkey en un dispositivo nuevo.**
  - Web: `web/src/components/Welcome.svelte` (el boton "Restore with
    passkey") y `web/src/lib/restore.ts` (`applyRestored`: lo que se escribe
    al restaurar).
  - Native: portado. `Cha7App/PasskeyRestoreButton.swift` pone el boton
    "Restore with passkey" en la primera pantalla de la app (la que se ve
    cuando este equipo todavia no tiene cuenta) y `AppModel+Passkey.swift`
    trae `restoreWithPasskey` (las passkeys de este equipo se prueban una a
    una contra el servidor) y `applyRestoredPasskey` (lo que se escribe al
    restaurar: la cuenta, la cadena de claves, los contactos y los grupos;
    los mensajes y las fotos no vienen, como en el web).

- [x] **El aviso "No backup yet"** (`web/src/components/Home.svelte`: la
    barra amarilla que ofrece guardar un respaldo y desaparece al
    confirmarlo).
  - Native: hecho. La barra amarilla esta encima de la lista de chats:
    "No backup yet. Lose this Mac, lose the account." (el web dice
    "Lose this browser"), el boton "Save to passkey", el boton "Backup
    file" y la cruz, que la esconde por treinta dias. Solo sale cuando la
    cuenta esta solo en este Mac (`AppModel+Backup.swift`).

- [x] **Group chats.** — DONE.
  - Web: `lib/groups.ts`, `components/NewGroup.svelte`, the group half of
    `components/ChatView.svelte`.
  - Native, done:
    - The estado del grupo (`Groups.swift` y `GroupFlow.swift`): los miembros,
      quien lo puede cambiar, la firma, el juicio de un estado nuevo, las
      lineas del sistema y las menciones. Con tests.
    - El modelo: la fila de un chat de grupo dice lo que el grupo sabe de si
      mismo, y una fila de mensaje dice como llego con cada miembro (`mem`),
      las reacciones de los demas (`reacts`), las lineas (`sys`) y a quien
      menciona (`mentions`). La migracion 7 de la base.
    - El export de un chat de grupo, con el nombre de cada miembro.
    - El planificador: el estado del grupo, el reparto a cada miembro, los
      mensajes y las reacciones de un grupo, y los recibos por miembro.
    - Crear un grupo: `GroupFlow.newGroup` firma el estado v1,
      `GroupFlow.createProblem` dice cuando puede hacerse, `AppModel.createGroup`
      lo crea y lo manda a cada miembro (con una cola duradera para lo que no
      sale), y `NewGroupView.swift` es la pantalla (el boton esta en la barra
      y en el menu).
    - Las pantallas: las menciones `@` en el compositor, el nombre del
      remitente sobre su burbuja con el color del miembro, y las lineas del
      grupo en el chat.
    - El panel del grupo (`GroupPanelView.swift`): los miembros con su color,
      y lo que el dueno puede hacer con ellos (renombrar, anadir, quitar,
      cambiar el dueno) y lo que puede hacer cualquiera (salir del grupo).
    - La invitacion: alguien me anade (o me anade otra vez) a un grupo que ya
      existia, y la app pregunta antes de que yo este dentro. La fila del
      grupo la guarda (`invite`), la barra con Join e Ignore esta sobre el
      log, y el grupo esta en las peticiones de la lista y no en los chats.
      `acceptInvite`, `ignoreInvite`, `gstateOut` y `uninvite`, con el aviso
      a los otros dispositivos (`gignore`).
    - Los ticks por miembro: la burbuja de un mensaje mio en un grupo dice
      cuanto leyo cada uno ("Read by 3 of 4"), el menu del mensaje dice el
      reparto ("Delivered 2/3 · Read 1/3") y una linea por miembro, y el
      recibo de un grupo lleva el id del grupo, para que el otro lado sepa de
      que copia habla.
    - Los recibos con hora: la columna `rc` de los mensajes dice cuando llego
      y cuando se leyo, y el puntero del tick lo dice ("Read 21:07").
    - El segundo interruptor de la privacidad ("Read receipts in groups"),
      como en el web: sin el, un grupo ve "delivered" y no "read", y aqui no
      se ve cuando lo leen.
    - El limite de personas del grupo (`maxGroup`) llega con el `hello` del
      servidor, y el grupo arranca con el temporizador por defecto.
    - El retraso de los recibos: la cola (`Cha7Core/PendingReceipts.swift`, con
      tests) y el reloj de la app (`AppModel+Receipts.swift`). Un recibo espera
      3 s en un 1:1 y 60 s en un grupo, y se va con el siguiente mensaje a esa
      persona: una tanda de mensajes es una sola peticion (el viaje en el mismo
      envio). Lo que espera se guarda en la base (`pendingReceipts`), asi que un
      recibo que quedo esperando al cerrar la app sale al abrirla, y al ir a
      segundo plano salen todos (el web hace lo mismo). En un grupo el recibo
      va al autor de cada mensaje y lleva el id del grupo, y el de un mensaje
      de una sola vista va al autor tambien.
  - Native, left: nada; las llamadas de un grupo (`gcall`) tambien estan
    (ver abajo).

- [x] **Calls.**
  - Web: `lib/call.svelte.ts`, `lib/rtc.ts`, `components/CallScreen.svelte`.
  - Native: `Sources/Cha7App/Calls.swift` (la maquina de estados de una
    llamada), `Sources/Cha7App/RTC.swift` (la conexion, el microfono y la
    camara), `Sources/Cha7App/CallView.swift` (la pantalla), `Sources/Cha7App/CallRing.swift`
    (el timbre) y `Sources/Cha7App/AppModel+Calls.swift` (la senalizacion y
    los relays). Las reglas puras, en `Sources/Cha7Core/CallRules.swift` y
    `CallVideo.swift`.
  - El `p2p` ya no se tira: la oferta, la respuesta, el rechazo, el fin y
    el "taken" de otra pantalla hacen lo que hacen en el web. Los relays
    (TURN) se piden al servidor con una peticion firmada, y se guardan
    mientras sus credenciales sirvan.
  - El boton de llamada esta en la cabecera del chat (solo para un contacto,
    nunca para un grupo), la lista de chats dice "Is calling", "Call" o
    "Missed call", y el interruptor "Relay only" esta en Ajustes.
  - WebRTC entra por SPM (`stasel/WebRTC`): la unica dependencia del paquete,
    y solo en el binario de la app. `make-app.sh` copia el framework dentro
    del `.app` y lo firma.

- [x] **Nearby (P2P without a server).**
  - Web: `lib/near.ts`, `components/P2PNear.svelte`.
  - Native: `Sources/Cha7Core/Nearwire.swift` (los codigos, el nucleo puro),
    `Sources/Cha7Core/P2PWire.swift` (los fotogramas del canal),
    `Sources/Cha7App/Nearwire.swift` (la conexion y el chat),
    `Sources/Cha7App/NearbyView.swift` (la pantalla) y
    `Sources/Cha7App/AppModel+Nearby.swift` (la clave que comparten).
  - Los codigos son los del web, byte a byte: la misma descripcion compacta,
    la misma etiqueta (el HMAC de la clave que comparten las dos cuentas) y el
    mismo base45, de modo que un codigo hecho aqui se abre en el navegador. El
    test con los vectores del web lo comprueba.
  - La conexion no pide ningun servidor (ni un STUN): solo las direcciones de
    esta red. El chat va por el canal de datos con los fotogramas del web
    (mensaje, recibido, reaccion y fin).
  - La pantalla se abre desde la cabecera del chat (el boton con el icono del
    QR).
  - Left: nothing of this one: the files go by that channel (the web sends
    them in 16 KB pieces) and the P2P chat that goes through the server is
    done too.


- [x] **El chat P2P que pasa por el servidor.**
  - Web: `lib/p2p.svelte.ts` (el flujo), `components/P2PChat.svelte` (el
    chat), `components/P2PInfo.svelte` (la pagina del contacto: empezar o
    unirse a un P2P, como funciona, el relay-only y el camino a Nearby) y
    `lib/p2pwire.ts` (los fotogramas, que ya estan portados).
  - Native: hecho. `Cha7App/P2PChat.swift` es el flujo del web: la oferta
    y la respuesta van como sobres firmados por el camino normal (el
    servidor solo avisa), el canal de datos se abre de dispositivo a
    dispositivo con STUN y, si no hay camino directo, con el relay (el
    relay-only del web es el mismo interruptor que el de las llamadas), y
    los mensajes, las reacciones, las citas y los archivos van por el canal
    (`Cha7Core/P2PWire.swift`). `Cha7App/P2PChatView.swift` es la pantalla:
    la pagina del contacto (empezar, unirse, declinar, la privacidad y el
    camino a Nearby) y el chat. El boton del chat es el icono del P2P de
    la cabecera, y la lista de chats dice "Wants a P2P chat" o "P2P chat
    open", como el web. La linea que dice como acabo el ultimo P2P se ve
    en el chat, como la de las llamadas.
  - Adaptacion: la pagina del contacto y el chat son la misma ventana
    (el web los tiene separados), y el menu de la burbuja es el del sistema
    (el web tiene uno de dos columnas).
  - Privacidad: el servidor solo avisa; los mensajes y los archivos no
    pasan por el.

- [x] **Los archivos por el canal P2P (y por el de Nearby).**
  - Web: `lib/p2pwire.ts` (el fotograma `file`, los trozos binarios de
    16 KB y el conjunto del archivo), hasta 25 MB.
  - Native: hecho. `Cha7Core/P2PWire.swift` tiene el fotograma `file`, el
    troceado de 16 KB y el conjunto del archivo (`P2PFileAdd`), con los
    limites del web (25 MB). `Cha7App/NearFiles.swift` lo lleva por el
    canal de datos: el archivo se prepara, se trocea y se manda, y al otro
    lado se vuelve a armar. Los archivos se guardan en la carpeta de medios
    de este equipo y no pasan por el servidor. Con tests.
  - Privacidad: los trozos van por el canal de datos de la llamada, que
    WebRTC cifra; el archivo se arma en este equipo y no pasa por el
    servidor.

- [x] **Compartir la pantalla en una llamada.**
  - Web: `components/CallScreen.svelte` (el boton, solo en computadora) y
    `lib/callvideo.ts` (los limites de lo que se puede compartir).
  - Native: hecho. `Cha7App/ScreenShare.swift` captura la pantalla del
    sistema (ScreenCaptureKit) y la mete en la pista de video de la
    llamada, en el lugar de la camara (`RTC.swift`: `startScreenShare` y
    `stopScreenShare`); el boton "Share screen" esta en la pantalla de la
    llamada, y el otro lado ve la pantalla marcada con "Screen" (el
    fotograma `.cam(on:screen:)`). Los limites son los del web (1080p a 15
    pictures por segundo, 720p a 5 por un relay).
  - Lo que no se ha podido comprobar aqui: el permiso de "grabacion de
    pantalla" de macOS, que el sistema pide la primera vez y que este
    entorno no puede dar.
  - Privacidad: la pantalla va solo al otro lado de la llamada, por el
    mismo canal de video; el boton se apaga al terminar.

- [x] **El boton de altavoz** (elegir por donde sale el sonido).
  - Web: `components/CallScreen.svelte`.
  - Native: `Sources/Cha7App/AudioOutput.swift` (los dispositivos de
    salida del sistema, con CoreAudio) y el boton en las dos pantallas de
    llamada (la de dos personas y la del grupo). En un Mac no hay salida
    por llamada: se cambia la salida del sistema, asi que lo oyen tambien
    las demas apps.
  - Privacidad: solo cambia por donde sale el sonido en este equipo; no se
    manda nada.

- [x] **La luz de la llamada.**
  - Web: `lib/ringlight.ts` (un marco de color plano alrededor de la
    pantalla que ilumina la cara, con el aviso "Too dark?"). Nada sale
    del dispositivo.
  - Native: `Sources/Cha7Core/RingLight.swift` (las cuentas, las mismas
    del web, con sus vectores en el test) y `Sources/Cha7App/CallView.swift` (el
    marco, el boton y los ajustes de brillo y calidez). El brillo y la
    calidez se guardan en los ajustes del sistema, como el web en el
    localStorage.
  - Privacidad: es un marco de color en esta pantalla; no sale nada del
    dispositivo.
  - Left: la luz no se atenua alrededor del puntero (el web la desvanece),
    y el aviso "Too dark?" no tiene la imagen propia que medir (falta el
    video en pantalla).

- [x] **Las notas que faltan en la llamada de un grupo.**
  - Web: `lib/groupcall.svelte.ts` (`nosend`, `norelay` y `nomic`: las
    lineas que dicen por que se cayo una llamada) y los eventos de
    microfono.
  - Native: `Sources/Cha7App/GroupCalls.swift` (las tres lineas y las
    condiciones que las producen: sin microfono, sin relay, sin poder
    avisar) y `Sources/Cha7App/ChatView.swift` (la linea en el chat del
    grupo, con la cruz que la quita). La llamada de dos personas tiene
    las suyas propias, con los textos del web.
  - Privacidad: la nota dice por que se cayo (sin microfono, sin relay) y
    no sale del dispositivo.
  - Left: el aviso de microfono que el web da cuando el sistema se lleva
    el microfono en mitad de la llamada: aqui se mira el permiso del
    sistema, que es lo mas parecido que hay en macOS
    (`Sources/Cha7App/MicWatcher.swift`).

- [x] **Los mensajes con estrella.**
  - Web: `lib/db.ts` (la columna) y `lib/chats.svelte.ts` (la lista).
  - Native: la columna, el payload y el modelo ya estaban; lo que faltaba
    era la consulta y su test: `Store.listStarred(peer)` (las de ese chat,
    las mas nuevas primero, las borradas fuera) y
    `AppModel.starredMessages(peer)`, con test. La **pantalla** no se hace, y
    no es un hueco: el web tampoco la tiene. Su `starred(peer)` no lo llama
    ningun componente (el unico sitio donde se nombra la estrella es el
    texto del almacenamiento), asi que una pantalla aqui seria una funcion
    de mas y no un 1:1.
  - Privacidad: la estrella es de este equipo; el web tampoco la envia al
    servidor (la lista esta solo en la base local).

- [x] **Los adjuntos de una importacion.**
  - Web: `lib/importer.ts`.
  - Native: hecho. Las fotos y los audios que estan en el zip se guardan: el
    archivo se escribe en la carpeta de medios de este equipo y la fila es
    una de medios (`Importer.importedMedia` en `Cha7Core/Importer.swift`).
    El video y el resto se quedan como una nota que dice lo que el export
    dejo fuera, como el web. Un mensaje importado lleva el campo `imported`
    (con el nombre de la fuente), asi que editar o borrar uno mio no
    llega al servidor por un mensaje que el servidor nunca vio. Con tests.
  - Privacidad: los ficheros se suben al buzon cifrado como cualquier
    adjunto; el servidor solo guarda el cifrado.

- [x] **El video de las llamadas no se dibuja.**
  - Web: `components/CallScreen.svelte` (su camara grande, la mia
    pequena en una esquina, y el boton de compartir la pantalla).
  - Native: hecho. `Cha7App/CallVideoViews.swift` dibuja la pista de video
    con el renderer del framework (`RTCMTLNSVideoView`): la de ellos grande
    y la mia en una esquina, como el web. `RTC.swift` expone las dos
    pistas (`localVideoTrack` y `remoteVideoTrack`) y la pantalla de la
    llamada las dibuja (`CallView.swift`).
  - Privacidad: el video va por el canal de la llamada, que WebRTC cifra
    punto a punto; en un Mac no sale nada de la pantalla.

- [x] **El destino de compartir.**
  - Web: `lib/sharein.ts` y el `share_target` del manifiesto: otra
    aplicacion puede mandar una foto a cha7.
  - Native: hecho. `Cha7Share` es la extension de compartir (un target
    nuevo, con su `Info.plist` y su `NSExtension`): recibe los archivos, el
    texto y el enlace, los deja en la carpeta que la app y la extension
    comparten, y abre la app. `Cha7Core/Share.swift` es la parte pura (el
    texto del mensaje y la nota del share, con sus reglas) y
    `Cha7App/AppModel+Share.swift` con `Cha7App/ShareInView.swift` son la
    parte de la app: lo que se compartio espera a que se elija un chat, y
    ahi el texto es el mensaje y los archivos los que estan esperando, sin
    que se envie nada hasta que se pulse Send (el web's `ShareTo`).
  - Adaptacion: la carpeta compartida es la de la app cuando la firma no
    lleva el permiso del grupo (`group.com.cha7.shared`), que necesita un
    perfil de provisioning; con el perfil, es el grupo de los dos. Sin ese
    perfil la extension no se puede probar aqui.
  - Privacidad: la extension le pasa el archivo a la app, que lo sube
    cifrado; el servidor nunca ve el archivo en claro.

- [x] **El panel de admin del web (los ajustes del servidor, los miembros y las invitaciones abiertas).**
  - Web: la pestana "Me > Admin" de `web/src/components/Home.svelte`, con
    los 16 ajustes y sus rangos en `shared/src/config.ts` y las llamadas
    `serverConfig`, `listMembers`, `removeMember`, `listInvites` y
    `deleteInvite` de `web/src/lib/api.ts`.
  - Native: hecho. `Cha7Core/AdminConfig.swift` es el catalogo (los seis
    grupos, las etiquetas, las unidades, las pistas y el rango de cada
    ajuste, y el rango que el panel muestra es el que el clamp de
    `ServerConfig.parse` da). `Cha7App/AdminView.swift` es la pantalla (la
    tarjeta de uso, los ajustes, los miembros y las invitaciones
    pendientes) y `Cha7App/AppModel+Admin.swift` esta detras (las llamadas
    al registro, los nombres que el admin da a los miembros y lo que se
    guarda en este equipo). La entrada es la tarjeta "Admin" de Ajustes,
    que solo sale para la cuenta del admin, como en el web.
  - Adaptacion: en el web la pantalla es una pestana mas de "Me"; aqui es
    una ventana propia, como la de los dispositivos, porque el panel lleva
    16 ajustes, la lista de miembros y la de invitaciones.
  - Privacidad: los nombres que el admin da a los miembros se quedan en
    este equipo (la fila "memberLabels" de la base local), como en el web;
    el servidor solo ve claves.

- [x] **El enlace de invitacion del web ("Me > Invite").**
  - Web: la pestana "Invite someone" de `web/src/components/Home.svelte` y
    `createInvite` de `web/src/lib/api.ts`, con `inviteRedeem` e
    `inviteProof` de `shared/src/membership.ts`.
  - Native: hecho. `Cha7App/AppModel+Invite.swift` hace el enlace: el token
    se genera aqui y nunca sale (el registro solo recibe su hash, con
    `Membership.inviteHash`), la prueba que reconoce el "hola" del miembro
    nuevo se guarda en la fila "myInvites" (la misma del web, y la que el
    planificador ya mira), y el fragmento lleva el token y mi contacto
    (`Membership.inviteFragment`). La tarjeta "Invite someone" de Ajustes
    lo crea, lo muestra y lo copia.
  - Adaptacion: el enlace apunta al servidor que la app tiene configurado
    (el mismo origen que usa el enlace de contacto), que es donde vive el
    cliente web; un Mac no puede registrar un manejador de URL, asi que el
    enlace se abre en el navegador o se pega en la app.
  - Privacidad: al servidor solo va el hash del token, nunca el token.

## 4. Debts — not features

- [x] **The settings screen promised encryption at rest.** The text changed:
  Ajustes now says that the window is covered while the lock is on. And the
  local database is now encrypted like the web's: `Cha7Core/DbCrypto.swift`
  and `Store.setDbKey`/`recryptAll` seal the rows with XChaCha20-Poly1305
  while the lock is on, and open them again when it is taken off (the
  plaintext never reaches the file: the seal happens inside SQLite's own
  triggers).

- [x] **The clock's refusal counter is wired into the app.**
  `Cha7Core/Refusals.swift` counts the 401s of the requests this device
  signed, `Net.perform` feeds it, and after five in a row the requests the
  app makes by itself (the key lookups) wait a quarter of an hour. A person
  doing something (coming back to the app) makes it try at once.

## 5. Los doce huecos de la matriz de paridad (cerrados)

La matriz **[PARITY.md](PARITY.md)** (128 filas: los 126 modulos del web, mas
`main.ts` y `app.css`) encontro doce huecos reales, todos comprobados uno por
uno en el codigo de los dos lados. Los doce estan cerrados:

- [x] **El GIF animado.** `Cha7Core/Gif.swift` (con tests): sale con sus bytes
  si cabe (mas de un fotograma y 4096 px de lado), como el web.
- [x] **La foto de perfil en la lista de chats.** `ChatListView.swift`: el
  avatar es la foto cuando la hay, y la inicial cuando no.
- [x] **Las dos marcas de la fila**: el reloj de los mensajes que se borran y
  la insignia `@` de los grupos que te nombran.
- [x] **Las menciones resaltadas** en el texto (`BlocksView.swift`).
- [x] **El visor de fotos**: zoom, arrastre y las flechas de album ("2 / 5").
- [x] **La galeria del chat**: las cinco pestanas (Photos, Videos, Audio,
  Files, Links) y la limpieza por chat.
- [x] **Los dos estados del fichero** ("Removed from this device" y "Asked your
  other devices..."), con el mecanismo que lo pide a los otros dispositivos
  (el frame `sync` `want`).
- [x] **Quien abrio una vista de un solo uso** ("Opened 2/4").
- [x] **La cola de los controles**: una reaccion, una edicion o un borrado que
  no sale se reintenta solo, y puede reemplazar lo que ya estaba encolado.
- [x] **La notificacion local que abre el chat** (`AppModel+Notifications.swift`).
- [x] **El desbloqueo biometrico de la app** (`AppModel+LockBiometrics.swift`):
  el secreto en el llavero del sistema, detras del dedo, y el estado de copia
  vieja con las palabras del web.
- [x] **El cifrado de la base local en reposo** (`Cha7Core/DbCrypto.swift`,
  `Store.setDbKey`/`recryptAll` y `MediaStore.setDbKey`/`recryptAll`): las
  filas **y los archivos de medios** (las fotos y los videos de la carpeta de
  medios de este equipo) se sellan con XChaCha20-Poly1305 mientras el cierre
  esta puesto, y se abren otra vez al quitarlo. El archivo en disco lleva la
  marca `cha7m1` que dice que esta sellado, y sin la clave no se abre: lo
  mismo que el web con `sealMedia`. El caso de quitar el cierre tambien esta
  cableado como el web (`mig: 'off'`): el registro dice primero que se esta
  quitando, un cierre a medias lo termina el siguiente desbloqueo (avisando
  al servidor), y el estado de la migracion se ve con su barra y su
  `Try again`.
- [x] **La segunda auditoria de pantallas** (los 35 componentes del web
  contra las vistas nativas, con dos workers de solo lectura): 25 diferencias
  reales, todas cerradas. La lista esta en `PARITY.md` §4.1 bis.

Lo que queda de la lista es el push, que esta abierto **a proposito** (lo
decidio el usuario).

## Done

- [x] The account's seed in the Keychain (`Account.swift`, `KeychainSeeds`).
- [x] The seed behind the fingerprint (`Biometrics.swift`, `SeedGate`,
      `SeedGrant`): the system asks for the finger (or the face, or the
      password of the Mac) and the answer is what the Keychain gets, so the
      person never types the password of the Mac for cha7. A finger that is
      not put on is not a lost account: the app waits and asks again
      (`FingerprintView.swift`).
- [x] The Keychain item written once per identity, not once per build
      (`KeychainItem.identityFingerprint`): the item belongs to the
      certificate the app is signed with, and that does not change with
      every build, so the Mac is not asked for its password after every
      change of the code.

- [x] The safety number and its QR (`Safety.swift`, `SafetyNumberView.swift`).
- [x] The clock corrected by the server (`Clock.swift`, `AppModel+Clock.swift`).
- [x] The export of a chat, the text size, the QR of the contact link, the
      auto-download, the disappearing-messages timer, the devices, the device
      link, the archive, the location, the contact card, the date picker, the
      connection log, the switcher, the gallery.
- [x] The profile photo, the photo editor, the account deletion, the import,
      the voice notes.
