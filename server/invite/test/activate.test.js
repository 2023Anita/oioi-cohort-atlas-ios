// Worker tests: real schema.sql + SQL on node:sqlite, real Ed25519. Synthetic codes and install ids only.
import { test } from "node:test";
import assert from "node:assert/strict";
import { FakeD1 } from "./fake-d1.js";
import { TEST_PRIVATE_PKCS8, TEST_PUBLIC_RAW } from "./test-key.js";
import { activate, normalizeCode, importSigningKey, codeHash, b64decode, ALPHABET } from "../src/core.js";
import worker from "../src/index.js";

const IID_A = "11111111-2222-4333-8444-555555555555";
const IID_B = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee";
const NOW = 1_800_000_000;

async function setup(rows = []) {
  const db = new FakeD1();
  for (const r of rows) {
    db.db.prepare("INSERT INTO codes (code, note, created_at, expires_at, max_uses, revoked) VALUES (?, ?, ?, ?, ?, ?)")
      .run(r.code, r.note ?? "", NOW - 100, r.expires_at ?? null, r.max_uses === undefined ? 1 : r.max_uses, r.revoked ?? 0);
  }
  const env = { DB: db, KEY_ID: "k1", RATE_SALT: "test-salt", RATE_LIMIT_PER_WINDOW: "10", RATE_WINDOW_SECONDS: "600" };
  const signingKey = await importSigningKey(TEST_PRIVATE_PKCS8);
  const call = async (body, o = {}) => {
    const res = await activate(body, env, { now: o.now ?? NOW, ip: o.ip ?? "203.0.113.7", signingKey });
    return { status: res.status, body: await res.json(), headers: res.headers };
  };
  return { db, env, call };
}

async function verify(token) {
  const [p, s] = token.split(".");
  const pub = await crypto.subtle.importKey("raw", Buffer.from(TEST_PUBLIC_RAW, "base64"), { name: "Ed25519" }, false, ["verify"]);
  const ok = await crypto.subtle.verify({ name: "Ed25519" }, pub, b64decode(s), b64decode(p));
  return { ok, payload: JSON.parse(new TextDecoder().decode(b64decode(p))) };
}

test("normalizeCode accepts spacing / case / missing prefix, rejects confusable characters", () => {
  assert.equal(normalizeCode("OIOI-XK7M-9PQR"), "OIOI-XK7M-9PQR");
  assert.equal(normalizeCode(" oioi xk7m 9pqr "), "OIOI-XK7M-9PQR");
  assert.equal(normalizeCode("xk7m9pqr"), "OIOI-XK7M-9PQR");
  assert.equal(normalizeCode("OIOI-XK0M-9PQR"), null); // 0
  assert.equal(normalizeCode("OIOI-XKOM-9PQR"), null); // O
  assert.equal(normalizeCode("OIOI-XK1M-9PQR"), null); // 1
  assert.equal(normalizeCode("OIOI-XKLM-9PQR"), null); // L
  assert.equal(normalizeCode("OIOI-XK7M-9PQ"), null);
  assert.equal(normalizeCode(42), null);
  for (const c of "0O1IL") assert.ok(!ALPHABET.includes(c));
});

test("first activation: 200, credential verifies, binds the install, counts one use", async () => {
  const { db, call } = await setup([{ code: "OIOI-XK7M-9PQR" }]);
  const r = await call({ code: "oioi xk7m 9pqr", install_id: IID_A });
  assert.equal(r.status, 200);
  assert.equal(r.body.ok, true);
  const v = await verify(r.body.credential);
  assert.ok(v.ok, "signature verifies with the public key");
  assert.deepEqual(Object.keys(v.payload).sort(), ["ch", "iat", "iid", "kid", "v"]);
  assert.equal(v.payload.iid, IID_A);
  assert.equal(v.payload.v, 1);
  assert.equal(v.payload.kid, "k1");
  assert.equal(v.payload.iat, NOW);
  assert.equal(v.payload.ch, await codeHash("OIOI-XK7M-9PQR"));
  assert.ok(!r.body.credential.includes("XK7M"), "the code itself is not in the credential");
  const row = db.db.prepare("SELECT used_count, install_id, activated_at FROM codes").get();
  assert.deepEqual({ ...row }, { used_count: 1, install_id: IID_A, activated_at: NOW });
});

