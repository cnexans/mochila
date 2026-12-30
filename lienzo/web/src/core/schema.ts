// Port of LienzoCore `Schema.swift` / `Schema.kt`.
import type { SqliteDatabase } from './database'

/**
 * Schema migrations, character for character identical to LienzoCore's `Schema.migrations` (conformance/schema.json
 * pins both this text and the resulting `sqlite_master`). `migrations[v]` upgrades `user_version` v to v+1.
 * The sync tables of v2 are created (a database file stays interchangeable with the apps) but never used here.
 */
export const Schema = {
  migrations: [
    // v1
    `CREATE TABLE IF NOT EXISTS boards (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    parent_id TEXT,
    permission TEXT NOT NULL DEFAULT 'free',
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    updated_by TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS boards_parent ON boards(parent_id, deleted);

CREATE TABLE IF NOT EXISTS items (
    id TEXT PRIMARY KEY,
    board_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    x REAL NOT NULL DEFAULT 0,
    y REAL NOT NULL DEFAULT 0,
    w REAL NOT NULL,
    h REAL,
    z INTEGER NOT NULL DEFAULT 0,
    color TEXT,
    parent_item_id TEXT,
    sort_index REAL NOT NULL DEFAULT 0,
    content TEXT NOT NULL DEFAULT '{}',
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    updated_by TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS items_board ON items(board_id, deleted);
CREATE INDEX IF NOT EXISTS items_parent ON items(parent_item_id);

CREATE TABLE IF NOT EXISTS connections (
    id TEXT PRIMARY KEY,
    board_id TEXT NOT NULL,
    from_id TEXT NOT NULL,
    to_id TEXT NOT NULL,
    label TEXT,
    color TEXT,
    style TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    updated_by TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS connections_board ON connections(board_id, deleted);
CREATE INDEX IF NOT EXISTS connections_from ON connections(from_id);
CREATE INDEX IF NOT EXISTS connections_to ON connections(to_id);

CREATE TABLE IF NOT EXISTS assets (
    id TEXT PRIMARY KEY,
    mime TEXT NOT NULL,
    size INTEGER NOT NULL,
    original_name TEXT,
    width INTEGER,
    height INTEGER,
    created_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS batches (
    id TEXT PRIMARY KEY,
    actor TEXT NOT NULL,
    intent TEXT,
    status TEXT NOT NULL,
    created_at REAL NOT NULL,
    undo_of TEXT
);
CREATE INDEX IF NOT EXISTS batches_status ON batches(status);

CREATE TABLE IF NOT EXISTS changes (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    batch_id TEXT NOT NULL,
    board_id TEXT,
    entity TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    op TEXT NOT NULL,
    actor TEXT NOT NULL,
    "before" TEXT,
    "after" TEXT,
    at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS changes_batch ON changes(batch_id);
CREATE INDEX IF NOT EXISTS changes_board ON changes(board_id, seq);
CREATE INDEX IF NOT EXISTS changes_entity ON changes(entity_id, seq);

CREATE TABLE IF NOT EXISTS links (
    source_board_id TEXT NOT NULL,
    source_item_id TEXT,
    target_board_id TEXT NOT NULL,
    target_item_id TEXT,
    kind TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS links_source_item ON links(source_item_id);
CREATE INDEX IF NOT EXISTS links_source_board ON links(source_board_id);
CREATE INDEX IF NOT EXISTS links_target_board ON links(target_board_id);
CREATE INDEX IF NOT EXISTS links_target_item ON links(target_item_id);

CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
    item_id UNINDEXED, board_id UNINDEXED, kind UNINDEXED, title, body,
    tokenize = 'unicode61 remove_diacritics 2'
);
CREATE VIRTUAL TABLE IF NOT EXISTS boards_fts USING fts5(
    board_id UNINDEXED, title,
    tokenize = 'unicode61 remove_diacritics 2'
);`,
    // v2: sync change capture (generation + dirty boards, written by Writer.finish only while sync tracking is
    // enabled) and the recoverable trash (entries over soft deletion; payloads purged after retention, markers kept).
    `CREATE TABLE IF NOT EXISTS sync_tracking (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 0
);
INSERT OR IGNORE INTO sync_tracking (id, enabled) VALUES (1, 0);
CREATE TABLE IF NOT EXISTS sync_generation (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    generation INTEGER NOT NULL DEFAULT 0
);
INSERT OR IGNORE INTO sync_generation (id, generation) VALUES (1, 0);
CREATE TABLE IF NOT EXISTS sync_dirty (
    board_id TEXT PRIMARY KEY,
    generation INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sync_dirty_generation ON sync_dirty(generation);

CREATE TABLE IF NOT EXISTS trash (
    id TEXT PRIMARY KEY,
    entity TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    board_id TEXT NOT NULL,
    parent_id TEXT,
    card_id TEXT,
    title TEXT NOT NULL,
    batch_id TEXT NOT NULL,
    actor TEXT NOT NULL,
    deleted_at REAL NOT NULL,
    restored_at REAL,
    purged_at REAL
);
CREATE INDEX IF NOT EXISTS trash_entity ON trash(entity_id, restored_at);
CREATE TABLE IF NOT EXISTS trash_members (
    trash_id TEXT NOT NULL,
    entity TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    PRIMARY KEY (trash_id, entity, entity_id)
);`,
    // v3: how a connection bends (`ConnectionShape`) and its bend points (JSON `[{"x","y"}]`, `Connection.points`).
    `ALTER TABLE connections ADD COLUMN shape TEXT;
ALTER TABLE connections ADD COLUMN points TEXT;`,
    // v4: sidebar folders (`Folder`, organization only, no canvas) and the folder of a top-level board.
    `CREATE TABLE IF NOT EXISTS folders (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    parent_id TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    updated_by TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS folders_parent ON folders(parent_id, deleted);
ALTER TABLE boards ADD COLUMN folder_id TEXT;
CREATE INDEX IF NOT EXISTS boards_folder ON boards(folder_id, deleted);`,
  ] as readonly string[],

  /** Single statements of a migration script (the DDL has no `;` inside a statement). */
  statements(script: string): string[] {
    return script.split(';').map((s) => s.trim()).filter((s) => s.length > 0)
  },

  migrate(db: SqliteDatabase): void {
    if (db.userVersion >= Schema.migrations.length) return
    db.writeTransaction(() => {
      const current = db.userVersion
      if (current < Schema.migrations.length) {
        for (let v = current; v < Schema.migrations.length; v++) {
          for (const sql of Schema.statements(Schema.migrations[v])) db.exec(sql)
        }
        db.setUserVersion(Schema.migrations.length)
      }
    })
  },
}
