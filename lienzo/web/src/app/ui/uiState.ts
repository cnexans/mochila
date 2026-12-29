// Small UI state owned by the panels (not part of AppModel): which panel overlays are open.
import { signal } from '@preact/signals'
import type { ExportFormat } from '../../core'

/** The "Mapa de tableros" overlay (see BoardMap.tsx). */
export const boardMapVisible = signal(false)

export function toggleBoardMap(): void {
  boardMapVisible.value = !boardMapVisible.value
}

/** The "Papelera" dialog (see overlays.tsx `TrashDialog`). */
export const trashVisible = signal(false)

/** Format preselected by the export dialog the next time it opens ("Exportar ▸ JSON…" of a menu or the palette). */
export const exportFormatChoice = signal<ExportFormat>('md')

/** True on narrow screens, where the sidebar and the inspector float above the canvas (see panels.css). */
export function isNarrowScreen(): boolean {
  return typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia('(max-width: 759px)').matches
}
