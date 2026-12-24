-- Atlas accounts operator migration. The public listener has no DDL privileges.
CREATE TABLE IF NOT EXISTS auth.passkeys (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL REFERENCES auth.users(id),
    rp_id TEXT NOT NULL CHECK (length(rp_id) BETWEEN 1 AND 253),
    credential_id BYTEA NOT NULL CHECK (octet_length(credential_id) BETWEEN 1 AND 1023),
    public_credential TEXT NOT NULL CHECK (octet_length(public_credential) BETWEEN 1 AND 16384),
    name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 64),
    created_at BIGINT NOT NULL,
    revoked_at BIGINT,
    UNIQUE (rp_id, credential_id)
);

CREATE INDEX IF NOT EXISTS atlas_passkeys_active_user
ON auth.passkeys (user_id, rp_id, created_at)
WHERE revoked_at IS NULL;
