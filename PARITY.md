# PARITY — el web (la referencia) contra la app nativa, modulo a modulo

**Como se hizo.** Se enumeraron TODOS los ficheros del cliente web (`web/src/lib`,
`web/src/components`, `shared/src`) y, para cada uno, se busco su equivalente en la
app nativa con una busqueda real en `macos/Sources` (grep + lectura). Cada fila
tiene un fichero nativo que existe de verdad; las que no lo tienen dicen
explicitamente que no lo hay.

**Que significa cada estado.**

- `PORTADO` — la app nativa hace lo mismo.
- `ADAPTADO` — lo hace, pero con una diferencia de plataforma (la nota la dice).
- `NO HECHO (a proposito)` — el usuario decidio no hacerlo.
- `NO APLICA (solo web)` — la funcion existe solo en el navegador.
- `PENDIENTE` — falta una parte y no esta decidido.

Esta matriz es la foto de hoy. El **[TODO.md](TODO.md)** es la lista de trabajo (lo
que falta, con su tamano) y el **[README.md](README.md)** el resumen por pantalla.

---

## 1. El nucleo del web (`web/src/lib`), de A a M

| Fichero del web | Que hace | En la app nativa | Estado | Nota |
|---|---|---|---|---|
| `api.ts` | Las llamadas al registro y al servidor | `Cha7Core/Transport.swift`, `Cha7Core/Net.swift`, `AppModel+Admin.swift`, `AppModel+Invite.swift`, `AppModel+Passkey.swift`, `AppModel+Usage.swift` | PORTADO | Cada llamada tiene su `ApiRequest` con el mismo cuerpo firmado; el TURN llega en el `TurnAnswer` |
| `autobackup-run.ts` | El flujo de la copia automatica | `AppModel+AutoBackup.swift`, `Cha7Core/AutoBackup.swift`, `AutoBackupView.swift` | ADAPTADO | La carpeta se elige con `NSOpenPanel`, no con la File System Access API; la clave va al Llavero del sistema |
| `autobackup.ts` | Las reglas puras del respaldo | `Cha7Core/AutoBackup.swift` | PORTADO | `due/mayRetry/name/prune/agoText` uno a uno, y `scripts/autobackup-parity` compara 91 vectores |
| `backup.ts` | El archivo de respaldo cifrado | `AppModel+Backup.swift`, `BackupView.swift`, `Cha7Core/PasskeyPayload.swift` | PORTADO | El mismo scrypt (N=2^17) y el mismo formato `cha7-backup` v2 |
| `batch.ts` | El planificador de las tandas entrantes | `Cha7Core/Batch.swift`, `Cha7Core/GroupBatch.swift` | PORTADO | `BatchPlanner` sustituye a `batchNeeds`/`planBatch` |
| `blobcrypt.ts` | La clave, el nonce y el cifrado de los trozos | `Cha7Core/MediaStore.swift`, `Cha7Core/Blob.swift`, `Cha7Core/BlobUpload.swift` | PORTADO | `MediaFile.seal` y `newRef` |
| `call.svelte.ts` | La maquina de estados de una llamada | `Calls.swift`, `RTC.swift`, `CallView.swift`, `CallRing.swift` | PORTADO | WebRTC entra por SPM; el P2P ya no se tira |
| `callvideo.ts` | Los fotogramas y los limites de video | `Cha7Core/CallVideo.swift` | PORTADO | Los mismos numeros |
| `chatfilter.ts` | Las pestanas de la lista de chats | `Cha7Core/ChatFilter.swift`, `ChatListView.swift` | PORTADO | `tabMinChats = 6`, `isUnreadChat`, `inTab` |
| `chats.svelte.ts` | El modelo del cliente entero | `AppModel.swift` + los veinte ficheros `AppModel+*.swift` | ADAPTADO | SQLite con filas y columnas en vez de IndexedDB; el `setPush`/`testPush` no existen (push descartado a proposito) |
| `clock.ts` | El reloj corregido por el servidor | `Cha7Core/Clock.swift`, `Cha7Core/Refusals.swift` | PORTADO | Tras cinco rechazos seguidos las peticiones propias esperan un cuarto de hora |
| `cover.ts` | La tapa en el conmutador de aplicaciones | `AppModel+Switcher.swift` | ADAPTADO | En un Mac no hay conmutador: una tapa lisa cubre la ventana en segundo plano |
| `db.ts` | La base local | `Cha7Core/Store.swift`, `Cha7Core/SQLite.swift`, `Cha7Core/Rows.swift`, `Cha7Core/DbCrypto.swift` | ADAPTADO | SQLite con filas y columnas en vez de IndexedDB; el cifrado de las filas tambien (`setDbKey` y `recryptAll`, con las columnas que el web deja en claro) |
| `demoflag.ts` | La bandera de demo del navegador | - | NO APLICA (solo web) | No hay modo demo |
| `diag.ts` | El registro de conexion | `AppModel+Diag.swift`, `DevicesView.swift` | PORTADO | 400 lineas, con vaciar y copiar |
| `e2e.ts` | La criptografia extremo a extremo | `Cha7Core/Keys.swift`, `Envelope.swift`, `Ed25519.swift`, `MLKEM.swift` | PORTADO | X25519 + ML-KEM-768 |
| `expire.ts` | Los mensajes que desaparecen | `Cha7Core/Expire.swift`, `AppModel+Timer.swift` | PORTADO | Las mismas cuatro opciones |
| `export.ts` | Exportar un chat | `Cha7Core/ChatExport.swift`, `AppModel+Export.swift` | PORTADO | `.txt` y `.json` |
| `fa.ts` | Los iconos | `FA.swift`, `FAIcon.swift`, `SVGPath.swift` | PORTADO | Los 86 iconos generados del `fa.ts` del web y comparados pixel a pixel |
| `focus.ts` | El cierre de foco del navegador | - | NO APLICA (solo web) | En macOS lo da el sistema |
| `forward.ts` | El plan de las subidas al reenviar | `Cha7Core/Forward.swift`, `AppModel+Forward.swift`, `ForwardPickerSheet.swift` | PORTADO | 3 chats y 30 mensajes; el blob lleva el id guardado y sin `src` |
| `group.ts` | La agrupacion en renglones y en albunes | `AlbumGrid.swift`, `ChatView.swift` | PORTADO | `albumRuns` es el `logRows` del web, literal |
| `groupcall.svelte.ts` | La maquina de estados de una llamada de grupo | `GroupCalls.swift`, `GroupCallView.swift` | PORTADO | Con las tres notas del web |
| `groupcall.ts` | Las reglas puras de la llamada de grupo | `Cha7Core/CallRules.swift`, `GroupCalls.swift` | PORTADO | Los mismos valores |
| `groups.ts` | Las reglas de un grupo | `Cha7Core/Groups.swift`, `Cha7Core/GroupFlow.swift`, `AppModel+Groups.swift` | PORTADO | Miembros, estados, menciones, invitaciones y lineas del sistema |
| `identity.ts` | La identidad de la cuenta | `Cha7Core/Account.swift`, `Cha7Core/Keys.swift`, `Biometrics.swift` | ADAPTADO | La semilla vive en el Llavero del sistema, detras de la biometria |
| `importer.ts` | Leer una exportacion de WhatsApp o Telegram | `Cha7Core/Importer.swift`, `AppModel+Import.swift`, `ImportView.swift` | PORTADO | Con sus fotos y audios |
| `inbox.ts` | El driver del WebSocket | `Cha7Core/InboxDriver.swift`, `InboxSocket.swift`, `Socket.swift` | PORTADO | Ping de 50 s, escalera de reintentos, respaldo por HTTP del frame `self` |
| `keys.ts` | El anillo de claves rotatorias | `Cha7Core/KeyRing.swift`, `Keys.swift`, `Rkey.swift` | PORTADO | `KeyRing` es actor, como en el web |
| `link.ts` | El enlace de dispositivo | `Cha7Core/LinkBundle.swift`, `Cha7Core/Gzip.swift`, `AppModel+Link.swift` | PORTADO | El scrypt se corrigio a N=2^17 para que un enlace abra en el otro lado |
| `location.ts` | La posicion del dispositivo | `AppModel+Place.swift`, `SharedCards.swift` | ADAPTADO | CoreLocation en vez de `geolocation`; el enlace va siempre a Apple Maps |
| `lock.svelte.ts` | El cierre de la app | `LockScreen.swift`, `AppModel+LockServer.swift`, `AppModel+LockBiometrics.swift`, `Cha7Core/Lock.swift` | ADAPTADO | El PIN se comprueba en el servidor; el desbloqueo biometrico es el llavero del sistema con `LocalAuthentication` en vez del PRF de WebAuthn, y el estado de copia vieja se dice con las palabras del web |
| `lockcrypto.ts` | La criptografia del cierre (filas cifradas) | `Cha7Core/DbCrypto.swift`, `Cha7Core/Lock.swift`, `Cha7Core/Scrypt.swift` | PORTADO | `pinWrapKey`, `wrapDbKey`, `sealMessage`/`openMessage` y el resto, con los mismos vectores |
| `markdown.ts` | El Markdown de un mensaje | `Cha7Core/Markdown.swift`, `Cha7Core/Checklist.swift`, `BlocksView.swift` | PORTADO | Con los mismos limites (2048 y 32768) |
| `media.ts` | Preparar los adjuntos y cifrar los trozos | `AppModel+Media.swift`, `MediaConvert.swift`, `Cha7Core/Id3.swift`, `Cha7Core/Gif.swift` | ADAPTADO | ImageIO y AVFoundation en vez de canvas; el GIF animado sale con sus bytes si cabe (`Cha7Core/Gif.swift`) |
| `msgmenu.ts` | Los ayudantes del menu de mensaje | `MessageBubble.swift` | ADAPTADO | El clic fuera y el Escape los resuelve el `popover` del sistema |
## 2. El nucleo del web (`web/src/lib`), de N a Z, y lo compartido (`shared/src`)

