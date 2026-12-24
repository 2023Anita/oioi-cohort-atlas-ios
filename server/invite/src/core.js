// OiOi Cohort Atlas · invite-code activation (pure logic; runs in Cloudflare Workers and in Node ≥ 22 for tests).
//
// POST /activate {code, install_id}
//   → 200 {ok:true, credential}  credential = base64url(payload) + "." + base64url(Ed25519 signature of payload)
//                                payload    = {"v":1,"kid":KEY_ID,"iid":install_id,"ch":sha256("oioi-invite/v1:"+code),"iat":unix[,"exp":unix]}
//   b31: exp = the code's expires_at (department contract end), so the app ends the licence offline on that date;
//        no exp = never (App Review code). Re-activating from the same install signs the CURRENT expires_at
//        (a renewed contract = the admin moves expires_at, the member enters the same code again).
//   → 400 bad_request · 404 code_invalid · 409 code_used · 410 code_expired / code_revoked · 429 rate_limited
// The same install activating the same code again gets the same credential back (reinstall recovery).
// Nothing personal or medical is sent or stored: the code, a random install id the app made up, counters, times.

export const ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"; // no 0/O, 1/I/L
const ENC = new TextEncoder();

/** "oioi xk7m-9pqr" / "XK7M9PQR" / "OIOI-XK7M-9PQR" → "OIOI-XK7M-9PQR"; null when it cannot be a code. */
export function normalizeCode(input) {
  if (typeof input !== "string") return null;
  let s = input.toUpperCase().replace(/[\s\-_–—·.]/g, "");
  if (s.startsWith("OIOI")) s = s.slice(4);
  if (s.length !== 8) return null;
  for (const c of s) if (!ALPHABET.includes(c)) return null;
  return `OIOI-${s.slice(0, 4)}-${s.slice(4)}`;
}

/** The app makes a random UUID per install (Keychain). Anything else is rejected. */
export function validInstallId(id) {
  return typeof id === "string" && /^[A-Za-z0-9-]{16,64}$/.test(id);
}

