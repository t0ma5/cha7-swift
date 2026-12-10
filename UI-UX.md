# UI/UX — la revision de la app nativa y la propuesta "glass"

Este documento es la revision de la interfaz de la app nativa de macOS:
donde esta hoy, que se parece a lo que el web dibuja y que no, y que se
puede hacer para que la app se sienta una app de Mac y no una pagina
envuelta en una ventana.

La app nativa y el cliente web tienen las **mismas funcionalidades** (la
parte 1 lo deja claro). Lo que todavia no tiene es la **forma**: el
esqueleto es de Mac, pero cada panel, cada borde, cada boton y cada
parrafo son el CSS del web portado a mano.

La diferencia deliberada con el web (los emoji old school, sin imagenes)
se mantiene: esto habla solo de como se dibuja.

## 1. El 1:1 de las funcionalidades: donde esta

La lista de trabajo de este repositorio es el `macos/TODO.md`, medida
contra el commit del upstream `ba6e956` (ya mergeado). Esa lista
recorre, uno por uno, todo lo que el web tiene, con el fichero del web
donde vive cada cosa. Al cerrar el panel de admin y la tarjeta de
invitacion (commit `6beb9d6`), **la lista se queda con una sola linea
abierta**:

    - [ ] Push notifications. — NOT DONE, ON PURPOSE.

Es decir: no falta ninguna funcionalidad del web en la app nativa. Las
que no estan, y por que, son las de la parte 6 de este documento (las
notificaciones push, que son una decision del usuario; la passkey del
navegador, que necesita un perfil de provisioning que es del usuario; y
las piezas que son del navegador y no de la app).

La tabla "Where the 1:1 stands" del `macos/README.md` es el resumen
de esa lista, con el fichero de la app en cada fila.

## 2. Lo que se ve hoy: el diagnostico

### 2.1 La forma de la ventana ya es de Mac

La app usa lo que una app de Mac usa: `NavigationSplitView` con la
lista de chats a la izquierda y el chat abierto a la derecha
(`Cha7App.swift:160`), una barra de herramientas de verdad (los botones
de grupo, de contacto y de ajustes viven en la barra, no en un
cabecero dibujado), `⌘,` para los ajustes, `⌘N` y `⌘⇧G`, hojas para
las tareas modales y el `WindowGroup` de una ventana normal.

Eso es medio camino hecho. El problema es que todo lo que hay **dentro**
de esa forma es del web.

### 2.2 El contenido es el CSS del web portado a mano

- La tarjeta es `.panel` del web: relleno opaco, borde de 1 px y radio
  de 8 (`Theme.swift:328`, `Cha7Card`).
- El campo es `input` del web: rectangulo plano con su propio borde
  (`Theme.swift:455`, `Cha7Field`), dibujado a mano porque "macOS
  dibuja su propio borde redondeado" (y el web no).
- El boton es `button` del web: verde de marca, radio de 8, 40 px de
  alto (`Theme.swift:406`).
- La nota es `.note` del web: un parrafo con su caja y su tinte
  (`Theme.swift:342`).
- El interruptor esta dibujado a mano (`Theme.swift:522`, `Cha7Switch`).

Cada uno de esos cinco bloques es una regla del web reimplementada en
SwiftUI. Funcionan, pero el resultado se ve como el web: bordes por
todo, superficies planas, nada de profundidad.

### 2.3 No hay ni un material en toda la app

`NSVisualEffectView`, `.material`, `visualEffect`: **0 apariciones**
en `Sources/`. La ventana no tiene fondo trasparente ni deja ver el
escritorio. En macOS, eso es lo que mas se nota: una app de Mac
"vibra" con el escritorio debajo (Finder, Mail, Notes, Xcode), y cha7
no vibra con nada.

### 2.4 El color: una sola paleta, siempre oscura

La app fuerza el aspecto oscuro en dos sitios (`Cha7App.swift:24` y
`Cha7App.swift:75`), con el motivo de que el web solo tiene modo
oscuro. La paleta tiene las dos variantes (`Cha7Palette.dynamic`) y las
capturas se pueden pedir en claro (`--appearance=light`), pero la app
nunca se ve en claro.

