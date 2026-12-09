# Third-party notices

Libreta is MIT licensed (see `LICENSE`). It includes, links or adapts the following third-party work. Each entry
lists where it is used and its license; full license texts are reproduced below or shipped next to the component.

## Swift Argument Parser

- Used by: the `libreta` CLI (build dependency, Swift Package Manager).
- Source: https://github.com/apple/swift-argument-parser
- License: Apache License 2.0, Copyright (c) Apple Inc. and the Swift project authors.

## fractional-indexing (algorithm)

- Used by: `SortKey` (Swift core) and its Kotlin port — base-62 fractional indexing keys, reimplemented from the
  published algorithm.
- Source: https://github.com/rocicorp/fractional-indexing (after David Greenspan's "Implementing Fractional Indexing").
- License: CC0 1.0 Universal (public domain dedication).

## perfect-freehand (design reference)

- Used by: the ink outline (`Sources/LibretaCore/Ink/InkGeometry.swift` and its Kotlin port) follows the published
  ideas of perfect-freehand (pressure thinning, streamline, start/end taper, rounded caps). No code is copied; the
  outline construction is Libreta's own.
- Source: https://github.com/steveruizok/perfect-freehand
- License: MIT, Copyright (c) 2021 Stephen Ruiz Ltd.

## SplitMix64 and FNV-1a (algorithms)

- Used by: the pencil grain noise, the cover patterns (`CoverRandom`, seeded by FNV-1a) and the test fixture
  generator (`InkGeometry.latticeValue`, `InkFixtureSynth`), reimplemented from the published algorithms (Steele, Lea,
  Flood, "Fast splittable pseudorandom number generators", 2014, and Vigna's reference C code; Fowler, Noll, Vo,
  FNV-1a).
- License: public domain (CC0 reference implementation; FNV is public domain).

## Lienzo

- Used by: parts of the SQLite wrapper (`Sources/LibretaCore/Storage/SQLite.swift`), test and CLI scaffolding, Makefile
  and e2e script structure, the hostile-PDF budget (`Sources/LibretaCore/PDF/PDFBudget.swift`) and the font decoding
  of PDF text extraction (`PDFTextExtractor.FontDecoder`) and the PDF page drawing math
  (`CGDisplayListRenderer.drawPDFPage`), adapted from the sibling project Lienzo. The Kotlin core's PDF parser
  (`android/core/.../PdfReader.kt`: lexer, xref and object streams, filters, budget, RC4/AES decryption) is Lienzo's
  `PdfReader.kt` adapted (package, open result, page enumeration).
- License: MIT, Copyright (c) 2026 Carlos Nexans (same author and license as Libreta).

## MathJax 3

- Used by: math typesetting. `shared/mathjax/mathjax-tex-svg.js` is a vendored bundle of mathjax-full 3.2.2 (TeX input
  with the packages listed in `shared/mathjax/entry.js`, SVG output, lite DOM adaptor), run headless by JavaScriptCore
  (`MathTypesetter`) and by the Android core's JavaScript engine. Rebuilt only by `shared/mathjax/build.sh`.
- Source: https://github.com/mathjax/MathJax-src (npm `mathjax-full`).
- License: Apache License 2.0, Copyright (c) 2009–2022 The MathJax Consortium. The full license text ships next to the
  bundle (`shared/mathjax/LICENSE`); `shared/mathjax/VERSION` records the exact versions and the bundle's sha256.
  The bundle is MathJax's code unmodified except for bundling and minification; `entry.js` is Libreta's glue.

## mhchemParser

- Used by: the `\ce{…}` / `\pu{…}` chemistry notation inside the MathJax bundle (dependency of mathjax-full's mhchem
  package).
- Source: https://github.com/mhchem/mhchemParser (npm `mhchemparser`).
- License: Apache License 2.0, Copyright (c) 2015–2022 Martin Hensel.

## Hershey Fonts (test fixture only)