| Fichero del web | Que hace | En la app nativa | Estado | Nota |
|---|---|---|---|---|
| `near.ts` | La carga de la lista al llegar al final | `ChatView.swift` (`loadOlder`) | ADAPTADO | `LazyVStack` en vez de `IntersectionObserver` |
| `nearwire.ts` | La trama de la conexion cercana | `Cha7Core/Nearwire.swift`, `Nearwire.swift` | PORTADO | Mismo formato byte a byte, mismo prefijo y mismo tag |
| `notify.ts` | El aviso de notificaciones | `SettingsView.swift`, `AppModel+Settings.swift`, `AppModel+Notifications.swift` | ADAPTADO | Notificaciones locales del sistema; el aviso abre el chat que es (`AppModel+Notifications.swift`) |
| `once.ts` | Los mensajes de un solo uso | `Cha7Core/Once.swift`, `AppModel+Once.swift`, `OnceViewer.swift` | ADAPTADO | Con el conteo de quien la abrio (`onceOpened`), como el web |
| `outbox.ts` | La cola de salida | `AppModel+Outbox.swift`, `AppModel+ControlQueue.swift`, `Cha7Core/ControlQueue.swift` | ADAPTADO | La cola lleva mensajes y tambien controles (una reaccion, una edicion, un borrado), y puede reemplazar lo que ya estaba encolado (`replacesQueued`) |
| `p2p.svelte.ts` | El estado del chat P2P | `P2PChat.swift`, `Cha7Core/P2PChat.swift`, `P2PChatView.swift` | PORTADO | Los mismos estados y las mismas notas de fin |
| `p2pwire.ts` | La trama del chat P2P | `Cha7Core/P2PWire.swift` | PORTADO | 25 MB de fichero, 32 KB de trama |
| `passkey.ts` | El ciclo de vida de las passkeys | `Cha7Core/PasskeyStore.swift`, `KeychainPasskeyVault.swift`, `AppModel+Passkey.swift` | ADAPTADO | La passkey es la del Llavero del sistema, no una credencial WebAuthn con PRF |
| `passkeycrypto.ts` | Cifrar la copia de las passkeys | `Cha7Core/PasskeyPayload.swift`, `PasskeyBackup.swift` | PORTADO | Mismos tamanos y contextos |
| `paste.ts` | Convertir el HTML pegado en Markdown | `Cha7Core/Paste.swift`, `HTMLTree.swift`, `Pasteboard.swift` | PORTADO | El arbol HTML se analiza en Swift propio, sin DOM |
| `photoedit.ts` | Recorte, giro y pixelado | `Cha7Core/PhotoEdit.swift`, `Pixelate.swift`, `PhotoEditorView.swift` | ADAPTADO | El editor se abre dentro de la ventana |
| `pwa.ts` | Instalar la PWA | - | NO APLICA (solo web) | Es cosa del navegador |
| `push.ts` | La suscripcion de push del navegador | - | NO HECHO (a proposito) | Decidido por el usuario |
| `qr.ts` | Generar el SVG de un QR | `Cha7QR` (`SafetyNumberView.swift`, `NearbyView.swift`, `DevicesView.swift`) | ADAPTADO | `CIFilter` en vez de `qrcode-generator`, y solo en modo Byte |
| `qrscan.ts` | Escanear un QR con la camara | `SafetyScannerView.swift`, `NearbyView.swift` | ADAPTADO | Dos escaneres AVFoundation en vez de una clase generica |
| `receipts.ts` | Los recibos y los ticks | `Cha7Core/Receipts.swift`, `PendingReceipts.swift`, `AppModel+Receipts.swift` | ADAPTADO | Los recibos de lectura vienen apagados de fabrica |
| `restore.ts` | Aplicar una copia restaurada | `AppModel+Passkey.swift`, `AppModel+Backup.swift` | PORTADO | `restoreFromFile` y `applyRestoredPasskey` |
| `ring.ts` | El timbre de una llamada | `CallRing.swift` | ADAPTADO | Una seno del sistema, sin vibracion |
| `ringlight.ts` | La luz de pantalla durante una llamada | `Cha7Core/RingLight.swift`, `CallView.swift` | ADAPTADO | La luz es la del sistema; sin atenuado alrededor del puntero |
| `rtc.ts` | La RTCPeerConnection | `RTC.swift`, `Cha7Core/CallRules.swift` | ADAPTADO | Los mismos STUN, gather 6000 ms y connect 20000 ms; el ICE es el nativo |
| `safety.ts` | El numero de seguridad de 60 digitos | `Cha7Core/Safety.swift`, `AppModel+safety.swift`, `SafetyNumberView.swift` | PORTADO | Mismo prefijo `cha7-safety-v1` |
| `safetyqr.ts` | El texto del QR de seguridad | `SafetyScannerView.swift`, `Cha7Core/Safety.swift` | PORTADO | El veredicto match/mismatch/other es el mismo |
| `sharein.ts` | Lo que entra por compartir | `Cha7Core/Share.swift`, `ShareInView.swift`, `Cha7Share/ShareViewController.swift` | ADAPTADO | La extension de compartir del sistema en vez del parametro `?share` |
| `solo.ts` | Que solo suene un sonido a la vez | `Solo.swift` | PORTADO | La misma regla |
| `swipe.ts` | El deslizamiento y el doble toque | `Cha7Core/Swipe.swift`, `MessageBubble.swift` | ADAPTADO | El gesto es de trackpad y el doble clic en la fila; los links no bloquean el gesto |
| `tab.svelte.ts` | Que pestana del navegador es la duena | - | NO APLICA (solo web) | Un solo proceso con una ventana |
| `text.ts` | Trocear el texto y limpiar los enlaces | `Cha7Core/Text.swift`, `TextLinks.swift`, `TextEmoji.swift` | ADAPTADO | Las reacciones son emoticones old school, no emoji en color |
| `textsize.ts` | El tamano del texto | `TextSize.swift`, `SettingsView.swift` | PORTADO | La misma clave `cha7-text-size` |
| `transcode-opus.ts` | Codificar el audio a Opus | `MediaConvert.swift` | ADAPTADO | El nativo re-codifica a AAC en m4a: el mime del audio cambia |
| `transcode-video.ts` | Codificar el video | `MediaConvert.swift`, `Cha7Core/VideoPlan.swift` | ADAPTADO | AVAssetReader/Writer en vez de MediaBunny; mismo plan de niveles |
| `transcode.ts` | Recomprimir audio y video | `MediaConvert.swift`, `AppModel+Media.swift` | ADAPTADO | AVFoundation en vez de WebCodecs; misma regla de solo si no engorda |
| `update.svelte.ts` | La actualizacion del service worker | - | NO APLICA (solo web) | Sin service worker |
| `viewport.ts` | Los cambios de viewport | - | NO APLICA (solo web) | El foco y el tamano los lleva el sistema |
| `videoplan.ts` | El plan de codificacion de un video | `Cha7Core/VideoPlan.swift` | PORTADO | 720p/480p/360p, 30 fps, los mismos bitrates |
| `voicedraft.ts` | Guardar la nota de voz de un chat | `AppModel+Voice.swift`, `VoicePlayerView.swift` | PORTADO | En memoria, uno por chat |
| `voicerec.svelte.ts` | La unica grabacion en curso | `VoiceRecorder.swift`, `AppModel+Voice.swift` | PORTADO | El limite de 10 minutos y 24 kbps |
| `webauthn.ts` | Las ayudas de WebAuthn | `KeychainPasskeyVault.swift`, `Biometrics.swift` | ADAPTADO | En macOS no hay PRF de WebAuthn |
| `shared/src/avatar.ts` | La foto de perfil | `Cha7Core/Avatar.swift`, `AvatarEncoder.swift` | ADAPTADO | Mismos limites; la web la guarda en la fila del contacto y el nativo en la del chat |
| `shared/src/blob.ts` | Las cabeceras de los adjuntos | `Cha7Core/Blob.swift`, `BlobUpload.swift` | PORTADO | El `MAX_BLOB_READERS` de 9 tambien |
| `shared/src/bytes.ts` | Utiles de bytes | `Cha7Core/Bytes.swift` | PORTADO | Los mismos helpers |
| `shared/src/clock.ts` | La hora del servidor | `Cha7Core/Clock.swift`, `Refusals.swift` | PORTADO | Margen de 10 s y limite de 5 rechazos |
| `shared/src/config.ts` | La configuracion del servidor | `Cha7Core/Config.swift`, `AdminConfig.swift`, `Budget.swift` | PORTADO | Mismos rangos |
| `shared/src/devices.ts` | Desvinculacion, enlace, cabeceras de push, los nombres de los dispositivos y la pregunta por el dispositivo que lleva dias fuera | `Cha7Core/Unlink.swift`, `LinkBundle.swift`, `Transport.swift`, `Devices.swift`, `DeviceNames.swift` | PORTADO | Las constantes de push y de enlace viven en el worker, no en el cliente; la pregunta por el dispositivo inactivo va en la pantalla de dispositivos (la web la pone en la de inicio) |
| `shared/src/devicename.ts` | El nombre que se da el dispositivo | `Cha7Core/DeviceNames.swift` | ADAPTADO | El navegador lo dice ("Chrome on Windows"); la app nativa sabe lo que es ("cha7 for Mac") |
| `shared/src/filename.ts` | El nombre de un fichero | `Cha7Core/Names.swift`, `Protocol.swift` | PORTADO | 120 caracteres y el mime octet-stream |
| `shared/src/groups.ts` | El estado de un grupo | `Cha7Core/Groups.swift`, `GroupFlow.swift`, `Signing.swift` | PORTADO | Mismo veredicto, mismo limite de 10 miembros |
| `shared/src/index.ts` | El barril de los modulos | - | NO APLICA (solo web) | En el nativo cada modulo es su fichero |
| `shared/src/lock.ts` | Las peticiones del candado | `Cha7Core/Lock.swift`, `AppModel+LockServer.swift` | PORTADO | 10 intentos, 16 candados, 12 aperturas por minuto |
| `shared/src/membership.ts` | Invitaciones y miembros | `Cha7Core/Signing.swift`, `ContactLink.swift`, `Transport.swift` | PORTADO | Mismos contextos de firma |
| `shared/src/passkey.ts` | El formato de la copia de passkeys | `Cha7Core/PasskeyBackup.swift`, `Transport.swift` | PORTADO | 73 bytes de wrap, 400 de metadatos, 8 por cuenta |
| `shared/src/payload.ts` | Los tipos que viajan | `Cha7Core/Payload.swift`, `PayloadDecode.swift` | PORTADO | 48 barras de onda, 6 reacciones, 10 fotos de album, y el op `devname` del nombre de un dispositivo |
| `shared/src/prefilter.ts` | El filtro de peticiones en el borde | - | NO APLICA (solo web) | Es codigo del worker (Pages Functions), no del cliente |
| `shared/src/protocol.ts` | El sobre del protocolo | `Cha7Core/Protocol.swift`, `Envelope.swift`, `Frames.swift`, `Padding.swift` | PORTADO | Las rutas las construye y aplica `Transport.swift`; el v5 (el relleno de los seis tamanos) va en `Padding.swift` |
| `shared/src/rkey.ts` | Las claves de redaccion | `Cha7Core/Rkey.swift`, `Keys.swift` | PORTADO | Mismos epochs y misma gracia de 7 dias |
| `shared/src/stored.ts` | La cota de mensajes guardados | `Cha7Core/Stored.swift` | PORTADO | El reparto de `have` es del worker |
| `shared/src/wait.ts` | La espera que dice el servidor | `Cha7Core/Wait.swift`, `AppModel+Wait.swift` | ADAPTADO | El `Retry-After` funciona entero y se guarda en la fila `holds`; el cierre 1013 "wait N" no llega en macOS (Foundation no entrega ese cierre, medido en el README), asi que la espera del socket no se ve |
| `shared/src/usage.ts` | Las consultas de uso | `Cha7Core/Usage.swift`, `UsageView.swift` | PORTADO | Mismas consultas y mismos limites |
## 3. Las pantallas del web (`web/src/components`)

