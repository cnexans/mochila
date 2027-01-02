// «Plantillas»: the template bank (docs/SPEC.md «Templates»). A gallery by category with search, a picture of every
// template and the two ways of using one: on this board or on a new one. Also the templates offered on an empty board.
import { useState } from 'preact/hooks'
import { Templates } from '../../core'
import type { TemplateLanguage, TemplatePreset, TemplatePreview } from '../../core'
import { useApp } from '../context'
import { Modal, Segmented } from './modal'

const previews = new Map<string, TemplatePreview>()
function previewOf(id: string): TemplatePreview {
  let p = previews.get(id)
  if (!p) {
    p = Templates.preview(id)
    previews.set(id, p)
  }
  return p
}

/** A small picture of a template: its cards as plain shapes, in their colors. */
export function TemplatePicture({ id }: { id: string }) {
  const p = previewOf(id)
  // A box of height 100; very wide or very tall templates are letterboxed by the SVG itself.
  const w = Math.min(Math.max(p.aspect, 0.4), 4) * 100
  return (
    <svg class="template-picture" viewBox={`-4 -4 ${w + 8} 108`} preserveAspectRatio="xMidYMid meet" aria-hidden="true">
      {p.shapes.map((s, index) => {
        const box = { x: s.x * w, y: s.y * 100, width: Math.max(s.w * w, 1.5), height: Math.max(s.h * 100, 1.5) }
        const kind = s.kind === 'column' ? 'column' : s.kind === 'board' ? 'board' : s.look === 'text' ? 'text' : s.look === 'sticky' ? 'sticky' : 'note'
        const round = s.look === 'pill' || s.look === 'ellipse' ? box.height / 2 : kind === 'column' ? 2.5 : 1.5
        return <rect key={index} class={`tp-${kind} ${s.color ? `tp-${s.color}` : ''}`} {...box} rx={round} />
      })}
    </svg>
  )
}

const LANGUAGES: { value: TemplateLanguage; label: string }[] = [{ value: 'es', label: 'Español' }, { value: 'en', label: 'English' }]
const FEATURED = 'featured'

function Panel() {
  const app = useApp()
  const language = app.templateLanguage.value
  const [query, setQuery] = useState('')
  const [category, setCategory] = useState<string>(FEATURED)
  const [chosen, setChosen] = useState<string | null>(null)
  const searching = query.trim().length > 0
  const found = searching ? Templates.search(query) : category === FEATURED ? Templates.featured() : Templates.inCategory(category)
  const selected: TemplatePreset | null = found.find((t) => t.id === chosen) ?? found[0] ?? null
  const hasBoard = app.currentBoardId.value != null
  const close = () => { app.showsTemplates.value = false }
  const use = (target: 'here' | 'new') => { if (selected) app.useTemplate(selected.id, target) }
  const categories = Templates.categories()
  const heading = searching
    ? `${found.length} ${found.length === 1 ? 'resultado' : 'resultados'}`
    : category === FEATURED ? 'Sugeridas' : categories.find((c) => c.id === category)?.title.es ?? ''
  return (
    <Modal title="Plantillas" class="templates-panel" testId="templates.panel" width={880} onClose={close} closeButton initialFocus="input"
      onSubmit={() => use(hasBoard ? 'here' : 'new')}>
      <div class="templates-top">
        <input class="text-field" type="text" autocomplete="off" spellcheck={false} aria-label="Buscar plantillas" placeholder="Buscar: retro, kanban, mapa mental…"
          value={query} data-testid="templates.search" onInput={(e) => setQuery((e.currentTarget as HTMLInputElement).value)} />
        <Segmented options={LANGUAGES} value={language} label="Idioma de la plantilla" testId="templates.language" onChange={(l) => app.setTemplateLanguage(l)} />
      </div>
      <div class="templates-body">
        <nav class="templates-categories" aria-label="Categorías">
          {[{ id: FEATURED, title: 'Sugeridas', count: Templates.featured().length }, ...categories.map((c) => ({ id: c.id, title: c.title.es, count: Templates.inCategory(c.id).length }))].map((c) => (
            <button key={c.id} type="button" class={!searching && category === c.id ? 'selected' : ''} aria-current={!searching && category === c.id ? 'true' : undefined}
              data-testid={`templates.category.${c.id}`} onClick={() => { setQuery(''); setCategory(c.id); setChosen(null) }}>
              <span>{c.title}</span><span class="count">{c.count}</span>
            </button>
          ))}
        </nav>
        <div class="templates-list" data-scrollable>
          <h3>{heading}</h3>
          <div class="templates-grid">
            {found.map((t) => (
              <button key={t.id} type="button" class={`template-tile ${selected?.id === t.id ? 'selected' : ''}`} aria-pressed={selected?.id === t.id}
                data-testid={`template.${t.id}`} onClick={() => setChosen(t.id)} onDblClick={() => app.useTemplate(t.id, hasBoard ? 'here' : 'new')}>
                <TemplatePicture id={t.id} />
                <span class="template-title">{t.title[language]}</span>
                <span class="template-summary">{t.summary[language]}</span>
              </button>
            ))}
          </div>
          {found.length === 0 ? <p class="elements-empty">Ninguna plantilla coincide</p> : null}
        </div>
        {selected ? (
          <aside class="templates-detail" data-testid="templates.detail">
            <TemplatePicture id={selected.id} />
            <h3>{selected.title[language]}</h3>
            <p>{selected.summary[language]}</p>
            <div class="templates-actions">
              <button type="button" class="button primary" data-testid="templates.useHere" disabled={!hasBoard} onClick={() => use('here')}>Usar en este tablero</button>
              <button type="button" class="button" data-testid="templates.useNew" onClick={() => use('new')}>Crear un tablero nuevo</button>
            </div>
          </aside>
        ) : null}
      </div>
    </Modal>
  )
}

/** Renders `app.showsTemplates`. */
export function TemplatesPanel() {
  return useApp().showsTemplates.value ? <Panel /> : null
}

/** The templates offered on an empty board: one click puts one on it. */
export function FeaturedTemplates() {
  const app = useApp()
  const language = app.templateLanguage.value
  return (
    <div class="featured-templates" data-interactive data-testid="canvas.templates">
      <div class="featured-templates-title">O empezá con una plantilla</div>
      <div class="featured-templates-grid">
        {Templates.featured().map((t) => (
          <button key={t.id} type="button" class="template-tile" data-testid={`canvas.template.${t.id}`} onClick={() => app.useTemplate(t.id, 'here')}>
            <TemplatePicture id={t.id} />
            <span class="template-title">{t.title[language]}</span>
          </button>
        ))}
      </div>
      <button type="button" class="link-button" data-testid="canvas.templates.all" onClick={() => { app.showsTemplates.value = true }}>
        Ver las {Templates.all().length} plantillas
      </button>
    </div>
  )
}