- Used by: `App/LibretaTests/Fixtures/handwriting-hershey.json`, handwriting test data generated from the
  «Hershey Script 1-stroke» SVG font (npm package `hersheytext` 2.0.0, MIT, Copyright (c) 2014 James T.
  Sanders, https://github.com/techninja/hersheytextjs) by `App/LibretaTests/Scripts/make-handwriting-fixture.py`.
  Nothing of it ships in Libreta.
- Acknowledgements required by the Hershey Fonts' terms:
  - The Hershey Fonts were originally created by Dr. A. V. Hershey while working at the U. S. National Bureau of
    Standards.
  - The format of the Font data in this distribution was originally created by James Hurt, Cognition, Inc., 900
    Technology Park Drive, Billerica, MA 01821 (mit-eddie!ci-dandelion!hurt).
- SVG conversion: Windell H. Oskay (Evil Mad Scientist Laboratories), from Marty McGuire's «Hershey Fonts in SVG».

## esbuild (build tool only)

- Used by: `shared/mathjax/build.sh` to bundle MathJax. Nothing of esbuild ships in Libreta.
- Source: https://github.com/evanw/esbuild
- License: MIT, Copyright (c) 2020 Evan Wallace.

## Fonts

Bundled in `shared/fonts/` (variable TrueType files from https://github.com/google/fonts) and copied into the Apple apps'
bundles (registered per process with CoreText; the CLI uses them when installed, else close system fonts) and into the Android APK's assets. Each font ships with its
license as `shared/fonts/OFL-<Family>.txt`.

- Source Serif 4 (roman and italic; text boxes «Serif») — SIL Open Font License 1.1, Copyright 2014 The Source Serif 4
  Project Authors (https://github.com/adobe-fonts/source-serif).
- JetBrains Mono (roman and italic; «Mono» and code) — SIL Open Font License 1.1, Copyright 2020 The JetBrains Mono
  Project Authors (https://github.com/JetBrains/JetBrainsMono).
- Caveat («A mano») — SIL Open Font License 1.1, Copyright 2014 The Caveat Project Authors
  (https://github.com/googlefonts/caveat).

## Kotlin standard library

- Used by: the Kotlin core (`android/core`) and the Android app.
- Source: https://github.com/JetBrains/kotlin
- License: Apache License 2.0, Copyright JetBrains s.r.o. and Kotlin Programming Language contributors.

## AndroidX SQLite (`androidx.sqlite:sqlite`, `androidx.sqlite:sqlite-bundled`)

- Used by: the Kotlin core's database connection (the same bundled SQLite, with FTS5, on the JVM and on Android).
- Source: https://android.googlesource.com/platform/frameworks/support (androidx.sqlite)
- License: Apache License 2.0, Copyright The Android Open Source Project.

## AndroidX and Jetpack Compose

- Used by: the Android app (`android/app`): Compose UI, Material 3 and Material Icons (extended), Activity,
  Lifecycle/ViewModel, Core KTX, `androidx.graphics:graphics-core` (front-buffered low-latency ink),
  `androidx.input:input-motionprediction`, `androidx.javascriptengine` (MathJax in an isolated JavaScript sandbox),
  `androidx.concurrent:concurrent-futures`; AndroidX Test and Compose UI Test for the instrumented tests only.
- Source: https://android.googlesource.com/platform/frameworks/support
- License: Apache License 2.0, Copyright The Android Open Source Project.

## Google ML Kit Digital Ink Recognition (`com.google.mlkit:digital-ink-recognition`)

- Used by: the Android app's «Escritura a texto» (handwriting → typed text, on device). The library and its
  dependencies (ML Kit common, Google Play services base/tasks, Firebase components and data transport, OkHttp, Okio,
  WorkManager) ship in the APK; the Spanish recognition model is not bundled: it is downloaded once from Google after
  the user accepts the in-app consent dialog. ML Kit's usage logging transport is unregistered in the app's manifest.
- Terms: ML Kit is provided by Google under the ML Kit Terms of Service (https://developers.google.com/ml-kit/terms);
  it is not open source. OkHttp and Okio: Apache License 2.0, Copyright Square, Inc. WorkManager, Firebase components
  and data transport: Apache License 2.0.

## kotlinx.coroutines

- Used by: the Android app (background store work and rendering).
- Source: https://github.com/Kotlin/kotlinx.coroutines
- License: Apache License 2.0, Copyright JetBrains s.r.o. and Kotlin Programming Language contributors.

## JUnit 4 (tests only)

- Used by: the Kotlin core's JVM tests (`android/core/src/test`, `src/testFixtures`) and the app's tests. Nothing of JUnit ships in the app.
- Source: https://github.com/junit-team/junit4
- License: Eclipse Public License 1.0.

## Gradle Wrapper (build tool only)

- Used by: `android/gradlew`, `android/gradle/wrapper/gradle-wrapper.jar` (downloads and runs Gradle to build the
  Android project). Nothing of Gradle ships in the app.
- Source: https://github.com/gradle/gradle
- License: Apache License 2.0, Copyright the original authors (Gradle Inc.).

## SQLite

- Used by: the library database (the system `libsqlite3` on Apple platforms; the bundled SQLite of androidx.sqlite on
  Android).
- License: public domain.

---

## Apache License 2.0 (summary of obligations)

Redistributions must include a copy of the license (https://www.apache.org/licenses/LICENSE-2.0), keep copyright,
patent and attribution notices, and state significant changes. The full text is available at the URL above and is
shipped alongside the bundled MathJax files (`shared/mathjax/LICENSE`; it covers mhchemParser too).

## SIL Open Font License 1.1 (summary of obligations)

The fonts may be bundled, embedded and redistributed with software; they may not be sold by themselves; modified
versions must not use the reserved font names. The full text (https://openfontlicense.org) ships with each font as
`shared/fonts/OFL-<Family>.txt`.
