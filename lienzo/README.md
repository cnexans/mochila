# Lienzo

Tableros visuales para ideas: notas, notas adhesivas, formas, piezas de sistemas (colas, bases de datos…), enlaces, vídeos de YouTube, imágenes y columnas sobre un lienzo
infinito, unidos por flechas con etiqueta y organizados en un árbol de tableros (sub-tableros, tarjetas de
referencia y enlaces `[[wiki]]`). Lienzo es **nativo para IA**: los agentes (Claude Code) leen y editan la
misma biblioteca local con la CLI `lienzo` o su servidor MCP, y tú ves sus cambios en vivo, resaltados en
morado, con "Deshacer lote" de un clic por cada lote del agente.

La etapa 1 incluye tres apps. Cada una guarda su propia biblioteca local (SQLite); **no hay sincronización
entre dispositivos** hasta la etapa 2. Los tableros viajan de un dispositivo a otro como archivos `.lienzo`.

| Plataforma | Qué incluye | Código |
| --- | --- | --- |
| macOS 14+ | Lienzo.app + CLI `lienzo` + servidor MCP `lienzo mcp` + skill de Claude Code | `App/Lienzo`, `Sources/`, `skill/` |
| iPadOS 17+ | LienzoPad + extensión para compartir "Guardar en Lienzo" (sin CLI ni MCP) | `App/LienzoPad`, `App/LienzoShare` |
| Android 14+ (API 34) | Lienzo para móviles y tablets, probado para el Galaxy S26 Ultra con S Pen (sin CLI ni MCP) | `android/` |
| Web (navegador) | En <https://lienzo.mochila.page>. Lienzo sin servidor: la biblioteca vive en el navegador; abre y descarga archivos `.lienzo` (sin CLI, MCP ni sincronización) | `web/` |

La interfaz está en español en las tres apps; el código, los comandos de la CLI y la documentación técnica
están en inglés.

## Estructura del repositorio

| Ruta | Contenido |
| --- | --- |
| `Package.swift` | Paquete Swift: biblioteca `LienzoCore`, ejecutable `lienzo`, tests |
| `Sources/LienzoCore/` | Núcleo compartido (sin AppKit/UIKit/SwiftUI): SQLite, lotes, deshacer, historial de cambios, índice de enlaces, búsqueda FTS5, colocación automática, formato `.lienzo` |
| `Sources/lienzo/` | CLI `lienzo` y servidor MCP; `Skill/EmbeddedSkill.swift` lleva la skill dentro del binario |
| `Tests/` | Tests del núcleo (`LienzoCoreTests`) y de la CLI + MCP (`LienzoCLITests`) |
| `App/project.yml` | Especificación XcodeGen del proyecto `App/Lienzo.xcodeproj` (generado, no versionado) |
| `App/Lienzo/`, `App/Shared/` | App de macOS y el código de interfaz que comparte con el iPad |
| `App/LienzoPad/`, `App/LienzoShare/` | App de iPad y su extensión "Guardar en Lienzo" |
| `App/*Tests/`, `App/*UITests/` | Tests de lógica y XCUITests de macOS y de iPad |
| `android/` | Proyecto Gradle: `:core` (port en Kotlin de LienzoCore) y `:app` (Jetpack Compose, Material 3) |
| `web/` | App web estática (Vite + Preact): `src/core` (port en TypeScript de LienzoCore sobre SQLite WASM) y `src/app`; ver `web/README.md` |
| `conformance/` | Corpus compartido que los núcleos Swift, Kotlin y TypeScript deben reproducir igual |
| `skill/lienzo/` | Skill de Claude Code (`SKILL.md` + planes de ejemplo) |
| `scripts/`, `mk/` | Scripts de durabilidad y rendimiento; targets de make de iPad (`mk/ipad.mk`) y Android (`mk/android.mk`) |
| `docs/` | Especificación y notas técnicas (ver "Documentación") |
| `e2e-artifacts/` | Resultados de las suites end-to-end (no versionado) |

## Requisitos

Todo se compila en un Mac con Apple silicon.

- **Xcode 26** (Swift 6.2; el paquete usa `swift-tools-version` 5.10) con los SDK de macOS e iOS y un
  simulador de iPad (`make ipad` / `make e2e-ipad` usan "iPad Pro 11-inch (M5)"; se cambia con `IPAD_SIM="…"`).
