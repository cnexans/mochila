// Shared pieces of the overlays: the Escape stack, focus handling, the modal shell and the segmented control.
import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useRef } from 'preact/hooks'

// MARK: - Escape stack

type EscapeHandler = () => void
const escapeStack: EscapeHandler[] = []
let escapeListening = false

function onWindowKeyDown(e: KeyboardEvent): void {
  if (e.key !== 'Escape' || e.isComposing) return
  const top = escapeStack[escapeStack.length - 1]
  if (!top) return
  // The topmost overlay takes Escape: nothing under it (other overlays, the canvas) sees the key.
  e.preventDefault()
  e.stopPropagation()
  top()
}

/** While `active`, Escape runs `handler` (only for the most recently opened overlay). */
export function useEscape(active: boolean, handler: EscapeHandler): void {
  const latest = useRef(handler)
  latest.current = handler
  useLayoutEffect(() => {
    if (!active) return
    const entry: EscapeHandler = () => latest.current()
    escapeStack.push(entry)
    if (!escapeListening) {
      window.addEventListener('keydown', onWindowKeyDown, true)
      escapeListening = true
    }
    return () => {
      const index = escapeStack.lastIndexOf(entry)
      if (index >= 0) escapeStack.splice(index, 1)
      if (escapeStack.length === 0 && escapeListening) {
        window.removeEventListener('keydown', onWindowKeyDown, true)
        escapeListening = false
      }
    }
  }, [active])
}

// MARK: - Focus

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'

export function focusableElements(root: HTMLElement): HTMLElement[] {
  return [...root.querySelectorAll<HTMLElement>(FOCUSABLE)].filter((el) => el.offsetParent !== null || el === document.activeElement)
}

/** Keeps Tab inside `root`. */
export function trapTab(e: KeyboardEvent, root: HTMLElement): void {
  if (e.key !== 'Tab') return
  const items = focusableElements(root)
  if (items.length === 0) {
    e.preventDefault()
    root.focus()
    return
  }
  const first = items[0]
  const last = items[items.length - 1]
  const active = document.activeElement
  if (e.shiftKey && (active === first || !root.contains(active))) {
    e.preventDefault()
    last.focus()
  } else if (!e.shiftKey && (active === last || !root.contains(active))) {
    e.preventDefault()
    first.focus()
  }
}

/** Gives the focus back to what had it before the overlay opened. */
export function useRestoreFocus(): void {
  useLayoutEffect(() => {
    const previous = document.activeElement instanceof HTMLElement ? document.activeElement : null
    return () => {
      if (previous && previous.isConnected && previous !== document.body) {
        // Only when the focus was left nowhere (or inside the closing overlay): never steal it from a new overlay.
        queueMicrotask(() => {
          const active = document.activeElement
          if (!active || active === document.body || !active.isConnected) previous.focus({ preventScroll: true })
        })
      }
    }
  }, [])
}

/**
 * Keys typed inside an overlay never reach the canvas shortcuts (Delete would remove the selected cards).
 * Combinations with ⌘ / Ctrl still bubble so the app shortcuts keep working.
 */
export function stopPlainKeys(e: KeyboardEvent): void {
  if (!e.metaKey && !e.ctrlKey) e.stopPropagation()
}

// MARK: - Modal

export interface ModalProps {
  title: string
  onClose: () => void
  children: ComponentChildren
  /** Buttons at the bottom right. */
  footer?: ComponentChildren
  /** Extra content at the bottom left (next to the buttons). */
  footerStart?: ComponentChildren
  class?: string
  testId?: string
  /** Hides the title bar text visually (still announced). */
  hideTitle?: boolean
  /** Enter anywhere in the dialog (outside buttons and text areas) runs this. */
  onSubmit?: () => void
  /** `alertdialog` for confirmations. */
  role?: 'dialog' | 'alertdialog'
  /** Element to focus first: a selector inside the dialog (default: the first focusable element). */
  initialFocus?: string
  /** Shows a close button in the header. */
  closeButton?: boolean
  width?: number
}

let modalSeq = 0

