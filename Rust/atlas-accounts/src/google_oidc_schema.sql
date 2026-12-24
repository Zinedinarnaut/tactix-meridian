-- Operator-only migration. Never run by the public accounts listener.
CREATE TABLE IF NOT EXISTS auth.google_identities (
 issuer TEXT NOT NULL CHECK(issuer='https://accounts.google.com'),
 subject TEXT NOT NULL CHECK(length(subject) BETWEEN 1 AND 255),
 user_id TEXT NOT NULL REFERENCES auth.users(id), created_at BIGINT NOT NULL,
 PRIMARY KEY(issuer,subject)
);
CREATE INDEX IF NOT EXISTS google_identity_user ON auth.google_identities(user_id);
