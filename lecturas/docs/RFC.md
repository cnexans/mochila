# Lecturas — RFC

Dec 11, 2026 · @Carlos Nexans

## Resumen

Lecturas es la tercera app de Mochila: una biblioteca de libros y un lector de PDF y EPUB que funcionan sin conexión, para Mac, iPad y Android. Es la versión local de wst (Wan Shi Tong), sin IA ni servidor, con el diseño de Libreta y Lienzo.

- **Para quién:** estudiantes que juntan libros, papers, apuntes y guías, y quieren encontrarlos, leerlos y tomar notas en un solo lugar.
- **Qué conserva de wst:** el carrusel Focus de portadas, las categorías (Libros, Papers, Guías…), la ficha de cada libro y la búsqueda.
- **Qué agrega:** un lector propio con índice, marcadores, resaltado, notas adhesivas y un cuaderno de notas por libro, que se puede enviar a Libreta.
- **Qué deja fuera:** todo lo que en wst usa IA o red: metadatos generados, temas detectados, portadas de internet, modo servidor.
- **Licencia y modelo:** MIT con atribución (© 2026 Carlos Nexans), como el resto de Mochila: pago único o donación.

Las pantallas están en los [mockups de Lecturas](https://claude.ai/artifact/EEDgQueezH12T7LuRFaACe): biblioteca Focus, cuadrícula y búsqueda, ficha tras cargar, lector con panel de notas, lector con calco, nota adhesiva e índice, y la biblioteca en Android.

## Decisiones

Tomadas por Carlos el 11 de diciembre de 2026. Cambiar cualquiera requiere actualizar este RFC y los mockups antes del código.

| Tema | Decisión |
| --- | --- |
| Nombre | Lecturas |
| Plataformas | Mac, iPad y Android, como Libreta y Lienzo |
| Datos de wst | La app empieza de cero, sin importador. Para desarrollo y pruebas de interfaz, un script copia la biblioteca de wst a una biblioteca de prueba, solo leyendo \~/wst |
| Vista principal | Carrusel Focus de portadas; además cuadrícula y fila «Seguir leyendo» |
| Categorías | Las de wst más las que crea el usuario; categoría y etiquetas se ponen a mano |
| Largo | Filtro por páginas en tramos: Corto (menos de 100), Medio (100 a 300), Largo (más de 300) |
| Búsqueda | Metadatos y texto completo de los libros, local |
| Cargar | Se copia a la biblioteca de Lecturas y se renombra; el original queda intacto |
| Metadatos | Se leen del archivo y luego se editan en la ficha |
| Formatos | PDF y EPUB |
| Pasar páginas | Página a página por defecto; scroll continuo como ajuste |
| Lápiz | Barra de herramientas con Mano por defecto |
| Resaltar | Selección de texto con colores y también marcador libre |
| Notas adhesivas | Con texto o a mano alzada; en la página se ven como un ícono que se abre con un toque |
| Notas | Un cuaderno por libro; cada nota guarda la página donde se escribió |
| Hoja de notas | Panel lateral o calco translúcido, a elección; se muestra y oculta |
| Referencia en EPUB | Solo el capítulo, si el EPUB lo tiene; si no, ninguna |
| Enviar a Libreta | Un cuaderno por libro que se va llenando; solo viajan las hojas de notas |
| Sincronización | Ninguna en v1; exportar e importar un libro con sus notas |
| Proceso | RFC y mockups aprobados por Carlos el 11 de diciembre de 2026; implementación por agentes con revisores |
| Libro sin portada | Se genera una con color de fondo, el título y, opcionalmente, el autor |
| Ícono | C · «Leer y marcar»: libro abierto con un resaltado amarillo y una nota adhesiva azul sobre terracota #B5532F (docs/icon.svg; plano y a sangre, como los de Libreta y Lienzo) |
| CLI | lecturas en Mac, como libreta y lienzo, sobre la misma biblioteca que la app |

## Biblioteca

La biblioteca abre en el carrusel Focus: una portada grande al centro, las vecinas inclinadas en 3D a los lados y el fondo teñido con el color de la portada enfocada.

- **Focus:** se navega con flechas ←/→, deslizando con el dedo, el lápiz o el trackpad. Enter o un toque en un libro lo abre donde quedó (seguir leyendo); la ficha se abre con el botón de información de la portada enfocada, manteniendo pulsado o con clic derecho, y con ⌘I en Mac. Bajo la portada: título, autor, categoría, páginas y progreso de lectura.
- **Cuadrícula:** todas las portadas en filas, con la misma selección por teclado. La vista elegida se recuerda.
- **Seguir leyendo:** una fila arriba con los libros abiertos recientemente, cada uno con su página actual y una barra de progreso. Un toque abre el libro donde quedó.
- **Categorías:** vienen creadas las de wst: Libros, Novelas, Libros de texto, Papers, Apuntes, Ejercicios, Guías teóricas y Guías prácticas. El usuario crea, renombra y borra las suyas. Cada libro tiene una categoría.
- **Etiquetas:** texto libre, varias por libro, escritas a mano en la ficha con autocompletado de las existentes. Se guardan tal como se escriben, con espacios, tildes y mayúsculas («Juegos de rol», «Física II»), sin # ni guiones; dos etiquetas que solo difieren en mayúsculas o tildes se tratan como la misma.
- **Filtros:** chips arriba del carrusel por categoría, por etiqueta y por largo (Corto, Medio, Largo). Los filtros se combinan y se quitan con un toque.
- **Orden:** título, autor, año, recién agregados, recién leídos y páginas.
- **Búsqueda (⌘F o la lupa):** un solo campo que busca a la vez en metadatos (título, autor, etiquetas, editorial, ISBN) y en el texto completo de los libros. Los resultados por metadatos van primero; debajo, las coincidencias dentro de los libros con el fragmento y la página. Un toque en un fragmento abre el libro en esa página con la frase resaltada.
- **Ficha del libro:** portada, título, autor, año, editorial, ISBN, idioma, páginas, categoría, etiquetas, fecha de carga y archivo original. Botones Leer, Abrir en Libreta, Editar, Exportar y Eliminar. Todo es editable salvo páginas y archivo.

## Cargar libros

Cargar un libro lo copia a la biblioteca de Lecturas; el archivo original nunca se mueve, renombra ni borra.

1. **Elegir:** botón Cargar (selector de archivos o carpeta), arrastrar y soltar en Mac y iPad, o «Compartir → Lecturas» desde otra app en iPad y Android. Se aceptan .pdf y .epub; el resto se rechaza con un aviso.
2. **Duplicados:** si el SHA-256 del archivo ya está en la biblioteca, se omite y se avisa «Ya está: \<título>».
3. **Metadatos locales:** título, autor, año, editorial, idioma e ISBN de los metadatos incrustados (Info y XMP del PDF, OPF del EPUB). Si faltan, se toman del nombre del archivo con el patrón «Autor - Título (Año)». Páginas del PDF; en EPUB, capítulos.
4. **Portada:** la del EPUB si la declara; en un PDF, la primera página si parece una portada (poco texto y una imagen grande). Si no hay portada, Lecturas genera una: color de fondo de una paleta fija elegido según el título, el título en serif y, opcionalmente, el autor. En la ficha se elige entre la portada del libro y la generada; de la generada se cambia el color y se muestra u oculta el autor. Swift y Kotlin generan la misma portada, verificado por la prueba de conformidad.
5. **Copia y nombre:** el archivo queda como «Autor - Título (Año).pdf» en la biblioteca, con « (1)» si el nombre ya existe. Si se corrigen los metadatos, el archivo se renombra igual.
6. **Texto para buscar:** el texto de cada página se indexa en segundo plano; el libro se puede abrir antes de que termine. Un PDF escaneado sin capa de texto se marca «Sin texto» y solo se busca por metadatos (OCR queda para después).
7. **Ficha:** al terminar una carga, se muestra la ficha de cada libro nuevo para elegir categoría, poner etiquetas y corregir lo que haga falta. Se puede saltar; la categoría por defecto es Libros.

Una carga de muchos archivos muestra una lista con el estado de cada uno (cargado, omitido, falló) y se puede cancelar.

## Lector

El lector abre el libro en la última página leída, página a página, con la herramienta Mano activa: nada se raya por accidente.

- **Pasar páginas:** deslizar horizontal, tocar los bordes, flechas o barra espaciadora. En iPad y Mac apaisados se ven dos páginas. Ajuste «Scroll continuo» para una tira vertical, como Libreta. Pellizcar hace zoom en los dos modos.
- **EPUB:** se pagina al tamaño de la pantalla; tamaño de letra, tipografía (serif o sans) y fondo (blanco, sepia, oscuro) se ajustan. El progreso se mide en porcentaje y capítulo.
- **Barra inferior:** deslizador de página con miniaturas al arrastrar y «p. 47 de 388» (en EPUB, el capítulo y el porcentaje).
- **Índice:** del esquema del PDF o la tabla de contenidos del EPUB. Se abre en un panel, muestra los niveles anidados y marca la sección actual; un toque salta. Si el libro no trae índice, el panel lo dice y ofrece las miniaturas.
- **Marcadores:** un toque en la cinta de la esquina marca la página, con nombre opcional. El panel lateral tiene pestañas Índice, Marcadores, Resaltados y Notas, cada entrada con su página.
- **Buscar en el libro:** campo con la lista de coincidencias, su fragmento y su página; flechas para ir de una a otra, resaltadas en la página.

### Herramientas

La barra del lector tiene cuatro herramientas. El dedo siempre navega; el lápiz y el mouse hacen lo que diga la herramienta activa.

| Herramienta | Qué hace |
| --- | --- |
| Mano (por defecto) | Lápiz, dedo y mouse solo pasan páginas, desplazan y hacen zoom. Tocar un resaltado o una nota adhesiva la abre. |
| Resaltar texto | Arrastrar sobre el texto lo selecciona y lo resalta en el color elegido (amarillo, verde, azul, rosa). Un toque en un resaltado permite cambiar el color, agregar una nota o borrarlo. En páginas sin texto, el arrastre marca un rectángulo. |
| Marcador libre | Trazo de resaltador a mano alzada, translúcido, con los mismos colores y un borrador de trazo. |
| Nota adhesiva | Un toque en la página deja una nota en ese punto y la abre para escribir con teclado o a mano. Cerrada, se ve como un pequeño cuadrado de color en el margen; un toque la abre, arrastrarla la mueve. |

Al igual que en Libreta, doble toque o apretón del Pencil y el botón del S Pen vuelven a la herramienta anterior, y mantener la barra espaciadora en Mac y iPad activa Mano mientras se mantiene.

Resaltados, trazos, notas adhesivas y marcadores se guardan en Lecturas, nunca dentro del PDF. «Exportar» puede generar una copia del PDF con los resaltados y las notas incrustados.

## Notas

Cada libro tiene su cuaderno de notas, una Libreta simplificada dentro del lector. Cada hoja guarda dónde estabas en el libro al crearla.

- **Abrir:** el botón Notas de la barra (o ⌘⇧N) despliega la hoja; el mismo botón la oculta. El libro y la hoja se usan a la vez: el lector mantiene la página y la herramienta propias.
- **Dos presentaciones, a elección desde la propia hoja:**
  - **Panel lateral:** se desliza desde la derecha y ocupa alrededor del 40 % en iPad apaisado y Mac; el libro queda al lado. En teléfono y iPad vertical ocupa la mitad inferior. El borde se arrastra para cambiar el ancho.
  - **Calco:** una hoja translúcida sobre la página, con la opacidad ajustable, para escribir viendo el libro debajo. Mientras está visible, el libro no se mueve; Mano se usa para mover la hoja.
- **Herramientas de la hoja:** las de Libreta reducidas a bolígrafo, lápiz, resaltador, borrador, lazo y texto, con la misma tinta y el mismo papel (rayado, cuadriculado, liso). Sin PDFs, imágenes, fórmulas ni escritura a texto.
- **Referencia:** al crear una hoja se le pone la etiqueta «p. 47» con la página visible en ese momento (en EPUB, el nombre del capítulo si existe; si no, ninguna). Un toque en la etiqueta lleva el libro a esa página. «Nueva hoja» siempre usa la página actual.
- **Todas las notas:** la pestaña Notas del panel lateral lista las hojas del libro en orden de página, con miniatura y referencia. Desde ahí se abren, se borran o se envían a Libreta.
- **Biblioteca:** la ficha muestra cuántas hojas, resaltados y notas adhesivas tiene el libro.

## Integración con Libreta

Lecturas manda a Libreta tres cosas, y todas llegan a un mismo cuaderno por libro, «Notas — \<Título>», que se crea la primera vez y después crece por el final.

| Acción | Dónde está | Qué llega a Libreta |
| --- | --- | --- |
| Abrir en Libreta | Ficha del libro | El PDF entero como cuaderno nuevo con su nombre, como si se importara en Libreta. No usa el cuaderno de notas. |
| Enviar página actual | Barra del lector | La página visible como página PDF (en EPUB, lo que se ve en pantalla), con la etiqueta «p. 47». |
| Enviar notas | Pestaña Notas y menú de cada hoja | Las hojas elegidas, o todas, como páginas de Libreta editables (tinta y texto), cada una con su referencia. |

- **Qué no viaja:** resaltados, trazos del marcador libre, notas adhesivas y marcadores se quedan en Lecturas.
- **Sin duplicar:** cada hoja enviada recuerda su envío; volver a enviar «todas» solo agrega las nuevas o las cambiadas desde el último envío (las cambiadas llegan como página nueva, no reemplazan la anterior).
- **Cómo pasa entre apps:** Lecturas escribe un paquete .libreta con el identificador estable del libro y lo entrega con el mecanismo del sistema: «Abrir con Libreta» en Mac, la hoja de compartir en iPad y un intent explícito a dev.libreta.app en Android. No se usan carpetas compartidas ni red.
- **Cambio necesario en Libreta:** al recibir un paquete de Lecturas, Libreta busca el cuaderno con ese identificador y agrega las páginas al final; si no existe (o se borró), lo crea. Esto se especifica en el SPEC de Libreta antes de implementarlo.
- **Sin Libreta instalada:** los botones de envío explican que hace falta Libreta y ofrecen exportar el paquete o un PDF.

## CLI

`lecturas` es la CLI de Mac, como `libreta` y `lienzo`. Usa la misma biblioteca que la app (\~/Library/Application Support/Lecturas) y sirve para scripts, pruebas y el set de datos de wst. Todos los comandos aceptan `--json`.

| Comando | Qué hace |
| --- | --- |
| `lecturas add <archivos o carpetas>` | Carga PDF y EPUB igual que la app: copia, metadatos, portada e índice de texto. Acepta `--category` y `--tag`. |
| `lecturas list` | Lista libros; filtra con `--category`, `--tag` y `--length corto\|medio\|largo`, y ordena con `--sort`. |
| `lecturas show <libro>` | Ficha, progreso, marcadores, resaltados, notas adhesivas y hojas de notas. |
| `lecturas search <texto>` | Busca en metadatos y en el texto completo; devuelve libro y página. |
| `lecturas edit <libro>` | Cambia título, autor, año, editorial, ISBN, idioma y categoría; `--add-tag` y `--remove-tag`. |
| `lecturas cover <libro>` | `--generated` (con `--color` y `--no-author`), `--from-page N` o `--image <archivo>`. |
| `lecturas category`, `lecturas tag` | Crear, renombrar, borrar y listar con cuántos libros tiene cada una. |
| `lecturas export <libro>` | Paquete .lecturas, PDF con las anotaciones (`--annotated`) o las notas como .libreta. |
| `lecturas import <archivo.lecturas>` | Importa un libro con sus anotaciones y notas. |
| `lecturas remove <libro>` | Borra el libro y sus anotaciones; pide confirmación salvo con `--yes`. |
| `lecturas check`, `lecturas version` | Revisa la integridad de la base; muestra la versión. |

`<libro>` es el identificador o un texto que coincida con un solo libro.

- **Sin IA ni red:** como la CLI de Libreta, no tiene MCP ni hace conexiones.
- **Datos de wst:** `make seed-wst` arma la biblioteca de prueba con `lecturas add` y `lecturas edit`, así esos libros pasan por el mismo camino que los que carga un usuario.
- **iPad y Android:** no tienen CLI. Las pruebas cruzadas usan la CLI de Mac para escribir y leer bibliotecas y paquetes .lecturas, como en Libreta.

## Arquitectura

Lecturas sigue el modelo de Libreta: un núcleo en Swift, su port en Kotlin verificado con el mismo corpus, y apps nativas encima. La tinta, la hoja de notas y el texto de los PDF vienen del núcleo de Libreta.

### Componentes

Las apps son finas: la lógica (cargar, metadatos, portadas, búsqueda, anotaciones, notas, paquetes) vive en el núcleo, que existe dos veces, en Swift y en Kotlin, y las dos versiones pasan el mismo corpus de conformidad. Todo corre en el dispositivo; no hay servidor.

```mermaid
flowchart TB
    subgraph apple["Mac y iPad"]
        mac["Lecturas (Mac)<br/>SwiftUI + PDFKit + WKWebView"]
        pad["LecturasPad (iPad)<br/>SwiftUI + PDFKit + WKWebView"]
        cli["CLI lecturas (Mac)<br/>add, list, search, edit, export…"]
    end
    subgraph droid["Android"]
        app["Lecturas (Android)<br/>Compose + PdfRenderer + WebView"]
    end
    subgraph core["Núcleo de Lecturas"]
        lc["LecturasCore (Swift)"]
        kc["lecturas :core (Kotlin)"]
        conf[("conformance/<br/>corpus compartido")]
    end
    subgraph lib["Núcleo de Libreta (../libreta)"]
        ls["LibretaCore (Swift)<br/>PDF, tinta, cuadernos"]
        lk["dev.libreta.core (Kotlin)"]
    end
    mac --> lc
    pad --> lc
    cli --> lc
    app --> kc
    lc --> ls
    kc --> lk
    conf -. "mismas entradas,<br/>mismas salidas" .- lc
    conf -. "mismas entradas,<br/>mismas salidas" .- kc
    lc --> home[("LECTURAS_HOME<br/>en el dispositivo")]
    kc --> home
```

### Datos en el dispositivo

Cada dispositivo tiene su propia biblioteca. Cargar un libro lo copia; el original no se toca. Entre dispositivos solo viajan paquetes .lecturas (un libro con sus anotaciones y notas) y, hacia Libreta, paquetes .libreta con las hojas de notas.

```mermaid
flowchart LR
    orig["PDF / EPUB del usuario<br/>(queda intacto)"] -- "cargar: copia,<br/>renombra, lee metadatos" --> books
    subgraph home["LECTURAS_HOME"]
        db[("lecturas.db<br/>libros, categorías, etiquetas,<br/>progreso, anotaciones,<br/>FTS5 de metadatos y texto")]
        books["books/<br/>«Autor - Título (Año).pdf»"]
        covers["covers/<br/>portadas del libro"]
        notes["notes/<br/>cuadernos de notas<br/>(formato de Libreta)"]
        tmp["tmp/outbox/"]
    end
    books -- "indexar texto" --> db
    notes -- "Enviar a Libreta<br/>(.libreta)" --> tmp
    tmp -- "abrir con Libreta /<br/>compartir / intent" --> libreta["Libreta<br/>«Notas — Libro»"]
    db -- "Exportar (.lecturas)" --> pkg["paquete .lecturas<br/>libro + JSON + hojas"]
    pkg -- "Importar en otro<br/>dispositivo" --> other["Lecturas en<br/>otro dispositivo"]
```

### Detalle

- **Código:** carpeta lecturas/ del monorepo Mochila, con Sources/LecturasCore (paquete Swift), Sources/lecturas (la CLI), App/ (XcodeGen: Lecturas para Mac y LecturasPad para iPad), android/ (:core y :app) y docs/ (SPEC y mockups). Identificador dev.lecturas.app.
- **Reutilización de Libreta:** LecturasCore depende de LibretaCore por ruta local (../libreta) y el :core de Kotlin de dev.libreta.core por build compuesto. Si Lecturas necesita algo nuevo de ese núcleo, como la posición de cada palabra para seleccionar texto, se agrega en Libreta con sus pruebas.
- **Datos:** LECTURAS\_HOME (Application Support/Lecturas en Apple, almacenamiento interno en Android) guarda lecturas.db, books/, covers/ y notes/. En lecturas.db: libros, categorías, etiquetas, progreso, marcadores, resaltados, trazos, notas adhesivas, hojas de notas y envíos a Libreta; una tabla FTS5 para metadatos y otra con el texto de cada página.
- **Intercambio:** .lecturas es un zip con el libro, un JSON con metadatos y anotaciones, y las hojas de notas. Swift y Kotlin lo leen y escriben igual, y lo comprueba la prueba de conformidad.
- **Lectura:** PDF con PDFKit en Apple y PdfRenderer en Android, con selección basada en el texto posicionado del núcleo. EPUB con un paginador propio sobre WKWebView o WebView, sin ejecutar scripts del libro.
- **Sin red:** ninguna dependencia de red. La app Android no declara el permiso INTERNET y las vistas web bloquean cualquier carga externa.

## Propuesta: respaldo de libros (pendiente de aprobación)

Pedido de Carlos del 11 de diciembre de 2026: poder recuperar los libros en un dispositivo nuevo. Es una propuesta; no cambia v1 hasta que se apruebe, y al aprobarla se actualizan este RFC, los mockups y la regla «sin red».

**Qué es:** un servicio de respaldo, no de sincronización. El dispositivo sigue siendo la fuente: cada libro vive en el dispositivo como copia propia, se lee sin conexión y el servicio solo guarda una copia cifrada para restaurar. No hay lectura en la nube, ni edición desde dos dispositivos a la vez, ni mezcla de cambios.

| Tema | Propuesta |
| --- | --- |
| Qué se respalda | El archivo de cada libro (PDF o EPUB) y, en un manifiesto, sus metadatos, categoría, etiquetas, portada elegida, progreso, anotaciones y hojas de notas, en el formato de .lecturas. Las portadas generadas y el índice de texto no viajan: se rehacen al restaurar |
| Cuándo | Activado por el usuario en Ajustes («Respaldar mis libros»), apagado por defecto. Sube en segundo plano los libros nuevos o cambiados, con Wi‑Fi y, en iPad y Android, con el dispositivo cargando |
| Cifrado | De extremo a extremo: se cifra en el dispositivo con una clave de la cuenta que el servicio no conoce (AES‑256‑GCM o XChaCha20‑Poly1305). La clave se guarda en el llavero del sistema y se puede recuperar con una «clave de recuperación» de 24 palabras que se muestra una vez. El servidor ve blobs opacos y su tamaño |
| Nombres en el servidor | Cada blob se nombra con un HMAC del sha256 del libro con una clave del usuario: el mismo libro no se sube dos veces y el servidor no puede saber qué libro es |
| Restaurar | En el dispositivo nuevo: iniciar sesión y la clave (del llavero sincronizado o la de recuperación). Lecturas baja la lista de libros y muestra la biblioteca al instante con portadas generadas (la del libro aparece cuando baja su archivo); los archivos bajan en segundo plano, o a pedido al abrir un libro. Cada libro entra por el mismo camino que importar un .lecturas (mismos ids, anotaciones y notas) |
| Borrar | Quitar un libro del dispositivo lo quita del respaldo a los 30 días (papelera del respaldo). «Borrar mi respaldo» elimina todo en el servidor de inmediato |
| Cuenta | Iniciar sesión con Apple, con Google o con una passkey; sin contraseñas propias |
| Infraestructura | Cloudflare R2 (almacenamiento, sin costo de salida) y un Worker como API con cuotas por usuario, en la cuenta de Cloudflare de Mochila. A precios de lista de R2, una biblioteca de 8 GB cuesta unos 0,12 USD por mes |
| Red | El código de red vive solo en un módulo «Respaldo» y habla solo con el dominio del servicio. Con el respaldo apagado, Lecturas no abre ninguna conexión (la prueba actual sigue valiendo); con el respaldo prendido, la prueba verifica que no hay conexiones a ningún otro host. Android pasa a declarar INTERNET |
| Límites | Los mismos de la app (2 GiB por libro); cuota por cuenta a definir |

```mermaid
flowchart LR
    subgraph dev["Dispositivo (fuente)"]
        home[("LECTURAS_HOME<br/>libros + lecturas.db")]
        mod["Módulo Respaldo<br/>cifra en el dispositivo"]
        kc["Llavero<br/>clave de la cuenta"]
    end
    subgraph cf["Cloudflare (solo respaldo)"]
        api["Worker /v1<br/>auth, cuotas, URLs firmadas"]
        r2[("R2<br/>blobs cifrados<br/>por usuario")]
    end
    idp["Apple / Google /<br/>passkey"]
    home --> mod
    kc --> mod
    mod -- "HTTPS: blobs cifrados" --> api
    api --> r2
    mod -. "iniciar sesión" .-> idp
    new["Dispositivo nuevo"] -- "restaurar" --> api
```

```mermaid
sequenceDiagram
    participant L as Lecturas (dispositivo nuevo)
    participant A as API de respaldo
    participant R as R2
    L->>A: iniciar sesión (Apple / Google / passkey)
    A-->>L: token de la cuenta
    Note over L: clave de cifrado: llavero sincronizado<br/>o clave de recuperación
    L->>A: lista de libros
    A-->>L: índice cifrado (manifiestos)
    Note over L: descifra y muestra la biblioteca<br/>con portadas generadas
    loop cada libro (en segundo plano o al abrirlo)
        L->>A: pedir blob (HMAC del sha256)
        A-->>L: URL firmada
        L->>R: GET blob cifrado
        R-->>L: blob
        Note over L: descifra, verifica el sha256 e importa<br/>como un .lecturas (mismos ids y notas)
    end
```

**Notas enviadas a Libreta:** viajan con Libreta, no con este respaldo. Para que un cuaderno «Notas — …» mudado a otro dispositivo siga recibiendo hojas sin duplicarse, Libreta decidió que su exportación lleve el vínculo con Lecturas (SPEC de Libreta, «Implementation decisions»); eso tiene que estar hecho antes de lanzar el respaldo.

**Alternativas consideradas:**

- **Carpeta elegida por el usuario** (iCloud Drive, Google Drive o un disco, desde el selector de archivos del sistema): Lecturas escribe ahí un paquete por libro y el sistema lo sube. La app sigue sin código de red y no hay servidor, pero depende de que el usuario tenga esa nube, el paso entre iPad y Android no es directo y restaurar es manual. Sirve como primer paso, o como opción para quien no quiere cuenta.
- **iCloud (CloudKit) en Apple y Google Drive (appDataFolder) en Android:** sin servidor propio, pero no permite pasar de iPad a Android, son dos implementaciones distintas y las cuotas son las del usuario.
- **Servicio propio (la propuesta):** una sola implementación para las tres plataformas, cifrado de extremo a extremo y restauración guiada. Requiere operar un Worker y un bucket, y cambia la regla «sin red» a «sin red salvo el respaldo, opcional».

**Preguntas abiertas para Carlos:** gratis con cuota o parte del pago único; si las notas y anotaciones viajan desde el principio o solo los libros; cuota por cuenta; si la opción de carpeta sale antes que el servicio.

## Fuera de alcance en v1

- **IA:** metadatos generados, resúmenes, temas detectados, búsqueda semántica y enriquecimiento con búsqueda web.
- **Red:** portadas de Open Library o Google Books, modo servidor, respaldo en la nube.
- **Sincronización** entre dispositivos; solo exportar e importar un libro con sus notas (paquete .lecturas).
- **OCR** de PDFs escaneados.
- **Otros formatos:** DjVu, MOBI, CBZ.
- **Importar desde wst.**
- **iPhone y Android en teléfono como objetivo principal:** la app corre, pero el diseño se prueba en iPad, Mac y tablet o teléfono grande (Galaxy S26 Ultra).

Posibles etapas siguientes, sin compromiso: OCR local, sincronización, temas sugeridos sin IA a partir de las etiquetas.

## Criterios de aceptación

Cada criterio tiene una prueba automatizada en las tres plataformas salvo que diga lo contrario. Las pruebas usan una biblioteca temporal (LECTURAS\_HOME), nunca la real.

- [ ] Cargar 50 PDFs y 10 EPUB de prueba: los originales quedan intactos (mismo hash), los duplicados se omiten y cada libro tiene título, autor, páginas y portada sacados del archivo.
- [ ] El carrusel Focus mantiene 60 fps con 500 libros en Mac e iPad; los filtros por categoría, etiqueta y largo dan el resultado esperado.
- [ ] Buscar una frase que solo está en la página 312 de un libro devuelve ese libro con la página 312 y abre el lector ahí.
- [ ] Con Mano activa, un arrastre de lápiz, dedo o mouse pasa página y no crea nada.
- [ ] Resaltar texto, trazar con el marcador, poner una nota adhesiva y un marcador; cerrar y reabrir la app: todo sigue en su lugar.
- [ ] El índice de un PDF con esquema de tres niveles se muestra completo y cada entrada salta a su página.
- [ ] Una hoja de notas creada en la página 47 lleva «p. 47» y su toque vuelve a esa página; en EPUB lleva el capítulo.
- [ ] Enviar notas dos veces a Libreta crea un cuaderno y luego solo le agrega las hojas nuevas.
- [ ] Lecturas no abre ninguna conexión de red (prueba que falla ante cualquier socket).
- [ ] Un paquete .lecturas exportado en Mac se importa en Android con el libro, sus resaltados y sus notas (prueba de conformidad Swift ↔ Kotlin).
- [ ] Un PDF de apuntes sin portada muestra la portada generada, con el mismo color y texto en Mac, iPad y Android; cambiarla a «del libro» y volver funciona.
- [ ] Cada comando de la CLI hace lo mismo que su acción en la app, sobre la misma biblioteca, y su salida `--json` es estable (pruebas de la CLI).
- [ ] Manual en el iPad y el S26 de Carlos: leer un capítulo con el Pencil y el S Pen usando Mano, resaltar y tomar una nota.

### Datos de prueba: la biblioteca de wst de Carlos

La interfaz se prueba con la biblioteca real de wst, porque tiene lo que los datos sintéticos no tienen: portadas, etiquetas, índices y libros de 1 a 1 452 páginas. El mirror \~/wst-mirror tiene 291 libros (290 PDF y 2 EPUB, 7,9 GB), todos con portada y etiquetas.

- **Script de desarrollo:** `make seed-wst` (por defecto desde \~/wst-mirror/library; se puede cambiar con WST\_LIBRARY) crea una biblioteca de Lecturas en una carpeta temporal. Lee wst.db en solo lectura y clona los PDF y las portadas con copias APFS, que no ocupan espacio extra.
- **Correspondencia:** el tipo de wst pasa a la categoría (book → Libros, paper → Papers, guide-theory → Guías teóricas, guide-practice → Guías prácticas). Las etiquetas y los temas pasan a etiquetas, y el título, autor, año, editorial, ISBN e idioma pasan tal cual. La portada de wst reemplaza la de la primera página.
- **Límites:** nunca escribe en \~/wst ni en \~/wst-mirror, no se incluye en la app y sus datos no entran al repo. Las pruebas automatizadas siguen usando el corpus sintético; este set es para mirar la UI y medir el rendimiento con una biblioteca de tamaño real.
- **En dispositivos:** `make seed-wst-ipad` y `make seed-wst-android` cargan un subconjunto (por defecto 60 libros, con todas las categorías y los 2 EPUB) en la app de prueba del simulador o emulador. En el iPad y el S26 de Carlos solo se carga cuando él lo pide.
