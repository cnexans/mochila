// Card contents by kind (twins of App/Shared/Cards/*.swift).
import type { ComponentChildren } from 'preact'
import { useState } from 'preact/hooks'
import { ArXiv, YouTube, itemLook } from '../../core'
import type { Item, ItemContent } from '../../core'
import { cachedBlocks, parseInline } from '../markdown'
import type { Inline, MarkdownBlock } from '../markdown'
import type { AppModel } from '../model'
import type { BoardCardInfo, ImageCardInfo, LinkPreviewInfo, RefCardInfo } from '../state'
import { IconBoardFill, IconDoc, IconExternal, IconGlobe, IconImage, IconPlay, IconSquare, IconSquareCheck, IconVideo, KindIcon } from '../ui/icons'

// MARK: - Notes

function renderInline(nodes: Inline[]): ComponentChildren {
  return nodes.map((n, i) => {
    switch (n.type) {
      case 'text': return n.text
      case 'strong': return <strong key={i}>{renderInline(n.children)}</strong>
      case 'em': return <em key={i}>{renderInline(n.children)}</em>
      case 'del': return <del key={i}>{renderInline(n.children)}</del>
      case 'code': return <code key={i}>{n.text}</code>
      case 'link': return <a key={i} class="note-link" data-href={n.href} role="link" tabIndex={-1}>{renderInline(n.children)}</a>
      case 'wiki': return <a key={i} class="note-link wiki" data-wiki={n.target} role="link" tabIndex={-1}>{n.text}</a>
    }
  })
}

function Block({ block, itemId }: { block: MarkdownBlock; itemId: string }) {
  const k = block.kind
  const inline = () => renderInline(parseInline(block.text))
  switch (k.type) {
    case 'heading': return <div class={`md-h md-h${Math.min(k.level, 3)}`}>{inline()}</div>
    case 'paragraph': return <div class="md-p">{inline()}</div>
    case 'bullet':
      return <div class="md-li" style={{ paddingLeft: `${k.indent * 14}px` }}><span class="md-marker">•</span><div class="md-p">{inline()}</div></div>
    case 'ordered':
      return <div class="md-li" style={{ paddingLeft: `${k.indent * 14}px` }}><span class="md-marker num">{k.number}</span><div class="md-p">{inline()}</div></div>
    case 'task':
      return (
        <div class={`md-li md-task${k.checked ? ' checked' : ''}`} style={{ paddingLeft: `${k.indent * 14}px` }}>
          <button type="button" class="md-check" data-task={block.line} data-testid={`card.${itemId}.task.${block.line}`}
            role="checkbox" aria-checked={k.checked} aria-label={k.checked ? 'Tarea hecha' : 'Tarea pendiente'}>
            {k.checked ? <IconSquareCheck size={15} /> : <IconSquare size={15} />}
          </button>
          <div class="md-p">{inline()}</div>
        </div>
      )
    case 'quote': return <div class="md-quote"><div class="md-p">{inline()}</div></div>
    case 'code': return <pre class="md-code">{block.text}</pre>
    case 'rule': return <hr class="md-rule" />
    case 'spacer': return <div class="md-spacer" />
  }
}

export function NoteCard({ item }: { item: Item }) {
  const text = item.content.text ?? ''
  const blocks = cachedBlocks(text)
  return (
    <div class="note-body">
      {blocks.length === 0 ? <div class="md-p placeholder">{itemLook(item) ? '\u00a0' : 'Nota vacía'}</div> : blocks.map((b) => <Block key={b.line} block={b} itemId={item.id} />)}
    </div>
  )
}

// MARK: - Links and videos

export const LinkDisplay = {
  domain(url: string | undefined): string | null {
    if (!url) return null
    try {
      const host = new URL(url).hostname
      if (!host) return null
      return host.toLowerCase().startsWith('www.') ? host.slice(4) : host
    } catch {
      return null
    }
  },

  title(content: ItemContent, fallback: string): string {
    const title = content.title?.trim()
    if (title) return title
    let url = content.url
    if (!url) return fallback
    for (const prefix of ['https://', 'http://']) if (url.toLowerCase().startsWith(prefix)) url = url.slice(prefix.length)
    if (url.toLowerCase().startsWith('www.')) url = url.slice(4)
    return url.endsWith('/') ? url.slice(0, -1) : url
  },

  /** Only http(s) image sources are ever loaded. */
  previewURL(raw: string | undefined): string | null {
    if (!raw) return null
    try {
      const u = new URL(raw)
      return u.protocol === 'http:' || u.protocol === 'https:' ? u.href : null
    } catch {
      return null
    }
  },

  videoThumbnailURL(content: ItemContent): string | null {
    const stored = LinkDisplay.previewURL(content.imageURL)
    if (stored) return stored
    const id = content.videoId ?? (content.url ? YouTube.videoId(content.url) : null)
    return id ? YouTube.thumbnailURL(id) : null
  },

  isPDF(content: ItemContent): boolean {
    const type = content.contentType?.toLowerCase()
    if (type) return type.startsWith('application/pdf')
    if (!content.url) return false
    try {
      const path = new URL(content.url).pathname.toLowerCase()
      return path.endsWith('.pdf') || (ArXiv.paperId(content.url) != null && ArXiv.isPDF(content.url))
    } catch {
      return false
    }
  },

  videoSource(content: ItemContent): string {
    const channel = [content.channel, content.summary].map((s) => s?.trim()).find((s) => s)
    return channel ? `YouTube · ${channel}` : 'YouTube'
  },
}