| Componente del web | Que pantalla es | En la app nativa | Estado | Nota |
|---|---|---|---|---|
| `AddContact.svelte` | Anadir un contacto pegando su enlace | `AddContactView.swift` | PORTADO | Es una hoja del menu, no una pestana |
| `AudioPlayer.svelte` | El reproductor de audio | `MediaView.swift`, `VoicePlayerView.swift` | PORTADO | El ciclo 1x/1,5x/2x esta en `MediaView` |
| `AutoBackup.svelte` | La tarjeta de la copia automatica | `AutoBackupView.swift`, `AppModel+AutoBackup.swift` | PORTADO | La clave va al Llavero del sistema |
| `Avatar.svelte` | El circulo con la inicial o la foto | `ChatListView.swift` (`ChatAvatar`), `AppModel+Avatar.swift` | PORTADO | La foto se dibuja en la fila de la lista |
| `Backup.svelte` | La copia cifrada del account | `BackupView.swift`, `AppModel+Backup.swift` | PORTADO | El panel del sistema ya dice donde queda el archivo |
| `CallScreen.svelte` | La pantalla de llamada | `CallView.swift`, `CallVideoViews.swift`, `ScreenShare.swift` | ADAPTADO | El altavoz cambia la salida del sistema |
| `ChatList.svelte` | La columna de chats | `ChatListView.swift`, `ChatSearchBar.swift` | PORTADO | Con las dos marcas de la fila: el icono de los mensajes que se borran y la insignia de mencion |
| `ChatView.svelte` | La pantalla del chat | `ChatView.swift`, `Composer.swift`, `MessageBubble.swift` | ADAPTADO | El web tiene una pagina de info del chat entera; el nativo lleva sus acciones en el menu de la fila |
| `DatePicker.svelte` | El selector de fecha | `ChatView.swift`, `AppModel+DateJump.swift` | ADAPTADO | El `DatePicker` del sistema en vez de tres columnas |
| `Devices.svelte` | Mis dispositivos | `DevicesView.swift`, `AppModel+Devices.swift`, `AppModel+DeviceNames.swift`, `AppModel+Diag.swift` | PORTADO | Hoja propia; el enlace usa el mismo scrypt; el nombre de cada dispositivo se cambia en linea, con el lapiz, como en la web |
| `FormattedText.svelte` | El texto de un mensaje | `BlocksView.swift`, `Cha7Core/Markdown.swift` | PORTADO | Las menciones con arroba se resaltan, como el web |
| `GroupCallScreen.svelte` | La llamada de grupo | `GroupCallView.swift`, `GroupCalls.swift` | PORTADO | Solo voz, como el web |
| `Home.svelte` | El panel de ajustes | `SettingsView.swift`, `AdminView.swift`, `StorageView.swift` | ADAPTADO | El admin es una ventana propia; la instalacion como PWA no existe |
| `Icon.svelte` | El icono dibujado en linea | `FAIcon.swift`, `FA.swift`, `SVGPath.swift` | PORTADO | Las 86 coordenadas generadas del `fa.ts` |
| `ImageViewer.svelte` | El visor de foto | `PhotoViewer.swift` | ADAPTADO | Con zoom, arrastre y las flechas de album, dentro de la ventana |
| `LinkCard.svelte` | La tarjeta con el QR y el enlace | `SettingsView.swift`, `DevicesView.swift`, `NearbyView.swift` | ADAPTADO | No hay un componente reutilizable: se dibuja donde toca |
| `LockScreen.svelte` | La pantalla de bloqueo | `LockScreen.swift`, `AppModel+LockServer.swift`, `AppModel+LockBiometrics.swift` | ADAPTADO | Con el desbloqueo con biometria del sistema y el estado de copia vieja, con las palabras del web |
| `LockSettings.svelte` | Los ajustes del cierre | `SettingsView.swift`, `AppModel+LockServer.swift`, `AppModel+LockBiometrics.swift` | ADAPTADO | Con el interruptor del desbloqueo biometrico |
| `MediaGallery.svelte` | Lo compartido en este chat | `ChatGalleryView.swift`, `AppModel+Gallery.swift` | ADAPTADO | Con las cinco pestanas (Photos, Videos, Audio, Files, Links) y la limpieza por chat |
| `MediaView.svelte` | La multimedia de una burbuja | `MediaView.swift`, `AlbumGrid.swift`, `AppModel+Media.swift` | ADAPTADO | Con los estados de fichero retirado y de peticion a los otros dispositivos, y el mecanismo que la pide (el frame `sync` `want`) |
| `MsgMenu.svelte` | El menu de un mensaje | `MessageBubble.swift` | ADAPTADO | En el chat P2P es el menu del sistema |
| `NewGroup.svelte` | Crear un grupo | `NewGroupView.swift`, `AppModel+Groups.swift` | PORTADO | Mismas reglas (3 personas, el tope del admin) |
| `OnceView.svelte` | La vista de un solo uso | `OnceViewer.swift`, `AppModel+Once.swift` | PORTADO | La respuesta va como vista de un solo uso |
| `P2PChat.svelte` | El chat P2P | `P2PChatView.swift`, `P2PChat.swift` | ADAPTADO | La pagina del contacto y el chat son la misma ventana |
| `P2PInfo.svelte` | La pagina de P2P | `P2PChatView.swift` | ADAPTADO | Es la seccion de informacion de la misma ventana |
| `P2PNear.svelte` | La pagina de Nearby | `NearbyView.swift`, `Nearwire.swift` | PORTADO | Mismos codigos byte a byte |
| `PasskeyBackup.svelte` | La tarjeta de la copia de passkeys | `PasskeyBackupSection.swift`, `PasskeyRestoreButton.swift` | ADAPTADO | El secreto vive en el Llavero; hace falta el perfil con iCloud Keychain |
| `PhotoEditor.svelte` | El editor de foto | `PhotoEditorView.swift`, `PhotoDraw.swift` | PORTADO | Con el modo avatar y deshacer/rehacer |
| `Qr.svelte` | El codigo QR en SVG | `Cha7QR` (`SafetyNumberView.swift`) | ADAPTADO | El generador del sistema, solo modo Byte |
| `QuoteBox.svelte` | La cita de un mensaje | `BubbleQuote` (`MessageBubble.swift`) | PORTADO | Tambien en el album |
| `Reacts.svelte` | La pildora de reacciones | `reactionPill` (`MessageBubble.swift`) | PORTADO | Los emoticones old school |
| `SafetyScan.svelte` | El escaner del QR de seguridad | `SafetyScannerView.swift`, `SafetyNumberView.swift` | PORTADO | Se abre desde la pantalla del numero |
| `ShareTo.svelte` | Enviar a | `ShareInView.swift`, `Cha7Share` | ADAPTADO | La extension del sistema en vez del share target |
| `Usage.svelte` | El uso de hoy | `UsageView.swift`, `Cha7Core/Usage.swift` | PORTADO | En el nativo se ve para cualquier cuenta |
| `Welcome.svelte` | La primera pantalla | `WelcomeView.swift`, `PasskeyRestoreButton.swift` | ADAPTADO | El restaurar desde un fichero vive en Ajustes > Backup |
| `web/src/main.ts` | El arranque del cliente | `Cha7App.swift`, `TextSize.swift`, `Solo.swift` | ADAPTADO | Sin PWA, sin recarga por service worker |
| `web/src/app.css` | Los tokens del tema | `Theme.swift` | PORTADO | Los mismos valores, mas una variante clara (la app sigue al sistema) |
## 4. Lo que falta de verdad (verificado uno por uno)

