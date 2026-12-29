// «Elementos»: everything that can be put on the board, by group, with a search field (twin of ElementsPanel in
// ElementViews.swift).
import { useState } from 'preact/hooks'
import { ElementIcon, ElementLook, ElementPreset, elementPathData } from '../../core'
import { IconGlyph } from '../canvas/elements'
import { useApp } from '../context'
import { IconNote } from './icons'
import { Modal } from './modal'

/** Miniature of a catalogue entry. */
function Miniature({ preset }: { preset: ElementPreset }) {
  if (ElementIcon.data(preset.icon)) return <IconGlyph name={preset.icon} size={30} />
  if (!preset.look) return <IconNote size={24} />
  if (preset.look === 'text') return <span class="element-mini-text">T</span>
  const [w, h] = preset.look === 'sticky' ? [26, 26] : preset.look === 'cylinder' ? [24, 26] : [38, 26]
  // The outline is computed at board size and scaled down, so corners keep their proportion.
  const k = 0.35
  const paths = ElementLook.paths(preset.look, w / k, h / k)
  return (
    <svg class={`element-mini ${preset.look === 'sticky' ? 'sticky' : ''}`} width={w + 2} height={h + 2} viewBox={`${-1 / k} ${-1 / k} ${(w + 2) / k} ${(h + 2) / k}`} aria-hidden="true">
      <path d={elementPathData(paths.outline)} />
      {paths.detail ? <path d={elementPathData(paths.detail)} /> : null}
    </svg>
  )
}

function Panel() {
  const app = useApp()
  const [query, setQuery] = useState('')
  const found = ElementPreset.search(query)
  const close = () => { app.showsElements.value = false }
  const insert = (preset: ElementPreset) => {
    close()
    app.createElement(preset)
  }
  return (
    <Modal title="Elementos" class="elements-panel" testId="elements.panel" width={440} onClose={close} closeButton initialFocus="input"
      onSubmit={() => { if (query.trim().length > 0 && found.length > 0) insert(found[0]) }}>
      <input class="text-field" type="text" autocomplete="off" spellcheck={false} aria-label="Buscar elementos" placeholder="Buscar elementos"
        value={query} data-testid="elements.search" onInput={(e) => setQuery((e.currentTarget as HTMLInputElement).value)} />
      <div class="elements-list">
        {ElementPreset.groups.map((group) => {
          const entries = found.filter((e) => e.group === group.id)
          if (entries.length === 0) return null
          return (
            <section key={group.id}>
              <h3>{group.title}</h3>
              <div class="elements-grid">
                {entries.map((preset) => (
                  <button key={preset.id} type="button" class="element-tile" data-testid={`element.${preset.id}`} onClick={() => insert(preset)}>
                    <span class="element-tile-icon"><Miniature preset={preset} /></span>
                    <span>{preset.title}</span>
                  </button>
                ))}
              </div>
            </section>
          )
        })}
        {found.length === 0 ? <p class="elements-empty">Ningún elemento coincide</p> : null}
      </div>
    </Modal>
  )
}

/** Renders `app.showsElements`. */
export function ElementsPanel() {
  return useApp().showsElements.value ? <Panel /> : null
}
