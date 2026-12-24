// Port of LienzoCore `ChangeObserver.swift` / `ChangeObserver.kt`. The browser has one process per library, so the
// Flow / polling observer becomes a callback fired after each committed write.
import { changes } from './batches'
import type { Change } from './models'
import { changeAffectedBoardIds } from './models'
import type { LienzoStore } from './store'

/**
 * Pull-style observer: `drain` returns every change after the last one seen (filtered by `boardId`) and advances the
 * cursor.
 */
export class ChangeCursor {
  private seq: number

  constructor(
    private readonly store: LienzoStore, since: number | null = null, readonly boardId: string | null = null,
    readonly pageSize = 500,
  ) {
    let start = since
    if (start == null) {
      try {
        start = store.latestSeq()
      } catch {
        start = 0
      }
    }
    this.seq = start
  }

  get lastSeq(): number {
    return this.seq
  }

  drain(): Change[] {
    const all: Change[] = []
    for (;;) {
      const page = changes(this.store, this.seq, null, this.pageSize)
      if (page.length === 0) break
      this.seq = Math.max(this.seq, page[page.length - 1].seq)
      const boardId = this.boardId
      if (boardId == null) all.push(...page)
      else for (const c of page) if (changeAffectedBoardIds(c).has(boardId)) all.push(c)
      if (page.length < this.pageSize) break
    }
    return all
  }
}

export interface ChangeObserverOptions {
  /** Report changes after this seq (default: the latest seq when the observer starts). */
  since?: number | null
  /** Only changes that affect this board. */
  boardId?: string | null
  pageSize?: number
}

/**
 * Calls `onChanges` with the new changes (never an empty list) after every committed write of `store`. Returns the
 * function that stops observing. Replaces the platform `changeFlow` / `ChangeObserver`.
 */
export function observeChanges(store: LienzoStore, options: ChangeObserverOptions, onChanges: (changes: Change[]) => void): () => void {
  const cursor = new ChangeCursor(store, options.since ?? null, options.boardId ?? null, options.pageSize ?? 500)
  return store.subscribe(() => {
    const list = cursor.drain()
    if (list.length > 0) onChanges(list)
  })
}