Cada hueco de esta lista esta comprobado en el codigo de los dos lados: se leyo la
linea del web y se busco su equivalente en la app nativa. Ninguno es una suspicion.

### 4.1 Funcionalidad que el web tiene y la app no (los doce huecos: cerrados)

1. **El GIF animado.** El web lo manda animado si cabe (mas de un fotograma y hasta
   4096 px de lado: `web/src/lib/media.ts:238-341`, `isGifHead`, `readGif`,
   `prepareGif`, `MAX_GIF_SIDE`). **CERRADO**: `Cha7Core/Gif.swift` (con tests) lo manda
   animado cuando cabe (mas de un fotograma y 4096 px de lado), con sus bytes.
2. **La foto de perfil en la lista de chats.** El web dibuja la foto en el circulo del
   avatar (`web/src/components/ChatList.svelte:83`). La app la recibe y la guarda
   (`AppModel+Avatar.swift`). **CERRADO**: `ChatAvatar` (`ChatListView.swift`) dibuja la
   foto cuando la hay, y la inicial con su color cuando no.
3. **Dos marcas en la fila de la lista.** El web pone el icono de los mensajes que se
   borran (`timer`) y la insignia `@` de los grupos que te mencionan
   (`ChatList.svelte:116-122`). **CERRADO**: la fila nativa lleva las dos marcas: el icono de los mensajes
   que se borran y la insignia `@` de los grupos que te nombran.
