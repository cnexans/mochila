// Right-hand inspector: "Este tablero" (path, id, children, backlinks, outgoing links, export) and "Actividad"
// (batches with undo / accept / discard, agent permission). Twin of App/Shared/Window/InspectorView.swift.
import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import * as core from '../../core'
import type { BoardInfo, BoardPermission, LinkKind } from '../../core'
import { useApp } from '../context'
import type { InspectorTab } from '../state'
import {
  ACTIVITY_LIMIT, activityEntries, activityHeadline, agentDisplayName, cardCountText, changesToggleText, panelActivities,
  pendingHeaderText, permissionTitle, relativeTime, statusBadge,
} from './activity'
import type { ActivityEntry, ActivityIcon, ActivityLine } from './activity'
import { IconBoard, IconChevron, IconClose, IconDownload, IconExternal, IconLink, IconFolder, IconMore, IconText, IconUndo, KindIcon } from './icons'
import { Segmented, readSetting, useInterval, writeSetting } from './modal'
import { copyBoardLink, requestExport, setBoardPermission } from './panelActions'
import { IconAlertCircle, IconArrowRight, IconClock, IconCopy, IconPerson, IconSparkles } from './panelIcons'

const TABS: readonly { value: InspectorTab; label: string }[] = [
  { value: 'info', label: 'Este tablero' },
  { value: 'activity', label: 'Actividad' },
]

export function Inspector() {
  const app = useApp()
  const tab = app.inspector.value ?? 'info'
  return (
    <aside class="inspector" aria-label="Inspector" data-testid="inspector">
      <div class="inspector-header">
        <Segmented class="inspector-tabs" label="Panel" testId="inspector.tabs" options={TABS} value={tab} onChange={(value) => { app.inspector.value = value }} />
        <button type="button" class="icon-button small inspector-close" aria-label="Cerrar el inspector" title="Cerrar" data-testid="inspector.close"
          onClick={() => { app.inspector.value = null }}>
          <IconClose size={14} />
        </button>
      </div>
      {tab === 'info' ? <BoardInfoPanel /> : <ActivityPanel />}
    </aside>
  )
}

// MARK: - "Este tablero"

function BoardInfoPanel() {
  const app = useApp()
  const boardId = app.currentBoardId.value
  const revision = app.revision.value
  const info = useMemo<BoardInfo | null>(() => {
    if (!boardId) return null
    try {
      return core.boardInfo(app.store, boardId)
    } catch {
      return null
    }
  }, [boardId, revision])

  return (
    <div class="panel-scroll" data-testid="boardInfo">
      {info ? <BoardInfoContent info={info} /> : boardId == null ? <PanelPlaceholder icon={<IconBoard size={26} />} text="No hay ningún tablero abierto" /> : null}
    </div>
  )
}

function linkKindIcon(kind: LinkKind): ComponentChildren {
  switch (kind) {
    case 'child': return <IconBoard size={13} />
    case 'ref': return <IconExternal size={13} />
    case 'wiki': return <IconLink size={13} />
    case 'connection': return <IconArrowRight size={13} />
  }
}

