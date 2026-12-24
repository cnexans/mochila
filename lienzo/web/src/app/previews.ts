// Link previews in the browser (web counterpart of AppModel+LinkPreviews.swift). A page can only be read when its
// server allows cross-origin requests, so this is best effort: YouTube titles come from its oEmbed endpoint, other
// pages from their HTML when CORS permits. A card without a fetched preview shows its address, and a preview image
// that could not be stored is displayed straight from its URL.
import * as core from '../core'
import type { Item, ItemPatch } from '../core'
import type { AppModel } from './model'

const TIMEOUT_MS = 8000
const MAX_HTML_BYTES = 2 * 1024 * 1024
const MAX_IMAGE_BYTES = 5 * 1024 * 1024

export type PreviewOutcome = 'updated' | 'unchanged' | 'unavailable'

async function fetchBytes(url: string, accept: string, maxBytes: number): Promise<{ bytes: Uint8Array; contentType: string | null; url: string } | null> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS)
  try {
    const response = await fetch(url, {
      credentials: 'omit', referrerPolicy: 'no-referrer', redirect: 'follow', signal: controller.signal, headers: { Accept: accept },
    })
    if (!response.ok) return null
    if (Number(response.headers.get('content-length') ?? '0') > maxBytes) return null
    const reader = response.body?.getReader()
    const chunks: Uint8Array[] = []
    let total = 0
    if (reader) {
      for (;;) {
        const { done, value } = await reader.read()
        if (done) break
        chunks.push(value)
        total += value.length
        if (total > maxBytes) {
          void reader.cancel()
          break
        }
      }
    }
    const bytes = new Uint8Array(Math.min(total, maxBytes))
    let offset = 0
    for (const chunk of chunks) {
      const part = chunk.subarray(0, Math.min(chunk.length, bytes.length - offset))
      bytes.set(part, offset)
      offset += part.length
      if (offset >= bytes.length) break
    }
    return { bytes, contentType: response.headers.get('content-type'), url: response.url || url }
  } catch {
    return null
  } finally {
    clearTimeout(timer)
  }
}

/** What a fetched preview would write on a card. */
export interface FetchedPreview {
  title: string | null
  summary: string | null
  imageURL: string | null
  siteName: string | null
  channel: string | null
  contentType: string | null
  image: { bytes: Uint8Array; mime: string | null } | null
}

async function fetchVideoPreview(videoId: string): Promise<FetchedPreview | null> {
  const got = await fetchBytes(core.YouTube.oEmbedURL(videoId), 'application/json', 256 * 1024)
  if (!got) return null
  try {
    const json = JSON.parse(new TextDecoder().decode(got.bytes)) as { title?: unknown; author_name?: unknown }
    const title = typeof json.title === 'string' && json.title.trim() ? json.title.trim() : null
    const channel = typeof json.author_name === 'string' && json.author_name.trim() ? json.author_name.trim() : null
    if (!title && !channel) return null
    return { title, summary: null, imageURL: core.YouTube.thumbnailURL(videoId), siteName: 'YouTube', channel, contentType: null, image: null }
  } catch {
    return null
  }
}

