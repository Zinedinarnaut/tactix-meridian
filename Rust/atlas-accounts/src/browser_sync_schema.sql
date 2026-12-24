CREATE SCHEMA IF NOT EXISTS browser_sync;
CREATE TABLE IF NOT EXISTS browser_sync.metadata (
 singleton BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK(singleton),
 version INTEGER NOT NULL CHECK(version=1), key_fingerprint TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS browser_sync.accounts (
 user_id TEXT PRIMARY KEY REFERENCES auth.users(id),
 revision BIGINT NOT NULL DEFAULT 0 CHECK(revision>=0),
 payload_bytes BIGINT NOT NULL DEFAULT 0 CHECK(payload_bytes>=0),
 record_count INTEGER NOT NULL DEFAULT 0 CHECK(record_count>=0)
);
CREATE TABLE IF NOT EXISTS browser_sync.devices (
 user_id TEXT NOT NULL REFERENCES browser_sync.accounts(user_id), device_id TEXT NOT NULL,
 name_box TEXT NOT NULL, platform TEXT NOT NULL CHECK(platform IN ('macOS','iOS','Windows')),
 last_seen_at BIGINT NOT NULL, PRIMARY KEY(user_id,device_id)
);
CREATE TABLE IF NOT EXISTS browser_sync.records (
 user_id TEXT NOT NULL REFERENCES browser_sync.accounts(user_id),
 kind TEXT NOT NULL CHECK(kind IN ('bookmark','history','tab')), record_id TEXT NOT NULL,
 device_id TEXT NOT NULL, revision BIGINT NOT NULL CHECK(revision>0),
 deleted BOOLEAN NOT NULL, payload_box TEXT NOT NULL, payload_bytes INTEGER NOT NULL CHECK(payload_bytes>=0),
 updated_at BIGINT NOT NULL, PRIMARY KEY(user_id,kind,record_id),
 FOREIGN KEY(user_id,device_id) REFERENCES browser_sync.devices(user_id,device_id)
);
CREATE INDEX IF NOT EXISTS browser_sync_feed ON browser_sync.records(user_id,revision);

-- Additive platform migration: existing encrypted rows and device IDs stay intact.
ALTER TABLE browser_sync.devices DROP CONSTRAINT IF EXISTS devices_platform_check;
ALTER TABLE browser_sync.devices ADD CONSTRAINT devices_platform_check CHECK(platform IN ('macOS','iOS','Windows'));
