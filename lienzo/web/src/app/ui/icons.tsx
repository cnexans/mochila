// Line icons (24×24, stroke = currentColor).
import type { ComponentChildren } from 'preact'
import type { ItemKind } from '../../core/models'

function Svg({ children, size = 18, fill = false }: { children: ComponentChildren; size?: number; fill?: boolean }) {
  return (
    <svg class="icon" width={size} height={size} viewBox="0 0 24 24" fill={fill ? 'currentColor' : 'none'} stroke={fill ? 'none' : 'currentColor'}
      stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      {children}
    </svg>
  )
}

type P = { size?: number }
export const IconNote = (p: P) => <Svg {...p}><rect x="4" y="3.5" width="16" height="17" rx="2.5" /><path d="M8 8.5h8M8 12h8M8 15.5h5" /></Svg>
export const IconLink = (p: P) => <Svg {...p}><path d="M10 14a4.5 4.5 0 0 0 6.4 0l3-3a4.5 4.5 0 0 0-6.4-6.4l-1.2 1.2" /><path d="M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 0 0 6.4 6.4l1.2-1.2" /></Svg>
export const IconImage = (p: P) => <Svg {...p}><rect x="3.5" y="5" width="17" height="14" rx="2.5" /><circle cx="9" cy="10" r="1.6" /><path d="m5 17 4.5-4 3.5 3 2.5-2 3.5 3" /></Svg>
export const IconVideo = (p: P) => <Svg {...p}><rect x="3.5" y="5.5" width="17" height="13" rx="2.5" /><path d="m10.5 9.5 4 2.5-4 2.5z" fill="currentColor" /></Svg>
export const IconColumn = (p: P) => <Svg {...p}><rect x="3.5" y="5" width="17" height="14" rx="2.5" /><path d="M9.2 5v14M14.8 5v14" /></Svg>
export const IconElements = (p: P) => <Svg {...p}><rect x="4" y="4" width="11" height="11" rx="2" /><circle cx="14.5" cy="14.5" r="5.5" /></Svg>
export const IconTemplates = (p: P) => <Svg {...p}><rect x="4" y="4" width="16" height="16" rx="2.5" /><path d="M4 9.5h16M10 9.5V20" /></Svg>
export const IconBoard = (p: P) => <Svg {...p}><rect x="4" y="4" width="7" height="7" rx="1.5" /><rect x="13" y="4" width="7" height="7" rx="1.5" /><rect x="4" y="13" width="7" height="7" rx="1.5" /><rect x="13" y="13" width="7" height="7" rx="1.5" /></Svg>
export const IconFolder = (p: P) => <Svg {...p}><path d="M3.5 7.5A1.5 1.5 0 0 1 5 6h4.2l2 2.2H19a1.5 1.5 0 0 1 1.5 1.5v8.3A1.5 1.5 0 0 1 19 19.5H5A1.5 1.5 0 0 1 3.5 18z" /></Svg>
export const IconFolderPlus = (p: P) => <Svg {...p}><path d="M3.5 7.5A1.5 1.5 0 0 1 5 6h4.2l2 2.2H19a1.5 1.5 0 0 1 1.5 1.5v8.3A1.5 1.5 0 0 1 19 19.5H5A1.5 1.5 0 0 1 3.5 18z" /><path d="M12 11v5.5M9.25 13.75h5.5" /></Svg>
export const IconBoardFill = (p: P) => <Svg {...p} fill><rect x="4" y="4" width="7" height="7" rx="1.5" /><rect x="13" y="4" width="7" height="7" rx="1.5" /><rect x="4" y="13" width="7" height="7" rx="1.5" /><rect x="13" y="13" width="7" height="7" rx="1.5" /></Svg>
export const IconConnect = (p: P) => <Svg {...p}><circle cx="6" cy="18" r="2.2" /><circle cx="6" cy="6" r="2.2" /><circle cx="18" cy="9" r="2.2" /><path d="M6 8.2v7.6M15.8 9.4C10 10.5 6.5 12 6 15.8" /></Svg>
export const IconSearch = (p: P) => <Svg {...p}><circle cx="11" cy="11" r="6.5" /><path d="m16 16 4.5 4.5" /></Svg>
export const IconInfo = (p: P) => <Svg {...p}><circle cx="12" cy="12" r="8.5" /><path d="M12 11v5.5M12 7.6v.2" /></Svg>
export const IconActivity = (p: P) => <Svg {...p}><path d="M3.5 12h4l2.5-6 4 12 2.5-6h4" /></Svg>
export const IconBack = (p: P) => <Svg {...p}><path d="m14.5 5.5-6.5 6.5 6.5 6.5" /></Svg>
export const IconForward = (p: P) => <Svg {...p}><path d="m9.5 5.5 6.5 6.5-6.5 6.5" /></Svg>
export const IconUp = (p: P) => <Svg {...p}><path d="M12 19V6M6 11.5 12 5.5l6 6" /></Svg>
export const IconSidebar = (p: P) => <Svg {...p}><rect x="3.5" y="4.5" width="17" height="15" rx="2.5" /><path d="M9.5 4.5v15" /></Svg>
export const IconPlus = (p: P) => <Svg {...p}><path d="M12 5v14M5 12h14" /></Svg>
export const IconMinus = (p: P) => <Svg {...p}><path d="M5 12h14" /></Svg>
export const IconFit = (p: P) => <Svg {...p}><path d="M4 9V5.5A1.5 1.5 0 0 1 5.5 4H9M15 4h3.5A1.5 1.5 0 0 1 20 5.5V9M20 15v3.5a1.5 1.5 0 0 1-1.5 1.5H15M9 20H5.5A1.5 1.5 0 0 1 4 18.5V15" /></Svg>
export const IconClose = (p: P) => <Svg {...p}><path d="m6 6 12 12M18 6 6 18" /></Svg>
export const IconChevron = (p: P) => <Svg {...p}><path d="m9 6 6 6-6 6" /></Svg>
export const IconMore = (p: P) => <Svg {...p}><circle cx="5.5" cy="12" r="1.2" fill="currentColor" /><circle cx="12" cy="12" r="1.2" fill="currentColor" /><circle cx="18.5" cy="12" r="1.2" fill="currentColor" /></Svg>
export const IconExternal = (p: P) => <Svg {...p}><path d="M8 16 17 7M10 7h7v7" /></Svg>
export const IconGlobe = (p: P) => <Svg {...p}><circle cx="12" cy="12" r="8.5" /><path d="M3.5 12h17M12 3.5c2.6 2.4 3.9 5.2 3.9 8.5s-1.3 6.1-3.9 8.5c-2.6-2.4-3.9-5.2-3.9-8.5s1.3-6.1 3.9-8.5Z" /></Svg>
export const IconDoc = (p: P) => <Svg {...p}><path d="M7 3.5h7l4 4V19a1.5 1.5 0 0 1-1.5 1.5h-9.5A1.5 1.5 0 0 1 5.5 19V5A1.5 1.5 0 0 1 7 3.5Z" /><path d="M14 3.5v4h4M8.5 12h7M8.5 15.5h5" /></Svg>
export const IconText = (p: P) => <Svg {...p}><path d="M4.5 7h15M4.5 12h10M4.5 17h13" /></Svg>
export const IconUndo = (p: P) => <Svg {...p}><path d="M8.5 5.5 4.5 9.5l4 4" /><path d="M4.5 9.5h9a5.5 5.5 0 0 1 0 11h-3" /></Svg>
export const IconRedo = (p: P) => <Svg {...p}><path d="m15.5 5.5 4 4-4 4" /><path d="M19.5 9.5h-9a5.5 5.5 0 0 0 0 11h3" /></Svg>
export const IconDownload = (p: P) => <Svg {...p}><path d="M12 4v11M7 10.5l5 5 5-5M5 19.5h14" /></Svg>
export const IconUpload = (p: P) => <Svg {...p}><path d="M12 15.5V4.5M7 9l5-5 5 5M5 19.5h14" /></Svg>
export const IconTrash = (p: P) => <Svg {...p}><path d="M5 7h14M10 7V4.5h4V7M7 7l.8 12a1.5 1.5 0 0 0 1.5 1.5h5.4a1.5 1.5 0 0 0 1.5-1.5L17 7" /></Svg>
export const IconCheck = (p: P) => <Svg {...p}><path d="m5 12.5 4.5 4.5L19 7.5" /></Svg>
export const IconHelp = (p: P) => <Svg {...p}><circle cx="12" cy="12" r="8.5" /><path d="M9.6 9.6a2.5 2.5 0 1 1 3.6 2.3c-.8.5-1.2 1-1.2 2M12 16.9v.2" /></Svg>
export const IconPlay = (p: P) => <Svg {...p} fill><path d="M8 5.5v13l11-6.5z" /></Svg>
export const IconSquare = (p: P) => <Svg {...p}><rect x="4.5" y="4.5" width="15" height="15" rx="3" /></Svg>
export const IconSquareCheck = (p: P) => (
  <svg class="icon" width={p.size ?? 18} height={p.size ?? 18} viewBox="0 0 24 24" aria-hidden="true">
    <rect x="4" y="4" width="16" height="16" rx="3.5" fill="currentColor" />
    <path d="m7.8 12.4 2.9 2.9 5.6-6" fill="none" stroke="var(--card-bg)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" />
  </svg>
)

export function KindIcon({ kind, size }: { kind: ItemKind; size?: number }) {
  switch (kind) {
    case 'note': return <IconText size={size} />
    case 'link': return <IconLink size={size} />
    case 'video': return <IconVideo size={size} />
    case 'image': return <IconImage size={size} />
    case 'board': return <IconBoard size={size} />
    case 'ref': return <IconExternal size={size} />
    case 'column': return <IconColumn size={size} />
  }
}
