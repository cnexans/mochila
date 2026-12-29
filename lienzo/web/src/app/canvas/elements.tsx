// Drawing of notes with a look: the outline behind the text, where the text goes, and the icon above it.
import { ElementIcon, ElementLook, elementPathData } from '../../core'
import type { Item } from '../../core'

/** Outline of the element at its size. `halo` shows around it when the card is selected or highlighted. */
export function ElementFrame({ look, width, height }: { look: ElementLook; width: number; height: number }) {
  const paths = ElementLook.paths(look, width, height)
  const outline = elementPathData(paths.outline)
  return (
    <svg class="element-frame" width={width} height={height} viewBox={`0 0 ${width} ${height}`} aria-hidden="true">
      <path class="halo" d={outline} />
      <path class="outline" d={outline} />
      {paths.detail ? <path class="detail" d={elementPathData(paths.detail)} /> : null}
    </svg>
  )
}

/** Width of the text box, moved off the lid of a cylinder (which starts half a lid inside the box). */
export function elementTextOffset(look: ElementLook, width: number, height: number): Record<string, string> {
  const style: Record<string, string> = { width: `${ElementLook.textArea(look).w * 100}%` }
  const lid = ElementLook.paths(look, width, height).detail?.[0].values
  if (lid) style.transform = look === 'queue' ? `translateX(${lid[0] - width}px)` : `translateY(${lid[1]}px)`
  return style
}

export function ElementGlyph({ item }: { item: Item }) {
  return <IconGlyph name={item.content.icon} size={32} />
}

/** Icon of the catalogue; nothing for an unknown name. */
export function IconGlyph({ name, size }: { name: string | null | undefined; size: number }) {
  const icon = ElementIcon.data(name)
  if (!icon) return null
  return (
    <svg class="element-icon" width={size} height={size} viewBox={`0 0 ${ElementIcon.box} ${ElementIcon.box}`} fill="none"
      stroke="currentColor" stroke-width={2} stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      {icon.tint ? <path d={icon.tint} fill="currentColor" fill-opacity={0.18} stroke="none" /> : null}
      <path d={icon.path} />
    </svg>
  )
}
