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
        // v3 (docs/2026/12-15-sincronizacion-local RFC «Adapter obligations»): personal-device sync change tracking.
        // Inert unless sync_tracking.enabled is set (Lecturas never sets it). Triggers mark the folder or notebook
        // document a committed row change affects with the pending generation (current + 1); LibretaStore.write bumps
        // sync_generation once per outer write. A document inserted and deleted before that bump (born = 1) nets out.
        // opened_at, last_page_id, search_docs and operations are not synced and mark nothing.
        """
        CREATE TABLE sync_tracking (
            enabled INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO sync_tracking (enabled) VALUES (0);

        CREATE TABLE sync_generation (
            value INTEGER NOT NULL
        );
        INSERT INTO sync_generation (value) VALUES (0);

        CREATE TABLE sync_dirty (
            doc_kind TEXT NOT NULL CHECK (doc_kind IN ('folder', 'notebook')),
            native_id TEXT NOT NULL,
            generation INTEGER NOT NULL,
            born INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (doc_kind, native_id)
        );
        CREATE INDEX sync_dirty_generation ON sync_dirty(generation);

        CREATE TRIGGER sync_folders_ai AFTER INSERT ON folders WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation, born) VALUES ('folder', NEW.id, (SELECT value FROM sync_generation) + 1, 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_folders_au AFTER UPDATE OF parent_id, title, deleted_at ON folders
        WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation) VALUES ('folder', NEW.id, (SELECT value FROM sync_generation) + 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_folders_ad AFTER DELETE ON folders WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'folder', OLD.id, (SELECT value FROM sync_generation) + 1
            WHERE NOT EXISTS (SELECT 1 FROM sync_dirty WHERE doc_kind = 'folder' AND native_id = OLD.id AND born = 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
            DELETE FROM sync_dirty WHERE doc_kind = 'folder' AND native_id = OLD.id AND born = 1;
        END;

        CREATE TRIGGER sync_notebooks_ai AFTER INSERT ON notebooks WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation, born) VALUES ('notebook', NEW.id, (SELECT value FROM sync_generation) + 1, 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_notebooks_au AFTER UPDATE OF folder_id, title, cover_json, default_paper_json, favorite, sort_key, created_at, updated_at, deleted_at ON notebooks
        WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation) VALUES ('notebook', NEW.id, (SELECT value FROM sync_generation) + 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_notebooks_ad AFTER DELETE ON notebooks WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', OLD.id, (SELECT value FROM sync_generation) + 1
            WHERE NOT EXISTS (SELECT 1 FROM sync_dirty WHERE doc_kind = 'notebook' AND native_id = OLD.id AND born = 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
            DELETE FROM sync_dirty WHERE doc_kind = 'notebook' AND native_id = OLD.id AND born = 1;
        END;

        CREATE TRIGGER sync_pages_ai AFTER INSERT ON pages WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', id, (SELECT value FROM sync_generation) + 1 FROM notebooks WHERE id = NEW.notebook_id
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_pages_au AFTER UPDATE OF notebook_id, sort_key, paper_json, background_json, bookmarked, created_at, updated_at, deleted_at ON pages
        WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', id, (SELECT value FROM sync_generation) + 1 FROM notebooks WHERE id IN (OLD.notebook_id, NEW.notebook_id)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_pages_ad AFTER DELETE ON pages WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', id, (SELECT value FROM sync_generation) + 1 FROM notebooks WHERE id = OLD.notebook_id
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;

        CREATE TRIGGER sync_elements_ai AFTER INSERT ON elements WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', notebook_id, (SELECT value FROM sync_generation) + 1 FROM pages WHERE id = NEW.page_id
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_elements_au AFTER UPDATE OF page_id, kind, z_key, data_json, stroke_blob, created_at, updated_at ON elements
        WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', notebook_id, (SELECT value FROM sync_generation) + 1 FROM pages WHERE id IN (OLD.page_id, NEW.page_id)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
        CREATE TRIGGER sync_elements_ad AFTER DELETE ON elements WHEN (SELECT enabled FROM sync_tracking) BEGIN
            INSERT INTO sync_dirty (doc_kind, native_id, generation)
            SELECT 'notebook', notebook_id, (SELECT value FROM sync_generation) + 1 FROM pages WHERE id = OLD.page_id
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation;
        END;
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