- **XcodeGen**: `brew install xcodegen` (el proyecto de Xcode se genera desde `App/project.yml`).
- `sqlite3` y `python3` (los de macOS sirven; los usan algunos scripts y tests).
- **Android** (para la app de Android y para `make e2e` y `make conformance`, que también prueban el núcleo
  en Kotlin y el emulador):
  - Android Studio, cuyo JDK 21 integrado (JBR) ejecuta Gradle. Los targets de make ya lo usan; a mano:
    `export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`.
  - SDK en `~/Library/Android/sdk`. Instala "Android SDK Command-line Tools" desde el SDK Manager de
    Android Studio y luego:
    ```sh
    sdk=~/Library/Android/sdk/cmdline-tools/latest/bin
    $sdk/sdkmanager "platform-tools" "platforms;android-35" "build-tools;35.0.0" "emulator" \
                    "system-images;android-35;google_apis;arm64-v8a"
    ```
  - El emulador de `make e2e-android` (sin ventana; el target lo arranca y lo apaga):
    ```sh
    $sdk/avdmanager create avd -n lienzo_e2e -k "system-images;android-35;google_apis;arm64-v8a" -d pixel_9_pro_xl
    ```
- Para instalar en tus dispositivos: un Apple ID (sirve la cuenta gratuita) para el iPad y un cable USB-C.

## Compilar y probar

`make help` lista todos los targets. Todos los tests usan bibliotecas temporales (`LIENZO_HOME` = un
directorio nuevo de `mktemp -d`); nunca abren tu biblioteca real.

### macOS (núcleo, CLI, MCP, app)

```sh
make build            # núcleo + CLI (swift build)
make test             # tests del núcleo, la CLI y el MCP (sin red: las vistas previas usan conformance/http/)
make app              # genera el proyecto de Xcode y compila Lienzo.app (Debug)
make app-test         # tests de lógica de la app (no abren la interfaz)
make e2e-durability   # kill -9 durante escrituras de la CLI: no se pierde nada confirmado
make e2e-perf         # tablero de 500 tarjetas: tiempos de lectura de la CLI + medidas del núcleo
make e2e-noui         # test + durabilidad + rendimiento (puedes seguir usando el Mac)
make e2e-ui           # XCUITests de la app de macOS: TOMAN EL CONTROL DEL RATÓN Y EL TECLADO
make perf-ui          # mide CA6 (500 tarjetas, Release): latencia de pan/zoom frente a la referencia; toma el ratón; nunca falla
make make-check       # comprueba las reglas del Makefile (sin compilar): toda ejecución de tests de UI tiene límite de tiempo
```

`make e2e-ui` se lanza a propósito y sin tocar el ordenador mientras corre
(`UI_TESTS=LienzoUITests/<Clase>[/<test>]` ejecuta solo una parte). Necesita el modo de automatización de
macOS: si pide contraseña de administrador, contéstala, o actívalo una vez sin contraseña con
`sudo automationmodetool enable-automationmode-without-authentication`. Activa No molestar: los banners de
notificaciones pueden tapar la barra de herramientas. Los fallos dejan capturas y una copia de la base de
datos en `e2e-artifacts/ui`.

`make e2e` ejecuta todo menos `make e2e-ui` y `make perf-ui`: `make-check`, `e2e-noui`, `app-test`, `e2e-ipad`, `e2e-android` y
`conformance` (necesita Android; sin él, ejecuta `make e2e-noui app-test e2e-ipad`).

