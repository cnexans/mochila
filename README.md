# Mochila

Apps de código abierto para estudiantes, nativas para macOS, iPad y Android. El código es libre (MIT); la app lista
para instalar se paga una sola vez, sin suscripciones, o se apoya con donaciones. Cada una vive en su carpeta, con su propio Makefile,
especificación, núcleo compartido (Swift y su port a Kotlin) y pruebas end-to-end.

| App | Qué es | Plataformas | Versión |
| --- | --- | --- | --- |
| [Lienzo](lienzo/) | Tableros visuales para ideas (notas, enlaces, vídeos, imágenes, flechas), nativo para IA: los agentes leen y editan la misma biblioteca con la CLI `lienzo` o su servidor MCP | macOS, iPad, Android | [0.1.0](https://github.com/cnexans/mochila/releases/tag/lienzo-v0.1.0) |
| [Libreta](libreta/) | Cuadernos digitales al estilo GoodNotes: escritura a mano con Apple Pencil o S Pen, Markdown, LaTeX, PDFs anotables y escritura a texto | macOS, iPad, Android | [0.1.0](https://github.com/cnexans/mochila/releases/tag/libreta-v0.1.0) |
| [Lecturas](lecturas/) | Biblioteca de PDF y EPUB con búsqueda, anotaciones y envío de hojas a Libreta | macOS, iPad, Android | En desarrollo |

Las tres apps guardan todo en local (SQLite), sin cuentas ni servidores. La interfaz está en español; el código y la
documentación técnica, en inglés.

El [índice de iniciativas](docs/) reúne propuestas, requisitos y registros de cambios por fecha.

## Compilar

Se compila en un Mac con Apple silicon, Xcode 26 y XcodeGen (`brew install xcodegen`); la parte de Android usa
Android Studio y su SDK. Cada app explica sus requisitos y sus targets de `make` en su README:

```sh
cd libreta   # o lienzo, o lecturas
make build   # núcleo + CLI
make test    # pruebas del núcleo y de la CLI
```

Las versiones se publican como releases de código fuente con la etiqueta `<app>-v<versión>`.
Al publicar un release de un commit de `main`, el workflow [Release build](.github/workflows/release.yml) compila esa
app y adjunta al release el APK de Android, la app de Mac y la CLI. La etiqueta debe coincidir con la versión que
llevan los proyectos de Android y de Xcode de la app; si no, el workflow se detiene antes de compilar. Sin los secretos
de firma de Android el APK se adjunta sin firmar, y la app de Mac va firmada ad hoc, sin notarizar.

## Instalar en un iPad o Android

Desde la raíz del repositorio ejecutá `./scripts/install.py` con Python 3.9 o posterior.
Elegí el dispositivo si hay varios y luego la app. Se instala la versión Debug sobre la anterior
sin desinstalarla. Para actualizar, mantené la misma firma.

- **iPad** — En un Mac con Xcode y XcodeGen, iniciá sesión con tu Apple ID en Xcode.
  Vinculá el iPad, activá el modo de desarrollador y desbloquealo. Indicá el Team ID de
  Signing & Capabilities cuando se solicite o guardalo en `.ipad-team` en la raíz.
  Con equipo personal, reinstalá cada siete días. Lienzo se firma sin App Groups y su
  extensión guarda en una carpeta separada.
- **Android** — Instalá el JDK y el SDK indicados por la app, configurá `ANDROID_HOME`,
  activá la depuración USB y autorizá la computadora. Se omiten los emuladores locales.

Para automatizar, reemplazá ID por el identificador de la lista. Podés elegir
`lecturas`, `libreta`, `lienzo` o `all` para las tres en el mismo dispositivo.

```sh
./scripts/install.py --list --json
./scripts/install.py lecturas --device ID --dry-run --json
./scripts/install.py lecturas --device ID --json
```

Con `--json` no hay preguntas. El resultado en stdout incluye `ok`, `warnings` e
`installed`. Los diagnósticos van a stderr y un error devuelve un código distinto de cero.
Usá `--platform ipad` o `--platform android` para limitar la búsqueda y `--team` para
indicar el equipo de Apple. Si hay varios destinos, especificá `--device`.
La simulación comprueba la selección sin validar la firma ni compilar.

## Estructura

Cada app conserva su historial de git (importado con `git subtree`). Lecturas usa el núcleo de Libreta para las hojas de notas y el intercambio de apuntes. Mantené ambas carpetas juntas al compilar.

## Licencia

[MIT](LICENSE) © 2026 Carlos Nexans, para todo el repositorio. Puedes usar, copiar, modificar y distribuir el código,
también en productos comerciales, siempre que conserves el aviso de copyright y el texto de la licencia (la
atribución). Cada app lista sus componentes de terceros en su `THIRD_PARTY_NOTICES.md`.
