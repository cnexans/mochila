# Banco de plantillas · Lienzo y Libreta

Plan · 2027-01-02 · en curso: Lienzo tiene el banco en web, Mac, iPad y Android ([estado](#estado))

Carlos pidió un banco de plantillas: agendas, calendarios y papeles como GoodNotes, y tableros de retro, planificación
y demás como Miro y Whimsical. La parte de GoodNotes va en **Libreta** y la de Miro y Whimsical en **Lienzo**
(confirmado por Carlos el 2027-01-02), con una misma idea de producto y dos implementaciones. Los wireframes de las
dos apps están en un artefacto privado de Claude.

## La idea en una línea

Una plantilla **no es un tipo de dato nuevo**: al usarla se convierte en tarjetas o páginas normales, en un solo paso
que se deshace con ⌘Z. Por eso se sincroniza, se exporta y la editan los agentes sin trabajo extra. Y las agendas de
Libreta **se generan** (año, inicio de semana, tamaño y color de papel a elección) en lugar de venir como PDFs fijos,
que es lo que vende GoodNotes.

## Qué encontramos

### Miro, Whimsical, Milanote (tableros)

Cifras de uso que muestra miro.com/templates el 2027-01-02. Whimsical y Milanote no publican cifras.

| Familia | Las más usadas (usos en Miro) | Señal |
| --- | --- | --- |
| Retros | Sailboat 50K (la n.º 1), Starfish 6,7K, Start/Stop/Continue 4,1K, 4 L's 3,9K, Rose/Thorn/Bud 3,5K, Mad/Sad/Glad 1,2K | 1.406 plantillas de retro: la colección más grande, por mucho |
| Planificación | Weekly Wins Planner 19K, Project Timeline 8,9K, Agile Roadmap 8,3K, OKR 5,3K, calendarios anuales ~5K, WBS 4,9K | Kanban, roadmap y sprint planning están en los tres productos |
| Estrategia | Business Model Canvas 12K, Problem Tree 8,1K, SWOT 5,2K, Lean Canvas 4,5K | Matrices 2×2 (Eisenhower, impacto/esfuerzo) en los tres |
| Investigación y diseño | User Journey Map 13K, Customer Journey 8,1K, Empathy Map 6,1K, Service Blueprint 5,8K, Persona 3,6K | |
| Diagramas | Fishbone 14K, Concept Map 5K, SIPOC 4,7K, Swimlane 4,5K, User Flows 4,2K | Whimsical pone diagramas, mapas mentales y flujos primero |
| Talleres | Emotions Wheel 24K, Lightning Decision Jam 12K, Design Sprint 11K | Rompehielos: muy usados, poco valor para estudiantes |
| Creativo (Milanote) | Moodboard, brief, storyboard, plan de proyecto, brainstorming | Sus cinco categorías insignia |

Cómo funciona el selector en los tres: se abre al crear un tablero y desde la barra del tablero; tiene categorías,
búsqueda y vista previa; inserta en el tablero actual o crea uno nuevo; y deja guardar un tablero propio como plantilla
(Milanote: «Convert to template»; Miro: tablero o marco; Whimsical: «Save as template»). Milanote ofrece las
plantillas en la esquina de todo tablero vacío: es el punto de entrada más natural.

No verificado: los artículos de ayuda de Miro devolvieron 403 (los detalles de su selector vienen de fragmentos de
búsqueda) y no hay cifras de Kanban, mapa mental ni flowchart propios de Miro.

### GoodNotes (cuadernos)

| Qué | Hallazgo |
| --- | --- |
| Papeles incluidos | Esenciales (blanco, puntos, cuadrícula, rayado angosto y ancho, flashcards), Escritura (1, 2 y 3 columnas, legal, Cornell), Agenda (mensual, semanal, lista de tareas, contabilidad), Música (pentagrama, tablatura de guitarra). Fuente: una reseña, no la documentación oficial |
| Opciones | Blanco, amarillo y negro; vertical y horizontal; tamaños de A7 a A3, Carta y Tabloide |
| Cambiar plantilla | Por página («Change Template»). Cambiar todo el cuaderno de una vez es un pedido recurrente de sus usuarios |
| Plantillas propias | Se importa un PDF o imagen como papel o portada; solo se usa la primera página del PDF |
| Agendas | Son PDFs con enlaces internos (pestañas por mes). Las páginas que agregás después no quedan enlazadas |
| Qué se vende | La portada del Marketplace la lideran las **agendas con fecha del año** (diaria, semanal, todo en uno, inicio lunes o domingo, varios colores), luego agendas TDAH, paquetes, cuadernos de estudiante («120 plantillas», «12 pestañas») y stickers. Precio típico 9,99 a 14,99 USD |

No verificado: no hay cifras de ventas ni lista oficial de nombres (el soporte devolvió 403 y goodnotes.com/templates
no existe).

### Dónde está cada app hoy

- **Lienzo** (Mac, iPad, Android, web): 40 elementos en `elements/catalog.json` (notas, sticky, texto con tamaño,
  formas, piezas de sistemas), columnas, flechas, sub-tableros, planes `apply` y archivos `.lienzo` que se importan con
  ids nuevos. Ya hay tres «recetas» para agentes en `skill/lienzo/examples/`. No hay nada de plantillas en las apps,
  ni un elemento que funcione como **zona** (área con título que contiene tarjetas).
- **Libreta** (Mac, iPad, Android): 10 papeles × 4 colores × 4 tamaños × 2 orientaciones, con la geometría en el núcleo
  y fijada por el corpus de conformidad. Ya existe el selector de papel al añadir página y «Cambiar papel» por página,
  selección o libreta entera (lo que a GoodNotes le piden). Faltan los papeles de agenda y columnas, y
  `docs/SPEC.md` deja **fuera de alcance** las agendas con enlaces y la tienda de stickers.

## Lienzo: banco de plantillas de tablero

### Experiencia

1. **Tablero vacío.** El aviso del lienzo vacío suma «Empezar con una plantilla» y muestra seis sugeridas.
2. **Galería** («Plantillas», en la barra, en «Nuevo tablero» y en la paleta ⌘K): categorías a la izquierda, búsqueda,
   «Recientes» y «Mis plantillas». Cada tarjeta muestra una miniatura real y una línea de para qué sirve.
3. **Usar.** En un tablero vacío lo llena. En uno con contenido la coloca en el primer hueco libre junto a lo que hay
   (misma regla que la colocación automática) y centra la vista. Siempre es un lote con un solo deshacer.
4. **Texto guía.** Las tarjetas traen ejemplos cortos en español («Algo que salió bien…») que se reemplazan al escribir.
5. **Guardar como plantilla.** Menú del tablero → «Guardar como plantilla…» (nombre, categoría). Aparece en «Mis
   plantillas»; se puede renombrar y eliminar.
6. **Agentes.** `lienzo templates`, `lienzo template use <id> [--board b | --new "Título"]`, `lienzo template save
   <board>`; MCP `list_templates`, `use_template`, `save_template`. El skill aprende a proponer una plantilla antes de
   armar un tablero desde cero y a rellenarla («hacé la retro de la semana con 4 L's»).

### Diseño

- **Formato: un `.lienzo` sin assets por plantilla**, en `lienzo/templates/<id>.lienzo`, más
  `templates/catalog.json` (`id, title, category, summary, keywords, featured`). Importar un `.lienzo` con ids nuevos
  ya existe en Swift, Kotlin y la web, soporta sub-tableros (plantillas tipo «centro de semestre») y hace que
  «Guardar como plantilla» sea un export. Alternativa descartada: planes `apply`; son cómodos para escribir pero no
  llevan sub-tableros y dependen de la colocación automática.
- **Autoría.** Cada plantilla se escribe como plan legible en `templates/src/<id>.json`; `scripts/build-templates.py`
  la aplica con la CLI sobre una biblioteca temporal, exporta el `.lienzo` con ids y fechas fijos y genera la miniatura
  SVG. Un script como `generate-elements.py` copia catálogo, archivos y miniaturas a los cuatro frentes. Una prueba
  falla si lo generado no coincide con las fuentes.
- **Núcleo.** `TemplateCatalog` (listar, buscar) e `instantiateTemplate(id, into:, at:)` en Swift, Kotlin y TypeScript,
  sobre el import existente más un desplazamiento al hueco libre. El corpus de conformidad fija que los tres núcleos
  producen las mismas tarjetas, posiciones y conexiones.
- **Mis plantillas.** Tabla local `templates(id, title, category, archive, created_at, updated_at, deleted)`
  (esquema v5). No se sincronizan ni viajan en `.lienzo` en esta versión, igual que las carpetas; se exportan e
  importan como archivo.
- **Sync.** Lo insertado son tarjetas normales y se sincroniza como hoy. La excepción es el elemento nuevo de abajo.

### Pieza nueva: «Zona»

Las plantillas de columnas (retros, kanban, semana) y las de diagrama salen con lo que hay. Las matrices y los canvas
(FODA, Eisenhower, Lean Canvas, velero) necesitan un área con título donde soltar tarjetas. Con rectángulos grandes
se puede dibujar, pero el fondo se arrastra por accidente y no lleva consigo lo que tiene encima.

Propuesta: elemento `zone` («Zona»), una nota con `look: zone`: fondo tenue con título arriba, siempre detrás de las
tarjetas, se selecciona solo por el título o el borde, y al moverla mueve las tarjetas cuyo centro está dentro. No
cambia el esquema (la pertenencia es geométrica, no guardada). En sync viaja como versión nueva de la nota, como pasó
con el tamaño de texto, para que un dispositivo viejo pida actualizarse. Sirve también fuera de las plantillas.

### Catálogo inicial (39)

| Categoría | Plantillas | Necesita Zona |
| --- | --- | --- |
| Retros | Empezar / Parar / Seguir · 4 L's · Feliz / Triste / Enojado · Rosa, espina, brote · Retro semanal · Estrella de mar · Velero | las dos últimas |
| Planificación | Kanban · Semana (7 columnas) · Ahora / Después / Más adelante · Planificación de sprint · OKR · Línea de tiempo · Plan de proyecto | no |
| Priorizar | Matriz de Eisenhower · Impacto / Esfuerzo · Lista de pros y contras | las dos primeras |
| Estrategia | FODA · Business Model Canvas · Lean Canvas · Árbol de problemas | las tres primeras |
| Ideas | Mapa mental · Lluvia de ideas · Diagrama de afinidad · Mapa conceptual · Espina de pescado · 5 porqués | afinidad |
| Personas | Mapa de recorrido · Mapa de empatía · Persona | las tres |
| Diagramas | Diagrama de flujo · Carriles (swimlane) · Arquitectura de sistema · Organigrama | carriles |
| Estudio (propias de Mochila) | Centro del semestre (un sub-tablero por materia) · Ficha de lectura · Plan de tesis · Preparar un examen · Notas de reunión | no |

«Arquitectura de sistema» usa las 29 piezas de sistemas que ya tiene Lienzo: ni Miro ni Whimsical lo traen tan a mano.
Quedan fuera a propósito los rompehielos y los talleres con temporizador y votación, que dependen de la colaboración en
vivo que Lienzo no tiene.

### Etapas

| Etapa | Entrega | Notas |
| --- | --- | --- |
| L1 | Formato, script de construcción, núcleo en Swift/Kotlin/TS, conformidad, CLI y MCP, 27 plantillas sin Zona | Sin cambios de esquema |
| L2 | Galería y aviso de tablero vacío en Mac, iPad, Android y web, con pruebas en cada una | Paridad en el mismo release |
| L3 | Elemento Zona en los cuatro frentes, registro de sync y las 12 plantillas que la usan | El paso más grande |
| L4 | «Guardar como plantilla» y «Mis plantillas» (esquema v5), CLI y MCP | |
| L5 | Skill: elegir y rellenar plantillas; recetas actuales migradas al banco | Solo Mac (CLI/MCP), ya anotado en PARITY |

## Libreta: papeles, agendas y plantillas propias

### Experiencia

1. **Más papeles** en el selector que ya existe (nueva libreta, añadir página, cambiar papel), agrupados como en
   GoodNotes: Esenciales, Escritura, Agenda, Estudio, Música.
2. **«Nueva agenda»** junto a «Nueva libreta»: año o rango de meses, semana que empieza lunes o domingo, vistas a
   incluir (año, mes, semana, día), y portada, color y tamaño de papel como cualquier libreta. Vista previa en vivo.
   El resultado es una libreta normal con las páginas ya armadas.
3. **Pestañas.** Las páginas de agenda traen pestañas de meses al borde y cada día del mes lleva a su semana o su
   día. Se siguen con el dedo o el cursor; el lápiz siempre escribe. Las páginas que agregás en medio no rompen nada.
4. **Mis plantillas.** «Guardar página como plantilla» (con o sin lo escrito) e «Importar plantilla» desde PDF o
   imagen. Aparecen como una categoría más del selector.

### Diseño

- **Papeles paramétricos.** `paper_json` suma `params` opcional. La geometría sigue saliendo del núcleo y se fija en
  `conformance/paper`. Los papeles nuevos heredan los 4 colores, 4 tamaños y 2 orientaciones sin trabajo extra:
  GoodNotes ofrece 3 colores y sus agendas compradas vienen en uno.
- **Texto en el papel.** Una agenda necesita rótulos («Lunes», «Prioridades», números de día). Hoy el papel solo emite
  líneas y puntos. Se agrega una primitiva de texto a la lista de dibujo, con contornos de una fuente incluida en
  `shared/fonts`, para que Swift y Kotlin dibujen igual y el PDF exportado siga siendo vectorial. **Es la incógnita
  técnica principal** y conviene prototiparla antes de comprometer fechas.
- **Agenda generada.** `PlannerBuilder` en el núcleo toma `{desde, hasta, inicioSemana, vistas}` y devuelve las
  páginas, cada una con su papel y `params` (`{year, month}`, `{isoWeek}`, `{date}`). El calendario (años bisiestos,
  semanas ISO) se prueba en ambos núcleos con los mismos casos. Una agenda anual con vista diaria ronda las 430
  páginas: hay que medir creación y apertura contra los presupuestos de rendimiento.
- **Enlaces.** El papel emite `links: [{rect, target}]` con destinos lógicos («mes 2027-03»), que el núcleo resuelve
  a la página de esa libreta con ese `params`. No se guardan ids de página, así que duplicar, reordenar y sincronizar
  no rompen los enlaces.
- **Formato y sync.** Un `.libreta` o un par de sync con un papel que no conoce debe pedir actualización, no degradar
  en silencio a papel en blanco. Hay que revisar qué hace hoy con un `template` desconocido antes de L-B1.
- **Alcance.** Esto revierte «hyperlinked planners» como fuera de alcance en `libreta/docs/SPEC.md`. Los stickers
  siguen fuera.

### Catálogo

| Grupo | Ya están | Nuevos |
| --- | --- | --- |
| Esenciales | Blanco, rayado ×3, cuadrícula 5 y 10, puntos, isométrico | Fichas (flashcards) |
| Escritura | Cornell | 2 columnas, 3 columnas, legal, caligrafía |
| Agenda sin fecha | — | Día (horario + prioridades + notas), semana, mes, año, lista de tareas, hábitos, contabilidad |
| Agenda con fecha | — | Las mismas vistas, generadas por «Nueva agenda» |
| Estudio | — | Apuntes de clase, notas de reunión, plan de estudio semanal, registro de lecturas, guion gráfico |
| Música | Pentagrama | Tablatura de guitarra |

### Etapas

| Etapa | Entrega | Notas |
| --- | --- | --- |
| B1 | Papeles sin texto: columnas, legal, fichas, tablatura, caligrafía; selector agrupado | Solo geometría: bajo riesgo |
| B2 | Texto en el papel + agenda sin fecha y papeles de estudio | Depende del prototipo de fuente |
| B3 | «Nueva agenda» con fecha y `PlannerBuilder` | |
| B4 | Enlaces y pestañas | Revisar dedo vs. lápiz en iPad y S Pen |
| B5 | Mis plantillas: guardar página e importar PDF o imagen | Reusa los fondos de página que ya existen |

Todas en Mac, iPad y Android a la vez.

## Orden sugerido

L1 → L2 da plantillas en Lienzo sin tocar el modelo y es lo más rápido de ver. B1 puede ir en paralelo. Después L3
(Zona) y B2 (texto en el papel), que son los dos pasos con riesgo, y recién entonces el resto. Cada etapa sigue
`AGENTS.md`: un commit por paso con sus pruebas, revisión contra la SPEC y la SPEC actualizada en la misma etapa.

## Criterios de aceptación

1. Desde un tablero vacío se llega a una retro lista para escribir en dos toques, en las cuatro plataformas.
2. Usar una plantilla en un tablero con contenido no pisa ni mueve nada, y ⌘Z la quita entera.
3. La misma plantilla produce las mismas tarjetas en Swift, Kotlin y web (conformidad al 100 %).
4. Un tablero guardado como plantilla se vuelve a usar con imágenes y sub-tableros intactos.
5. `lienzo template use` hace aparecer la plantilla en la app abierta en menos de 1 s, como cualquier lote de agente.
6. Mover una Zona mueve sus tarjetas; deshacer devuelve todo a su sitio.
7. Una agenda 2027 con inicio en lunes tiene el 1 de enero en viernes y 53 semanas ISO tocadas, igual en ambos núcleos.
8. Tocar «Mar» en cualquier página de la agenda lleva a marzo; sigue funcionando después de añadir y reordenar páginas.
9. Cada papel nuevo se dibuja en los 4 colores, 4 tamaños y 2 orientaciones, y exporta a PDF vectorial.
10. Cambiar el papel de una página de agenda no mueve lo escrito.

## Decisiones

Resueltas por Carlos el 2027-01-02:

1. La parte de GoodNotes va en Libreta; la de Miro y Whimsical, en Lienzo.
2. El contenido de las plantillas va en español y en inglés. En Lienzo cada plantilla lleva los dos idiomas y la
   galería deja elegir; en Libreta los rótulos de los papeles y de la agenda se eligen igual.

Abiertas:

1. **¿Agendas con enlaces en Libreta?** Hoy están fuera de alcance por decisión escrita en `libreta/docs/SPEC.md`.
2. **¿Zona como elemento nuevo en Lienzo?** Las 27 plantillas entregadas no la necesitan; las otras 12 sí.
3. **¿Mis plantillas se sincronizan entre dispositivos?** El plan dice que no en la primera versión.
4. **Stickers en Libreta:** quedan fuera; es lo tercero más vendido en GoodNotes, por si querés retomarlo.

## Estado

2027-01-02 (rama `claude/intelligent-archimedes-nddmur`, PR #11). Lienzo tiene el banco en las cuatro plataformas:

- **Contenido y generador:** las 27 plantillas sin Zona en español e inglés (`lienzo/templates/`) y
  `lienzo/scripts/generate-templates.py`, que escribe el catálogo de los tres núcleos.
- **Núcleos:** `Templates`, `useTemplate` e `importArchive` con `into` en TypeScript, Swift y Kotlin, con las mismas
  pruebas en los tres.
- **Apps:** galería «Plantillas» y plantillas sugeridas en el tablero vacío en la web, Mac, iPad y Android. Detalle
  en `lienzo/docs/SPEC.md` «Templates».
- **Cambios respecto del diseño de arriba:** el generador es un script de Python que escribe los archivos `.lienzo`
  directamente (sin pasar por la CLI) y los incrusta en el código de cada núcleo, en vez de dejar un `.lienzo` suelto
  por plantilla; la miniatura la dibuja cada app con `Templates.preview`, sin SVG generados; y sobre un tablero con
  contenido la plantilla cae debajo de lo que hay, alineada a la izquierda, como ya hace la importación de Markdown.
- **Qué se pudo comprobar donde se hizo** (un contenedor Linux, sin Mac): la web entera; el núcleo Kotlin y la app
  Android compilados, con sus pruebas de JVM; el núcleo Swift compilado en Linux con sustitutos locales de CryptoKit
  y SQLite3, con sus pruebas de plantillas.
- **Comprobado después en una Mac** (2027-01-02): las apps de Mac y iPad compilan sin cambios; pasan las pruebas del
  núcleo, la CLI y el MCP (420) y las de lógica de la app de Mac, con las cinco de `TemplateUITests`. Lienzo está
  instalado en la Mac y el iPad de Carlos. **Sin correr:** las pruebas de interfaz de Mac, las de iPad (Carlos pidió no
  usar el simulador) y la instrumentada de Android (`templatesSheetPutsATemplateBelowTheCardsOfTheBoard`).
- **Sigue:** CLI y MCP (`lienzo templates`, `template use`), casos de `useTemplate` en el corpus de conformidad, L3
  (Zona y sus 12 plantillas) y L4 («Guardar como plantilla»).

Libreta, etapa B1 (2027-01-02):

- **Hecho:** seis papeles sin texto (fichas, 2 y 3 columnas, bloc legal, caligrafía y tablatura de guitarra) en los dos
  núcleos y la CLI, con casos nuevos en el corpus de conformidad, y el selector agrupado en Mac, iPad y Android:
  Esenciales, Escritura y Música. «Estudio» y «Agenda» aparecen cuando tengan papeles (B2 y B3).
- **Papel desconocido:** ninguna versión lo convertía en papel en blanco: rechazaba el archivo o el registro, pero sin
  decir que hacía falta actualizar. Ahora un `.libreta` con papeles nuevos lleva la versión 3 y la sincronización usa
  `libreta.notebook.v2` y `libreta.page.v2`; las versiones anteriores piden actualizar. Detalle en
  `libreta/docs/SPEC.md` «Paper».
- **Sin comprobar:** las pruebas de interfaz de Mac, iPad y Android no se corrieron (las de iPad y Android necesitan
  simulador o emulador), y el selector agrupado no se vio en pantalla.
- **Sigue:** B2 (papeles con rótulos), B3 (agendas), B4 (enlaces y pestañas) y B5 («Mis plantillas»), con sus preguntas abiertas de arriba.

## Fuentes

- Miro: <https://miro.com/templates/> · <https://miro.com/templates/popular/> · <https://miro.com/templates/retrospective/>
- Whimsical: <https://whimsical.com/templates> · <https://whimsical.com/learn/themes/templates>
- Milanote: <https://milanote.com/templates> · <https://help.milanote.com/en/articles/1945249-custom-templates>
- GoodNotes: <https://marketplace.goodnotes.com/en/> · <https://www.goodnotes.com/blog/digital-planners> ·
  <https://support.goodnotes.com/hc/en-us/articles/7353743758991-Change-a-page-template-in-Goodnotes> ·
  <https://support.goodnotes.com/hc/en-us/articles/7353728093199-Import-and-manage-custom-notebook-templates> ·
  <https://thesweetsetup.com/apps/the-best-app-for-taking-handwritten-notes-with-an-ipad/> ·
  <https://paperlike.com/blogs/paperlikers-insights/best-note-taking-template-packs>