Rendimiento (CA6, pan y zoom fluidos en un tablero de 500 tarjetas): `make perf-ui` mide una compilación
**Release** (`PERF_CONFIGURATION=Debug` mide Debug) la latencia de cada paso de pan/zoom (del evento al
fotograma confirmado) y compara con `docs/perf-baseline.txt`, imprimiendo `REGRESSION vs baseline` si empeora;
nunca hace fallar la compilación y se detiene si se cuelga (límite de 5 minutos). El presupuesto de CA6 es
p95 ≤ 33 ms por paso, es decir, como mucho dos fotogramas a 60 Hz: es un presupuesto de latencia, no 60 fps.
Última medida (7 dic. 2026, 09:16, Release, Mac con chip M compartido con otras compilaciones,
`e2e-artifacts/LienzoPerfUITests-20261207-091602.xcresult`): 55 pasos, mediana 7,8 ms, p95 28,1 ms y peor 32,4 ms,
dentro del presupuesto; 8 pasos (15 %) superan un fotograma de 60 Hz (16,7 ms), así que no llega a 60 fps
constantes (perf-ui informa ese porcentaje). Arranque hasta reposo 2,2 s, primer render 3,8 s. Las referencias de
`docs/perf-baseline.txt` indican de qué ejecución sale cada línea. `make e2e-ui` (Debug) solo vigila
regresiones y cuelgues: 3 secuencias de pan/zoom con p95 < 45 ms (medido en Debug: 17,7-27,7 ms; 27,4 ms en la
última ejecución, `e2e-artifacts/LienzoUITests-20261207-111630.xcresult`). **El presupuesto de CA6 (p95 ≤ 33 ms) solo lo comprueba `make perf-ui`, que hay que lanzar a
mano**: ninguna suite bloqueante (`make e2e`, `make e2e-ui`) falla si el p95 queda entre 33 y 45 ms. Ver
docs/APP_NOTES.md, "CA6 rendering".

### iPad

```sh
make ipad             # compila LienzoPad + la extensión para el simulador
make e2e-ipad         # tests de lógica y XCUITests en el simulador + ida y vuelta de .lienzo con la CLI del Mac
make ipad-device IPAD_TEAM=<team id>   # compila para tu iPad (ver "Instalación")
```

Los XCUITests del iPad (13 tests) corren dentro del simulador (no mueven el ratón del Mac) y tardan unos 5 minutos
(unos 6,5 con la compilación y los tests de lógica: 297,6 s y 382 s en la última ejecución).
El teclado físico (CA13) se prueba con un test corto por atajo; cada test falla a los 1-2 minutos si la app
deja de quedar en reposo, en vez de esperar 60 s por acción (ver docs/MOBILE_NOTES.md, "XCUITest notes").

### Android

```sh
make android          # APK de depuración (:app con :core) + tests unitarios JVM de la app
make conformance      # corpus compartido en los núcleos Swift y Kotlin (+ cruces .lienzo con la CLI)
make e2e-android      # tests unitarios + instrumentados en el emulador lienzo_e2e (sin ventana)
                      # + ida y vuelta de .lienzo con la CLI del Mac
make android-fixture  # regenera el .lienzo de referencia del Mac (si android-fixture-check falla)
```

`make e2e-android` solo usa el emulador que arranca (fija `ANDROID_SERIAL`): un teléfono conectado nunca se
toca.

## Instalación

### macOS

```sh
make install
```

Compila en Release e instala la CLI en `~/.local/bin/lienzo` y la app en `~/Applications/Lienzo.app`
(firma ad hoc, sin sandbox; la app y la CLI comparten la biblioteca). Asegúrate de que `~/.local/bin` está
en tu `PATH` (por ejemplo, `export PATH="$HOME/.local/bin:$PATH"` en `~/.zshrc`).

La biblioteca vive en `~/Library/Application Support/Lienzo/` (`lienzo.sqlite` + `assets/`); la variable
`LIENZO_HOME` usa otra carpeta. Los enlaces `lienzo://b/<tablero>[#<tarjeta>]` abren la app en ese tablero
o tarjeta.

### iPad

El proyecto no tiene equipo de firma (solo simulador): para tu iPad, firma con tu Apple ID.

**Desde Xcode** (lo más sencillo):

1. Xcode → Settings → Accounts → "+" → Apple ID. Una cuenta gratuita crea un "Personal Team".
2. Genera el proyecto y ábrelo:
   ```sh
   make project
   open App/Lienzo.xcodeproj
   ```
3. Elige el esquema **LienzoPad** (arriba, junto al botón Run).
4. En el navegador del proyecto, selecciona el proyecto "Lienzo" y, en Signing & Capabilities, para **los dos
   targets `LienzoPad` y `LienzoShare`** (la extensión "Guardar en Lienzo" también se firma): marca
   "Automatically manage signing" y elige tu equipo en "Team". Xcode registra los identificadores
   (`dev.lienzo.LienzoPad`, `dev.lienzo.LienzoPad.share`) y el grupo de apps `group.dev.lienzo` que
   comparten la app y la extensión.