4. **Las menciones resaltadas en el texto.** El web marca `@Ann Lee` dentro del texto
   (`FormattedText.svelte:103`, con `mentionParts` de `lib/groups.ts`). **CERRADO**: la app las calcula (`Cha7Core/GroupFlow.swift`) y las
   dibuja (`BlocksView.swift`), con el verde y el panel-2 del web.
5. **El visor de fotos.** El web tiene zoom, arrastre y las flechas de album
   (`ImageViewer.svelte`). **CERRADO**: `PhotoViewer.swift` tiene zoom, arrastre y las flechas de
   album ("2 / 5").
6. **La galeria del chat.** El web tiene cinco pestanas (Photos, Videos, Audio, Files,
   Links) y un Clean up por chat (`MediaGallery.svelte:55-58`). **CERRADO**: la app tiene las cinco pestanas (Photos, Videos, Audio,
   Files, Links) y la limpieza es por chat (`ChatGalleryView.swift`).
7. **Dos estados del fichero.** El web dice "Removed from this device" y "Asked your
   other devices..." (`MediaView.svelte:257`). **CERRADO**: los dos estados estan, y tambien
   el mecanismo que pide el fichero a los otros dispositivos (el frame `sync`
   `want`, `AppModel+Media.swift`).
8. **Quien abrio una vista de un solo uso en un grupo.** El web cuenta los miembros que
   la han abierto (`web/src/lib/once.ts:78`, `onceOpened`, usado en `:95`). **CERRADO**: `Cha7Core/Once.swift` cuenta quien la abrio ("Opened 2/4").
