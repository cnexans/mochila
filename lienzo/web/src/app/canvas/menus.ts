// Context menus of the canvas (twins of CardContextMenu and the connection menu of ConnectionsLayer.swift).
import { ElementPreset } from '../../core'
import type { Item, ItemColor } from '../../core'
import { isElement } from '../model'
import type { AppModel } from '../model'
import type { ContextMenuItem } from '../state'

export const ITEM_COLORS: ItemColor[] = ['white', 'yellow', 'green', 'blue', 'red', 'purple']

export function colorName(color: ItemColor | null): string {
  switch (color) {
    case null: return 'Predeterminado'
    case 'white': return 'Blanco'
    case 'yellow': return 'Amarillo'
    case 'green': return 'Verde'
    case 'blue': return 'Azul'
    case 'red': return 'Rojo'
    case 'purple': return 'Morado'
  }
}

function colorItems(current: ItemColor | null, pick: (c: ItemColor | null) => void): ContextMenuItem[] {
  return [null, ...ITEM_COLORS].map((color) => ({
    label: colorName(color), checked: current === color, action: () => pick(color), testId: `menu.color.${color ?? 'default'}`,
  }))
}

/** «Convertir en»: the catalogue by group. */
function convertItems(app: AppModel, item: Item, targets: () => string[]): ContextMenuItem[] {
  return ElementPreset.groups.map((group) => ({
    label: group.title,
    testId: `menu.convert.${group.id}`,
    submenu: ElementPreset.all.filter((e) => e.group === group.id).map((preset) => ({
      label: preset.title, checked: isElement(item, preset), action: () => app.convert(targets(), preset), testId: `menu.element.${preset.id}`,
    })),
  }))
}

export function cardMenu(app: AppModel, id: string): ContextMenuItem[] {
  const item = app.item(id)
  if (!item) return []
  const items: ContextMenuItem[] = []
  switch (item.kind) {
    case 'link':
      items.push(
        { label: 'Abrir enlace', action: () => app.openItem(id) },
        { label: 'Actualizar vista previa', action: () => app.refreshLinkPreview(id) },
        { label: 'Editar título', action: () => app.startEditing(id) },
      )
      break
    case 'video':
      items.push(
        { label: 'Reproducir aquí', action: () => app.playVideo(id) },
        { label: 'Abrir en YouTube', action: () => app.openItemExternally(id) },
        { label: 'Actualizar vista previa', action: () => app.refreshLinkPreview(id) },
      )
      break
    case 'board':
    case 'ref':
      items.push({ label: 'Abrir', action: () => app.openItem(id) })
      break
    case 'note':
    case 'column':
      items.push({ label: 'Editar', action: () => app.startEditing(id), testId: 'menu.edit' })
      break
    case 'image':
      items.push(
        { label: 'Abrir imagen', action: () => app.openItem(id) },
        { label: 'Descargar imagen', action: () => app.downloadImage(id) },
      )
      break
  }
  const targets = () => app.targetIds(id)
  items.push({ label: 'Color', submenu: colorItems(item.color, (c) => app.setColor(c, targets())), testId: 'menu.color' })
  if (item.kind === 'note') items.push({ label: 'Convertir en', submenu: convertItems(app, item, targets), testId: 'menu.convert' })
  if (app.layout.value.columnOf.has(id)) items.push({ label: 'Sacar de la columna', action: () => app.moveOutOfColumn(targets()) })
  items.push({ label: 'Traer al frente', action: () => app.bringToFront(targets()) })
  if (app.selection.value.length === 2 && app.isSelected(id)) items.push({ label: 'Conectar las dos tarjetas', action: () => app.connectSelection() })
  items.push(
    { separator: true },
    { label: 'Copiar enlace a tarjeta', action: () => app.copyDeepLink(id), testId: 'menu.copyLink' },
    { label: 'Copiar ID para agente', action: () => app.copyID(id), testId: 'menu.copyId' },
    { separator: true },
    { label: 'Duplicar', action: () => app.duplicate(targets()), testId: 'menu.duplicate' },
    { label: 'Eliminar', destructive: true, action: () => app.deleteItems(targets()), testId: 'menu.delete' },
  )
  return items
}

export function connectionMenu(app: AppModel, id: string): ContextMenuItem[] {
  const connection = app.doc.value?.connectionsById.get(id)
  if (!connection) return []
  const style = connection.style ?? 'solid'
  return [
    { label: 'Editar etiqueta', action: () => app.startLabelEditing(id), testId: 'menu.editLabel' },
    { label: 'Color', submenu: colorItems(connection.color, (c) => app.setConnectionColor(id, c)) },
    {
      label: 'Estilo',
      submenu: ([['solid', 'Continua'], ['dashed', 'Discontinua'], ['dotted', 'Punteada']] as const).map(([value, label]) => ({
        label, checked: style === value, action: () => app.setConnectionStyle(id, value),
      })),
    },
    { separator: true },
    { label: 'Eliminar conexión', destructive: true, action: () => app.deleteConnection(id), testId: 'menu.deleteConnection' },
  ]
}

export function backgroundMenu(app: AppModel, world: { x: number; y: number }): ContextMenuItem[] {
  return [
    { label: 'Nueva nota aquí', action: () => app.createNote(world), testId: 'menu.newNote' },
    { label: 'Elementos…', action: () => { app.showsElements.value = true }, testId: 'menu.elements' },
    { label: 'Nueva columna', action: () => app.createColumn() },
    { label: 'Nuevo sub-tablero', action: () => app.createChildBoardCard() },
    { label: 'Añadir enlace…', action: () => { app.urlPrompt.value = 'link' } },
    { label: 'Añadir imagen…', action: () => app.chooseImages() },
    { separator: true },
    { label: 'Pegar', action: () => app.pasteFromClipboard(false) },
    { label: 'Seleccionar todo', action: () => app.selectAll() },
    { label: 'Ajustar a la ventana', action: () => app.zoomToFit() },
  ]
}
