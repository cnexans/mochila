// Key caps of the help sheet (src/app/ui/shortcuts.ts).
import { describe, expect, it } from 'vitest'
import { SHORTCUTS, SHORTCUT_GROUPS, formatShortcut, shortcutCaps } from '../../src/app/ui/shortcuts'

describe('shortcuts', () => {
  it('writes Apple modifiers as symbols, in the system order', () => {
    expect(shortcutCaps('Mod+Shift+N', true)).toEqual([['⇧', '⌘', 'N']])
    expect(shortcutCaps('Mod+Alt+1', true)).toEqual([['⌥', '⌘', '1']])
    expect(formatShortcut('Mod+Shift+Z / Mod+Y', true)).toBe('⇧⌘Z / ⌘Y')
    expect(formatShortcut('Mod+ArrowUp / U', true)).toBe('⌘↑ / U')
    expect(formatShortcut('Backspace / Delete', true)).toBe('⌫ / ⌦')
  })

  it('writes the keys of other platforms in words', () => {
    expect(shortcutCaps('Mod+Shift+N', false)).toEqual([['Ctrl', 'Mayús', 'N']])
    expect(formatShortcut('Mod+Alt+V', false)).toBe('Ctrl+Alt+V')
    expect(formatShortcut('Backspace / Delete', false)).toBe('Retroceso / Supr')
    expect(formatShortcut('Escape', false)).toBe('Esc')
  })

  it('keeps the plus, minus and slash keys', () => {
    expect(shortcutCaps('Mod++ / +', false)).toEqual([['Ctrl', '+'], ['+']])
    expect(shortcutCaps('Mod+- / -', true)).toEqual([['⌘', '-'], ['-']])
    expect(shortcutCaps('Mod+F / /', true)).toEqual([['⌘', 'F'], ['/']])
    expect(shortcutCaps('Mod+\\', false)).toEqual([['Ctrl', '\\']])
  })

  it('lists every group in the flat list, without repeated labels in a group', () => {
    expect(SHORTCUTS.length).toBe(SHORTCUT_GROUPS.reduce((n, g) => n + g.shortcuts.length, 0))
    for (const group of SHORTCUT_GROUPS) {
      expect(new Set(group.shortcuts.map((s) => s.label)).size).toBe(group.shortcuts.length)
      for (const shortcut of group.shortcuts) {
        expect(shortcutCaps(shortcut.keys, true).every((caps) => caps.length > 0 && caps.every((c) => c.length > 0))).toBe(true)
      }
    }
  })
})