El vidrio sin fondo (vibrance) en claro es la mitad de su gracia, y en
oscuro el material se ensucia con facilidad. Forzar oscuro es
justo lo contrario de lo que pide un look "glass".

### 2.5 La tipografia: la del web, no la del sistema

La app registra **Inter Variable** al arrancar (`Theme.swift:29`) y
todas las fuentes pasan por `Cha7Type`, que multiplica por la escala
del tamano de texto. Inter es la fuente del web; en un Mac, la fuente
del sistema (SF) es la que da las medidas, los pesos y el renderizado
correctos, y no hace falta registrar nada.

### 2.6 Los iconos: los del web

Los 86 iconos son los de Font Awesome, leidos de `web/src/lib/fa.ts` y
generados en `FA.swift`. La decision esta tomada y documentada (el
app dibuja lo que el web dibuja), y para la identidad de la marca es
lo correcto. Pero un engranaje, un `+`, una papelera, una flecha y un
circulito de grabacion tienen su equivalente en SF Symbols, y el sistema
los dibuja con la sombra y el grosor que corresponde a cada tamano y a
cada aspecto (claro y oscuro).

### 2.7 El texto: unos 16.000 caracteres de prosa

347 textos literales en las vistas, unos 16.000 caracteres. Y 20
parrafos explicativos solo en la ventana de Ajustes
(`SettingsView.swift`), cada uno bajo su fila.

La regla del repo es "las palabras del web, verbatim", y por eso estan
todos. Pero esa regla sirve para lo que el otro lado **ve** (los
mensajes, los numeros de seguridad, las lineas del sistema) y se ha
extendido a lo que el usuario **lee en su propia pantalla**. En un
navegador, un parrafo explicativo bajo un interruptor es aceptable
(la pagina es larga y el texto se lee). En una app de Mac, ese mismo
parrafo es ruido: el sistema ya tiene un sitio para el "por que": el
tooltip (`.help()`) y la ayuda.

### 2.8 La lista de chats y el compositor

La lista de chats es un `ScrollView` con un `LazyVStack` dentro
(`ChatListView.swift:355`), no una `List`. En macOS, una `List` da
de regalo la seleccion, el foco con el teclado, el arrastre de filas, la
separacion de secciones y el comportamiento de "insinuado" al pasar el
raton. El compositor es un campo dibujado a mano sobre un fondo opaco,
con el boton de enviar al lado: en macOS, el compositor suele ser una
capsula translucida pegada abajo, con el campo encima.

### 2.9 Los ajustes son una hoja

En macOS, los ajustes son una **ventana propia** (`⌘,` y el menu de la
app), con un estilo de lista agrupada a la izquierda. Aqui los ajustes
son una hoja (`SettingsView.swift:1275`) con una columna de tarjetas
que hay que recorrer arrastrando. Y el panel de admin, que tambien es
una hoja, es una hoja **de** la hoja.

## 3. La propuesta: "glass" de macOS

### 3.1 Que es "glass" y que no es

En macOS, "glass" (vibrancia) es una sola cosa: **un material
semitransparente que deja ver lo que hay detras** y que el sistema
ajusta a la luz de la pantalla, al aspecto y al contenido de fondo. No
es "poner todo transparente": es dejar pasar la luz y las formas de lo
que hay debajo, con el texto encima siempre legible.

Reglas propias de un buen glass:

1. **El fondo vibra, el contenido no.** El papel de fondo de la ventana
   y el de la lista vibran; el texto, los campos y las burbujas no.
2. **El borde es sombra, no linea.** Una superficia translucida se
   separa del fondo con una sombra suave y un filete de 0.5 px, no con
   un borde de 1 px opaco.
3. **El radio es el del sistema** (10-14 en las superficies grandes, 6-8
   en las pequenas), y las superficies grandes tienen esquinas mas
   grandes.
4. **El contraste se respeta siempre.** El material no puede dejar el
   texto ilegible: por eso macOS usa un "vibrancy blending" con un
   velo sutil encima.

### 3.2 Los materiales (el fondo de la ventana)

El cambio de fondo, con el material de fondo de la ventana:

    struct GlassBackground: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .underWindowBackground
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }

Y la lista de chats con el material de panel lateral, que es el
clásico de Finder:

    ChatListView()
        .background(.ultraThinMaterial)   // o NSVisualEffectView con .sidebar

El chat abierto, en cambio, **no** vibra: las burbujas tienen que
contrastar contra lo que pasa por debajo, y el fondo del log va opaco
(o casi). Es la misma regla de Mail y de Notes: la lista vibra, el
documento no.

### 3.3 La profundidad y el borde

- `Cha7Card` deja de rellenar con `Cha7Palette.panel` opaco y pasa a
  un material translucido (`ThinMaterial` o un `NSVisualEffectView`
  con `.hudWindow`), con sombra suave (`.shadow(color: .black.opacity(0.18),
  radius: 12, y: 4)`) y sin borde de 1 px.
- Las tarjetas de Ajustes se vuelven "group boxes" del sistema: un
  `GroupBox` con el titulo en capitals y la fila dentro.
- Los separadores entre filas pasan a ser `Divider()`, con el color
  que el sistema pone (no un rectangulo de 1 px).

### 3.4 Los controles del sistema

Aqui esta el salto de "parece una pagina" a "es una app":

| Hoy (dibujado a mano) | Propuesta (el sistema) |
|---|---|
| `Cha7ButtonLabel` (verde plano) | `.buttonStyle(.borderedProminent)` / `.bordered` |
| `Cha7Field` (rectangulo con borde) | `.textFieldStyle(.roundedBorder)` |
| `Cha7Switch` (dibujado) | `Toggle(...).toggleStyle(.switch)` (el del admin ya lo es) |
| Tres botones en fila (auto-descarga, tamano, temporizador) | `Picker(...).pickerStyle(.segmented)` |
| `row(titulo) { valor }` a mano | `LabeledContent("Titulo") { valor }` |
| Filas de numeros del admin | `TextField` con `.number` y un `Stepper` al lado |

### 3.5 La tipografia y el color

- Dejar de registrar Inter y usar la fuente del sistema: `Font.system`
  con los mismos pesos, y la escala de `Cha7Type` conservada (el
  tamano de texto del usuario se sigue aplicando igual).
- Dejar de forzar el aspecto oscuro: quitar `NSAppearance(named:
  .darkAqua)` y `.preferredColorScheme(.dark)`, y dejar que el sistema
  decida. La paleta de dos variantes ya esta hecha (`Cha7Palette`).
- Usar los colores semanticos del sistema (`Color.primary`,
  `.secondary`, `Color(nsColor: .controlBackgroundColor)`) para lo
  que es estructura, y guardar el verde de la marca para lo que es
  identidad y acento.

### 3.6 Los iconos

- SF Symbols para lo que es interfaz: engranaje, mas, papelera, compartir,
  camara, chevron, reloj, candado, flecha.
- Los icons de la marca (el logo, el de Nearby, el de P2P) se quedan con
  Font Awesome, que es donde la identidad vive.
- El `FaIcon` actual dibuja un path con su propio tamano; con SF
  Symbols el sistema hace el escalado, el peso y el modo claro/oscuro.

### 3.7 Las ventanas, donde toca

- **Ajustes**: una ventana propia (`Settings` scene), con la lista
  agrupada de macOS a la izquierda y el panel a la derecha. Es el
  cambio mas grande de la lista y el que mas "Mac" hace la app.
- **Admin**: una ventana propia, no una hoja de una hoja (hoy son dos
  niveles de hojas: la de Ajustes y, dentro, la del panel).
- **Dispositivos**: igual, ventana propia.
- **Lo que queda en hoja**: lo que de verdad es modal (anadir contacto,
  el editor de foto, el codigo de seguridad, el de Nearby).

## 4. Menos texto: la regla

### 4.1 El patron

Tres niveles, y cada cosa en el suyo:

1. **Lo que se ve**: el nombre de la cosa y su valor. "Notifications",
   "On". Nada mas.
2. **El tooltip** (`.help()`): el porque, en una linea. El sistema lo
   dibuja cuando el raton se para encima o con el teclado.
