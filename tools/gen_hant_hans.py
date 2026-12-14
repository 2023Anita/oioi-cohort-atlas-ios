#!/usr/bin/env python3
"""Regenerate Packages/CohortCore/Sources/CohortCore/Linkage/HantHansTable.swift (traditional → simplified, single BMP
characters, first candidate) from OpenCC's TSCharacters.txt (Apache-2.0).
  pip install opencc-python-reimplemented && python3 tools/gen_hant_hans.py
The table is committed; changing it changes name fingerprints, so existing identity tables would stop matching names."""
import os, opencc
src = os.path.join(os.path.dirname(opencc.__file__), "dictionary", "TSCharacters.txt")
pairs = []
for line in open(src, encoding="utf-8"):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    k, v = line.split("\t")
    s = v.split(" ")[0]
    if len(k) == 1 and len(s) == 1 and k != s and ord(k) < 0x10000 and ord(s) < 0x10000:
        pairs.append((k, s))
chunk = lambda s: "\n".join(s[i:i + 60] for i in range(0, len(s), 60))
out = ("// OiOi Cohort Atlas · b12 traditional → simplified characters for identity fingerprints (names only).\n"
       "// Generated from OpenCC TSCharacters.txt (Apache-2.0, first candidate, single BMP characters) by\n"
       "// tools/gen_hant_hans.py. Fixed table, not ICU: a fingerprint must come out identical on every device and OS version.\n\n"
       "enum HantHansTable {\n    static let traditional: String = \"\"\"\n" + chunk("".join(p[0] for p in pairs)) +
       "\n\"\"\"\n    static let simplified: String = \"\"\"\n" + chunk("".join(p[1] for p in pairs)) + "\n\"\"\"\n}\n")
dst = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Packages", "CohortCore", "Sources", "CohortCore", "Linkage", "HantHansTable.swift")
open(dst, "w", encoding="utf-8").write(out)
print(f"wrote {len(pairs)} pairs")