test("same install again (reinstall) → same credential, no extra use, even after expiry", async () => {
  const { db, call } = await setup([{ code: "OIOI-XK7M-9PQR", expires_at: NOW + 60 }]);
  const a = await call({ code: "OIOI-XK7M-9PQR", install_id: IID_A });
  const b = await call({ code: "OIOI-XK7M-9PQR", install_id: IID_A }, { now: NOW + 3600 });
  assert.equal(b.status, 200);
  assert.equal(b.body.credential, a.body.credential);
  assert.equal(b.body.restored, true);
  assert.equal(db.db.prepare("SELECT used_count FROM codes").get().used_count, 1);
});

test("another install → 409 code_used", async () => {
  const { call } = await setup([{ code: "OIOI-XK7M-9PQR" }]);
  await call({ code: "OIOI-XK7M-9PQR", install_id: IID_A });
  const r = await call({ code: "OIOI-XK7M-9PQR", install_id: IID_B }, { ip: "198.51.100.9" });
  assert.equal(r.status, 409);
  assert.deepEqual(r.body, { ok: false, error: "code_used" });
});

test("unknown / malformed → 404, revoked → 410, expired → 410", async () => {
  const { call } = await setup([
    { code: "OIOI-AAAA-BBBB", revoked: 1 },
    { code: "OIOI-CCCC-DDDD", expires_at: NOW - 1 },
  ]);
  assert.equal((await call({ code: "OIOI-ZZZZ-ZZZZ", install_id: IID_A })).body.error, "code_invalid");
  assert.equal((await call({ code: "hello", install_id: IID_A })).body.error, "code_invalid");
  const rv = await call({ code: "OIOI-AAAA-BBBB", install_id: IID_A });
  assert.equal(rv.status, 410); assert.equal(rv.body.error, "code_revoked");
  const ex = await call({ code: "OIOI-CCCC-DDDD", install_id: IID_A });
  assert.equal(ex.status, 410); assert.equal(ex.body.error, "code_expired");
});

test("revoked after activation → the same install is refused too", async () => {
  const { db, call } = await setup([{ code: "OIOI-XK7M-9PQR" }]);
  await call({ code: "OIOI-XK7M-9PQR", install_id: IID_A });
  db.db.exec("UPDATE codes SET revoked = 1");
  assert.equal((await call({ code: "OIOI-XK7M-9PQR", install_id: IID_A })).body.error, "code_revoked");
});

test("App Review code: unlimited uses, no expiry, each install its own credential", async () => {
  const { db, call } = await setup([{ code: "OIOI-REVW-2K26", max_uses: null }]);
  const ids = Array.from({ length: 5 }, (_, i) => `review-install-000000000${i}`);
  const creds = new Set();
  for (const [i, id] of ids.entries()) {
    const r = await call({ code: "OIOI-REVW-2K26", install_id: id }, { ip: `192.0.2.${i}`, now: NOW + 86400 * 365 * 3 });
    assert.equal(r.status, 200);
    creds.add(r.body.credential);
  }
  assert.equal(creds.size, 5);
  assert.equal(db.db.prepare("SELECT used_count FROM codes").get().used_count, 5);
});

test("max_uses 3: three installs, the fourth gets 409", async () => {
  const { call } = await setup([{ code: "OIOI-TEAM-3333", max_uses: 3 }]);
  for (let i = 0; i < 3; i++) assert.equal((await call({ code: "OIOI-TEAM-3333", install_id: `team-install-00000000${i}` }, { ip: `192.0.2.${i}` })).status, 200);
  assert.equal((await call({ code: "OIOI-TEAM-3333", install_id: "team-install-000000009" }, { ip: "192.0.2.9" })).status, 409);
});

test("rate limit: 10 attempts per IP per window, then 429 with retry-after; a new window resets", async () => {
  const { db, call } = await setup([]);
  for (let i = 0; i < 10; i++) {
    const r = await call({ code: `OIOI-AAAA-AAA${ALPHABET[i]}`, install_id: `guess-install-000000${String(i).padStart(3, "0")}` });
    assert.equal(r.status, 404);
  }
  const blocked = await call({ code: "OIOI-AAAA-AAAZ", install_id: "guess-install-000000999" });
  assert.equal(blocked.status, 429);
  assert.equal(blocked.body.error, "rate_limited");
  assert.ok(Number(blocked.headers.get("retry-after")) > 0);
  const later = await call({ code: "OIOI-AAAA-AAAZ", install_id: "guess-install-000000999" }, { now: NOW + 601 });
  assert.equal(later.status, 404);
  // the IP is never stored in clear
  const keys = db.db.prepare("SELECT key FROM rate_limits").all().map((r) => r.key);
  assert.ok(keys.every((k) => !k.includes("203.0.113.7")));
});

