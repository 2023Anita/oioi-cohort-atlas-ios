#!/usr/bin/env python3
"""b30: tests for tools/invite_codes.py (stdlib unittest; the SQL runs against server/invite/schema.sql in sqlite3)."""
import contextlib
import io
import os
import pathlib
import re
import shutil
import sqlite3
import stat
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import invite_codes as ic  # noqa: E402


def run(*args):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = ic.main(list(args))
    return rc, out.getvalue(), err.getvalue()


def db():
    c = sqlite3.connect(":memory:")
    c.executescript((ROOT / "server/invite/schema.sql").read_text())
    return c


class InviteCodesTests(unittest.TestCase):
    def test_alphabet_matches_worker(self):
        js = (ROOT / "server/invite/src/core.js").read_text()
        self.assertIn(f'ALPHABET = "{ic.ALPHABET}"', js)
        for ch in "0O1IL":
            self.assertNotIn(ch, ic.ALPHABET)

    def test_codes_format_and_unique(self):
        codes = {ic.new_code() for _ in range(2000)}
        self.assertGreater(len(codes), 1990)
        for c in codes:
            self.assertRegex(c, r"^OIOI-[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{4}-[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{4}$")
            self.assertEqual(ic.normalize(c.lower().replace("-", " ")), c)

    def test_gen_sql_runs_on_schema(self):
        rc, sql, err = run("gen", "25", "--note", "常熟二院 呼吸科 O'Brien", "--expires", "2027-03-31")
        self.assertEqual(rc, 0)
        c = db()
        c.executescript(sql)
        rows = c.execute("SELECT code, note, expires_at, max_uses, used_count, revoked FROM codes").fetchall()
        self.assertEqual(len(rows), 25)
        self.assertEqual(len({r[0] for r in rows}), 25)
        self.assertTrue(all(r[1] == "常熟二院 呼吸科 O'Brien" and r[3] == 1 and r[4] == 0 and r[5] == 0 for r in rows))
        self.assertEqual(rows[0][2], 1806508799)  # 2027-03-31 23:59:59 +08:00
        self.assertEqual(len(re.findall(r"^-- OIOI-", err, re.M)), 25)

    def test_reviewer_unlimited_no_expiry(self):
        rc, sql, _ = run("reviewer")
        c = db()
        c.executescript(sql)
        self.assertEqual(c.execute("SELECT max_uses, expires_at, note FROM codes").fetchone(), (None, None, "App Review"))

    def test_revoke_and_reset_sql(self):
        c = db()
        c.execute("INSERT INTO codes (code, created_at, used_count, install_id, activated_at) VALUES ('OIOI-XK7M-9PQR', 1, 1, 'iid-aaaaaaaaaaaaaaaa', 5)")
        c.execute("INSERT INTO activations VALUES ('OIOI-XK7M-9PQR', 'iid-aaaaaaaaaaaaaaaa', 5)")
        _, sql, _ = run("revoke", "oioi xk7m 9pqr")
        c.executescript(sql)
        self.assertEqual(c.execute("SELECT revoked FROM codes").fetchone()[0], 1)
        _, sql, _ = run("reset", "OIOI-XK7M-9PQR")
        c.executescript(sql)
        self.assertEqual(c.execute("SELECT used_count, install_id, activated_at, revoked FROM codes").fetchone(), (0, None, None, 0))
        self.assertEqual(c.execute("SELECT count(*) FROM activations").fetchone()[0], 0)
        with self.assertRaises(SystemExit):
            run("revoke", "OIOI-0000-1111")

    @unittest.skipUnless(shutil.which("openssl"), "openssl CLI not installed")
    def test_keygen_never_prints_the_private_key(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "signing.key")
            rc, out, err = run("keygen", "--out", path)
            self.assertEqual(rc, 0)
            priv = pathlib.Path(path).read_text().strip()
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
            self.assertTrue(priv.startswith("MC4CAQAwBQYDK2VwBCIEI"))  # PKCS#8 Ed25519
            self.assertNotIn(priv, out + err)
            self.assertNotIn(priv[20:], out + err)
            pub = re.search(r"INVITE_PUBLIC_KEY = (\S+)", out).group(1)
            self.assertEqual(len(__import__("base64").b64decode(pub)), 32)
            with self.assertRaises(SystemExit):  # never overwrites a key
                run("keygen", "--out", path)


if __name__ == "__main__":
    unittest.main(verbosity=2)