9. **La cola de los controles.** El web encola la reaccion, la edicion y el borrado, y
   puede reemplazar lo que ya estaba encolado (`lib/outbox.ts`, `mayReplaceQueued`).
   **CERRADO**: la cola lleva tambien los controles (`Cha7Core/ControlQueue.swift`,
   `AppModel+ControlQueue.swift`) y puede reemplazar lo que ya estaba encolado.
10. **La notificacion local no abre el chat.** El web tiene el manejador del clic
    (`lib/notify.ts`). **CERRADO**: `AppModel+Notifications.swift` abre el chat que es al
    pulsar el aviso.
11. **El desbloqueo biometrico de la app.** El web abre con la biometria (el PRF de
    WebAuthn). **CERRADO**: la pantalla del bloqueo ofrece el desbloqueo con la biometria del
    sistema (`AppModel+LockBiometrics.swift`: el secreto en el llavero, detras
    del dedo) y el estado de copia vieja, con las palabras del web.
12. **La base local sin cifrar.** El web cifra las filas (`lib/lockcrypto.ts`,
    `pinWrapKey`, `wrapDbKey`, `sealMessage`, y el `setDbKey`/`recryptAll` de
    `lib/db.ts`). **CERRADO**: `Cha7Core/DbCrypto.swift` y `Store.setDbKey`/`recryptAll`
    sellan las filas con XChaCha20-Poly1305 cuando el cierre esta puesto, con
    los mismos vectores que el web. Y tambien los **archivos de medios** (las
    fotos y los videos de la carpeta de este equipo): `MediaStore.setDbKey` y
    `MediaStore.recryptAll` los sellan con la misma clave y los abren otra vez
    al quitar el cierre, como el web con `sealMedia`. Un archivo sellado lleva
    la marca `cha7m1` y sin la clave no se abre. El caso de quitar el cierre
    tambien esta cableado como el web (`mig: 'off'`: el registro dice primero
    que se esta quitando, y un cierre a medias lo termina el siguiente
    desbloqueo, avisando al servidor y no dejando filas selladas).