5. Conecta el iPad por cable, desbloquéalo y pulsa "Confiar en este ordenador". Elígelo como destino
   (junto al esquema).
6. La primera vez, iPadOS pide el **Modo de desarrollador**: Ajustes → Privacidad y seguridad → Modo de
   desarrollador → activar y reiniciar.
7. Pulsa Run (⌘R). Con cuenta gratuita, la primera apertura falla hasta que confías en el perfil: Ajustes →
   General → VPN y gestión de dispositivos → tu Apple ID → Confiar.

`App/Lienzo.xcodeproj` es generado: `make project` y los targets que lo regeneran (`app`, `app-test`, `ipad`,
`e2e-ipad`, `install`…) borran el equipo que elegiste en Xcode. Vuelve a elegirlo antes de instalar de nuevo.

**Con make** (alternativa sin tocar la configuración de Xcode), con tu team id de 10 caracteres (cuenta de pago:
developer.apple.com → Membership; Personal Team: la "Unidad organizativa" del certificado "Apple Development"
en Acceso a Llaveros, que Xcode crea al añadir la cuenta o al firmar por primera vez):
```sh
make ipad-device IPAD_TEAM=<team id>
xcrun devicectl device install app --device "<nombre o id del iPad>" \
  App/.build-pad/Build/Products/Debug-iphoneos/LienzoPad.app
```
(o instálala desde Xcode → Window → Devices and Simulators → "+").

**Cuenta gratuita: volver a firmar cada 7 días.** Con un Apple ID sin programa de desarrollador de pago, el
perfil caduca a los 7 días y la app deja de abrirse. Para renovarla, conecta el iPad y vuelve a pulsar Run en
Xcode (o repite `make ipad-device` + instalar). Reinstalar encima conserva tu biblioteca; **borrar la app la
borra**, así que exporta a `.lienzo` los tableros importantes. Las cuentas gratuitas también limitan cuántas
apps instaladas así puede haber en el dispositivo y cuántos identificadores se registran por semana. Con el
Apple Developer Program de pago el perfil dura un año. Si Xcode dice que un identificador ya está en uso por
otro equipo, cambia el prefijo `dev.lienzo` en `App/project.yml`, el grupo de apps en los dos `.entitlements`
y `PadLibrary.appGroup` (`App/LienzoPad/Support/PadLibrary.swift`).

### Android (Galaxy S26 Ultra u otro Android 14+)

```sh
make android
```

El APK queda en `android/app/build/outputs/apk/debug/app-debug.apk` (id de aplicación `dev.lienzo.app`).

**Con cable (adb):**

1. En el teléfono: Ajustes → Acerca del teléfono → Información de software → toca 7 veces "Número de
   compilación" para activar las Opciones de desarrollador.
2. Ajustes → Opciones de desarrollador → activa "Depuración USB".
3. Conecta el teléfono al Mac por USB-C y acepta "¿Permitir depuración USB?" en el teléfono.
4. Instala:
   ```sh
   adb=~/Library/Android/sdk/platform-tools/adb
   $adb devices                                   # anota el número de serie del teléfono
   $adb -s <serie> install -r android/app/build/outputs/apk/debug/app-debug.apk
   ```

**Sin cable (sideload):** copia el APK al teléfono (Google Drive, correo, transferencia de archivos por USB),
ábrelo desde "Mis archivos" y permite "Instalar apps desconocidas" para esa app cuando lo pida.

El APK de depuración está firmado con la clave de depuración de este Mac (`~/.android/debug.keystore`).
Para actualizar, instala encima (`install -r`): conserva la biblioteca. Un APK compilado en otro Mac tiene
otra firma y obliga a desinstalar primero, lo que borra la biblioteca: exporta antes a `.lienzo`.

## Agentes: CLI, MCP y skill

La CLI y el MCP solo existen en el Mac y trabajan sobre la biblioteca del Mac; el iPad y Android no tienen
CLI ni MCP en la etapa 1.

