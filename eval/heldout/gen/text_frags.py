# -*- coding: utf-8 -*-
"""Text-layer fragments of the held-out PDFs for the Linux harness (same fragment model as work/eval/extract_frags.py:
one fragment per PyMuPDF span, box normalised to the page, y from the top).  python3 text_frags.py OUT_DIR FRAGS.json"""
import json, glob, os, sys
import pymupdf
out, dst = sys.argv[1], sys.argv[2]
docs = []
for f in sorted(glob.glob(os.path.join(out, 'gold', 'documents', '*.json'))):
    g = json.load(open(f))
    d = pymupdf.open(os.path.join(out, 'pdf', g['patient_id'], g['file_text']))
    pages = []
    for p in d:
        W, H = p.rect.width, p.rect.height
        frags = []
        for b in p.get_text('dict')['blocks']:
            for l in b.get('lines', []):
                for s in l['spans']:
                    t = s['text'].strip()
                    if not t: continue
                    x0, y0, x1, y1 = s['bbox']
                    frags.append(dict(t=t, x=x0 / W, y=y0 / H, w=(x1 - x0) / W, h=(y1 - y0) / H))
        pages.append(frags)
    docs.append(dict(file='%s_text.pdf' % g['document_id'], patient=g['patient_id'], pages=pages))
json.dump(docs, open(dst, 'w'), ensure_ascii=False)
print(len(docs), 'documents')
