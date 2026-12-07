package dev.lienzo.core

/**
 * Schema migrations, character for character identical to LienzoCore's `Schema.migrations` (conformance/schema.json
 * pins both this text and the resulting `sqlite_master`). `migrations[v]` upgrades `user_version` v to v+1. The
 * androidx.sqlite driver runs one statement per call, so each migration is split on `;` (the DDL has none inside).
 */
internal object Schema {
    val migrations: List<String> = listOf(
        // v1
        """CREATE TABLE IF NOT EXISTS boards (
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
);""",
    )

    /** Single statements of a migration script. */
    fun statements(script: String): List<String> = script.split(';').map { it.trim() }.filter { it.isNotEmpty() }

    fun migrate(db: SqliteDatabase) {
        if (db.userVersion >= migrations.size) return
        db.writeTransaction {
            val current = db.userVersion
            if (current < migrations.size) {
                for (v in current until migrations.size) for (sql in statements(migrations[v])) db.exec(sql)
                db.setUserVersion(migrations.size)
            }
        }
    }
}