function Spinner({ size = 16 }: { size?: number }) {
  return <span class="spinner" style={{ width: `${size}px`, height: `${size}px` }} role="progressbar" aria-label="Cargando" />
}

function useFailedSources(): [Set<string>, (src: string) => void] {
  const [failed, setFailed] = useState<Set<string>>(() => new Set())
  return [failed, (src) => setFailed((old) => (old.has(src) ? old : new Set(old).add(src)))]
}

export function LinkCard({ item, preview, app, loading }: { item: Item; preview: LinkPreviewInfo | null; app: AppModel; loading: boolean }) {
  const content = item.content
  const [failed, fail] = useFailedSources()
  const isPDF = LinkDisplay.isPDF(content)
  const stored = app.assetUrl(preview?.imageAssetId)
  const candidates = [stored, preview?.imageAssetId ? null : LinkDisplay.previewURL(content.imageURL)]
  const image = candidates.find((c): c is string => c != null && !failed.has(c)) ?? null
  const iconUrl = app.assetUrl(preview?.iconAssetId)
  const icon = image == null && !loading && iconUrl && !failed.has(iconUrl) ? iconUrl : null
  const domain = LinkDisplay.domain(content.url)
  const site = content.siteName?.trim()
  let siteText: string
  if (site) {
    const normalized = site.toLowerCase().startsWith('www.') ? site.slice(4) : site
    if (domain && normalized.toLowerCase() !== domain.toLowerCase()) siteText = `${site} · ${domain}`
    else siteText = isPDF ? `PDF · ${normalized}` : normalized
  } else if (isPDF) siteText = domain ? `PDF · ${domain}` : 'PDF'
  else siteText = domain ?? 'Enlace'
  const summary = content.summary?.trim()
  const title = <div class="link-title" data-testid={`card.${item.id}.title`}>{LinkDisplay.title(content, 'Enlace')}</div>
  const siteLine = (glyph: boolean) => (
    <div class="link-site">
      {glyph ? (isPDF ? <IconDoc size={11} /> : <IconGlobe size={11} />) : null}
      <span class="ellipsis">{siteText}</span>
      {loading && image ? <Spinner size={9} /> : null}
    </div>
  )
  return (
    <div class="link-card">
      {image ? (
        <div class="link-image">
          <img src={image} alt="" draggable={false} loading="lazy" referrerpolicy="no-referrer" class={isPDF ? 'top' : ''}
            data-testid={`card.${item.id}.preview`} onError={() => fail(image)} />
          {isPDF ? <span class="pdf-badge">PDF</span> : null}
        </div>
      ) : loading ? (
        <div class="link-image loading" data-testid={`card.${item.id}.previewLoading`}>
          <Spinner />
          <span>Obteniendo vista previa…</span>
        </div>
      ) : null}
      <div class="link-text">
        {icon ? (
          <div class="link-with-icon">
            <img class="site-icon" src={icon} alt="Icono del sitio" draggable={false} data-testid={`card.${item.id}.siteIcon`} onError={() => fail(icon)} />
            <div class="link-with-icon-text">{siteLine(false)}{title}</div>
          </div>
        ) : (
          <>{siteLine(true)}{title}</>
        )}
        {summary ? <div class="link-summary">{summary}</div> : null}
        {domain ? <div class="link-domain"><span class="ellipsis">{domain}</span><IconExternal size={9} /></div> : null}
      </div>
    </div>
  )
}

