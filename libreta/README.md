# Libreta

Libreta es una app open source de cuadernos digitales, al estilo GoodNotes, para macOS, iPad y Android.
Escribe a mano con Apple Pencil o S Pen, teclea texto con Markdown y LaTeX, inserta imágenes y anota PDFs.
Todo es local: sin cuentas, sin sincronización y sin IA.

- Especificación: [docs/SPEC.md](docs/SPEC.md)
- API del núcleo: [docs/CORE_API.md](docs/CORE_API.md)
- Corpus de conformidad (Swift y Kotlin se comportan igual): [conformance/README.md](conformance/README.md)
- Notas de Android (núcleo Kotlin y app): [docs/ANDROID_NOTES.md](docs/ANDROID_NOTES.md)
- Notas de las apps de Apple (macOS e iPad): [docs/APP_NOTES.md](docs/APP_NOTES.md)

> Capturas de pantalla: próximamente.

## Estado

| Parte | Estado |
| --- | --- |
| Núcleo Swift (`LibretaCore`): biblioteca SQLite, carpetas, libretas, páginas, elementos, deshacer/rehacer, búsqueda, papelera, imágenes, `.libreta` | listo |
| CLI `libreta` | listo |
| Tinta (`LibretaCore/Ink`): bolígrafo, pluma, lápiz, marcador, resaltador; estabilización, borrador preciso, lazo, reconocimiento de formas | listo |
| Render (lista de dibujo + CoreGraphics), 10 papeles × 4 colores × 4 tamaños, 16 portadas con variantes, fórmulas LaTeX (MathJax 3), importar PDF (con texto buscable) y exportar a PDF vectorial, PNG y JPEG | listo |
| Núcleo Kotlin (`android/core`): el mismo núcleo portado a Kotlin/JVM, verificado con el mismo corpus de conformidad y contra la CLI de Swift | listo |
| App de macOS: biblioteca (carpetas, favoritas, recientes, papelera, búsqueda —también en PDFs escaneados con OCR—), hoja de nueva libreta, editor con scroll continuo, zoom 25–800 %, miniaturas, todas las herramientas de la barra, lazo, texto con Markdown y fórmulas (apoyado en el renglón en papel rayado), imágenes, PDF, `.libreta`, escritura a texto (Vision, sin red: líneas en su renglón, escribir dentro de un texto, tachar para borrar, barra para separar o unir palabras), tema claro/oscuro | lista |
| App de Android: biblioteca (carpetas, favoritas, recientes, papelera, búsqueda), nueva libreta, editor con scroll continuo y zoom 25–800 %, tinta de baja latencia con S Pen (presión, inclinación, botón y goma), rechazo de palma, lazo, formas, texto con Markdown y fórmulas, escritura a texto (ML Kit en el dispositivo), imágenes (galería, cámara, compartir), PDF (exportado en vectores), `.libreta`, miniaturas que se reordenan arrastrando, tema claro/oscuro | lista |
| App de iPad: la biblioteca y la hoja de nueva libreta de macOS, editor con tinta propia (sin PencilKit) a 120 Hz con toques combinados y predichos, rechazo de palma, doble toque y apretón del Pencil, cursor en hover, giro del Pencil Pro, escritura a texto (Vision, sin red), texto de la interfaz que sigue el tamaño de letra del sistema, atajos de teclado, arrastrar y soltar, Fotos/Archivos/cámara, compartir PDF/PNG/`.libreta`, Split View | lista |

## Requisitos

- macOS 14 o posterior con Xcode 26 (Swift 5.10+). `sqlite3` (incluido en macOS) para las pruebas de durabilidad.
- iPad: el simulador «iPad Pro 11-inch (M5)» de Xcode.
- Android: Android Studio (su JDK) y el Android SDK en `~/Library/Android/sdk`.

## Compilar y probar

```sh
make build        # núcleo + CLI
make test         # pruebas del núcleo, del CLI y de conformidad
make conformance  # corpus de conformidad: núcleo Swift y núcleo Kotlin (con la CLI de Swift)
make android-core # solo el núcleo Kotlin: compilar + pruebas en la JVM
make e2e-noui     # pruebas + conformidad + durabilidad (kill -9) + rendimiento
make app          # app de macOS (XcodeGen + xcodebuild)
make app-test     # pruebas lógicas de la app (sin interfaz)
make e2e-ui       # pruebas XCUITest de la app: toman el mouse y el teclado, no toques la Mac mientras corren
make perf-ui      # rendimiento de la app (compilación Release; informativo, también toma la interfaz)
make ipad         # app de iPad para el simulador
make e2e-ipad     # pruebas de iPad en el simulador: lógica, XCUITest y presupuestos de rendimiento (CA12)
make android      # app de Android (APK de depuración) + sus pruebas unitarias
make e2e-android  # pruebas en el emulador libreta_e2e (sin ventana) + ida y vuelta de .libreta con la CLI
make help         # todos los objetivos
```

Todas las pruebas usan bibliotecas temporales (`LIBRETA_HOME=$(mktemp -d)`): nunca abren tu biblioteca real.
Las pruebas con interfaz (`e2e-ui`, `perf-ui`, `e2e-ipad`) necesitan el acceso a las herramientas de desarrollo
(`sudo DevToolsSecurity -enable`, una vez): sin él, macOS pide una contraseña y las pruebas se quedarían esperando,
así que no arrancan y lo dicen. Cada corrida tiene plazos: si el ejecutor de pruebas no arranca, se detiene con un
diagnóstico en lugar de quedarse colgado. Si el simulador del iPad deja de rotar (las pruebas en vertical fallan con
`SIMULATOR-ORIENTATION-STUCK`), `make e2e-ipad` lo reinicia y vuelve a correr todas las pruebas que fallaron por eso.

