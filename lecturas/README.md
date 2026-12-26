# Lecturas

Tu biblioteca de libros (PDF y EPUB), sin conexión: un carrusel para elegir qué leer, un lector cómodo con resaltado,
marcador libre, notas adhesivas y marcadores, búsqueda en los datos y en el texto de todos tus libros, y hojas de
notas por libro que se mandan a [Libreta](../libreta) cuando quieras. Sin cuentas, sin red, sin IA.

Es la tercera app de **Mochila** (con Lienzo y Libreta). Estado: la parte central (núcleo y CLI) está hecha; las apps
de Mac, iPad y Android tienen su primera ronda (biblioteca, lector de PDF y EPUB, herramientas, hojas de notas, envío a
Libreta) y una primera revisión corregida.

## Qué hay

- `Sources/LecturasCore` — el núcleo (Swift): biblioteca SQLite, importación, metadatos, portadas generadas, índice de
  texto completo, búsqueda, `.lecturas` y la parte del lector: texto con posiciones de los PDF, selección, resaltados
  que se reubican solos, índice (esquema del PDF, nav/NCX del EPUB), números de página impresos, búsqueda dentro del
  libro y el saneador de EPUB (sin scripts ni red). Usa LibretaCore de `../libreta`.
- `Sources/lecturas` — la CLI `lecturas` (macOS).
- `android/core` — el núcleo en Kotlin (JVM, paquete `dev.lecturas.core`), portado entero y fijado por los mismos
  casos de `conformance/`: biblioteca, libros, categorías, etiquetas, búsqueda, portadas generadas, `.lecturas`
  idéntico byte a byte, la carga de PDF y EPUB con su indexado, el modelo del lector (texto con posiciones,
  selección, resaltados, índice, búsqueda en el libro, EPUB saneado), las anotaciones con deshacer, las hojas de
  notas, los paquetes `.libreta`, el PDF con anotaciones (idéntico byte a byte al de Swift) y la revisión de la
  biblioteca. Lo que hace cada plataforma a su manera (dibujar páginas, el PDF de las notas) está en
  `docs/ANDROID_NOTES.md`.
- `android/app` — la app de Android (Compose, Android 14 o más nuevo, sin permiso de internet): carrusel Focus,
  cuadrícula y estante, búsqueda, ficha, carga de archivos, lector de PDF y EPUB con Mano, Resaltar, Marcador y Nota (S Pen),
  hojas de notas y envío a Libreta.
- `App/` — las apps de Mac (`Lecturas`) y de iPad (`LecturasPad`), SwiftUI con el código compartido en `App/Shared`:
  carrusel Focus, cuadrícula y estante (etiquetas por cantidad de libros, con filtro), búsqueda que abre la página del
  resultado, ficha, lector de PDF (zoom nítido por regiones, centrado en el puntero) y de EPUB (se abre en segundo
  plano), índice con miniaturas de páginas cuando el libro no trae uno, resaltado, marcador libre también en EPUB,
  notas adhesivas y marcadores, y las hojas de notas (panel o calco) con bolígrafo, lápiz, resaltador, goma, lazo
  (mover, escalar, color, copiar, duplicar, eliminar) y texto. El detalle está en `docs/APP_NOTES.md`.
- `conformance/` — casos compartidos que fijan el comportamiento del núcleo de Swift y del de Kotlin.
- `docs/SPEC.md` (especificación), `docs/CORE_API.md` (API del núcleo), `docs/RFC.md` (con los diagramas de
  arquitectura y la propuesta de respaldo de libros, pendiente de aprobación), `docs/mockups/`.

## Compilar y probar

Hace falta Xcode 16 o más nuevo (Swift 5.10) y la carpeta `../libreta` al lado.

```sh
make build        # núcleo + CLI
make test         # pruebas del núcleo, de la CLI y de conformidad (bibliotecas temporales)
make e2e-noui     # pruebas + conformidad + durabilidad + rendimiento + envío a Libreta (las dos CLI) + guardia de red
make help         # todas las órdenes
make install      # instala la CLI en ~/.local/bin (y sus fuentes de portada en ~/.local/share/lecturas)
```

Para las apps de Apple: `make app` compila la app de Mac, `make app-test` corre sus pruebas de lógica (no abren
ventanas), `make e2e-ui` sus pruebas de interfaz (toman el mouse y el teclado; esperan su turno en
`/private/tmp/lienzo-ui.lock`), `make ipad` compila la app de iPad para el simulador «iPad Pro 11-inch (M5)» y
`make e2e-ipad` corre sus pruebas ahí; `make e2e-ipad-air` las corre en el «iPad Air 11-inch (M3)», en vertical y en
horizontal, con pruebas de que cada pantalla entra entera, también en ventanas angostas de 320, 400 y 590 pt como las
de Split View y Slide Over (`make e2e-ipad-all`, las dos). Nunca se instala nada en un dispositivo.

En el lector, la página sigue al dedo, al Pencil, al mouse o al trackpad y vuelve a su lugar si no la soltás con
decisión, como en Libros; en un EPUB también al cambiar de capítulo (la página del capítulo vecino entra al lado).
En Ajustes → Lectura, «Pasar página» elige entre «Deslizar», «Curvar» (solo iPad, en PDF; los EPUB se deslizan) y
«Scroll».

Para Android hacen falta Android Studio (su JDK) y el SDK de Android en `~/Library/Android/sdk`:
`make android` compila el APK y corre las pruebas de JVM, `make conformance-kotlin` compara el núcleo de Kotlin con la
CLI de Swift y `make e2e-android` corre las pruebas instrumentadas en el emulador `lecturas_e2e` (sin ventana; se
apaga al terminar; un «canario» en tu Mac comprueba que la app no abra ninguna conexión). `make perf-android` mide
tiempos en el emulador, solo a modo informativo. `make seed-wst-android` carga un subconjunto de tu biblioteca de wst
en ese emulador (solo lee wst).

Las pruebas nunca abren tu biblioteca: usan `LECTURAS_HOME=$(mktemp -d)`.

## CLI

```sh
lecturas add ~/Libros --category "Libros de texto" --tag Física
lecturas list --sort autor --length largo
lecturas search "variable compleja"
lecturas show "variable compleja" --toc              # con el índice completo del libro
lecturas search "campo eléctrico" --book <libro> --hits   # cada aparición dentro del libro, con su posición
lecturas edit <libro> --title "…" --year 2004 --isbn 978-84-481-4212-4
lecturas cover <libro> --generated --color terracota
lecturas cover <libro> --png tapa.png --width 600   # dibuja la portada como la app
lecturas export <libro> -o libro.lecturas        # y: lecturas import libro.lecturas
lecturas check --deep
```

Biblioteca: `--home <carpeta>`, si no `$LECTURAS_HOME`, si no `~/Library/Application Support/Lecturas`. Todas las
órdenes aceptan `--json`. Códigos de salida: 0 bien, 1 base de datos, 2 uso, 3 no existe, 4 dato no válido, 5
entrada/salida, 6 conflicto, 7 parcial, 130 interrumpido.

## Datos de desarrollo

`make seed-wst` arma una biblioteca temporal con los libros de `~/wst-mirror/library` (solo lectura: copias APFS
clonadas por la CLI) e imprime su `LECTURAS_HOME`.

## Licencia

MIT (ver `LICENSE`). Fuentes y otros componentes: `THIRD_PARTY_NOTICES.md`.
