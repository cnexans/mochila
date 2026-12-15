# Lecturas 1.7 · beta privada

Proyecto Node independiente en Vercel. Ejecutar `node --test` desde este directorio.
En producción, configurar como secretos `OPENROUTER_API_KEY` con tope de gasto y
`DEVICE_SHA256` con el digest SHA-256 hexadecimal del token de instalación.
Generar el token con 32 bytes aleatorios codificados en hexadecimal, sin salto de línea.
Copiar únicamente ese token con permisos privados según la plataforma.

- iPad Debug usa `Library/Caches/semantic-device.key` en el contenedor.
- macOS Debug usa `~/Library/Caches/dev.lecturas.Lecturas/semantic-device.key`.
- Android usa `cache/semantic-device.key` dentro de `dev.lecturas.app.beta`.
  Compilar con `./gradlew :app:assembleBeta` desde `lecturas/android`. La beta
  tiene una biblioteca independiente. Debug y Release mantienen el modo offline.

El sistema puede purgarlo. Para revocarlo, cambiar el digest y volver a desplegar.
Desplegar desde este directorio con `vercel deploy --prod` verificando antes el proyecto vinculado.
Mantener los secretos fuera de previews y de los builds de cliente.

Ambos POST usan JSON y Bearer. El servidor fija modelos, destinos, dimensiones y tamaños.
Las rutas bajo `/api/v1/` son `embeddings` (texts → vectors) y `categories` (groups → names).
Los límites por IP y por función viven en memoria y se reinician al reciclar instancias.
Antes de abrir el servicio al público hay que centralizar las cuotas, emitir credenciales
por usuario y formalizar el consentimiento y la retención de los proveedores.

La app envía títulos y muestras del texto indexado únicamente al confirmar.
Los grupos se calculan en el dispositivo. Con `review: true`, Haiku recibe hasta ocho
ejemplos de 150 bytes por grupo, ordenados del centro a la periferia. Los grupos
unitarios se nombran en una solicitud separada. La respuesta incluye `pending`
con pares de índices de grupo y ejemplo que requieren revisión. Las versiones
anteriores admiten cuatro ejemplos por grupo. La app conserva vectores en caché, y propuestas por cantidad de
grupos durante la revisión. No se escriben categorías hasta pulsar Aplicar.
