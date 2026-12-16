# Prototipos de sincronización local

Abrí [Libreta](Libreta.html) o [Lienzo](Lienzo.html) en un navegador desde una copia del repositorio. Los dos HTML usan el CSS y el JavaScript de esta carpeta y los iconos de las apps. Funcionan sin conexión. En GitHub, descargá el repositorio antes de abrirlos.

La barra superior sirve para comparar las apps y cargar escenarios independientes. Cambiar de escenario o de app restablece los datos de ejemplo. «Reiniciar» vuelve al primer paso. La barra y el pie quedan fuera de la interfaz propuesta.

## Guion de revisión

| Escenario | Acción | Resultado esperado |
| --- | --- | --- |
| Vinculación | Rechazar el código y luego confirmarlo | El rechazo no comparte datos. La confirmación abre la selección vacía |
| Selección | Alternar biblioteca, carpeta y documentos | Cambian los elementos incluidos y los MB en cada dirección |
| Sincronización | Cancelar, reintentar, pausar y reanudar | La cancelación deja cambios pendientes. La pausa permite sincronizar manualmente |
| Conflicto | Comparar los dos contenidos y conservar ambos | Aparecen dos documentos independientes |
| Tipo incompatible | Reintentar y simular la actualización | Solo queda pendiente el documento con imagen v2 hasta actualizar |
| Sin conexión | Reintentar y simular la reconexión | Se explica el problema y luego avanza la transferencia |
| Papelera | Restaurar el documento eliminado | El documento sale de la papelera |
| Dispositivo vinculado | Olvidar y confirmar | Se vuelve a la vinculación |

El prototipo representa un vínculo por código entre Mac y iPad. En pantallas angostas se adapta el diseño. La verificación por QR, los diálogos de permisos nativos y la representación específica de Android quedan pendientes. Los datos viven en memoria. No se generan credenciales ni se intercambian archivos.

[Requisitos](../PRD.md) · [Protocolo](../RFC.md)

## Casos de revisión del 16 de diciembre

- **Permisos.** La vinculación comienza después del permiso de red simulado. Elegí una carpeta y cancelá la aprobación del iPad. No se inicia la transferencia. Aprobá luego en el iPad para habilitar ediciones en ambos sentidos. Para revocar, entrá en «Editar», desmarcá todo y guardá. No se requiere aprobación remota para retirar el acceso.
- **Espacio insuficiente.** El iPad tiene 60 MB libres y recibe 50 MB. Necesita otros 20 MB temporales. Faltan 10 MB. Desmarcá el tercer documento para habilitar la aprobación. Las cifras son ejemplos fijos en MB decimales.
- **Conflicto.** El ejemplo empieza con las dos versiones guardadas localmente. Representa la revisión posterior a la recepción completa. No simula el almacenamiento persistente ni el reinicio de la app.
