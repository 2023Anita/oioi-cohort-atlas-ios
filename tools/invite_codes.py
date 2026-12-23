#!/usr/bin/env python3
"""OiOi Cohort Atlas · invite-code admin (b30). Standard library only (keygen also needs the `openssl` CLI).

Codes look like OIOI-XK7M-9PQR (alphabet without 0/O, 1/I/L). They live in the Cloudflare D1 database of
server/invite. Every command prints SQL by default (paste into `wrangler d1 execute oioi-cohort-invite --remote
--file codes.sql`), or runs it directly with --apply through the D1 HTTP API, using these environment variables:
    CLOUDFLARE_API_TOKEN   (D1 edit permission)   CF_ACCOUNT_ID   CF_D1_DATABASE_ID

    python3 tools/invite_codes.py gen 20 --note "常熟二院 呼吸科" --expires 2027-03-31 > codes.sql
    python3 tools/invite_codes.py reviewer --note "App Review"      # unlimited uses, never expires
    python3 tools/invite_codes.py list --apply
    python3 tools/invite_codes.py revoke OIOI-XK7M-9PQR --apply
    python3 tools/invite_codes.py reset  OIOI-XK7M-9PQR --apply      # 换机: the code can be activated again
    python3 tools/invite_codes.py keygen --out ~/oioi-invite-signing.key
        → writes the PRIVATE key to that file only (mode 600; then `wrangler secret put INVITE_SIGNING_KEY <
          ~/oioi-invite-signing.key` and delete the file), prints only the PUBLIC key for the app's
          INVITE_PUBLIC_KEY build setting. The private key is never printed.
"""
from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import secrets
import subprocess
import sys
import tempfile
import time
import urllib.request

ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"  # same as server/invite/src/core.js
PKCS8_ED25519_PREFIX = bytes.fromhex("302e020100300506032b657004220420")


def new_code() -> str:
    s = "".join(secrets.choice(ALPHABET) for _ in range(8))
    return f"OIOI-{s[:4]}-{s[4:]}"


def normalize(code: str) -> str | None:
    s = "".join(ch for ch in code.upper() if ch not in " -_\t")
    if s.startswith("OIOI"):
        s = s[4:]
    if len(s) != 8 or any(ch not in ALPHABET for ch in s):
        return None
    return f"OIOI-{s[:4]}-{s[4:]}"


def q(v) -> str:
    """SQL literal (codes and notes only; notes are admin text)."""
    if v is None:
        return "NULL"
    if isinstance(v, int):
        return str(v)
    return "'" + str(v).replace("'", "''") + "'"


def expiry(date: str | None) -> int | None:
    if not date:
        return None
    d = dt.datetime.strptime(date, "%Y-%m-%d").replace(hour=23, minute=59, second=59,
                                                       tzinfo=dt.timezone(dt.timedelta(hours=8)))  # end of day, Beijing time
    return int(d.timestamp())


def gen_sql(codes: list[str], note: str, expires_at: int | None, max_uses: int | None, now: int) -> str:
    rows = ",\n".join(f"  ({q(c)}, {q(note)}, {now}, {q(expires_at)}, {q(max_uses)})" for c in codes)
    return f"INSERT INTO codes (code, note, created_at, expires_at, max_uses) VALUES\n{rows};\n"


