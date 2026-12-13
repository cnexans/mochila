import Foundation

/// Migrations of `lecturas.db` keyed by `PRAGMA user_version` (v1 = index 0), run by LibretaCore's `SchemaMigrator`.
/// Never edit a shipped migration: append one. The resulting schema is pinned by `conformance/schema.json`; the
/// Kotlin core runs the same SQL text.
///
/// v1 is docs/SPEC.md «Data model» with the changes of D4 (`files.name_key`, `books.page_labels_json`,
/// `books.deleted_at`, `books.text_owner`, `books.text_heartbeat`, `progress.finished_at`, `sheets.calco_dx/dy`,
/// `sheets.deleted_at`, `prefix='2 3'` on the FTS tables, `notes_fts`). The eight built-in categories are created
/// here with fixed ids (the first 80 bits of sha256("lecturas-category:" + slug) in LibretaCore's id alphabet, as
/// D47 derives notebook ids), sort keys `a0`…`a7` and timestamps 0.
public enum LecturasSchema {
    public static let migrations: [String] = [
        // v1
        """
        CREATE TABLE categories (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            name_key TEXT NOT NULL UNIQUE,
            builtin TEXT UNIQUE,
            sort_key TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE TABLE files (
            sha256 TEXT PRIMARY KEY NOT NULL,
            format TEXT NOT NULL CHECK (format IN ('pdf', 'epub')),
            file_name TEXT NOT NULL UNIQUE,
            name_key TEXT NOT NULL UNIQUE,
            byte_size INTEGER NOT NULL,
            added_at INTEGER NOT NULL
        );

        CREATE TABLE books (
            id TEXT PRIMARY KEY NOT NULL,
            file_sha256 TEXT NOT NULL UNIQUE REFERENCES files(sha256),
            original_name TEXT NOT NULL,
            title TEXT NOT NULL,
            author TEXT NOT NULL DEFAULT '',
            year INTEGER,
            publisher TEXT NOT NULL DEFAULT '',
            isbn TEXT NOT NULL DEFAULT '',
            language TEXT NOT NULL DEFAULT '',
            category_id TEXT NOT NULL REFERENCES categories(id),
            page_count INTEGER NOT NULL,
            chapter_count INTEGER,
            toc_count INTEGER NOT NULL DEFAULT 0,
            page_labels_json TEXT,
            cover_json TEXT NOT NULL,
            cover_color TEXT NOT NULL,
            text_state TEXT NOT NULL CHECK (text_state IN ('pending', 'indexing', 'done', 'none', 'failed')),
            text_units_done INTEGER NOT NULL DEFAULT 0,
            text_error TEXT,
            text_owner TEXT,
            text_heartbeat INTEGER,
            title_key TEXT NOT NULL,
            author_key TEXT NOT NULL,
            added_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            opened_at INTEGER,
            deleted_at INTEGER
        );
        CREATE INDEX books_category ON books(category_id);
        CREATE INDEX books_text ON books(text_state, added_at);
        CREATE INDEX books_deleted ON books(deleted_at);

        CREATE TABLE tags (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            name_key TEXT NOT NULL UNIQUE,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE TABLE book_tags (
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            PRIMARY KEY (book_id, tag_id)
        );
        CREATE INDEX book_tags_tag ON book_tags(tag_id);

        CREATE TABLE progress (
            book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            locator_json TEXT NOT NULL,
            fraction REAL NOT NULL,
            page INTEGER,
            chapter TEXT,
            updated_at INTEGER NOT NULL,
            finished_at INTEGER
        );

        CREATE TABLE bookmarks (
            id TEXT PRIMARY KEY NOT NULL,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            locator_json TEXT NOT NULL,
            position REAL NOT NULL,
            name TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX bookmarks_book ON bookmarks(book_id, position);

        CREATE TABLE highlights (
            id TEXT PRIMARY KEY NOT NULL,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            anchor_json TEXT NOT NULL,
            position REAL NOT NULL,
            color TEXT NOT NULL CHECK (color IN ('yellow', 'green', 'blue', 'pink')),
            text TEXT NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX highlights_book ON highlights(book_id, position);

        CREATE TABLE marker_strokes (
            id TEXT PRIMARY KEY NOT NULL,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            anchor_json TEXT NOT NULL,
            position REAL NOT NULL,
            data_json TEXT NOT NULL,
            stroke_blob BLOB NOT NULL,
            min_x REAL,
            min_y REAL,
            max_x REAL,
            max_y REAL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX marker_strokes_book ON marker_strokes(book_id, position);

        CREATE TABLE sticky_notes (
            id TEXT PRIMARY KEY NOT NULL,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            anchor_json TEXT NOT NULL,
            position REAL NOT NULL,
            color TEXT NOT NULL CHECK (color IN ('yellow', 'green', 'blue', 'pink')),
            text TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX sticky_notes_book ON sticky_notes(book_id, position);

        CREATE TABLE sticky_strokes (
            id TEXT PRIMARY KEY NOT NULL,
            note_id TEXT NOT NULL REFERENCES sticky_notes(id) ON DELETE CASCADE,
            z INTEGER NOT NULL,
            data_json TEXT NOT NULL,
            stroke_blob BLOB NOT NULL
        );
        CREATE INDEX sticky_strokes_note ON sticky_strokes(note_id, z);

        CREATE TABLE book_notebooks (
            book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            notebook_id TEXT NOT NULL UNIQUE
        );

        CREATE TABLE sheets (
            page_id TEXT PRIMARY KEY NOT NULL,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            ref_json TEXT,
            ref_label TEXT NOT NULL DEFAULT '',
            position REAL NOT NULL,
            created_at INTEGER NOT NULL,
            calco_dx REAL NOT NULL DEFAULT 0,
            calco_dy REAL NOT NULL DEFAULT 0,
            deleted_at INTEGER
        );
        CREATE INDEX sheets_book ON sheets(book_id, position);

        CREATE TABLE sends (
            id TEXT PRIMARY KEY NOT NULL,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            kind TEXT NOT NULL CHECK (kind IN ('sheets', 'page', 'book')),
            channel TEXT NOT NULL CHECK (channel IN ('open-with', 'share', 'intent', 'file', 'cli')),
            notebook_key TEXT NOT NULL,
            package_sha256 TEXT,
            item_count INTEGER NOT NULL,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX sends_book ON sends(book_id, created_at);

        CREATE TABLE sheet_sends (
            sheet_id TEXT NOT NULL REFERENCES sheets(page_id) ON DELETE CASCADE,
            send_id TEXT NOT NULL REFERENCES sends(id) ON DELETE CASCADE,
            content_hash TEXT NOT NULL,
            item_key TEXT NOT NULL,
            PRIMARY KEY (sheet_id, send_id)
        );
        CREATE INDEX sheet_sends_send ON sheet_sends(send_id);

        CREATE TABLE page_text (
            rowid INTEGER PRIMARY KEY,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            unit INTEGER NOT NULL,
            text TEXT NOT NULL,
            UNIQUE (book_id, unit)
        );

        CREATE VIRTUAL TABLE text_fts USING fts5(
            text, content='page_text', content_rowid='rowid', prefix='2 3', tokenize='unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER page_text_ai AFTER INSERT ON page_text BEGIN
            INSERT INTO text_fts(rowid, text) VALUES (new.rowid, new.text);
        END;
        CREATE TRIGGER page_text_ad AFTER DELETE ON page_text BEGIN
            INSERT INTO text_fts(text_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
        END;
        CREATE TRIGGER page_text_au AFTER UPDATE ON page_text BEGIN
            INSERT INTO text_fts(text_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
            INSERT INTO text_fts(rowid, text) VALUES (new.rowid, new.text);
        END;

        CREATE VIRTUAL TABLE meta_fts USING fts5(
            book_id UNINDEXED, title, author, tags, publisher, isbn, prefix='2 3', tokenize='unicode61 remove_diacritics 2'
        );

        CREATE VIRTUAL TABLE notes_fts USING fts5(
            book_id UNINDEXED, kind UNINDEXED, ref_id UNINDEXED, text, prefix='2 3', tokenize='unicode61 remove_diacritics 2'
        );

        INSERT INTO categories (id, name, name_key, builtin, sort_key, created_at, updated_at) VALUES
            ('ymnm4hazg94ya8st', 'Libros', 'libros', 'libros', 'a0', 0, 0),
            ('92kzbsprpyf2shrf', 'Novelas', 'novelas', 'novelas', 'a1', 0, 0),
            ('sh7mfvmrrq7w49z2', 'Libros de texto', 'libros de texto', 'libros-de-texto', 'a2', 0, 0),
            ('idzhrticszxyqqty', 'Papers', 'papers', 'papers', 'a3', 0, 0),
            ('7ftauszjbnexnmca', 'Apuntes', 'apuntes', 'apuntes', 'a4', 0, 0),
            ('h7i6mjymath2vrz5', 'Ejercicios', 'ejercicios', 'ejercicios', 'a5', 0, 0),
            ('hd3h5a9axyh8xxj5', 'Guías teóricas', 'guias teoricas', 'guias-teoricas', 'a6', 0, 0),
            ('pjtghjkiqrfhu2wf', 'Guías prácticas', 'guias practicas', 'guias-practicas', 'a7', 0, 0);
        """,
    ]
}
