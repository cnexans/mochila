// Global keyboard shortcuts (twin of LienzoCommands.swift). Combos a browser reserves for itself (⌘N, ⌘O, ⌘T…)
// also have a plain-key alternate that works while no text field is focused.
import type { AppModel } from './model'
import { boardMapVisible, trashVisible } from './ui/uiState'

export const IS_MAC = typeof navigator !== 'undefined' && /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent)

const typing = (t: EventTarget | null) =>
  t instanceof HTMLElement && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable)

/** A dialog, menu or overlay is open: canvas shortcuts, paste and copy do not apply. */
export function isModalOpen(app: AppModel): boolean {
  return app.palette.value != null || app.urlPrompt.value != null || app.showsElements.value || app.confirm.value != null ||
    app.exportDialog.value != null || app.lightbox.value != null || app.helpVisible.value ||
    app.contextMenu.value != null || boardMapVisible.value || trashVisible.value
}

export interface KeyboardHooks {
  toggleBoardMap: () => void
}

export function installKeyboard(app: AppModel, hooks: KeyboardHooks): () => void {
  const onKeyDown = (e: KeyboardEvent) => {
    if (e.defaultPrevented || e.isComposing) return
    const mod = IS_MAC ? e.metaKey : e.ctrlKey
    const key = e.key.length === 1 ? e.key.toLowerCase() : e.key
    const inText = typing(e.target)
    const modal = isModalOpen(app)
    // Keys that also operate buttons, lists and panels act on the canvas only when the focus is there.
    const onCanvas = !(e.target instanceof Element) || e.target === document.body || e.target === document.documentElement ||
      e.target.closest('.canvas') != null
    const run = (action: () => void) => {
      e.preventDefault()
      action()
    }

    // Shortcuts that work everywhere, also while typing.
    if (mod && !e.altKey) {
      if (key === 'k' && !e.shiftKey) return run(() => app.openPalette('quick'))
      if (key === 'f' && !e.shiftKey) return run(() => app.openPalette('search'))
      if (key === 'o' && !e.shiftKey) return run(() => app.openPalette('goToBoard'))
    }
    if (inText || modal) return

    if (mod && e.altKey) {
      switch (e.code) {
        case 'Digit1': return run(() => app.toggleInspector('info'))
        case 'Digit2': return run(() => app.toggleInspector('activity'))
        case 'KeyN': return run(() => app.createChildBoardCard())
        case 'KeyV': return run(() => app.pasteFromClipboard(true))
      }
      return
    }
    if (mod) {
      if (e.shiftKey) {
        switch (key) {
          case 'z': return run(() => app.redo())
          case 'n': return run(() => app.createBoard(null))
          case 'l': return run(() => { app.urlPrompt.value = 'link' })
          case 'i': return run(() => app.chooseImages())
          case 'o': return run(() => app.chooseArchive())
          case 'k': return run(() => app.connectSelection())
          case 'v': return run(() => app.pasteFromClipboard(true))
          case '0': case ')': case '=': return run(() => app.zoomToFit())
          case 'e': return run(() => { if (app.currentBoardId.value) app.exportDialog.value = { boardId: app.currentBoardId.value } })
        }
        if (e.code === 'Digit0') return run(() => app.zoomToFit())
        return
      }
      switch (key) {
        case 'z': return run(() => app.undo())
        case 'y': return run(() => app.redo())
        case 'n': return run(() => app.createNote())
        case 'd': return run(() => app.duplicateSelection())
        case 'a': return run(() => app.selectAll())
        case '=': case '+': return run(() => app.zoomIn())
        case '-': return run(() => app.zoomOut())
        case '0': return run(() => app.resetZoom())
        case '[': return run(() => app.goBack())
        case ']': return run(() => app.goForward())
        case 'ArrowUp': return run(() => app.goToParent())
        case '\\': return run(() => { app.sidebarVisible.value = !app.sidebarVisible.value })
        case 'Enter': if (onCanvas) return run(() => app.returnKeyPressed())
      }
      return
    }
    if (e.altKey) {
      if (key === 'ArrowLeft') return run(() => app.goBack())
      if (key === 'ArrowRight') return run(() => app.goForward())
      if (key === 'ArrowUp') return run(() => app.goToParent())
      return
    }

    const step = e.shiftKey ? 10 : 1
    if (key === 'Escape') return run(() => app.escapeKeyPressed())
    if (!onCanvas && ['Enter', ' ', 'Delete', 'Backspace', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].includes(key)) return
    switch (key) {
      case 'Enter': return run(() => app.returnKeyPressed())
      case 'Delete': case 'Backspace': return run(() => app.deleteSelection())
      case 'ArrowLeft': return run(() => app.nudgeSelection(-step, 0))
      case 'ArrowRight': return run(() => app.nudgeSelection(step, 0))
      case 'ArrowUp': return run(() => app.nudgeSelection(0, -step))
      case 'ArrowDown': return run(() => app.nudgeSelection(0, step))
      case '?': return run(() => { app.helpVisible.value = true })
      case '/': return run(() => app.openPalette('search'))
      case '+': case '=': return run(() => app.zoomIn())
      case '-': return run(() => app.zoomOut())
    }
    if (e.shiftKey) {
      if (key === 'n') return run(() => app.createBoard(null))
      if (e.code === 'Digit1') return run(() => app.zoomToFit())
      return
    }
    switch (key) {
      case 'n': return run(() => app.createNote())
      case 'e': return run(() => { if (app.currentBoardId.value) app.showsElements.value = true })
      case 'c': return run(() => app.createColumn())
      case 'b': return run(() => app.createChildBoardCard())
      case 'l': return run(() => { app.urlPrompt.value = 'link' })
      case 'v': return run(() => { app.urlPrompt.value = 'video' })
      case 'i': return run(() => app.chooseImages())
      case 'k': return run(() => app.connectSelection())
      case 'g': return run(() => app.openPalette('goToBoard'))
      case 'm': return run(() => hooks.toggleBoardMap())
      case '0': return run(() => app.resetZoom())
      case '1': return run(() => app.zoomToFit())
      case '[': return run(() => app.goBack())
      case ']': return run(() => app.goForward())
      case 'u': return run(() => app.goToParent())
    }
  }
  window.addEventListener('keydown', onKeyDown)
  return () => window.removeEventListener('keydown', onKeyDown)
}
