import { createContext } from 'preact'
import { useContext } from 'preact/hooks'
import type { AppModel } from './model'

export const AppContext = createContext<AppModel | null>(null)

export function useApp(): AppModel {
  const app = useContext(AppContext)
  if (!app) throw new Error('AppContext missing')
  return app
}
