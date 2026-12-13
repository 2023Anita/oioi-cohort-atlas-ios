#!/usr/bin/env python3
"""Prepare the MedGemma .litertlm file for our download mirrors (run on a Mac / server, NOT in CI; nothing is uploaded).

  python3 tools/split_model.py medgemma-2-e4b-it.litertlm out/ --part-size 1900000000 \
      --mirror "Mirror A=https://example.org/models/medgemma-2-e4b-it/" [--mirror ...]

Writes out/<file>.part01 … (each < 2 GB, unmodified bytes), out/NOTICE (HAI-DEF Terms §3.1 notice),
out/HAI-DEF-Terms.txt + out/HAI-DEF-Prohibited-Use-Policy.txt (copy of the agreement for recipients), and
out/model-distribution.json (parts with sizes + SHA-256, whole-file SHA-256, mirrors). Upload the parts, NOTICE and
the terms copies to every mirror directory, then copy model-distribution.json over
CohortAtlas/Resources/model-distribution.json (or host it at configUpdateURL)."""
import argparse, hashlib, json, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(os.path.dirname(HERE), "CohortAtlas", "Resources")
MAX_PART = 2_000_000_000


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model"); ap.add_argument("out")
    ap.add_argument("--part-size", type=int, default=1_900_000_000)
    ap.add_argument("--mirror", action="append", default=[], help='"Name=https://host/dir/"')
    a = ap.parse_args()
    if not 0 < a.part_size < MAX_PART:
        sys.exit("part size must be below 2 GB (2e9 bytes)")
    os.makedirs(a.out, exist_ok=True)
    base = os.path.basename(a.model)
    whole = hashlib.sha256()
    parts = []
    with open(a.model, "rb") as f:
        i = 0
        while True:
            i += 1
            name = f"{base}.part{i:02d}"
            h = hashlib.sha256(); n = 0
            with open(os.path.join(a.out, name), "wb") as o:
                while n < a.part_size:
                    chunk = f.read(min(16 << 20, a.part_size - n))
                    if not chunk:
                        break
                    o.write(chunk); h.update(chunk); whole.update(chunk); n += len(chunk)
            if n == 0:
                os.remove(os.path.join(a.out, name)); break
            parts.append({"name": name, "bytes": n, "sha256": h.hexdigest()})
            print(f"{name}: {n} bytes {h.hexdigest()}")
    config = json.load(open(os.path.join(RES, "model-distribution.json"), encoding="utf-8"))
    config.update({"fileName": base, "totalBytes": sum(p["bytes"] for p in parts), "sha256": whole.hexdigest(), "parts": parts,
                   "mirrors": [{"name": m.split("=", 1)[0], "baseURL": m.split("=", 1)[1]} for m in a.mirror]})
    for m in config["mirrors"]:
        if not m["baseURL"].startswith("https://"):
            sys.exit(f"mirror must be https: {m}")
    json.dump(config, open(os.path.join(a.out, "model-distribution.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    with open(os.path.join(a.out, "NOTICE"), "w", encoding="utf-8") as n:
        n.write(config["notice"] + "\n")
    for f in ("HAI-DEF-Terms.txt", "HAI-DEF-Prohibited-Use-Policy.txt"):
        shutil.copy(os.path.join(RES, "Legal", f), os.path.join(a.out, f))
    print(f"{len(parts)} parts, total {config['totalBytes']} bytes, sha256 {config['sha256']}")


if __name__ == "__main__":
    main()
