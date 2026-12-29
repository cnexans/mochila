// Keyboard shortcuts listed in the help sheet (twins of App/Lienzo/App/LienzoCommands.swift and the canvas keys of
// CanvasEventMonitor.swift, with the plain-key alternates of src/app/keyboard.ts for the combinations a browser keeps
// for itself). `Mod` is ⌘ on Apple platforms and Ctrl elsewhere; `Alt` is ⌥ on Apple platforms.
// The list only documents the bindings: the handlers live in src/app/keyboard.ts.
export interface Shortcut {
  /** Keys joined with `+` (`Mod+Shift+N`); alternatives separated by ` / `. */
  keys: string
  label: string
}

export interface ShortcutGroup {
  title: string
  shortcuts: Shortcut[]
}

export const SHORTCUT_GROUPS: ShortcutGroup[] = [
  {
    title: 'Crear',
    shortcuts: [
      { keys: 'Mod+N / N', label: 'Nueva nota' },
      { keys: 'E', label: 'Elementos…' },
      { keys: 'C', label: 'Nueva columna' },
      { keys: 'Mod+Alt+N / B', label: 'Nuevo sub-tablero' },
      { keys: 'Mod+Shift+N / Shift+N', label: 'Nuevo tablero' },
      { keys: 'Mod+Shift+L / L', label: 'Añadir enlace…' },
      { keys: 'V', label: 'Añadir video…' },
      { keys: 'Mod+Shift+I / I', label: 'Añadir imágenes…' },
      { keys: 'Mod+Shift+O', label: 'Importar archivo .lienzo…' },
      { keys: 'Mod+Shift+E', label: 'Exportar tablero…' },
    ],
  },
  {
    title: 'Editar',
    shortcuts: [
      { keys: 'Mod+Z', label: 'Deshacer' },
      { keys: 'Mod+Shift+Z / Mod+Y', label: 'Rehacer' },
      { keys: 'Mod+V', label: 'Pegar' },
      { keys: 'Mod+Alt+V / Mod+Shift+V', label: 'Pegar como notas (una por línea)' },
      { keys: 'Mod+D', label: 'Duplicar' },
      { keys: 'Mod+A', label: 'Seleccionar todo' },
      { keys: 'Mod+Shift+K / K', label: 'Conectar selección' },
      { keys: 'Backspace / Delete', label: 'Eliminar selección' },
      { keys: 'Enter', label: 'Editar la tarjeta o la etiqueta seleccionada' },
      { keys: 'Escape', label: 'Terminar de editar o quitar la selección' },
      { keys: 'Arrows', label: 'Mover la selección (con Mayús, de 10 en 10)' },
    ],
  },
  {
    title: 'Ver',
    shortcuts: [
      { keys: 'Mod++ / +', label: 'Acercar' },
      { keys: 'Mod+- / -', label: 'Alejar' },
      { keys: 'Mod+0 / 0', label: 'Tamaño real' },
      { keys: 'Mod+Shift+0 / 1', label: 'Encajar todo' },
      { keys: 'Mod+\\', label: 'Mostrar u ocultar la barra lateral' },
      { keys: 'Mod+Alt+1', label: 'Este tablero' },
      { keys: 'Mod+Alt+2', label: 'Actividad' },
      { keys: 'M', label: 'Mapa de tableros' },
      { keys: '?', label: 'Atajos de teclado' },
    ],
  },
  {
    title: 'Ir',
    shortcuts: [
      { keys: 'Mod+F / /', label: 'Buscar…' },
      { keys: 'Mod+K', label: 'Paleta rápida…' },
      { keys: 'Mod+O / G', label: 'Ir a tablero…' },
      { keys: 'Mod+[ / Alt+ArrowLeft', label: 'Atrás' },
      { keys: 'Mod+] / Alt+ArrowRight', label: 'Adelante' },
      { keys: 'Mod+ArrowUp / U', label: 'Tablero padre' },
    ],
  },
]

/** Flat list of every shortcut (edit `SHORTCUT_GROUPS` to change the bindings shown). */
export const SHORTCUTS: Shortcut[] = SHORTCUT_GROUPS.flatMap((g) => g.shortcuts)

const APPLE_KEYS: Record<string, string> = {
  Mod: '⌘', Shift: '⇧', Alt: '⌥', Ctrl: '⌃', Enter: '↩', Escape: '⎋', Backspace: '⌫', Delete: '⌦', Space: 'Espacio',
  ArrowUp: '↑', ArrowDown: '↓', ArrowLeft: '←', ArrowRight: '→', Arrows: '← ↑ ↓ →',
}
const OTHER_KEYS: Record<string, string> = {
  Mod: 'Ctrl', Shift: 'Mayús', Alt: 'Alt', Ctrl: 'Ctrl', Enter: 'Intro', Escape: 'Esc', Backspace: 'Retroceso', Delete: 'Supr',
  Space: 'Espacio', ArrowUp: '↑', ArrowDown: '↓', ArrowLeft: '←', ArrowRight: '→', Arrows: '← ↑ ↓ →',
}

/** Splits `Mod+Shift+N` into its keys (`Mod++` is Mod and the plus key). */
function splitCombo(combo: string): string[] {
  const parts: string[] = []
  let current = ''
  for (const c of combo) {
    if (c === '+' && current.length > 0) {
      parts.push(current)
      current = ''
    } else {
      current += c
    }
  }
  if (current.length > 0) parts.push(current)
  return parts
}

/**
 * Key caps of a shortcut for the platform: one array of caps per alternative
 * (`Mod+Shift+N` → `[['⇧', '⌘', 'N']]` on Apple platforms, `[['Ctrl', 'Mayús', 'N']]` elsewhere).
 */
export function shortcutCaps(keys: string, apple: boolean): string[][] {
  const names = apple ? APPLE_KEYS : OTHER_KEYS
  // Apple writes modifiers in the order ⌃ ⌥ ⇧ ⌘.
  const order = ['Ctrl', 'Alt', 'Shift', 'Mod']
  return keys.split(' / ').map((combo) => {
    const parts = splitCombo(combo.trim())
    if (apple) {
      const modifiers = parts.filter((p) => order.includes(p)).sort((a, b) => order.indexOf(a) - order.indexOf(b))
      const rest = parts.filter((p) => !order.includes(p))
      return [...modifiers, ...rest].map((p) => names[p] ?? p)
    }
    return parts.map((p) => names[p] ?? p)
  })
}

/** `⇧⌘N` on Apple platforms, `Ctrl+Mayús+N` elsewhere. */
export function formatShortcut(keys: string, apple: boolean): string {
  return shortcutCaps(keys, apple).map((caps) => caps.join(apple ? '' : '+')).join(' / ')
}

export function isApplePlatform(): boolean {
  if (typeof navigator === 'undefined') return false
  return /Mac|iPhone|iPad|iPod/i.test(navigator.platform || navigator.userAgent || '')
}
