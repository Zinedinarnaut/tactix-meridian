CREATE SCHEMA IF NOT EXISTS auth;
CREATE TABLE IF NOT EXISTS auth.users (
 id TEXT PRIMARY KEY, username TEXT UNIQUE NOT NULL, display_name TEXT NOT NULL,
 password_hash TEXT NOT NULL, role TEXT NOT NULL CHECK(role IN ('admin','member')),
 scopes TEXT[] NOT NULL, disabled BOOLEAN NOT NULL DEFAULT FALSE,
 created_at BIGINT NOT NULL
);
CREATE TABLE IF NOT EXISTS auth.sessions (
 id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES auth.users(id),
 device_name TEXT NOT NULL, access_hash TEXT UNIQUE NOT NULL,
 access_expires_at BIGINT NOT NULL, refresh_expires_at BIGINT NOT NULL,
 created_at BIGINT NOT NULL, revoked_at BIGINT
);
CREATE INDEX IF NOT EXISTS sessions_user ON auth.sessions(user_id);
CREATE TABLE IF NOT EXISTS auth.refresh_tokens (
 token_hash TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES auth.sessions(id) ON DELETE CASCADE,
 created_at BIGINT NOT NULL, expires_at BIGINT NOT NULL, used_at BIGINT
);
CREATE INDEX IF NOT EXISTS refresh_session ON auth.refresh_tokens(session_id);
