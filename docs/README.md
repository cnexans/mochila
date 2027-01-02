# Iniciativas de Mochila

Usamos `docs/AAAA/MM-DD-nombre-de-iniciativa/` con la fecha local de apertura, mes y día de dos dígitos y nombre en minúsculas separado por guiones. Conservamos la ruta cuando el trabajo continúa otro día. Agregá una fila al índice por iniciativa.

| Apertura | Iniciativa | Estado | Documentos |
| --- | --- | --- | --- |
| 2026-12-15 | Sincronización local de Lienzo y Libreta | En integración (0.2.0, rama `feat/sincronizacion-local-0.2.0`): motor, adaptadores, apps, revisiones en la sesión y pruebas automáticas integrados; faltan las pruebas en dispositivos físicos y una corrida completa en verde del arnés de simuladores en la punta de la rama: A → B → C, Papelera → restaurar en Libreta y elegir una versión en «Revisar versiones» ya están automatizados en el arnés, pero todavía no pasaron en verde | [PRD](2026/12-15-sincronizacion-local/PRD.md) · [RFC](2026/12-15-sincronizacion-local/RFC.md) · [Protocolo](2026/12-15-sincronizacion-local/WIRE.md) · [Cambios](2026/12-15-sincronizacion-local/CHANGES.md) · [Estimación](2026/12-15-sincronizacion-local/ESTIMATE.md) · [Prototipos](2026/12-15-sincronizacion-local/ui/README.md) · [Pruebas en dispositivos](2026/12-15-sincronizacion-local/MANUAL-DEVICE-TESTS.md) · [Hallazgos](2026/12-15-sincronizacion-local/FINDINGS.md) |
| 2027-01-02 | Banco de plantillas de Lienzo y Libreta | En curso: plan con la investigación de GoodNotes, Miro, Whimsical y Milanote; Lienzo tiene 27 plantillas y la galería en web, Mac, iPad y Android (Mac y iPad sin compilar todavía); faltan CLI, MCP, Zona y Libreta | [Plan](2027/01-02-banco-de-plantillas/PLAN.md) |

El PRD describe el problema, los usuarios y los criterios de aceptación. El RFC documenta el diseño, las alternativas y los riesgos. En `CHANGES.md` registramos por fecha las decisiones, los cambios entregados, los commits y las verificaciones. Distinguimos propuestas de funcionalidad disponible.

Sumá prototipos, diagramas, pruebas y resultados en la misma carpeta según corresponda. Enlazá las especificaciones de las apps y actualizalas cuando se aprueben cambios de comportamiento.