## Instalar

```sh
make install      # CLI en ~/.local/bin/libreta y Libreta.app (Release) en ~/Applications
```

- **macOS**: `make app` genera el proyecto con XcodeGen (`brew install xcodegen`) y compila `Libreta.app`;
  `make install` la copia a `~/Applications`. La app y la CLI comparten la misma biblioteca. Atajos: B, F, P, M, H
  (plumas), E (goma), L (lazo), T (texto), ⌘Z / ⇧⌘Z, ⌘C / ⌘V, ⌫, ⌘F, ←/→ (páginas), ⌘+ / ⌘− / ⌘0.
- **iPad** (iPadOS 17 o posterior): `make ipad` compila `LibretaPad` para el simulador y `make e2e-ipad` corre sus
  pruebas (lógica y XCUITest en el simulador); para un iPad propio, abrí el proyecto en Xcode y elegí tu equipo de
  firma. El Pencil dibuja con presión e inclinación; una vez visto el Pencil, los dedos desplazan y hacen zoom (o
  dibujan, con «Dibujar con el dedo» en «Más»). Dos dedos tocando deshacen; tres, rehacen. Doble toque o apretón del
  Pencil: la acción elegida en Ajustes (goma, herramienta anterior, colores…). Con teclado, los mismos atajos que en
  macOS. Las libretas `.libreta` y los PDF se abren desde Archivos o desde otras apps.
- **Android** (Android 14 o posterior): `make android` genera el APK de depuración
  (`android/app/build/outputs/apk/debug/app-debug.apk`); instalalo con `adb install`. Todo funciona sin red; la
  única excepción es «Escritura a texto», que la primera vez pide permiso para descargar el modelo de escritura en
  español (20 MB) y después funciona sin conexión. Con S Pen: la punta dibuja, el botón lateral (o la goma del lápiz) borra y los
  dedos desplazan y hacen zoom; sin lápiz, el dedo dibuja (se puede cambiar en «Dibujar con el dedo»). Dos dedos
  tocando deshacen; tres, rehacen. Las libretas se comparten como `.libreta` (Exportar → Compartir) y se abren desde
  Archivos o desde otras apps.

## La CLI

```sh
libreta new notebook "Física II" --template grid-5 --cover waves
libreta new text "Física II" 'La **segunda** ley: $F = ma$'
libreta list --json
libreta search segunda
libreta export "Física II" -o fisica.libreta
libreta import fisica.libreta
libreta undo "Física II"

# PDF, imágenes y renders
libreta import apuntes.pdf                            # libreta nueva, una página por página del PDF
libreta export "Física II" --pdf -o fisica.pdf        # PDF vectorial, texto seleccionable
libreta export "Física II" --pdf --pages 1-3,7 -o parte.pdf
libreta export "Física II" --png --page 2 --scale 2 -o p2.png   # o --jpeg
libreta render "Física II" --page 1 -o p1.png         # una página a PNG
libreta render "Física II" --cover -o portada.png     # la portada
libreta render "Física II" --json --items             # la lista de dibujo (JSON)
```

Las fórmulas (`$…$` en línea, `$$…$$` en bloque) se componen con MathJax 3 sin red: el paquete está en
`shared/mathjax/` y `make install` lo copia a `~/.local/share/libreta/`.

La biblioteca está en `~/Library/Application Support/Libreta` (o en `$LIBRETA_HOME` / `--home`). `--json` imprime un
documento JSON; los errores salen en stderr como `{"error":{"code","message","hint"}}` con códigos de salida
0 ok, 1 base de datos, 2 uso, 3 no encontrado, 4 entrada no válida, 5 E/S, 6 conflicto.

## Formato `.libreta`

Un único archivo JSON canónico con la libreta, sus páginas, sus elementos y sus recursos (imágenes y PDF en base64).
Exportar la misma libreta da exactamente los mismos bytes en las tres plataformas. Importar y exportar leen y
escriben el archivo por partes, así que una libreta con PDF grandes no necesita caber en memoria. Las imágenes de un
`.libreta` deben ser PNG o JPEG sin rotación y de hasta 4096 px de lado (como las que guarda la app); un archivo con
otras imágenes se rechaza. Detalles en [docs/CORE_API.md](docs/CORE_API.md#exchange--exchangelibretaarchiveswift).

### Notas desde Lecturas

[Lecturas](../lecturas), la biblioteca de libros de Mochila, envía las notas de cada libro como un `.libreta` con un
objeto extra, `append`. Libreta lo abre igual que cualquier `.libreta` (Abrir con en el Mac, «Abrir en Libreta» en el
iPad, la intención de Android, `libreta import` en la terminal), pero en lugar de crear una libreta nueva cada vez
agrega las páginas al final de **una libreta por libro**, «Notas — <Título>», que se crea la primera vez. Las páginas
que ya habían llegado no se repiten, y nada de lo que hay en esa libreta se modifica. La app abre la libreta en la
primera página nueva y avisa lo que pasó («Se agregaron 2 páginas de Lecturas a «Notas — …»»).
`libreta import --as-new` importa el archivo como libreta nueva. Detalles en
[docs/SPEC.md](docs/SPEC.md#receiving-notes-from-lecturas-added-2026-12-11).

## Licencia

[MIT](LICENSE) © 2026 Carlos Nexans. Puedes usar, copiar, modificar y distribuir el código, también en productos
comerciales, siempre que conserves el aviso de copyright y el texto de la licencia (la atribución). Componentes de
terceros: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