3. **El pie de la ventana**: las dos o tres reglas que hay que leer
   alguna vez (que el PIN no se guarda, que la base local no esta
   cifrada, que el token de una invitacion no sale de aqui). En la web
   estan al lado de cada fila; en macOS, al final de la ventana, se
   leen una vez y no estorban.

Lo que **nunca** se oculta: los avisos de seguridad (el PIN no se
guarda, la base local no esta cifrada), los errores de una accion (lo
que el servidor acaba de decir) y el estado de algo que esta pasando
ahora (subiendo, fallando).

### 4.2 Los veinte parrafos de Ajustes, uno por uno

| El texto de hoy | Lo que se ve | Donde va el porque |
|---|---|---|
| "Every device of this account holds every message, sealed to its own key. A device can be forgotten here, and a new one can be brought in with a link and its code." | "Devices" + "Manage…" | tooltip del boton |
| "The settings of the server, the members of this account and the invites nobody has used yet. Only the admin's account has this." | "Admin" + "Manage…" | tooltip del boton |
| "Shared only with your contacts, end-to-end encrypted, like a message; the server never sees it." | (nada) | tooltip del boton de la foto |
| "The name is what other people see, on their screen. It is kept to 32 characters with no line breaks and it travels inside every message, so a name the protocol cannot say is refused here rather than in someone's chat." | "Name" + campo | tooltip del campo; el error, al guardar |
| "Works while cha7 is open (also minimized). When the app is fully closed, nothing arrives until you open it. Text preview is off by default." | "Notifications" + interruptor | tooltip |
| "On: photos in chats stay blurred until you tap one, so nobody sees them over your shoulder. Kept on this device." | "Blur photos" + interruptor | tooltip |
| "Off: contacts see your messages as delivered, never as read, and you don't see when they read yours either. Kept on this device." | "Read receipts" + interruptor | tooltip |
| "Off: group members see your messages as delivered, not as read, and you don't see when they read yours. Saves requests on the server. Kept on this device." | "Read receipts (groups)" + interruptor | tooltip |
| "On: every call goes through a relay (TURN), so contacts never see your IP address. A direct call is quicker and the relay is metered by the gigabyte. Kept on this device." | "Relay only" + interruptor | tooltip |
| "On: while cha7 is in the background, the system keeps no picture of its chats. Kept on this device." | "Hide in the app switcher" + interruptor | tooltip |
| "On: the chat list shows names, 'New message' and unread counts only: no text, no 'Photo', no file names. Kept on this device." | "Hide previews" + interruptor | tooltip |
| "The size of text in the whole app. Kept on this device." | "Text size" | (ya se ve: tres botones) |
| "Files that wait show their size; tap to load them. Useful on a metered connection: a Mac should not be made to pull a 20 MB video without being asked. A waiting file stays on the server as long as the server keeps it, and then it is gone." | "Auto-download" | tooltip |
| "New chats start with this timer. The messages of a chat with a timer are deleted by every device that holds them, one hour, one day or one week after they were sent. Chats that already exist keep the timer they have. Kept on this device." | "Default timer" | tooltip |
| "The web client never asks for this: a page is served from the server it talks to. cha7 starts again before a new address is used — the connection signs its proof over the address, so a new one is another server and not a redirect." | "Server" + campo | tooltip del campo |
| "The chats go with the keys: every message on disk was sealed to this device, so without its key the chat can never be opened again. The server is told too (the 'unlink' frame), and from then on it stops keeping messages for a forgotten device." | "Forget this device" | tooltip + pie (es una accion que no se puede deshacer) |
| "With the lock on, cha7 asks for a PIN when it is opened — and when it is in the background for as long as you choose. The PIN is not stored: only its proof, derived the same way the web client derives it." | "App lock" + interruptor | tooltip + pie (el PIN no se guarda) |
| "Your account exists only on this device. If cha7 data is cleared or the Mac is lost, a backup is the only way back. Save one, ideally both: a passkey in your Keychain, and a file. Nobody can recover it." | "Backup" | pie de la ventana (esto hay que leerlo) |

### 4.3 Los otros sitios con texto de sobra

- La cabecera del chat dice lo mismo dos veces: el nombre y la linea de
  debajo ("encrypted", "3 members · encrypted"). Con un vidrio, la
  sublinea puede bajar de peso a una linea de 11 px, y en un chat de una
  persona puede desaparecer (el candado ya esta en el sitio).