def d1(sql: str) -> list[dict]:
    tok, acct, dbid = (os.environ.get(k) for k in ("CLOUDFLARE_API_TOKEN", "CF_ACCOUNT_ID", "CF_D1_DATABASE_ID"))
    if not (tok and acct and dbid):
        sys.exit("--apply needs CLOUDFLARE_API_TOKEN, CF_ACCOUNT_ID and CF_D1_DATABASE_ID in the environment")
    req = urllib.request.Request(
        f"https://api.cloudflare.com/client/v4/accounts/{acct}/d1/database/{dbid}/query",
        data=json.dumps({"sql": sql}).encode(), method="POST",
        headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        body = json.load(r)
    if not body.get("success"):
        sys.exit(f"D1 error: {body.get('errors')}")
    out = []
    for res in body.get("result", []):
        out.extend(res.get("results", []))
    return out


def emit(sql: str, apply: bool) -> list[dict]:
    if apply:
        return d1(sql)
    sys.stdout.write(sql)
    return []


def keygen(out_path: str) -> str:
    """Private key → out_path (PKCS#8 DER base64, mode 600). Returns the raw 32-byte public key, base64."""
    out_path = os.path.expanduser(out_path)
    if os.path.exists(out_path):
        sys.exit(f"{out_path} exists; refusing to overwrite a key")
    with tempfile.TemporaryDirectory() as tmp:
        pem = os.path.join(tmp, "k.pem")
        subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519", "-out", pem], check=True, capture_output=True)
        der = subprocess.run(["openssl", "pkey", "-in", pem, "-outform", "DER"], check=True, capture_output=True).stdout
        pub = subprocess.run(["openssl", "pkey", "-in", pem, "-pubout", "-outform", "DER"], check=True, capture_output=True).stdout
    if not der.startswith(PKCS8_ED25519_PREFIX) or len(der) != 48 or len(pub) != 44:
        sys.exit("unexpected key encoding from openssl")
    fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(base64.b64encode(der).decode() + "\n")
    return base64.b64encode(pub[-32:]).decode()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("gen", help="make N one-time codes")
    g.add_argument("count", type=int)
    g.add_argument("--note", default="")
    g.add_argument("--expires", help="YYYY-MM-DD (end of that day, Beijing time); default never")
    g.add_argument("--max-uses", type=int, default=1, help="default 1 (one install)")
    r = sub.add_parser("reviewer", help="one App Review code: unlimited uses, never expires")
    r.add_argument("--note", default="App Review")
    sub.add_parser("list", help="all codes with their state")
    for name in ("revoke", "reset"):
        p = sub.add_parser(name)
        p.add_argument("code")
    k = sub.add_parser("keygen", help="new Ed25519 signing key (private → file only)")
    k.add_argument("--out", required=True)
    for p in sub.choices.values():
        p.add_argument("--apply", action="store_true", help="run against D1 now instead of printing SQL")
    a = ap.parse_args(argv)
    now = int(time.time())

    if a.cmd in ("gen", "reviewer"):
        n = a.count if a.cmd == "gen" else 1
        if not 1 <= n <= 1000:
            sys.exit("count must be 1…1000")
        made: set[str] = set()
        while len(made) < n:
            made.add(new_code())
        codes = sorted(made)
        max_uses = a.max_uses if a.cmd == "gen" else None
        exp = expiry(a.expires) if a.cmd == "gen" else None
        sql = gen_sql(codes, a.note, exp, max_uses, now)
        if a.apply:
            d1(sql)
        else:
            sys.stdout.write(sql)
        print("\n".join(f"-- {c}" for c in codes), file=sys.stderr if not a.apply else sys.stdout)
        return 0
    if a.cmd == "list":
        sql = ("SELECT code, note, datetime(created_at,'unixepoch') AS created, datetime(expires_at,'unixepoch') AS expires, "
               "max_uses, used_count, datetime(activated_at,'unixepoch') AS activated, revoked FROM codes ORDER BY created_at, code;\n")
        rows = emit(sql, a.apply)
        for row in rows:
            print(json.dumps(row, ensure_ascii=False))
        return 0
    if a.cmd in ("revoke", "reset"):
        c = normalize(a.code)
        if not c:
            sys.exit(f"not a code: {a.code}")
        if a.cmd == "revoke":
            sql = f"UPDATE codes SET revoked = 1 WHERE code = {q(c)};\n"
        else:
            sql = (f"UPDATE codes SET used_count = 0, install_id = NULL, activated_at = NULL, revoked = 0 WHERE code = {q(c)};\n"
                   f"DELETE FROM activations WHERE code = {q(c)};\n")
        emit(sql, a.apply)
        return 0
    if a.cmd == "keygen":
        pub = keygen(a.out)
        print(f"private key written to {os.path.expanduser(a.out)} (mode 600) — not printed")
        print(f"INVITE_PUBLIC_KEY = {pub}")
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
