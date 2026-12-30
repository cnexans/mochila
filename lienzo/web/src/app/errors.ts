// Spanish messages for core errors (twin of App/Shared/Support/UserFacingError.swift).
import { LienzoError } from '../core/errors'

const APP_HINT = 'lienzo-app'

/** An error whose message is already written for the user. */
export function appError(message: string): LienzoError {
  return new LienzoError('invalid', message, APP_HINT)
}

const INVALID_MESSAGES: [string, string][] = [
  ["board titles cannot contain '/'", 'Los títulos de tablero no pueden contener «/»'],
  ['board title cannot be empty', 'El título del tablero no puede estar vacío'],
  ['board titles must be a single line', 'El título del tablero debe tener una sola línea'],
  ["folder titles cannot contain '/'", 'Los nombres de carpeta no pueden contener «/»'],
  ['folder title cannot be empty', 'El nombre de la carpeta no puede estar vacío'],
  ['folder titles must be a single line', 'El nombre de la carpeta debe tener una sola línea'],
  ['a board inside another board cannot be in a folder', 'Un sub-tablero no puede estar en una carpeta'],
  ['not a YouTube URL', 'No es una URL de YouTube'],
  ['invalid URL', 'La URL no es válida'],
  ['not a valid URL', 'La URL no es válida'],
  ['a link needs a valid URL', 'La URL no es válida'],
  ['a video needs a valid URL', 'La URL no es válida'],
  ['a column needs a title', 'La columna necesita un título'],
  ['columns cannot be nested', 'Las columnas no se pueden anidar'],
  ['cannot put a column inside itself', 'Una columna no puede ir dentro de sí misma'],
  ['width must be', 'El tamaño está fuera de rango'],
  ['height must be', 'El tamaño está fuera de rango'],
  ['x must be', 'La posición está fuera de rango'],
  ['y must be', 'La posición está fuera de rango'],
  ['the offset must be finite', 'La posición está fuera de rango'],
  ['cannot connect a card to itself', 'Una tarjeta no se puede conectar consigo misma'],
]

function invalidMessage(m: string): string {
  const match = INVALID_MESSAGES.find(([prefix]) => m.startsWith(prefix))
  if (match) return match[1]
  const notImage = m.indexOf(' is not an image')
  if (notImage >= 0) {
    const name = m.slice(0, notImage)
    return name.length === 0 || name === 'the content' ? 'El contenido no es una imagen' : `«${name}» no es una imagen`
  }
  if (m === 'empty file') return 'El archivo está vacío'
  if (m.startsWith('not a valid .lienzo file') || m.startsWith('unexpected format') || m.startsWith('archive root board missing')
    || (m.startsWith('asset ') && m.endsWith('invalid base64 data'))) {
    return 'No es un archivo .lienzo válido'
  }
  if (m.startsWith('unsupported .lienzo version')) return 'El archivo .lienzo es de una versión más nueva de Lienzo'
  if (m.includes('is already undone') || m.includes('is already discarded')) return 'Ese lote ya se deshizo'
  if (m.includes('not pending')) return 'El lote ya no está pendiente'
  if (m.includes('another board')) return 'Las tarjetas están en tableros distintos'
  return 'No se pudo completar la acción: datos no válidos'
}

export function userMessage(error: unknown): string {
  if (!(error instanceof LienzoError)) {
    if (error instanceof DOMException && error.name === 'QuotaExceededError') return 'No queda espacio en el almacenamiento del navegador'
    return error instanceof Error && error.message ? error.message : 'Ocurrió un error inesperado'
  }
  if (error.hint === APP_HINT) return error.message
  const m = error.message
  switch (error.code) {
    case 'invalid': return invalidMessage(m)
    case 'not_found':
      if (m.startsWith('board')) return 'El tablero ya no existe'
      if (m.startsWith('folder')) return 'La carpeta ya no existe'
      if (m.startsWith('batch')) return 'El lote ya no existe'
      if (m.startsWith('asset')) return 'No se encontró la imagen en la biblioteca'
      return 'El elemento ya no existe'
    case 'ambiguous': return 'La referencia es ambigua: hay varios elementos con ese nombre'
    case 'readonly': return 'Este tablero es de sólo lectura para agentes'
    case 'cycle':
      if (m.startsWith('cannot move folder')) return 'No se puede mover una carpeta dentro de sí misma ni de una de sus carpetas'
      return 'No se puede mover un tablero dentro de sí mismo ni de uno de sus sub-tableros'
    case 'io': return 'No se pudo leer o escribir el archivo'
    case 'database': return 'Error de la base de datos de la biblioteca'
    case 'network': return 'No se pudo descargar el contenido'
    case 'conflict': return 'No se deshizo nada: todo lo que cambió el lote se modificó después'
  }
}
