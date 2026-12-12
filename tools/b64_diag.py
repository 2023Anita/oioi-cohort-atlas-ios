#!/usr/bin/env python3
"""CI helper: rebuild the distribution .p12 from the two base64 secret parts and verify it.

usage: b64_diag.py OUT_PATH EXPECTED_SHA256
Reads IOS_DIST_P12_A / IOS_DIST_P12_B from the environment. Prints only lengths, checksums and
positions (never the base64 content). If the decoded file does not match EXPECTED_SHA256, it tries
to undo a single stray run of up to 4 extra characters in either part (a copy/paste slip), and uses
the repaired value only when its checksum matches exactly.
"""
import base64
import binascii
import hashlib
import os
import re
import sys

out, expected = sys.argv[1], sys.argv[2].lower()


def clean(v):
    return re.sub(r"[^A-Za-z0-9+/=]", "", v)


def digest(b64):
    try:
        raw = base64.b64decode(b64, validate=True)
    except (binascii.Error, ValueError):
        return None, None
    return hashlib.sha256(raw).hexdigest(), raw


RAW_A, RAW_B = os.getenv("IOS_DIST_P12_A", ""), os.getenv("IOS_DIST_P12_B", "")


def stats(name, v):
    # Shape only (never content): helps tell how a browser/vault fill altered the value.
    print(f"{name}: raw={len(v)} backslashes={v.count(chr(92))} newlines={v.count(chr(10))} cr={v.count(chr(13))} "
          f"spaces={v.count(' ')} other_non_b64={len(re.sub(r'[A-Za-z0-9+/=]', '', v))}")


def unescape(v):
    # A value saved with literal escape sequences ("\n" as two characters) keeps the "n" after clean().
    return re.sub(r"\\[nrt]", "", v)


stats("A", RAW_A)
stats("B", RAW_B)
a, b = clean(RAW_A), clean(RAW_B)
print(f"part lengths: A={len(a)} B={len(b)}")
h, raw = digest(a + b)
print(f"decoded sha256: {h}")
if h != expected:
    ua, ub = clean(unescape(RAW_A)), clean(unescape(RAW_B))
    hh, rr = digest(ua + ub)
    print(f"after removing literal escape sequences: A={len(ua)} B={len(ub)} sha256={hh}")
    if hh == expected:
        print("::warning::IOS_DIST_P12_A/B contained literal escape sequences (e.g. \\n); removed them")
        a, b, h, raw = ua, ub, hh, rr
if h != expected:
    # A browser fill can append a re-typed tail to a long value. Try cutting trailing characters from
    # either part (up to 240 each) and accept only an exact checksum match.
    hit = None
    for la in range(len(a), max(0, len(a) - 240) - 1, -1):
        for lb in range(len(b), max(0, len(b) - 240) - 1, -1):
            if (la + lb) % 4:
                continue
            hh, rr = digest(a[:la] + b[:lb])
            if hh == expected:
                hit = (la, lb, hh, rr)
                break
        if hit:
            break
    if hit:
        la, lb, h, raw = hit
        print(f"::warning::IOS_DIST_P12_A/B had extra trailing characters; used the first {la} / {lb} characters "
              f"(cut {len(a) - la} / {len(b) - lb}); re-save the secrets when convenient")
        a, b = a[:la], b[:lb]
if h != expected:
    found = None
    for which in ("A", "B"):
        part = a if which == "A" else b
        for n in range(1, 5):
            for i in range(len(part) - n + 1):
                fixed = part[:i] + part[i + n:]
                cand = fixed + b if which == "A" else a + fixed
                if len(cand) % 4:
                    continue
                hh, rr = digest(cand)
                if hh == expected:
                    found = (which, i, n, rr)
                    break
            if found:
                break
        if found:
            break
    if not found:
        sys.exit("::error::p12 secret does not match the expected checksum and could not be repaired; re-save IOS_DIST_P12_A/B")
    which, i, n, raw = found
    print(f"::warning::repaired IOS_DIST_P12_{which}: removed {n} stray character(s) at position {i}; please re-save that secret")
with open(out, "wb") as f:
    f.write(raw)
print(f"wrote {out} ({len(raw)} bytes), sha256 OK")