- Las lineas de estado del chat (P2P, llamadas, sincronizacion) repiten
  la frase larga del web. En el chat, esas lineas son un "toast" breve o
  una linea pequena con el icono al lado.
- El "no hay chats" y el "no hay mensajes" pueden ser solo el icono y
  una palabra ("No chats", "Say hi").

## 5. El plan, por pasos

Cada paso es un commit, y cada uno se puede ver con las capturas
(`swift run Cha7App --snapshot=...`). Ninguno toca el protocolo, ni el
formato del cable, ni una sola palabra de lo que el otro lado ve.

| # | Paso | Que toca | Esfuerzo | Riesgo |
|---|---|---|---|---|
| 1 | El fondo vibra | `Theme.swift`, `Cha7App.swift` | bajo | bajo: solo pintando |
| 2 | La tipografia y el color | `Theme.swift`, quitar el aspecto forzado | medio | medio: cambia el aspecto de todo |
| 3 | Los controles del sistema | `Theme.swift`, `Cha7Field`, `Cha7Switch`, `Cha7ButtonLabel` | medio | medio: los tests de los textos |
| 4 | Menos texto | `SettingsView.swift` y los otros 19 parrafos | bajo | bajo |
| 5 | La lista y el compositor | `ChatListView.swift`, `Composer.swift` | medio | medio: el foco y el teclado |
| 6 | Los ajustes como ventana | `Cha7App.swift`, `SettingsView.swift` | alto | alto: el `⌘,` y el ciclo de vida |
| 7 | SF Symbols | `FAIcon.swift` y sus usos | medio | bajo |
| 8 | Admin y dispositivos como ventanas | `AdminView.swift`, `DevicesView.swift` | medio | bajo |

El orden importa: los pasos 1, 3 y 4 son los que mas se ven y los
menos tocan. El 6 es el que mas trabajo da y el que mas cambia el
uso; conviene hacerlo cuando el resto ya se ve como una app de Mac.

**Estado.** El usuario decidio hacer el refactor. Hechos: el 1 (el fondo
vibra), el 2 (la tipografia del sistema y el color semantico), el 3 (los
controles del sistema), el 4 (menos texto), el 5 (la lista como `List` y el
compositor como capsula) y el 7 (los iconos de la interfaz son los del
sistema, SF Symbols; los de la marca se quedan con Font Awesome). Faltan el
6 (los ajustes como ventana propia) y el 8 (admin y dispositivos como
ventanas), que son los dos que mas tocan el ciclo de vida de la app.

### Como se comprueba

- Las capturas: `swift run Cha7App --snapshot=/tmp/cha7` (y con
  `--appearance=light`), que ahora son 35 y las dibuja la ventana de
  verdad.
- `swift test`: 1001 casos, y los que miran los textos de la interfaz
  estan en `Tests/Cha7AppTests` (`FAIconTests`, `SoloTests`).
- La app firmada: `./make-app.sh` y abrir `build/cha7.app`.

## 6. Lo que no se toca

1. **El emoji old school**: sigue siendo la unica diferencia con el
   web, y a proposito.
2. **Lo que el otro lado ve**: los mensajes, las lineas del sistema, los
   numeros de seguridad y los nombres que viajan en el cable. Los
   textos de la app que se muestran dentro de una conversacion (las
   lineas de "X se unio", "se ha anadido a un grupo") son parte del
   protocolo de presentacion: se pueden acortar, pero no cambiar de
   sentido.
3. **El protocolo y el almacenamiento**: nada de esto toca
   `Cha7Core`.
4. **Las notificaciones push**: siguen sin estar, por decision del
   usuario.

## 7. Lo que queda de la decision

Esta era una propuesta; el usuario la acepto y se esta haciendo por los
pasos de arriba. Cambiar el aspecto de la app es apartarse del web a
proposito (el emoji ya lo es), asi que la desviacion queda escrita y
documentada en **[PARITY.md](PARITY.md)**: los iconos de la interfaz son los
del sistema, y el resto de lo que el otro lado ve (los mensajes, los
numeros de seguridad, los nombres) no cambia.
