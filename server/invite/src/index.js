// OiOi Cohort Atlas · invite-code Worker (Cloudflare Workers + D1). See README.md and core.js.
import { activate, fail, importSigningKey } from "./core.js";

let cachedKey = null; // CryptoKey, imported once per isolate

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/health" && request.method === "GET") {
      return new Response(JSON.stringify({ ok: true }), { headers: { "content-type": "application/json" } });
    }
    if (url.pathname !== "/activate") return fail(404, "not_found");
    if (request.method !== "POST") return fail(405, "method_not_allowed", { allow: "POST" });
    if (!env.INVITE_SIGNING_KEY || !env.DB) return fail(503, "not_configured");

    const text = await request.text();
    if (text.length > 1024) return fail(413, "bad_request");
    let body;
    try { body = JSON.parse(text); } catch { return fail(400, "bad_request"); }

    try {
      cachedKey = cachedKey || (await importSigningKey(env.INVITE_SIGNING_KEY));
      return await activate(body, env, {
        now: Math.floor(Date.now() / 1000),
        ip: request.headers.get("cf-connecting-ip") || "",
        signingKey: cachedKey,
      });
    } catch (e) {
      // No request details in the log: only that something failed.
      console.error("activate failed", e && e.name);
      return fail(500, "server_error");
    }
  },
};