/** Centered dialog over a dimmed backdrop. Escape and a click on the backdrop close it; Tab stays inside. */
export function Modal(props: ModalProps) {
  const root = useRef<HTMLDivElement>(null)
  const titleId = useRef(`modal-title-${++modalSeq}`).current
  useRestoreFocus()
  useEscape(true, props.onClose)
  useLayoutEffect(() => {
    const el = root.current
    if (!el) return
    const target = (props.initialFocus ? el.querySelector<HTMLElement>(props.initialFocus) : null) ?? focusableElements(el)[0] ?? el
    target.focus({ preventScroll: true })
    if (target instanceof HTMLInputElement && target.type === 'text') target.select()
  }, [])

  const onKeyDown = (e: KeyboardEvent) => {
    stopPlainKeys(e)
    if (root.current) trapTab(e, root.current)
    if (e.key === 'Enter' && props.onSubmit && !e.defaultPrevented && !e.isComposing) {
      const target = e.target as HTMLElement
      if (target.tagName !== 'BUTTON' && target.tagName !== 'TEXTAREA' && target.tagName !== 'A') {
        e.preventDefault()
        props.onSubmit()
      }
    }
  }

  return (
    <div class="modal-layer" onPointerDown={(e) => { if (e.target === e.currentTarget) props.onClose() }}>
      <div
        ref={root}
        class={`modal ${props.class ?? ''}`}
        role={props.role ?? 'dialog'}
        aria-modal="true"
        aria-labelledby={titleId}
        tabIndex={-1}
        data-testid={props.testId}
        style={props.width ? { width: `${props.width}px` } : undefined}
        onKeyDown={onKeyDown}
      >
        <div class={`modal-header${props.hideTitle ? ' visually-hidden' : ''}`}>
          <h2 id={titleId} class="modal-title">{props.title}</h2>
        </div>
        {props.closeButton && (
          <button type="button" class="icon-button modal-close" aria-label="Cerrar" title="Cerrar" onClick={props.onClose}>
            <svg class="icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
              <path d="m6 6 12 12M18 6 6 18" />
            </svg>
          </button>
        )}
        <div class="modal-body">{props.children}</div>
        {(props.footer || props.footerStart) && (
          <div class="modal-footer">
            <div class="modal-footer-start">{props.footerStart}</div>
            <div class="modal-footer-end">{props.footer}</div>
          </div>
        )}
      </div>
    </div>
  )
}

// MARK: - Segmented control

export interface SegmentedOption<T extends string> { value: T; label: string }

export interface SegmentedProps<T extends string> {
  options: readonly SegmentedOption<T>[]
  value: T
  onChange: (value: T) => void
  label: string
  testId?: string
  disabled?: boolean
  class?: string
}

/** macOS-like segmented picker (a radio group: arrows move the choice). */
export function Segmented<T extends string>(props: SegmentedProps<T>) {
  const root = useRef<HTMLDivElement>(null)
  const move = (delta: number) => {
    const index = props.options.findIndex((o) => o.value === props.value)
    const next = props.options[(index + delta + props.options.length) % props.options.length]
    if (!next) return
    props.onChange(next.value)
    // The roving tabindex follows the choice.
    queueMicrotask(() => root.current?.querySelector<HTMLElement>(`[data-value="${next.value}"]`)?.focus())
  }
  return (
    <div
      ref={root}
      class={`segmented ${props.class ?? ''}${props.disabled ? ' disabled' : ''}`}
      role="radiogroup"
      aria-label={props.label}
      aria-disabled={props.disabled ? 'true' : undefined}
      data-testid={props.testId}
      onKeyDown={(e) => {
        if (props.disabled) return
        if (e.key === 'ArrowRight' || e.key === 'ArrowDown') {
          e.preventDefault()
          e.stopPropagation()
          move(1)
        } else if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') {
          e.preventDefault()
          e.stopPropagation()
          move(-1)
        }
      }}
    >
      {props.options.map((option) => {
        const selected = option.value === props.value
        return (
          <button
            key={option.value}
            type="button"
            role="radio"
            aria-checked={selected ? 'true' : 'false'}
            class={`segment${selected ? ' selected' : ''}`}
            tabIndex={selected ? 0 : -1}
            disabled={props.disabled}
            data-value={option.value}
            data-testid={props.testId ? `${props.testId}.${option.value}` : undefined}
            onClick={() => { if (!selected) props.onChange(option.value) }}
          >
            {option.label}
          </button>
        )
      })}
    </div>
  )
}

/** Reads a small persisted UI setting (never throws: private browsing may refuse storage). */
export function readSetting(key: string): string | null {
  try {
    return window.localStorage.getItem(key)
  } catch {
    return null
  }
}

export function writeSetting(key: string, value: string): void {
  try {
    window.localStorage.setItem(key, value)
  } catch {
    // Not saved: the setting lasts for this session only.
  }
}

/** Calls `callback` every `ms` while mounted (relative times). */
export function useInterval(callback: () => void, ms: number): void {
  const latest = useRef(callback)
  latest.current = callback
  useEffect(() => {
    const timer = setInterval(() => latest.current(), ms)
    return () => clearInterval(timer)
  }, [ms])
}
