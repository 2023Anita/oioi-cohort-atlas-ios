# Compare a CI regeneration with the frozen manifests.  python3 verify.py FROZEN_DIR(eval/heldout) OUT
import json, sys, os, hashlib
frozen, out = sys.argv[1], sys.argv[2]
want = {}
for line in open(os.path.join(frozen, 'MANIFEST.sha256')):
    h, p = line.split(None, 1); want[p.strip()] = h
ok = bad = 0
for p, h in want.items():
    if p.startswith('pdf/') or p.startswith('gold/documents/'):
        q = os.path.join(out, p)
        if os.path.exists(q) and hashlib.sha256(open(q, 'rb').read()).hexdigest() == h: ok += 1
        else: bad += 1
print('pdf+gold identical to freeze: %d, different: %d' % (ok, bad))
im = json.load(open(os.path.join(frozen, 'img_manifest.json')))
ok = bad = 0
for p, v in im.items():
    q = os.path.join(out, p)
    if os.path.exists(q) and hashlib.sha256(open(q, 'rb').read()).hexdigest() == v['sha256']: ok += 1
    else: bad += 1
print('images identical to freeze: %d, different: %d' % (ok, bad))