export function VideoCard({ item, preview, app, playing, loading }: { item: Item; preview: LinkPreviewInfo | null; app: AppModel; playing: boolean; loading: boolean }) {
  const content = item.content
  const [failed, fail] = useFailedSources()
  const candidates = [app.assetUrl(preview?.imageAssetId), LinkDisplay.videoThumbnailURL(content)]
  const thumbnail = candidates.find((c): c is string => c != null && !failed.has(c)) ?? null
  const videoId = content.videoId ?? (content.url ? YouTube.videoId(content.url) : null)
  return (
    <div class="video-card">
      <div class="video-thumb">
        {playing && videoId ? (
          <div class="video-player" data-testid={`video.player.${item.id}`} data-interactive>
            <iframe
              src={`https://www.youtube-nocookie.com/embed/${encodeURIComponent(videoId)}?autoplay=1&playsinline=1&rel=0&modestbranding=1`}
              title={LinkDisplay.title(content, 'Video')}
              allow="autoplay; encrypted-media; picture-in-picture; fullscreen"
              allowFullScreen
              referrerpolicy="strict-origin-when-cross-origin"
              sandbox="allow-scripts allow-same-origin allow-presentation allow-popups"
            />
            <button type="button" class="video-close" data-testid="video.player.close" title="Cerrar el reproductor" aria-label="Cerrar el reproductor"
              onClick={() => { app.playingVideoId.value = null }}>×</button>
          </div>
        ) : (
          <>
            {thumbnail ? <img src={thumbnail} alt="" draggable={false} loading="lazy" referrerpolicy="no-referrer"
              data-testid={`card.${item.id}.preview`} onError={() => fail(thumbnail)} /> : null}
            <div class="video-shade" />
            <button type="button" class="video-play" data-testid={`card.${item.id}.play`} title="Reproducir aquí" aria-label="Reproducir aquí"
              onClick={() => app.playVideo(item.id)}>
              <IconPlay size={24} />
            </button>
          </>
        )}
      </div>
      <div class="video-footer">
        <div class="video-title ellipsis" data-testid={`card.${item.id}.title`}>{LinkDisplay.title(content, 'Video')}</div>
        <div class="video-meta">
          <span class="video-source"><span class="yt"><IconVideo size={12} /></span><span class="ellipsis">{LinkDisplay.videoSource(content)}</span>{loading ? <Spinner size={9} /> : null}</span>
          <button type="button" class="link-button" data-testid={`card.${item.id}.openExternal`} title="Abrir el video en el navegador"
            onClick={() => app.openItemExternally(item.id)}>
            Abrir en YouTube <IconExternal size={9} />
          </button>
        </div>
      </div>
    </div>
  )
}

export function ImageCard({ item, info, app }: { item: Item; info: ImageCardInfo | null; app: AppModel }) {
  const [failed, setFailed] = useState(false)
  const url = app.assetUrl(info?.assetId)
  const missing = !info?.assetId || failed
  return (
    <div class="image-card">
      {missing ? (
        <div class="image-missing">
          <IconImage size={28} />
          <div class="image-missing-title">{info?.title ?? 'Imagen'}</div>
          <div class="secondary small">No se encuentra el archivo</div>
        </div>
      ) : url ? (
        <img src={url} alt={info?.title ?? 'Imagen'} draggable={false} data-testid={`card.${item.id}.image`} onError={() => setFailed(true)} />
      ) : (
        <Spinner />
      )}
    </div>
  )
}

// MARK: - Boards, references, columns

export function BoardCard({ info }: { info: BoardCardInfo | null }) {
  const tiles = info?.preview ?? []
  const footer = !info || !info.exists ? 'Tablero eliminado' : `Sub-tablero · ${info.itemCount === 1 ? '1 tarjeta' : `${info.itemCount} tarjetas`}`
  return (
    <div class="board-card">
      <div class="board-card-title"><span class="accent"><IconBoardFill size={15} /></span><span class="clamp2">{info?.title ?? 'Tablero'}</span></div>
      {tiles.length === 0 ? (
        <div class="board-empty">Vacío</div>
      ) : (
        <div class="board-grid">
          {[0, 1, 2, 3, 4, 5].map((i) => {
            const tile = tiles[i]
            return tile ? (
              <div key={i} class={`board-tile${tile.color ? ` color-${tile.color}` : ''}`}>
                <KindIcon kind={tile.kind} size={8} />
                <span>{tile.title}</span>
              </div>
            ) : <div key={i} />
          })}
        </div>
      )}
      <div class="secondary small ellipsis">{footer}</div>
    </div>
  )
}

export function RefCard({ info }: { info: RefCardInfo | null }) {
  const title = info ? (info.cardTitle ?? info.boardTitle) : 'Referencia'
  let subtitle = ''
  if (info) {
    if (!info.exists) subtitle = info.targetBoardId == null || info.path.length === 0 ? 'Destino eliminado' : `Tarjeta eliminada · ${info.path}`
    else subtitle = info.path
  }
  return (
    <div class="ref-card">
      <div class="ref-kicker">↗ REFERENCIA</div>
      <div class="ref-title clamp3">{title}</div>
      {info?.cardTitle != null ? <div class="secondary small ellipsis">en {info.boardTitle}</div> : null}
      <div class={`small ellipsis ${info && !info.exists ? 'danger' : 'secondary'}`}>{subtitle}</div>
    </div>
  )
}

export function ColumnCard({ item, childCount }: { item: Item; childCount: number }) {
  const title = item.content.title ?? ''
  return (
    <div class="column-card">
      <div class="column-header">
        <span class="column-title ellipsis">{title.length ? title : 'Columna'}</span>
        <span class="column-count">{childCount}</span>
      </div>
      {childCount === 0 ? <div class="column-empty">Arrastra tarjetas aquí</div> : null}
    </div>
  )
}