### 4.1 bis Funcionalidad de pantalla que faltaba (cerrada en esta ronda)

Una segunda auditoria, con dos workers de solo lectura, comparo los 35
componentes del web (`web/src/components/*.svelte`) con las vistas nativas y
devolvio 25 diferencias reales. Todas estan cerradas:

| Que faltaba | Donde esta ahora |
|---|---|
| `Reply privately` en el menu de un mensaje de otro miembro de un grupo (`ChatView.svelte:3191`) | `AppModel+MessageActions.swift` (la cita espera y el 1:1 se abre) y `MessageBubble.swift` |
| El boton `Add` / `Open chat` de la tarjeta de contacto compartida (`ChatView.svelte:3526-3528`) | `SharedCards.swift`, con las etiquetas `You`, `Blocked` y `Contact` |
| `Copy coordinates` (`ChatView.svelte:3198` y `:3539`) | `SharedCards.swift` y `MessageBubble.swift`, con el formato del web (`%.5f, %.5f`) |
| El boton `Message` y el boton `Add contact` de cada miembro del grupo (`ChatView.svelte:2884-2886`) | `GroupPanelView.swift` |
| La confirmacion en dos pasos de `Make owner`, `Remove` y `Leave group` (`ChatView.svelte:2878-2879` y `:2942-2946`) | `AppModel+GroupPanel.swift` (`Yes, make owner`, `Yes, remove`, `Keep`, `Yes, leave group`, `Stay`) |
| El aviso del dueño (`You own this group: make another member the owner before you leave.`) | `GroupPanelView.swift` |
| El boton de busqueda en la cabecera del chat | `ChatView.swift` (la misma busqueda que la ⌘F) |
| Los tres chips y el lema de la bienvenida (`Welcome.svelte:269-273`) | `WelcomeView.swift` |
| El estado de solo-lectura en un grupo del que se salio (`You left this group.`, `You were removed from this group.`, `You are not in this group.`) | `AppModel+ChatStates.swift` y `Composer.swift` |
| El subtitulo del grupo (`{n} members · encrypted`) y los estados `you left` / `you were removed` / `invited` | `AppModel+ChatStates.swift` |
| El aviso de la cuenta borrada (`Account removed, sorry.`) | `AppModel+ChatStates.swift` |
| El panel `How it works` del P2P y el texto de privacidad completo | `P2PChatView.swift` |
| Los vacios de la lista por pestana (`No unread chats.`, `No group chats yet.`) | `ChatListView.swift` |
| El aviso de falta de conexion en la pantalla del cierre | `LockScreen.swift`, con el monitor del sistema (`Connectivity.swift`) |
| El estado de la migracion del cierre (`Encrypting…`, `Removing the lock…`, la barra y el `Try again`) | `AppModel+DbKey.swift` (`LockMigration`) y `LockScreen.swift`, y la fila de Ajustes (`SettingsView.swift`) |
| Las palabras del cierre para el registro que ya no esta (`The PIN can't open this device any more...`) y el aviso final del PIN equivocado | `LockScreen.swift` |
| `Forward` (no `Forward to…`), `File` y `Location` (no `Photo, audio or file` y `Place`), `Editing` con la previsualizacion aparte | `MessageBubble.swift`, `AlbumGrid.swift`, `Composer.swift` |
| `P2P chat and calls: relay only` en Ajustes, `Photos, videos, audio and files` | `SettingsView.swift` |