async function fetchPagePreview(url: string): Promise<FetchedPreview | null> {
  const got = await fetchBytes(url, 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.5', MAX_HTML_BYTES)
  if (!got) return null
  const mime = got.contentType?.split(';')[0].trim().toLowerCase() ?? null
  if (mime && !mime.includes('html')) {
    return { title: null, summary: null, imageURL: null, siteName: null, channel: null, contentType: mime, image: null }
  }
  const charset = core.HtmlCharset.detect(got.bytes, got.contentType ? core.HtmlCharset.charsetParameter(got.contentType) : null)
  const meta = core.LinkMetadata.parse(core.HtmlCharset.decode(got.bytes, charset), got.url)
  let image: FetchedPreview['image'] = null
  if (meta.imageURL && /^https?:/i.test(meta.imageURL)) {
    const img = await fetchBytes(meta.imageURL, 'image/*', MAX_IMAGE_BYTES)
    const imgMime = img?.contentType?.split(';')[0].trim().toLowerCase() ?? null
    if (img && img.bytes.length > 0 && img.bytes.length < MAX_IMAGE_BYTES) image = { bytes: img.bytes, mime: imgMime && imgMime.startsWith('image/') ? imgMime : null }
  }
  return { title: meta.title, summary: meta.summary, imageURL: meta.imageURL, siteName: meta.siteName, channel: null, contentType: mime, image }
}

export async function fetchPreview(item: Item): Promise<FetchedPreview | null> {
  const url = item.content.url
  if (!url) return null
  const videoId = item.content.videoId ?? core.YouTube.videoId(url)
  if (item.kind === 'video' && videoId) return fetchVideoPreview(videoId)
  return fetchPagePreview(url)
}

/** The patch a preview makes on `item`: on creation only empty fields are filled; a refresh overwrites. */
export function previewPatch(item: Item, preview: FetchedPreview, imageAssetId: string | null, overwrite: boolean): ItemPatch {
  const patch: ItemPatch = {}
  const c = item.content
  const set = <K extends 'title' | 'summary' | 'imageURL' | 'siteName' | 'channel' | 'contentType'>(key: K, value: string | null) => {
    if (!value || value === c[key]) return
    if (!overwrite && c[key]) return
    patch[key] = value
  }
  set('title', preview.title)
  set('summary', preview.summary)
  set('imageURL', preview.imageURL)
  set('siteName', preview.siteName)
  if (item.kind === 'video') set('channel', preview.channel)
  else set('contentType', preview.contentType)
  if (imageAssetId && imageAssetId !== c.imageAssetId) patch.imageAssetId = imageAssetId
  return patch
}

async function previewOne(app: AppModel, id: string, batchId: string | null, overwrite: boolean): Promise<PreviewOutcome> {
  const before = app.store.item(id)
  if (!before || (before.kind !== 'link' && before.kind !== 'video')) return 'unavailable'
  const preview = await fetchPreview(before)
  if (!preview) return 'unavailable'
  const item = app.store.item(id)
  if (!item || item.content.url !== before.content.url) return 'unavailable'
  let assetId: string | null = null
  if (preview.image) {
    try {
      assetId = app.store.importAsset(preview.image.bytes, null, preview.image.mime, true).id
    } catch { /* not a usable image: the card shows it from its URL */ }
  }
  const patch = previewPatch(item, preview, assetId, overwrite)
  if (core.itemPatchIsEmpty(patch)) return 'unchanged'
  if (!app.ownsLibrary.value) return 'unavailable'
  try {
    // Joins the batch that created the card, so undoing the card also undoes its preview.
    if (batchId) {
      app.store.write('user', null, batchId, (w) => core.editItem(w, id, patch))
      return 'updated'
    }
    // A refresh is a command of its own: one undo step.
    return app.perform('Actualizar vista previa', (w) => core.editItem(w, id, patch)) ? 'updated' : 'unavailable'
  } catch (e) {
    console.warn('link preview not written', e)
    return 'unavailable'
  }
}

function setLoading(app: AppModel, ids: string[], loading: boolean): void {
  const next = new Set(app.loadingPreviews.value)
  for (const id of ids) {
    if (loading) next.add(id)
    else next.delete(id)
  }
  app.loadingPreviews.value = next
}

export async function runPreviews(app: AppModel, ids: string[], batchId: string | null, overwrite: boolean): Promise<PreviewOutcome[]> {
  if (ids.length === 0) return []
  setLoading(app, ids, true)
  const outcomes = await Promise.all(ids.map(async (id) => {
    try {
      return await previewOne(app, id, batchId, overwrite)
    } finally {
      setLoading(app, [id], false)
    }
  }))
  if (outcomes.includes('updated')) app.noteWrite()
  return outcomes
}

export function refreshMessage(outcomes: PreviewOutcome[]): { text: string; style: 'info' | 'error' } {
  if (outcomes.every((o) => o === 'unavailable')) {
    return { text: 'El sitio no permite leer su vista previa desde el navegador', style: 'error' }
  }
  return outcomes.includes('updated')
    ? { text: 'Vista previa actualizada', style: 'info' }
    : { text: 'La vista previa ya estaba al día', style: 'info' }
}

const RESUME_WINDOW_S = 15 * 60

/** Previews cut short by a reload: link and video cards created moments ago that still have no preview. */
export function resumePreviews(app: AppModel): void {
  const now = Date.now() / 1000
  const ids = app.store.allItems().filter((i) =>
    (i.kind === 'link' || i.kind === 'video') && now - i.createdAt < RESUME_WINDOW_S && i.version <= 1 &&
    !i.content.title && !i.content.summary && !i.content.imageAssetId && !i.content.siteName).map((i) => i.id)
  if (ids.length === 0) return
  void runPreviews(app, ids, null, false)
}

export function installPreviews(app: AppModel): void {
  app.onLinksCreated = (items, batchId) => {
    void runPreviews(app, items.filter((i) => i.kind === 'link' || i.kind === 'video').map((i) => i.id), batchId, false)
  }
  app.refreshLinkPreview = (itemId) => {
    void runPreviews(app, [itemId], null, true).then((outcomes) => {
      if (outcomes.length === 0) return
      const message = refreshMessage(outcomes)
      app.show(message.text, message.style)
    })
  }
}
