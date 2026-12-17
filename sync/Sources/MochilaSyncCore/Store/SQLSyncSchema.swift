import Foundation

// The engine schema, verbatim from conformance/schema-sync.sql (StoreTests compares them byte for byte).
extension SQLSyncStore {
    public static let schema = #"""
-- MochilaSync engine tables, schema 1. Executed statement by statement by SyncStore.enable() on the host connection.
-- Idempotent: every statement uses IF NOT EXISTS. Swift (SQLSyncStore.schema) and Kotlin (SqlSyncStore.SCHEMA) embed
-- this text verbatim and their tests compare it with this file; schema-sync.golden.txt pins the resulting sqlite_master.
-- No private keys are stored here. Times are local epoch milliseconds for display only.
CREATE TABLE IF NOT EXISTS mochila_sync_meta (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_peers (pin TEXT PRIMARY KEY NOT NULL, installation TEXT NOT NULL, name TEXT NOT NULL, platform TEXT NOT NULL, paired_at INTEGER NOT NULL, last_contact INTEGER) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_grants (peer TEXT NOT NULL, epoch TEXT NOT NULL, state TEXT NOT NULL CHECK (state IN ('proposed', 'approvedLocally', 'active', 'revoked')), updated_at INTEGER NOT NULL, seq INTEGER NOT NULL, PRIMARY KEY (peer, epoch)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_grant_roots (peer TEXT NOT NULL, epoch TEXT NOT NULL, direction TEXT NOT NULL CHECK (direction IN ('outgoing', 'incoming')), position INTEGER NOT NULL, root TEXT NOT NULL, recursive INTEGER NOT NULL, PRIMARY KEY (peer, epoch, direction, position)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_mappings (namespace TEXT NOT NULL, local_id TEXT NOT NULL, logical TEXT NOT NULL, PRIMARY KEY (namespace, local_id), UNIQUE (namespace, logical)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_revisions (doc TEXT NOT NULL, rev TEXT NOT NULL, parents TEXT NOT NULL, digest TEXT NOT NULL, kind TEXT, author TEXT, PRIMARY KEY (doc, rev)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_manifests (digest TEXT PRIMARY KEY NOT NULL, bytes BLOB NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_heads (doc TEXT PRIMARY KEY NOT NULL, rev TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_acks (peer TEXT NOT NULL, doc TEXT NOT NULL, rev TEXT NOT NULL, PRIMARY KEY (peer, doc)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_plans (id TEXT PRIMARY KEY NOT NULL, peer TEXT NOT NULL, direction TEXT NOT NULL CHECK (direction IN ('incoming', 'outgoing')), doc TEXT NOT NULL, base TEXT, head TEXT NOT NULL, epoch TEXT NOT NULL, manifest_hash TEXT NOT NULL, bytes INTEGER NOT NULL, required_types TEXT NOT NULL, mode TEXT NOT NULL, state TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_receipts (plan TEXT PRIMARY KEY NOT NULL, peer TEXT NOT NULL, doc TEXT NOT NULL, head TEXT NOT NULL, manifest_hash TEXT NOT NULL, outcome TEXT NOT NULL CHECK (outcome IN ('committed', 'stored', 'conflict', 'rejected')), detail TEXT NOT NULL, at INTEGER NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_pending (plan TEXT NOT NULL, hash TEXT NOT NULL, peer TEXT NOT NULL, bytes INTEGER NOT NULL, received INTEGER NOT NULL CHECK (received >= 0 AND received <= bytes), path TEXT NOT NULL, PRIMARY KEY (plan, hash)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_reviews (id TEXT PRIMARY KEY NOT NULL, doc TEXT NOT NULL, local_head TEXT NOT NULL, remote_head TEXT NOT NULL, peer TEXT NOT NULL, state TEXT NOT NULL CHECK (state IN ('waiting', 'ready', 'resolved')), opened_at INTEGER NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_trash (doc TEXT PRIMARY KEY NOT NULL, deletion TEXT NOT NULL, affected TEXT NOT NULL, received_at INTEGER NOT NULL, restorable INTEGER NOT NULL) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_scope_exits (peer TEXT NOT NULL, doc TEXT NOT NULL, rev TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY (peer, doc)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS mochila_sync_move_groups (grp TEXT NOT NULL, doc TEXT NOT NULL, rev TEXT NOT NULL, source TEXT NOT NULL, PRIMARY KEY (grp, doc)) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS mochila_sync_pending_peer ON mochila_sync_pending (peer);
CREATE INDEX IF NOT EXISTS mochila_sync_receipts_doc ON mochila_sync_receipts (doc);
"""#
}
