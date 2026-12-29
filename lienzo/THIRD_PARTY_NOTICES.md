# Third-party notices

Lienzo is MIT licensed (see `LICENSE`). It depends on the following third-party work. Except for the
Lucide icons, none of it is copied into this repository: the build tools download each one, and it ships inside the built
apps under its own license.

| Component | Used by | License |
| --- | --- | --- |
| [Swift Argument Parser](https://github.com/apple/swift-argument-parser) | `lienzo` CLI | Apache License 2.0, © Apple Inc. and the Swift project authors |
| [Kotlin](https://github.com/JetBrains/kotlin) and [kotlinx.coroutines](https://github.com/Kotlin/kotlinx.coroutines) | Android `:core` and `:app` | Apache License 2.0, © JetBrains s.r.o. and contributors |
| [AndroidX](https://developer.android.com/jetpack/androidx) (Core, Activity, Lifecycle, SQLite) and [Jetpack Compose](https://developer.android.com/jetpack/compose) (UI, Material 3, Material Icons) | Android `:app`, `:core` | Apache License 2.0, © The Android Open Source Project |
| [OkHttp](https://github.com/square/okhttp) | Android link previews | Apache License 2.0, © Square, Inc. |
| [Coil](https://github.com/coil-kt/coil) (compose, svg) | Android images | Apache License 2.0, © Coil Contributors |
| [Lucide](https://lucide.dev) icons (`elements/icons`, redrawn as paths by `scripts/generate-elements.py`) | Icons of the elements, all platforms | ISC License, © Lucide Icons and Contributors; some derived from Feather, MIT License, © Cole Bemis (`elements/icons/LICENSE`) |
| [JUnit 4](https://github.com/junit-team/junit4) | Android tests only | Eclipse Public License 1.0 |
| [ZXing core](https://github.com/zxing/zxing) | Android «Dispositivos»: draws and reads the pairing QR on the device | Apache License 2.0, © ZXing authors |
| [AndroidX CameraX](https://developer.android.com/media/camera/camerax) (camera2, lifecycle, view) | Android «Escanear código» while pairing | Apache License 2.0, © The Android Open Source Project |

ZXing core rather than ML Kit barcode scanning: it is pure Java, has no network access or Google Play services
dependency, and both draws and reads the code (docs/2026/12-15-sincronizacion-local).

The Apache License 2.0 text: https://www.apache.org/licenses/LICENSE-2.0
