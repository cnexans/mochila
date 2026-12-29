import { signal } from '@preact/signals'

/** State of the library image in browser storage, for the toolbar indicator. */
export const saveState = signal<'saved' | 'saving' | 'error'>('saved')