```sh
lienzo skill install                  # instala la skill en ~/.claude/skills/lienzo/ (--dir para otra carpeta)
claude mcp add --scope user lienzo -- "$HOME/.local/bin/lienzo" mcp   # opcional: las mismas operaciones como herramientas MCP
lienzo tree                           # comprobación rápida: el árbol de tableros de tu biblioteca
```

- **Skill** (`skill/lienzo/SKILL.md`, incluida en el binario): enseña a Claude Code a leer antes de escribir
  (`lienzo show <tablero> --format md`), a pasar siempre `--intent`, a agrupar los cambios en un plan
  (`lienzo apply <tablero> -f plan.json`, una transacción y un lote), a colocar las tarjetas cerca de las
  relacionadas sin mover las tuyas, a navegar con `tree` / `neighbors` / `backlinks` / `path` y los colores
  (amarillo idea, verde decisión, rojo riesgo, morado pregunta). Se activa con frases como "organiza estas
  ideas", "haz un mapa" o un enlace `lienzo://`. `lienzo skill show` la imprime.
- **CLI**: `lienzo --help` y `lienzo <comando> --help`. Salida JSON cuando no es una terminal (o
  `--format json`), Markdown o texto para personas. Los agentes se identifican con `--actor <nombre>` o
  `LIENZO_ACTOR` (`claude` se registra como `agent:claude`; por defecto `agent:cli`).
- **MCP** (`lienzo mcp`, JSON-RPC por stdio): herramientas `list_boards`, `read_board`, `add_items`,
  `apply_plan`, `refresh_link`, `neighbors`, `find_path`… (cada llamada es un lote que puedes deshacer, con actor
  `agent:<nombre del cliente>`) y un recurso `lienzo://board/<id>` en Markdown por tablero.
- **Vistas previas de enlaces**: `lienzo add link` (y `add_items` / `apply` con enlaces) crea la tarjeta al
  instante y completa en el mismo lote su vista previa: título, resumen, imagen (og:image, la primera página
  de un PDF, la miniatura de YouTube con su canal, los autores de arXiv) o, si no hay imagen, el icono del
  sitio. Las imágenes se guardan en la biblioteca (máx. 5 MB, reducidas a 1200 px) y viajan en los `.lienzo`.
  Si la página no se puede leer (sin red, bloqueo anti-bots) la tarjeta queda con un título sacado de la URL;
  `lienzo refresh <tarjeta>` (o `refresh_link`) vuelve a pedirla. `--no-fetch` no usa la red.
  También se leen páginas `http://`. Una página de internet no puede hacer que Lienzo pida direcciones de tu red
  local o de tu Mac (solo se piden si el enlace que pegas apunta ahí, como `http://10.0.0.20` o un nombre de
  tu intranet o de Tailscale que resuelve a una dirección privada), y cada vista previa tarda como mucho unos
  20 s (un servidor que no responde se abandona a la primera). Un PDF hecho para inflarse a gigabytes (bomba de
  descompresión) se lee en milisegundos sin dibujar su página. Al pegar varios enlaces, cada tarjeta se completa
  en cuanto llega su vista previa, sin esperar a la más lenta.
  En las apps de Mac e iPad pasa lo mismo al pegar (⌘V), soltar, usar Enlace / Video de la barra o
  "Guardar en Lienzo" desde Safari: la tarjeta aparece en el acto con "Obteniendo vista previa…" y se completa
  sola; ⌘Z quita tarjeta y vista previa juntas. "Actualizar vista previa" (menú de la tarjeta) la vuelve a
  pedir (si la imagen no se puede descargar, conserva la anterior y lo dice). Si la extensión de compartir se
  cierra antes de que llegue, la app la termina al abrirse. Abrir un tablero importado nunca hace que las apps
  de Mac e iPad pidan imágenes a tu red local (router, NAS) ni descarguen más de 5 MB por imagen, aunque la
  tarjeta traiga una `imageURL` así; al pegar la URL de una imagen, la descarga respeta los mismos 20 s.

Con la app abierta, los cambios del agente aparecen en menos de un segundo, con borde morado y "Claude · hace
N s"; un aviso ofrece "Ver cambios" y "Deshacer todo", y el panel Actividad (⌥⌘2) lista cada lote con su
intención y "Deshacer lote". Cada tablero tiene un permiso para agentes, en Actividad → "Permisos de los
agentes en este tablero": Editar libremente, Pedir confirmación por lote (los lotes del agente esperan tu
Aceptar / Descartar) o Sólo lectura.

