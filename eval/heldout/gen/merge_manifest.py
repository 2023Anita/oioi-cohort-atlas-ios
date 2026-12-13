# Merge img_manifest*_*.json shards into img_manifest.json (sorted).  python3 merge_manifest.py OUT_DIR
import json, glob, os, sys
out = sys.argv[1]; m = {}
for f in sorted(glob.glob(os.path.join(out, 'img_manifest_*.json'))):
    m.update(json.load(open(f)))
json.dump(m, open(os.path.join(out, 'img_manifest.json'), 'w'), indent=1, sort_keys=True)
print(len(m), 'images')
