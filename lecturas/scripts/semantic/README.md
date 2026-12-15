# Evaluación de materias

El banco de pruebas funciona sin red con Python 3 y NumPy. Trabajar fuera del repositorio
con los datos privados. Los títulos, fragmentos, vectores, preferencias y credenciales no se versionan.

## Protocolo

1. Fijar la biblioteca y el tipo de documento. Asignar un tema de referencia a cada libro
   antes de ver los resultados. Revisar el índice cuando el título sea ambiguo. Separar
   los títulos repetidos del mismo modo al definir desarrollo y control.
2. Preparar un JSON con una lista de registros. Cada registro lleva un identificador único,
   una materia de referencia, una partición y los vectores previamente calculados.
   Todas las filas necesitan las mismas fuentes. Ejemplo de una fila:

   ```json
   {"id":"doc1","gold":"Física","split":"dev","vectors":{"title":[1,0],"body":[0.9,0.1]}}
   ```

   Usar `dev` y `test`. Las mezclas exigen un mismo modelo y espacio vectorial.
   Los vectores se normalizan por separado antes de combinarlos. Una mezcla
   `title:body:0.25` asigna 25 % al título.
3. Ejecutar desde este directorio, ajustando la ruta de trabajo y los recuentos.

   ```sh
   python3 -B -m unittest
   python3 evaluate.py "$DIR/corpus.json" "$DIR/runs.json" --counts 8,13,20,28,32 --explore --blend title:body:0.25
   python3 audit.py "$DIR/runs.json" "$DIR/review.json"
   ```

   El archivo de salida debe ser nuevo. El orden de cada grupo va del centro hacia
   la periferia. `+center` resta la media de los vectores unitarios y normaliza otra vez.
   `+link` usa agrupamiento jerárquico por similitud coseno media. Sin ese sufijo se usa
   K-means esférico con las semillas deterministas de la app. Los empates numéricos
   pueden cambiar el orden de los ejemplos. La exploración utiliza memoria cuadrática.
4. Pedir nombres para los grupos seleccionados con el mismo perfil, modelo y regla de
   ejemplos que se desea probar. Congelar las respuestas. Evaluar el nombre final para
   **cada** documento, también los que no se enviaron como ejemplos. El auditor espera
   un archivo con la fuente, K, nombres ordenados, juicios por identificador y casos de
   regresión opcionales.

   ```json
   {"source":"title","k":2,"names":["Física","Historia"],"ratings":{"a":"correct","b":"partial","c":"wrong"},"critical":["b"],"separate":[["a","c"]]}
   ```

   `correct` describe el tema principal. `partial` es un área relacionada pero demasiado
   estrecha, genérica o incompleta. `wrong` llevaría al lector a una materia equivocada.
   Reservar los casos críticos antes de elegir ajustes. Un promedio alto no compensa un
   fallo crítico. La señal de revisión marca los libros sin compañeros de grupo entre sus
   tres vecinos más cercanos, incluidos los grupos unitarios. No corrige asignaciones.

## Interpretación

La precisión B³ mide qué fracción del grupo asignado comparte la materia de referencia
del libro. La exhaustividad B³ mide qué fracción de su materia queda en ese grupo.
Se promedian ambas por libro y se calcula la media armónica. Se ordena por F1 de
desarrollo. La métrica de vecino más cercano excluye temas unitarios. En esta prueba
transductiva todos los vectores participan en el agrupamiento y solo se separan las
etiquetas usadas para puntuar. Un nuevo corpus independiente es necesario para validar
la generalización. Los nombres y la mezcla de grupos con nombres iguales se revisan
aparte de la geometría. Guardar también las decisiones humanas y los casos ambiguos.

## Comparación de versiones

Para comparar los nombres finales, exportar dos objetos JSON de identificador a nombre
en el mismo corpus, antes de excluir documentos pendientes de revisión. Ejecutar
`python3 compare.py "$DIR/corpus.json" "$DIR/baseline.json" "$DIR/candidate.json"`.
Se exige cobertura completa y mejora del F1 B³ tanto en desarrollo como en control.
La revisión cualitativa del nombre y los ejemplos críticos sigue siendo independiente.

La beta 1.7 usa `title:spread:0.75+center+link` en grupos de hasta 512 documentos.
Las cinco ventanas empiezan al 14, 31, 49, 69 y 86 % del texto indexado de muestra,
con un máximo de 245 caracteres por ventana. Se conserva íntegro el texto corto
hasta el límite de bytes. En grupos mayores se usa K-means centrado para acotar
la memoria. El comparador acepta las salidas reales de ambos métodos.
