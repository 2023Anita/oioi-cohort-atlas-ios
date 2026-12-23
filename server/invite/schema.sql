-- OiOi Cohort Atlas · invite codes (Cloudflare D1). No personal or medical data is stored here:
-- a code, an optional admin note, a random install id the app made up, timestamps and counters.

CREATE TABLE IF NOT EXISTS codes (
  code          TEXT PRIMARY KEY,               -- OIOI-XXXX-XXXX (normalised, upper case)
  note          TEXT NOT NULL DEFAULT '',        -- admin note, e.g. "常熟二院 呼吸科" (never shown to the app)
  created_at    INTEGER NOT NULL,                -- unix seconds
  expires_at    INTEGER,                         -- unix seconds; NULL = never expires
  max_uses      INTEGER DEFAULT 1,               -- NULL = unlimited (App Review code)
  used_count    INTEGER NOT NULL DEFAULT 0,
  install_id    TEXT,                            -- first install that activated it
  activated_at  INTEGER,                         -- first activation
  revoked       INTEGER NOT NULL DEFAULT 0
);

-- One row per (code, install): activating again from the same install returns the same credential
-- (reinstall / Keychain lost), and a multi-use code knows who already used it.
CREATE TABLE IF NOT EXISTS activations (
  code        TEXT NOT NULL,
  install_id  TEXT NOT NULL,
  issued_at   INTEGER NOT NULL,
  PRIMARY KEY (code, install_id)
);

-- Fixed-window attempt counters. key = 'ip:' + salted SHA-256 of the IP (never the IP itself) or 'iid:' + install id.
CREATE TABLE IF NOT EXISTS rate_limits (
  key           TEXT PRIMARY KEY,
  window_start  INTEGER NOT NULL,
  count         INTEGER NOT NULL
);
