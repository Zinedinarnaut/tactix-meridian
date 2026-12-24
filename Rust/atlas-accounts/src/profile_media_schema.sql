-- Account profile images are separate from browsing records and quotas.
-- Only the explicit operator initializer runs this migration.
CREATE TABLE IF NOT EXISTS browser_sync.profile_media (
 user_id TEXT NOT NULL REFERENCES auth.users(id),
 kind TEXT NOT NULL CHECK(kind IN ('avatar','banner','decoration')),
 revision BIGINT NOT NULL CHECK(revision>0), deleted BOOLEAN NOT NULL,
 mutation_id TEXT NOT NULL, payload_box TEXT NOT NULL,
 payload_bytes INTEGER NOT NULL CHECK(payload_bytes BETWEEN 0 AND 5242880),
 updated_at BIGINT NOT NULL, PRIMARY KEY(user_id,kind)
);
-- Receipts keep lost acknowledgements idempotent even after a later edit.
-- They hold encrypted request fingerprints, never historical image bodies.
CREATE TABLE IF NOT EXISTS browser_sync.profile_media_receipts (
 user_id TEXT NOT NULL REFERENCES auth.users(id),
 kind TEXT NOT NULL CHECK(kind IN ('avatar','banner','decoration')),
 mutation_id TEXT NOT NULL, revision BIGINT NOT NULL CHECK(revision>0),
 updated_at BIGINT NOT NULL, request_box TEXT NOT NULL,
 PRIMARY KEY(user_id,kind,mutation_id)
);
-- Extend existing installations without rewriting image rows, revisions or receipts.
ALTER TABLE browser_sync.profile_media DROP CONSTRAINT IF EXISTS profile_media_kind_check;
ALTER TABLE browser_sync.profile_media ADD CONSTRAINT profile_media_kind_check CHECK(kind IN ('avatar','banner','decoration'));
ALTER TABLE browser_sync.profile_media_receipts DROP CONSTRAINT IF EXISTS profile_media_receipts_kind_check;
ALTER TABLE browser_sync.profile_media_receipts ADD CONSTRAINT profile_media_receipts_kind_check CHECK(kind IN ('avatar','banner','decoration'));