function BoardInfoContent({ info }: { info: BoardInfo }) {
  const app = useApp()
  const board = info.board
  return (
    <div class="board-info">
      <div class="board-info-head">
        <h2 class="board-info-title selectable">{board.title}</h2>
        <div class="board-info-path selectable" data-testid="boardInfo.path">{info.path}</div>
        <div class="board-info-id">
          <code class="selectable" data-testid="boardInfo.id">{board.id}</code>
          <button type="button" class="icon-button small" title="Copiar ID para agente" aria-label="Copiar ID" data-testid="boardInfo.copyId" onClick={() => app.copyID(board.id)}>
            <IconCopy size={13} />
          </button>
          <button type="button" class="icon-button small" title="Copiar enlace lienzo://" aria-label="Copiar enlace" data-testid="boardInfo.copyLink" onClick={() => copyBoardLink(app, board.id)}>
            <IconLink size={13} />
          </button>
        </div>
        <div class="secondary small" data-testid="boardInfo.summary">
          {cardCountText(info.itemCount)} · Agentes: {permissionTitle(board.permission).toLowerCase()}
        </div>
        <div class="board-info-actions">
          <button type="button" class="button small" data-testid="boardInfo.export" onClick={() => requestExport(app, board.id)}>
            <IconDownload size={13} /> Exportar…
          </button>
        </div>
      </div>

      <PanelSection title="Hijos" count={info.children.length} empty="Sin sub-tableros">
        {info.children.map((child) => {
          const entry = app.entry(child.id)
          return (
            <PanelRow
              key={child.id}
              icon={<IconBoard size={13} />}
              title={child.title}
              subtitle={entry ? cardCountText(entry.itemCount) : null}
              testId={`boardInfo.child.${child.id}`}
              onClick={() => app.navigate(child.id)}
            />
          )
        })}
      </PanelSection>

      <PanelSection title="Enlazado desde" count={info.backlinks.length} empty="Ningún otro tablero enlaza aquí">
        {info.backlinks.map((backlink, index) => (
          <PanelRow
            key={index}
            icon={linkKindIcon(backlink.kind)}
            title={backlink.sourceTitle}
            subtitle={backlink.sourceBoardPath}
            snippet={backlink.snippet}
            testId={`boardInfo.backlink.${index}`}
            onClick={() => app.navigate(backlink.sourceBoardId, backlink.sourceItemId)}
          />
        ))}
      </PanelSection>

      <PanelSection title="Enlaza a" count={info.linksTo.length} empty="Este tablero no enlaza a otros">
        {info.linksTo.map((node) => (
          <PanelRow
            key={node.id}
            icon={node.entity === 'board' ? <IconBoard size={13} /> : node.kind ? <KindIcon kind={node.kind} size={13} /> : <IconText size={13} />}
            title={node.title}
            subtitle={node.path}
            testId={`boardInfo.linksTo.${node.id}`}
            onClick={() => {
              if (node.entity === 'board') app.navigate(node.id)
              else app.navigate(node.boardId, node.id)
            }}
          />
        ))}
      </PanelSection>
    </div>
  )
}

// MARK: - Activity

const SCOPE_KEY = 'lienzo.activity.scope.board'
type ActivityScope = 'board' | 'library'
const SCOPES: readonly { value: ActivityScope; label: string }[] = [
  { value: 'board', label: 'Este tablero' },
  { value: 'library', label: 'Toda la biblioteca' },
]
const PERMISSIONS: readonly BoardPermission[] = ['free', 'confirm', 'readonly']