export function b64url(bytes) {
  let s = "";
  for (const b of new Uint8Array(bytes)) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function b64decode(s) {
  const bin = atob(s.replace(/-/g, "+").replace(/_/g, "/"));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

export async function sha256Hex(text) {
  const d = await crypto.subtle.digest("SHA-256", ENC.encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export const codeHash = (code) => sha256Hex(`oioi-invite/v1:${code}`);

/** INVITE_SIGNING_KEY: Ed25519 private key, PKCS#8 DER, base64. */
export async function importSigningKey(pkcs8Base64) {
  const der = b64decode(pkcs8Base64.trim());
  try {
    return await crypto.subtle.importKey("pkcs8", der, { name: "Ed25519" }, false, ["sign"]);
  } catch {
    // Older Workers runtimes only know the non-standard name.
    return await crypto.subtle.importKey("pkcs8", der, { name: "NODE-ED25519", namedCurve: "NODE-ED25519" }, false, ["sign"]);
  }
}

async function sign(key, bytes) {
  const alg = key.algorithm && key.algorithm.name === "NODE-ED25519" ? { name: "NODE-ED25519" } : { name: "Ed25519" };
  return crypto.subtle.sign(alg, key, bytes);
}

/** Deterministic: Ed25519 signs the same payload to the same signature, so a re-activation returns the same token. */
export async function makeCredential(key, kid, installId, chash, issuedAt, expiresAt = null) {
  const body = { v: 1, kid, iid: installId, ch: chash, iat: issuedAt };
  if (expiresAt != null) body.exp = expiresAt;
  const payload = ENC.encode(JSON.stringify(body));
  const sig = await sign(key, payload);
  return `${b64url(payload)}.${b64url(sig)}`;
}

const json = (status, body, extra = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...extra },
  });

export const fail = (status, error, extra) => json(status, { ok: false, error }, extra);

/** Fixed window per key; true = allowed. Counts every attempt (successful ones too). */
export async function hit(db, key, now, limit, windowSec) {
  const row = await db.prepare("SELECT window_start, count FROM rate_limits WHERE key = ?1").bind(key).first();
  if (!row || now - row.window_start >= windowSec) {
    await db.prepare("INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, 1) ON CONFLICT(key) DO UPDATE SET window_start = ?2, count = 1")
      .bind(key, now).run();
    return { ok: true };
  }
  if (row.count >= limit) return { ok: false, retryAfter: windowSec - (now - row.window_start) };
  await db.prepare("UPDATE rate_limits SET count = count + 1 WHERE key = ?1").bind(key).run();
  return { ok: true };
}

/**
 * env: { DB (D1), INVITE_SIGNING_KEY, RATE_SALT, KEY_ID, RATE_LIMIT_PER_WINDOW, RATE_WINDOW_SECONDS }
 * opts: { now (unix s), ip, signingKey (CryptoKey, cached by the caller) }
 */
export async function activate(body, env, opts) {
  const now = opts.now;
  const code = normalizeCode(body && body.code);
  const iid = body && body.install_id;
  if (!validInstallId(iid)) return fail(400, "bad_request");

  // Rate limits first (also for malformed codes: guessing is what they stop). The IP is only kept as a salted hash.
  const limit = Number(env.RATE_LIMIT_PER_WINDOW || 10);
  const win = Number(env.RATE_WINDOW_SECONDS || 600);
  const keys = [`iid:${iid}`];
  if (opts.ip) keys.push(`ip:${(await sha256Hex(`${env.RATE_SALT || ""}|${opts.ip}`)).slice(0, 32)}`);
  for (const k of keys) {
    const r = await hit(env.DB, k, now, limit, win);
    if (!r.ok) return fail(429, "rate_limited", { "retry-after": String(r.retryAfter) });
  }
  // Old counters go away (a day is far longer than any window).
  await env.DB.prepare("DELETE FROM rate_limits WHERE window_start < ?1").bind(now - 86400).run();

  if (!code) return fail(404, "code_invalid");
  const row = await env.DB.prepare("SELECT code, expires_at, max_uses, used_count, revoked FROM codes WHERE code = ?1").bind(code).first();
  if (!row) return fail(404, "code_invalid");
  if (row.revoked) return fail(410, "code_revoked");

  const chash = await codeHash(code);
  const kid = env.KEY_ID || "k1";
  const prior = await env.DB.prepare("SELECT issued_at FROM activations WHERE code = ?1 AND install_id = ?2").bind(code, iid).first();
  if (prior) {
    // Same install again (reinstall, Keychain lost): the same credential, even after the code's expiry date.
    return json(200, { ok: true, credential: await makeCredential(opts.signingKey, kid, iid, chash, prior.issued_at, row.expires_at), restored: true });
  }
  if (row.expires_at != null && row.expires_at <= now) return fail(410, "code_expired");

  // Atomic: the use is counted only while uses are left; the activation row is written in the same transaction
  // only when the counter moved (changes() of the UPDATE).
  const res = await env.DB.batch([
    env.DB.prepare(
      "UPDATE codes SET used_count = used_count + 1, install_id = COALESCE(install_id, ?1), activated_at = COALESCE(activated_at, ?2) " +
      "WHERE code = ?3 AND revoked = 0 AND (max_uses IS NULL OR used_count < max_uses) AND (expires_at IS NULL OR expires_at > ?2)"
    ).bind(iid, now, code),
    env.DB.prepare("INSERT OR IGNORE INTO activations (code, install_id, issued_at) SELECT ?1, ?2, ?3 WHERE changes() > 0").bind(code, iid, now),
  ]);
  const changed = res[0] && res[0].meta ? res[0].meta.changes : 0;
  if (!changed) return fail(409, "code_used");
  return json(200, { ok: true, credential: await makeCredential(opts.signingKey, kid, iid, chash, now, row.expires_at) });
}
