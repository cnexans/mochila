// Icons used only by the panels and overlays (same 24×24 line style as icons.tsx).
import type { ComponentChildren } from 'preact'

function Svg({ children, size = 18, fill = false }: { children: ComponentChildren; size?: number; fill?: boolean }) {
  return (
    <svg class="icon" width={size} height={size} viewBox="0 0 24 24" fill={fill ? 'currentColor' : 'none'} stroke={fill ? 'none' : 'currentColor'}
      stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      {children}
    </svg>
  )
}

type P = { size?: number }
export const IconSparkles = (p: P) => (
  <Svg {...p} fill>
    <path d="M10 3.5 11.7 8a3 3 0 0 0 1.8 1.8L18 11.5l-4.5 1.7a3 3 0 0 0-1.8 1.8L10 19.5 8.3 15a3 3 0 0 0-1.8-1.8L2 11.5l4.5-1.7A3 3 0 0 0 8.3 8z" />
    <path d="m18.5 3 .8 2.2 2.2.8-2.2.8-.8 2.2-.8-2.2L15.5 6l2.2-.8zM18.5 15.5l.6 1.7 1.7.6-1.7.6-.6 1.7-.6-1.7-1.7-.6 1.7-.6z" />
  </Svg>
)
export const IconPerson = (p: P) => <Svg {...p} fill><circle cx="12" cy="8" r="4" /><path d="M4 20.5c0-4 3.6-6.5 8-6.5s8 2.5 8 6.5z" /></Svg>
export const IconShield = (p: P) => <Svg {...p}><path d="M12 3.5 5 6v5.5c0 4.3 2.9 7.6 7 9 4.1-1.4 7-4.7 7-9V6z" /><path d="m9 12 2.2 2.2L15 10" /></Svg>
export const IconLock = (p: P) => <Svg {...p}><rect x="5" y="10.5" width="14" height="10" rx="2.5" /><path d="M8 10.5V8a4 4 0 0 1 8 0v2.5" /></Svg>
export const IconCopy = (p: P) => <Svg {...p}><rect x="8.5" y="8.5" width="11" height="12" rx="2.2" /><path d="M15.5 8.5V6A2.2 2.2 0 0 0 13.3 3.8H6.7A2.2 2.2 0 0 0 4.5 6v8.3a2.2 2.2 0 0 0 2.2 2.2h1.8" /></Svg>
export const IconClock = (p: P) => <Svg {...p}><circle cx="12" cy="12" r="8.5" /><path d="M12 7.5V12l3 2" /></Svg>
export const IconAlertCircle = (p: P) => <Svg {...p}><circle cx="12" cy="12" r="8.5" /><path d="M12 7.5v5.5M12 16.3v.2" /></Svg>
export const IconWarningFill = (p: P) => (
  <svg class="icon" width={p.size ?? 18} height={p.size ?? 18} viewBox="0 0 24 24" aria-hidden="true">
    <path d="M10.3 4.3a2 2 0 0 1 3.4 0l7.3 12.4a2 2 0 0 1-1.7 3H4.7a2 2 0 0 1-1.7-3z" fill="currentColor" />
    <path d="M12 9v4.5M12 16.4v.2" fill="none" stroke="#fff" stroke-width="1.9" stroke-linecap="round" />
  </svg>
)
export const IconInfoFill = (p: P) => (
  <svg class="icon" width={p.size ?? 18} height={p.size ?? 18} viewBox="0 0 24 24" aria-hidden="true">
    <circle cx="12" cy="12" r="9" fill="currentColor" />
    <path d="M12 11v5.5M12 7.5v.2" fill="none" stroke="#fff" stroke-width="1.9" stroke-linecap="round" />
  </svg>
)
export const IconMap = (p: P) => (
  <Svg {...p}><circle cx="12" cy="5.5" r="2.2" /><circle cx="6" cy="18" r="2.2" /><circle cx="18" cy="18" r="2.2" /><path d="M12 7.7v3.8M12 11.5 6.8 15.9M12 11.5l5.2 4.4" /></Svg>
)
export const IconCommand = (p: P) => (
  <Svg {...p}><path d="M9 9h6v6H9zM9 9V6.5A2.5 2.5 0 1 0 6.5 9zM15 9V6.5A2.5 2.5 0 1 1 17.5 9zM9 15v2.5A2.5 2.5 0 1 1 6.5 15zM15 15v2.5a2.5 2.5 0 1 0 2.5-2.5z" /></Svg>
)
export const IconArrowRight = (p: P) => <Svg {...p}><path d="M5 12h14M13 6l6 6-6 6" /></Svg>
export const IconBraces = (p: P) => (
  <Svg {...p}><path d="M9 4.5c-2 0-3 .9-3 2.6v2.2c0 1.4-.7 2.3-2 2.7 1.3.4 2 1.3 2 2.7v2.2c0 1.7 1 2.6 3 2.6M15 4.5c2 0 3 .9 3 2.6v2.2c0 1.4.7 2.3 2 2.7-1.3.4-2 1.3-2 2.7v2.2c0 1.7-1 2.6-3 2.6" /></Svg>
)
export const IconBox = (p: P) => <Svg {...p}><path d="M4 8 12 4l8 4v8l-8 4-8-4z" /><path d="M4 8l8 4 8-4M12 12v8" /></Svg>
export const IconNewBoard = (p: P) => <Svg {...p}><rect x="4" y="4" width="16" height="16" rx="3" /><path d="M12 8.5v7M8.5 12h7" /></Svg>
export const IconPencil = (p: P) => <Svg {...p}><path d="m5 19 .8-3.6L15.9 5.3a1.8 1.8 0 0 1 2.6 0l.2.2a1.8 1.8 0 0 1 0 2.6L8.6 18.2z" /></Svg>