## Mover tableros entre dispositivos (`.lienzo`)

No hay sincronización en la etapa 1 (llega en la etapa 2 con el servidor de copias). Cada dispositivo tiene
su biblioteca; un tablero pasa de uno a otro exportándolo como archivo `.lienzo` (JSON con las imágenes
dentro) e importándolo en el otro. Un `.lienzo` exportado en cualquier plataforma se abre en las otras dos.

| | Exportar | Importar |
| --- | --- | --- |
| Mac (app) | Archivo → Exportar tablero → Archivo Lienzo… (pregunta si incluir sub-tableros), o clic secundario en el tablero de la barra lateral → Exportar → Archivo Lienzo | Abrir el archivo desde Finder, arrastrarlo al lienzo, o Archivo → Importar archivo .lienzo… (⇧⌘O) |
| Mac (CLI) | `lienzo export "/Ruta/Tablero" --format lienzo --with-children -o tablero.lienzo` | `lienzo import tablero.lienzo [--parent /Ruta] [--link-from /Ruta]` |
| iPad | Más → Exportar tablero → Archivo Lienzo, o pulsación larga en el tablero de la barra lateral → Exportar → Archivo Lienzo: abre la hoja de compartir (AirDrop, Guardar en Archivos, Mail…) | Abrir el archivo desde Archivos, AirDrop o Mail ("Abrir en Lienzo"), arrastrarlo al lienzo, o Más → Importar archivo .lienzo… |
| Android | Pulsación larga en el tablero del árbol de tableros → Exportar .lienzo, o menú ⋮ del tablero abierto → Compartir .lienzo / Guardar .lienzo en Archivos (incluye los sub-tableros) | Abrir el archivo desde Mis archivos o Descargas ("Abrir con" Lienzo), Compartir → "Importar en Lienzo", o menú ⋮ → Importar .lienzo |

Para llevarlo de un dispositivo a otro: AirDrop entre Mac e iPad; entre el Mac o el iPad y Android, Google
Drive, correo o el cable USB (transferencia de archivos).

Importar crea siempre una **copia nueva** (identificadores nuevos), no fusiona: si editas el mismo tablero en
dos dispositivos e importas el otro, tendrás las dos versiones una al lado de la otra. En el Mac y el iPad, con
un tablero abierto, la importación deja además una tarjeta de referencia al tablero importado. Se conserva la
autoría: las tarjetas que escribió un agente en el Mac llegan al iPad y a Android marcadas "Claude ·
importado (.lienzo)" (en el iPad, "Deshacer todo" deshace la importación; en Android, Actividad → "Quitar
las de Claude" las quita), y siguen siendo del agente al volver al Mac mientras no las edites.

Las imágenes de vista previa y los iconos de las tarjetas de enlace y de vídeo viajan también dentro del
`.lienzo`.

Los agentes también pueden preparar el archivo: pide a Claude "exporta el tablero X a un .lienzo" y la skill
usa `lienzo export … --format lienzo --with-children`.

## Documentación

- `docs/SPEC.md`: especificación de la etapa 1 (modelo de datos, CLI, MCP, app de macOS, criterios de
  aceptación).
- `docs/SPEC-MOBILE.md`: alcance de iPad y Android en la etapa 1.
- `docs/CORE_API.md`: API pública de LienzoCore (el contrato que implementan Swift y Kotlin).
- `docs/APP_NOTES.md`: notas de implementación de la app de macOS (arquitectura, tests, limitaciones).
- `docs/MOBILE_NOTES.md`: notas de implementación de iPad y Android (incluye la instalación en el iPad).
- `conformance/README.md`: el corpus de comportamiento compartido.
- `skill/lienzo/SKILL.md`: la skill de Claude Code.

## Licencia

[MIT](LICENSE) © 2026 Carlos Nexans. Puedes usar, copiar, modificar y distribuir el código, también en productos
comerciales, siempre que conserves el aviso de copyright y el texto de la licencia (la atribución). Componentes de
terceros: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