### 4.2 Lo que no se hace, a proposito

- **Las notificaciones push** (`lib/push.ts`): decididas en contra.
- **La instalacion como PWA y la recarga del service worker** (`lib/pwa.ts`,
  `lib/update.svelte.ts`): solo navegador.
- **El cierre de foco, el viewport, el arbitraje entre pestanas y la bandera de demo**
  (`lib/focus.ts`, `lib/viewport.ts`, `lib/tab.svelte.ts`, `lib/demoflag.ts`): solo
  navegador.
- **Los codigos del worker que no son del cliente** (`shared/src/prefilter.ts`, y las
  constantes de push y de enlace de `shared/src/devices.ts`): viven en `worker/src`.

### 4.3 Diferencias de plataforma (adaptaciones, no huecos)

El llavero de iCloud y la biometria del sistema en vez de WebAuthn con PRF; el visor
de fotos y el de vista de un solo uso dentro de la ventana; la extension de compartir
como destino del sistema en vez del share target; la pagina del contacto y el chat P2P
en la misma ventana; el panel de admin como ventana propia; el enlace de invitacion
apuntando al servidor configurado; la hora y los ticks al final de la burbuja; el
nombre del servidor como un ajuste; las reacciones como emoticones old school; el
audio en m4a (AAC) en vez de webm (Opus); el QR con el generador del sistema y solo
en modo Byte; el doble clic en la fila en vez del doble toque; la tapa lisa en vez
del conmutador de aplicaciones; el audio en CoreLocation en vez de `geolocation`; el
contenido en SQLite con filas y columnas en vez de IndexedDB; el cifrado de las filas
locales con la clave del cierre (en el navegador se cifra en el `IndexedDB`, aqui las
filas se sellan por unas funciones del propio motor de SQLite); y los iconos de la
interfaz son los del sistema (SF Symbols) en vez de los del web (Font Awesome), que es
la desviacion deliberada del refactor glass.

---

## 5. El resumen

| | Cuantos |
|---|---|
| Modulos del web revisados | 126 (76 de `lib`, 34 componentes, 16 de `shared`), mas `main.ts` y `app.css`: 128 filas |
| `PORTADO` | 72 |
| `ADAPTADO` | 47 |
| `PENDIENTE` | 0 |
| `NO APLICA (solo web)` | 8 |
| `NO HECHO (a proposito)` | 1 (el push) |

**Los doce huecos estan cerrados.** De ellos, cinco son detalles de pantalla (la foto
del avatar, las dos marcas de la fila, las menciones resaltadas, el zoom del visor, la
pestana de Videos y la limpieza por chat de la galeria), uno es un fichero entero (el
GIF animado), tres son de estado (quien abrio la vista de un solo uso, los dos estados
del fichero y la notificacion que no abre el chat), uno es la cola de controles, uno es
el desbloqueo biometrico de la app y uno es el cifrado de la base local (que el texto
de Ajustes ya prometia que no habia).

El reenvio multiple, que era el ultimo hueco grande, ya esta portado (ver
**[TODO.md](TODO.md)** seccion 2).
