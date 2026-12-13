import Foundation

/// Schema migrations keyed by `PRAGMA user_version` (v1 = index 0). Never edit a shipped migration: append one.
/// The resulting schema is pinned by `conformance/schema.json`; the Kotlin core runs the same SQL text.
enum Schema {
    static let migrations: [String] = [
        // v1
        """
        CREATE TABLE folders (
            id TEXT PRIMARY KEY NOT NULL,
            parent_id TEXT REFERENCES folders(id) ON DELETE CASCADE,
            title TEXT NOT NULL,
            sort_key TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
        );
        CREATE INDEX folders_parent ON folders(parent_id, sort_key);

        CREATE TABLE notebooks (
            id TEXT PRIMARY KEY NOT NULL,
            folder_id TEXT REFERENCES folders(id) ON DELETE CASCADE,
            title TEXT NOT NULL,
            cover_json TEXT NOT NULL,
            default_paper_json TEXT NOT NULL,
            favorite INTEGER NOT NULL DEFAULT 0,
            sort_key TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            opened_at INTEGER,
            deleted_at INTEGER,
            last_page_id TEXT REFERENCES pages(id) ON DELETE SET NULL
        );
        CREATE INDEX notebooks_folder ON notebooks(folder_id, sort_key);
        CREATE INDEX notebooks_deleted ON notebooks(deleted_at);

        CREATE TABLE pages (
            id TEXT PRIMARY KEY NOT NULL,
            notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
            sort_key TEXT NOT NULL,
            paper_json TEXT NOT NULL,
            background_json TEXT,
            bookmarked INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
        );
        CREATE INDEX pages_notebook ON pages(notebook_id, sort_key);

        CREATE TABLE elements (
            id TEXT PRIMARY KEY NOT NULL,
            page_id TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
            kind TEXT NOT NULL CHECK (kind IN ('stroke', 'text', 'image')),
            z_key TEXT NOT NULL,
            data_json TEXT NOT NULL,
            stroke_blob BLOB,
            min_x REAL NOT NULL,
            min_y REAL NOT NULL,
            max_x REAL NOT NULL,
            max_y REAL NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX elements_page ON elements(page_id, z_key);

        CREATE TABLE assets (
            id TEXT PRIMARY KEY NOT NULL,
            mime TEXT NOT NULL,
            byte_size INTEGER NOT NULL,
            width INTEGER,
            height INTEGER,
            page_count INTEGER,
            created_at INTEGER NOT NULL
        );

        CREATE TABLE operations (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
            session_id TEXT NOT NULL,
            entry TEXT NOT NULL CHECK (entry IN ('op', 'undo', 'redo')),
            kind TEXT NOT NULL,
            target_seq INTEGER,
            state TEXT NOT NULL CHECK (state IN ('done', 'undone', 'discarded', 'applied')),
            changes_json TEXT NOT NULL,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX operations_session ON operations(notebook_id, session_id, seq);

        CREATE TABLE search_docs (
            id INTEGER PRIMARY KEY,
            kind TEXT NOT NULL CHECK (kind IN ('notebook', 'text', 'pdf')),
            notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
            page_id TEXT REFERENCES pages(id) ON DELETE CASCADE,
            element_id TEXT REFERENCES elements(id) ON DELETE CASCADE,
            body TEXT NOT NULL
        );
        CREATE UNIQUE INDEX search_docs_source ON search_docs(kind, notebook_id, IFNULL(page_id, ''), IFNULL(element_id, ''));
        CREATE INDEX search_docs_page ON search_docs(page_id);
        CREATE INDEX search_docs_element ON search_docs(element_id);

        CREATE VIRTUAL TABLE search_fts USING fts5(
            body, content = 'search_docs', content_rowid = 'id',
            tokenize = 'unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER search_docs_ai AFTER INSERT ON search_docs BEGIN
            INSERT INTO search_fts(rowid, body) VALUES (new.id, new.body);
        END;
        CREATE TRIGGER search_docs_ad AFTER DELETE ON search_docs BEGIN
            INSERT INTO search_fts(search_fts, rowid, body) VALUES ('delete', old.id, old.body);
        END;
        CREATE TRIGGER search_docs_au AFTER UPDATE ON search_docs BEGIN
            INSERT INTO search_fts(search_fts, rowid, body) VALUES ('delete', old.id, old.body);
            INSERT INTO search_fts(rowid, body) VALUES (new.id, new.body);
        END;
        """,
        // v2 (docs/SPEC.md «Receiving notes from Lecturas»): the notebook a sending app's key points at, and the
        // items already received into each notebook (idempotency).
        """
        CREATE TABLE notebook_links (
            key TEXT PRIMARY KEY,
            notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
            source TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX notebook_links_notebook ON notebook_links(notebook_id);

        CREATE TABLE received_items (
            notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
            item_key TEXT NOT NULL,
            page_id TEXT REFERENCES pages(id) ON DELETE SET NULL,
            received_at INTEGER NOT NULL,
            PRIMARY KEY (notebook_id, item_key)
        );
        CREATE INDEX received_items_page ON received_items(page_id);
        """,
    ]

    /// Applies pending migrations inside one immediate transaction (safe against concurrent openers). A library
    /// written by a newer version (user_version above ours) is refused instead of being damaged.
    static func migrate(_ db: SQLiteDatabase) throws {
        try SchemaMigrator.migrate(db, migrations: migrations,
                                   newer: { LibretaError(.invalid, "La biblioteca es de una versión más nueva de Libreta (esquema \($0))",
                                                         hint: "Actualiza Libreta") })
    }
}

/// Migration runner by `PRAGMA user_version` (A0 of «Core additions for Lecturas»; Libreta's own `Schema.migrate` uses
/// it): `migrations[i]` takes the database from version i to i + 1. A database newer than `migrations.count` is refused
/// with `newer(version)`; otherwise every missing step runs in one `BEGIN IMMEDIATE` transaction (re-checked inside
/// it, so two processes opening a new library at once migrate it once) and `user_version` is set to the count.
@_spi(Lecturas) public enum SchemaMigrator {
    @_spi(Lecturas) public static func migrate(_ db: SQLiteDatabase, migrations: [String],
                                               newer: (Int) -> LibretaError) throws {
        let v = db.userVersion
        if v > migrations.count { throw newer(v) }
        if v == migrations.count { return }
        try db.writeTransaction {
            let current = db.userVersion
            if current > migrations.count { throw newer(current) }
            guard current < migrations.count else { return }
            for i in current..<migrations.count {
                try db.exec(migrations[i])
            }
            try db.setUserVersion(migrations.count)
        }
    }
}
