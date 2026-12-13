# Avisos de terceros

Lecturas se distribuye con licencia MIT (ver `LICENSE`). Incluye o usa:

| Componente | Uso | Licencia |
| --- | --- | --- |
| Inter 4.1 (Rasmus Andersson) — `shared/fonts/InterVariable*.ttf`, `Inter-Medium.ttf` (instancia estática) | interfaz, autor de las portadas generadas, lector («Sans») | SIL Open Font License 1.1 (`shared/fonts/OFL-Inter.txt`) |
| STIX Two Text (STI Pub Companies) — `shared/fonts/STIXTwoText-*.ttf`, `STIXTwoText-SemiBold.ttf` (instancia estática wght 600 hecha con fontTools) | títulos de las portadas generadas, lector («Serif») | SIL Open Font License 1.1 (`shared/fonts/OFL-STIXTwoText.txt`) |
| Caveat (Impallari Type) — desde `../libreta/shared/fonts` | fuente «Manuscrita» de las hojas de notas | SIL Open Font License 1.1 |
| Tabla de entidades con nombre de HTML5 (WHATWG) — `Sources/LecturasCore/XML/Generated/HTMLEntities.swift` y su copia en Kotlin `android/core/.../generated/HtmlEntities.kt` | lector XML acotado (ambos núcleos) | CC BY 4.0 (especificación HTML de WHATWG) |
| swift-argument-parser (Apple) | CLI `lecturas` | Apache License 2.0 |
| LibretaCore (`../libreta`, mismo autor) | SQLite, JSON, ids, PDF, tinta, paquetes `.libreta` | MIT |
| SQLite, zlib, CoreGraphics, ImageIO, CryptoKit, Compression (sistema) | base de datos, CRC-32, PDF, imágenes, SHA-256, inflate | dominio público / licencias del sistema |
| AndroidX (Core, Activity, Lifecycle, Jetpack Compose, Material 3, Material Icons, Graphics Core, Motion Prediction, SQLite) | app de Android | Apache License 2.0 |
| Kotlin, kotlinx.coroutines (JetBrains) | app y núcleo de Android | Apache License 2.0 |
| Inter, STIX Two Text y Caveat dentro del APK (`assets/fonts`, con sus `OFL-*.txt`) | app de Android | SIL Open Font License 1.1 |
| `shared/epub/paginator.js` (propio) dentro del APK (`assets/epub`) | paginación del EPUB en la app de Android | MIT |

El corpus de pruebas es sintético (`scripts/corpus/make-corpus.py`): texto generado a partir de una lista de palabras
comunes del español; no incluye obras con derechos ni archivos del usuario.