function ActivityPanel() {
  const app = useApp()
  const [scope, setScope] = useState<ActivityScope>(() => (readSetting(SCOPE_KEY) === 'false' ? 'library' : 'board'))
  const [expanded, setExpanded] = useState<Set<string>>(() => new Set())
  const [now, setNow] = useState(() => Date.now())
  useInterval(() => setNow(Date.now()), 20_000)
  const list = useRef<HTMLDivElement>(null)
  const boardId = app.currentBoardId.value
  const revision = app.revision.value
  const revealed = app.revealedBatchId.value
  const board = boardId ? app.entry(boardId)?.board ?? null : null

  // Pending batches are pinned first (library-wide, whatever the scope): see `panelActivities`.
  const entries = useMemo<ActivityEntry[]>(() => {
    try {
      const store = app.store
      return activityEntries(panelActivities(store, scope === 'board' ? boardId : null, ACTIVITY_LIMIT), store)
    } catch {
      return []
    }
  }, [boardId, revision, scope])
  useEffect(() => { setNow(Date.now()) }, [entries])

  // A batch to reveal ("Ver cambios"): opened and scrolled into view.
  useLayoutEffect(() => {
    if (!revealed || !entries.some((e) => e.id === revealed)) return
    setExpanded((previous) => (previous.has(revealed) ? previous : new Set(previous).add(revealed)))
    const row = list.current?.querySelector(`[data-batch-id="${revealed}"]`)
    row?.scrollIntoView({ block: 'nearest' })
  }, [revealed, entries])

  const pending = entries.filter((e) => e.batch.status === 'pending').length
  const toggle = (id: string) => {
    setExpanded((previous) => {
      const next = new Set(previous)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }

  return (
    <div class="activity-panel" data-testid="activity">
      <div class="activity-controls">
        {board ? (
          <fieldset class="permission-picker" data-testid="activity.permission">
            <legend class="panel-caption">Permisos de los agentes en este tablero</legend>
            {PERMISSIONS.map((permission) => (
              <label key={permission} class="radio-row">
                <input
                  type="radio"
                  name="activity-permission"
                  value={permission}
                  checked={board.permission === permission}
                  data-testid={`activity.permission.${permission}`}
                  onChange={() => setBoardPermission(app, board.id, permission)}
                />
                <span>{permissionTitle(permission)}</span>
              </label>
            ))}
          </fieldset>
        ) : null}
        <Segmented
          class="activity-scope"
          label="Alcance"
          testId="activity.scope"
          options={SCOPES}
          value={scope}
          onChange={(value) => {
            setScope(value)
            writeSetting(SCOPE_KEY, value === 'board' ? 'true' : 'false')
          }}
        />
      </div>
      {entries.length === 0 ? (
        <PanelPlaceholder icon={<IconClock size={26} />} text="Todavía no hay actividad" />
      ) : (
        <div ref={list} class="panel-scroll activity-list" role="list" aria-label="Actividad">
          {pending > 0 ? (
            <div class="activity-pending-header" role="status" data-testid="activity.pendingHeader">
              <IconAlertCircle size={13} /> {pendingHeaderText(pending)}
            </div>
          ) : null}
          {entries.map((entry) => (
            <ActivityRow
              key={entry.id}
              entry={entry}
              expanded={expanded.has(entry.id)}
              revealed={entry.id === revealed}
              now={now}
              onToggle={() => toggle(entry.id)}
            />
          ))}
        </div>
      )}
    </div>
  )
}

function LineIcon({ icon }: { icon: ActivityIcon }) {
  switch (icon) {
    case 'connection': return <IconArrowRight size={12} />
    case 'more': return <IconMore size={12} />
    case 'folder': return <IconFolder size={12} />
    default: return <KindIcon kind={icon} size={12} />
  }
}

function ActivityRow({ entry, expanded, revealed, now, onToggle }: {
  entry: ActivityEntry; expanded: boolean; revealed: boolean; now: number; onToggle: () => void
}) {
  const app = useApp()
  const batch = entry.batch
  const agent = entry.isAgent || entry.importedFrom != null
  const badge = statusBadge(batch)
  const classes = ['activity-row']
  if (batch.status === 'pending') classes.push('pending')
  if (revealed) classes.push('revealed')
  const linesId = `activity-lines-${entry.id}`

  const openLine = (line: ActivityLine) => {
    if (line.itemId && line.boardId) app.navigate(line.boardId, line.itemId)
    else if (line.boardId && app.entry(line.boardId)) app.navigate(line.boardId)
  }

  return (
    <div class={classes.join(' ')} role="listitem" data-batch-id={entry.id} data-testid={`activity.batch.${entry.id}`}>
      <div class="activity-main">
        <span class={`activity-avatar${agent ? ' agent' : ''}`} aria-hidden="true">{agent ? <IconSparkles size={13} /> : <IconPerson size={13} />}</span>
        <div class="activity-text">
          <div class="activity-meta">
            <span class={`activity-actor${entry.isAgent ? ' agent' : ''}`}>{entry.actorName}</span>
            {entry.importedFrom ? (
              <span class="activity-imported" data-testid={`activity.importedFrom.${entry.id}`}>importado de {agentDisplayName(entry.importedFrom)}</span>
            ) : null}
            <time class="secondary small" dateTime={new Date(batch.createdAt * 1000).toISOString()} title={new Date(batch.createdAt * 1000).toLocaleString('es')}>
              {relativeTime(batch.createdAt, now)}
            </time>
            <span class="activity-meta-spacer" />
            {badge ? <span class={`activity-badge${badge.pending ? ' pending' : ''}`}>{badge.text}</span> : null}
          </div>
          <div class="activity-headline clamp3">{activityHeadline(entry)}</div>
          {entry.summary.length > 0 ? <div class="secondary small">{entry.summary}</div> : null}
        </div>
      </div>
      <div class="activity-detail">
        <button type="button" class="activity-toggle" aria-expanded={expanded ? 'true' : 'false'} aria-controls={linesId}
          data-testid={`activity.changes.${entry.id}`} onClick={onToggle}>
          <span class={`activity-chevron${expanded ? ' open' : ''}`} aria-hidden="true"><IconChevron size={10} /></span>
          {changesToggleText(entry, expanded)}
        </button>
        {expanded ? (
          <div id={linesId} class="activity-lines">
            {entry.lines.map((line) => {
              const clickable = (line.itemId != null && line.boardId != null) || (line.boardId != null && app.entry(line.boardId) != null)
              return (
                <button key={line.id} type="button" class="activity-line" disabled={!clickable} onClick={() => openLine(line)}>
                  <span class="activity-line-icon" aria-hidden="true"><LineIcon icon={line.icon} /></span>
                  <span class="clamp2">{line.text}</span>
                </button>
              )
            })}
          </div>
        ) : null}
        {batch.status === 'pending' ? (
          <div class="activity-actions">
            <button type="button" class="button small agent" data-testid={`activity.accept.${entry.id}`} onClick={() => app.acceptBatch(entry.id)}>Aceptar</button>
            <button type="button" class="button small" data-testid={`activity.discard.${entry.id}`} onClick={() => app.discardBatch(entry.id)}>Descartar</button>
          </div>
        ) : batch.status === 'applied' ? (
          <div class="activity-actions">
            <button type="button" class="button small" data-testid={`activity.undoBatch.${entry.id}`} onClick={() => app.undoBatch(entry.id)}>
              <IconUndo size={12} /> Deshacer lote
            </button>
          </div>
        ) : null}
      </div>
    </div>
  )
}

// MARK: - Shared panel pieces

function PanelSection({ title, count, empty, children }: { title: string; count: number; empty: string; children: ComponentChildren }) {
  return (
    <section class="panel-section" aria-label={title}>
      <div class="panel-section-head">
        <h3 class="panel-heading">{title}</h3>
        {count > 0 ? <span class="panel-count">{count}</span> : null}
      </div>
      {count === 0 ? <div class="panel-empty">{empty}</div> : <div class="panel-rows">{children}</div>}
    </section>
  )
}

function PanelRow({ icon, title, subtitle, snippet, testId, onClick }: {
  icon: ComponentChildren; title: string; subtitle?: string | null; snippet?: string | null; testId?: string; onClick: () => void
}) {
  return (
    <button type="button" class="panel-row" data-testid={testId} onClick={onClick}>
      <span class="panel-row-icon" aria-hidden="true">{icon}</span>
      <span class="panel-row-text">
        <span class="panel-row-title clamp2">{title}</span>
        {subtitle ? <span class="panel-row-subtitle ellipsis">{subtitle}</span> : null}
        {snippet ? <span class="panel-row-snippet clamp3">“{snippet}”</span> : null}
      </span>
    </button>
  )
}

function PanelPlaceholder({ icon, text }: { icon: ComponentChildren; text: string }) {
  return (
    <div class="panel-placeholder">
      {icon}
      <div>{text}</div>
    </div>
  )
}
