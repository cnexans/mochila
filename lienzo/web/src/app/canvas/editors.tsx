// In-card editors: the note textarea with `[[wiki]]` autocomplete, and the title field of other cards.
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import type { AppModel } from '../model'
import { IconBoard, IconNote } from '../ui/icons'

export interface WikiSuggestion { label: string; detail: string; insert: string; isCard: boolean; create?: boolean }

/** `[[query` being typed right before `caret`, or null. */
export function wikiQueryAt(text: string, caret: number): { start: number; query: string } | null {
  const before = text.slice(0, caret)
  const open = before.lastIndexOf('[[')
  if (open < 0) return null
  const query = before.slice(open + 2)
  if (query.includes(']]') || query.includes('\n') || query.includes('[[') || query.length > 80) return null
  return { start: open, query }
}

const fold = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()

export function wikiSuggestions(app: AppModel, query: string, limit = 8): WikiSuggestion[] {
  const boards = app.boardList.value
  const hash = query.indexOf('#')
  if (hash >= 0) {
    const boardTitle = fold(query.slice(0, hash).trim())
    const cardQuery = fold(query.slice(hash + 1).trim())
    const entry = boardTitle.length === 0
      ? boards.find((b) => b.board.id === app.currentBoardId.value)
      : boards.find((b) => fold(b.board.title) === boardTitle) ?? boards.find((b) => fold(b.board.title).startsWith(boardTitle))
    if (!entry) return []
    const out: WikiSuggestion[] = []
    for (const title of app.cardTitles(entry.board.id)) {
      if (cardQuery.length && !fold(title).includes(cardQuery)) continue
      if (/[\]\[|#\n]/.test(title)) continue
      out.push({ label: title, detail: `en ${entry.board.title}`, insert: `${entry.board.title}#${title}`, isCard: true })
      if (out.length >= limit) break
    }
    return out
  }
  const q = fold(query.trim())
  const scored: { s: WikiSuggestion; rank: number }[] = []
  for (const b of boards) {
    const title = b.board.title
    if (/[\]\[|#\n]/.test(title)) continue
    const f = fold(title)
    const rank = q.length === 0 ? 2 : f === q ? 0 : f.startsWith(q) ? 1 : f.includes(q) ? 2 : -1
    if (rank < 0) continue
    // A title shared by several boards is written as its path, which is unambiguous.
    const unique = boards.filter((o) => fold(o.board.title) === f).length <= 1
    scored.push({ s: { label: title, detail: b.path, insert: unique ? title : b.path, isCard: false }, rank })
  }
  scored.sort((a, b) => a.rank - b.rank || a.s.detail.length - b.s.detail.length)
  const out = scored.slice(0, limit).map((x) => x.s)
  const wanted = query.trim()
  if (wanted.length > 0 && !/[\]\[|#\n/]/.test(wanted) && !boards.some((b) => fold(b.board.title) === q)) {
    out.push({ label: `Crear sub-tablero «${wanted}»`, detail: '', insert: wanted, isCard: false, create: true })
  }
  return out
}

export function NoteEditor({ app, itemId }: { app: AppModel; itemId: string }) {
  const editing = app.editing.value
  const ref = useRef<HTMLTextAreaElement>(null)
  const [wiki, setWiki] = useState<{ start: number; query: string; index: number } | null>(null)
  const [dismissedAt, setDismissedAt] = useState<number | null>(null)
  const text = editing?.itemId === itemId ? editing.text : ''

  useLayoutEffect(() => {
    const el = ref.current
    if (!el) return
    el.style.height = 'auto'
    el.style.height = `${el.scrollHeight}px`
  }, [text])

  useEffect(() => {
    const el = ref.current
    if (!el) return
    el.focus({ preventScroll: true })
    el.setSelectionRange(app.editing.peek()?.selectsAll ? 0 : el.value.length, el.value.length)
  }, [])

  const suggestions = wiki ? wikiSuggestions(app, wiki.query) : []

  const refreshWiki = () => {
    const el = ref.current
    if (!el || el.selectionStart !== el.selectionEnd) return setWiki(null)
    const found = wikiQueryAt(el.value, el.selectionStart)
    if (!found || found.start === dismissedAt) return setWiki(null)
    if (dismissedAt != null) setDismissedAt(null)
    setWiki((old) => ({ ...found, index: old && old.start === found.start && old.query === found.query ? old.index : 0 }))
  }

  const replaceRange = (start: number, end: number, insert: string, caretOffset = insert.length) => {
    const el = ref.current
    if (!el) return
    const next = el.value.slice(0, start) + insert + el.value.slice(end)
    el.value = next
    const caret = start + caretOffset
    el.setSelectionRange(caret, caret)
    app.updateEditingText(next)
  }

  const accept = (s: WikiSuggestion) => {
    const el = ref.current
    if (!el || !wiki) return
    const caret = el.selectionStart
    if (s.create) {
      const title = app.createBoardForWiki(s.insert, itemId)
      if (!title) return setWiki(null)
      s = { ...s, insert: title }
    }
    const closes = el.value.slice(caret, caret + 2) === ']]'
    const insert = `[[${s.insert}${closes ? '' : ']]'}`
    replaceRange(wiki.start, caret, insert, insert.length + (closes ? 2 : 0))
    setWiki(null)
  }

  const onKeyDown = (e: KeyboardEvent) => {
    e.stopPropagation()
    if (e.isComposing || e.keyCode === 229) return
    if (wiki && suggestions.length > 0) {
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault()
        const n = suggestions.length
        setWiki({ ...wiki, index: (wiki.index + (e.key === 'ArrowDown' ? 1 : n - 1)) % n })
        return
      }
      if (e.key === 'Enter' || e.key === 'Tab') {
        e.preventDefault()
        accept(suggestions[Math.min(wiki.index, suggestions.length - 1)])
        return
      }
      if (e.key === 'Escape') {
        e.preventDefault()
        setDismissedAt(wiki.start)
        setWiki(null)
        return
      }
    }
    if (e.key === 'Escape' || (e.key === 'Enter' && (e.metaKey || e.ctrlKey))) {
      e.preventDefault()
      app.commitEditing()
      return
    }
    if (e.key === 'Tab') {
      e.preventDefault()
      const el = e.currentTarget as HTMLTextAreaElement
      replaceRange(el.selectionStart, el.selectionEnd, '  ')
    }
  }

  return (
    <div class="note-editor" data-interactive>
      <textarea
        ref={ref}
        class="note-textarea"
        data-testid="note.editor"
        aria-label="Texto de la nota"
        value={text}
        rows={1}
        spellcheck
        placeholder="Escribe una nota… (markdown, [[enlaces]])"
        onInput={(e) => {
          app.updateEditingText((e.currentTarget as HTMLTextAreaElement).value)
          refreshWiki()
        }}
        onKeyDown={onKeyDown}
        onKeyUp={(e) => { if (e.key.startsWith('Arrow') || e.key === 'Home' || e.key === 'End') refreshWiki() }}
        onClick={refreshWiki}
        onPaste={(e) => e.stopPropagation()}
        onCopy={(e) => e.stopPropagation()}
        onCut={(e) => e.stopPropagation()}
      />
      {wiki && suggestions.length > 0 ? (
        <div class="wiki-popover" data-testid="wiki.autocomplete" role="listbox">
          {suggestions.map((s, i) => (
            <div key={s.insert} role="option" aria-selected={i === wiki.index}
              class={`wiki-option${i === wiki.index ? ' active' : ''}`}
              data-testid={`wiki.option.${i}`}
              onPointerDown={(e) => { e.preventDefault(); accept(s) }}>
              {s.isCard ? <IconNote size={13} /> : <IconBoard size={13} />}
              <span class="ellipsis">{s.label}</span>
              <span class="secondary small ellipsis">{s.detail}</span>
            </div>
          ))}
        </div>
      ) : null}
    </div>
  )
}

export function TitleEditor({ app, itemId, placeholder }: { app: AppModel; itemId: string; placeholder: string }) {
  const editing = app.editing.value
  const ref = useRef<HTMLInputElement>(null)
  useEffect(() => {
    ref.current?.focus({ preventScroll: true })
    ref.current?.select()
  }, [])
  return (
    <input
      ref={ref}
      class="title-editor"
      data-interactive
      data-testid="card.titleEditor"
      aria-label="Título"
      placeholder={placeholder}
      value={editing?.itemId === itemId ? editing.text : ''}
      onInput={(e) => app.updateEditingText((e.currentTarget as HTMLInputElement).value)}
      onKeyDown={(e) => {
        e.stopPropagation()
        if (e.isComposing || e.keyCode === 229) return
        // Escape commits, like the native apps (⌘Z undoes the rename).
        if (e.key === 'Enter' || e.key === 'Escape') { e.preventDefault(); app.commitEditing() }
      }}
      onPaste={(e) => e.stopPropagation()}
      onCopy={(e) => e.stopPropagation()}
      onCut={(e) => e.stopPropagation()}
    />
  )
}