test("rate limit per install id across IPs", async () => {
  const { call } = await setup([]);
  for (let i = 0; i < 10; i++) await call({ code: "OIOI-AAAA-AAAA", install_id: IID_A }, { ip: `192.0.2.${i}` });
  assert.equal((await call({ code: "OIOI-AAAA-AAAA", install_id: IID_A }, { ip: "192.0.2.99" })).status, 429);
});

test("bad install id → 400", async () => {
  const { call } = await setup([{ code: "OIOI-XK7M-9PQR" }]);
  assert.equal((await call({ code: "OIOI-XK7M-9PQR", install_id: "short" })).status, 400);
  assert.equal((await call({ code: "OIOI-XK7M-9PQR" })).status, 400);
  assert.equal((await call(null)).status, 400);
});

test("fetch handler: routes, methods, JSON errors, not configured", async () => {
  const db = new FakeD1();
  db.db.prepare("INSERT INTO codes (code, created_at) VALUES (?, ?)").run("OIOI-XK7M-9PQR", NOW);
  const env = { DB: db, INVITE_SIGNING_KEY: TEST_PRIVATE_PKCS8, RATE_SALT: "s", KEY_ID: "k1" };
  const req = (path, init) => new Request(`https://invite.example/${path}`, init);
  assert.equal((await worker.fetch(req("health"), env)).status, 200);
  assert.equal((await worker.fetch(req("nope"), env)).status, 404);
  assert.equal((await worker.fetch(req("activate"), env)).status, 405);
  assert.equal((await worker.fetch(req("activate", { method: "POST", body: "{" }), env)).status, 400);
  const ok = await worker.fetch(req("activate", { method: "POST", body: JSON.stringify({ code: "OIOI-XK7M-9PQR", install_id: IID_A }), headers: { "cf-connecting-ip": "203.0.113.1" } }), env);
  assert.equal(ok.status, 200);
  assert.ok((await verify((await ok.json()).credential)).ok);
  assert.equal((await worker.fetch(req("activate", { method: "POST", body: "{}" }), { DB: db })).status, 503);
});

test("fixture token for the Swift verifier tests (stable: Ed25519 is deterministic)", async () => {
  const key = await importSigningKey(TEST_PRIVATE_PKCS8);
  const { makeCredential } = await import("../src/core.js");
  const t = await makeCredential(key, "k1", IID_A, await codeHash("OIOI-XK7M-9PQR"), NOW);
  // Must equal InviteCredentialTests.fixtureToken in Packages/CohortCore/Tests/CohortCoreTests/B30InviteTests.swift.
  console.log("FIXTURE_TOKEN", t);
  assert.ok((await verify(t)).ok);
});

// b31: department seat codes end with the contract — the credential carries exp = expires_at; renewal re-signs it.
test("b31: exp = expires_at in the credential; none for a never-expiring code; renewal re-signs the new end", async () => {
  const { db, call } = await setup([
    { code: "OIOI-SEAT-AAAA", expires_at: NOW + 86400 * 365 },
    { code: "OIOI-REVW-AAAA", max_uses: null },
  ]);
  const a = await call({ code: "OIOI-SEAT-AAAA", install_id: IID_A });
  assert.equal(a.status, 200);
  const va = await verify(a.body.credential);
  assert.ok(va.ok);
  assert.equal(va.payload.exp, NOW + 86400 * 365);
  const r = await call({ code: "OIOI-REVW-AAAA", install_id: IID_B }, { ip: "198.51.100.9" });
  const vr = await verify(r.body.credential);
  assert.ok(vr.ok);
  assert.equal(vr.payload.exp, undefined, "App Review code: no end");
  // Contract renewed: the admin moves expires_at; the same install enters the same code again → new end, no extra use.
  db.db.prepare("UPDATE codes SET expires_at = ? WHERE code = 'OIOI-SEAT-AAAA'").run(NOW + 86400 * 730);
  const b = await call({ code: "OIOI-SEAT-AAAA", install_id: IID_A }, { now: NOW + 86400 * 400 });
  assert.equal(b.status, 200);
  const vb = await verify(b.body.credential);
  assert.equal(vb.payload.exp, NOW + 86400 * 730);
  assert.notEqual(b.body.credential, a.body.credential);
  assert.equal(db.db.prepare("SELECT used_count FROM codes WHERE code = 'OIOI-SEAT-AAAA'").get().used_count, 1);
});
