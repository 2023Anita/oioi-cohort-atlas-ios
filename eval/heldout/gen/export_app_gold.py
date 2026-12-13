# -*- coding: utf-8 -*-
"""Held-out gold → the app's own gold schema (cohort-atlas-gold/1, GoldStandard.parse), one file per document and
modality, file name "<doc>_<modality>.pdf" (text / scan / photo).  Used only for the app-evaluator comparison with the
tuning-set report; the primary scoring is score_heldout.py on gold/documents/*.json.  python3 export_app_gold.py OUT"""
import json, glob, os, sys
out = sys.argv[1]
for mod in ('text', 'scan', 'photo'):
    d = os.path.join(out, 'gold', 'app_gold', mod); os.makedirs(d, exist_ok=True)
    for f in sorted(glob.glob(os.path.join(out, 'gold', 'documents', '*.json'))):
        g = json.load(open(f))
        labs = [dict(item=l['app_item_id'] if l['app_item_id'] else l['printed_name'], specimen=l['specimen'], value=l['value_raw'],
                     unit=l['unit']) for l in g['labs'] if l['value_kind'] != 'missing']
        obs = [dict(item=o['app_item_id'], value=o['value'], unit=o['unit']) for o in g['observations']]
        ev = [dict(kind=e['kind'], name=e['name']) for e in g['events']]
        doc = dict(file='%s_%s.pdf' % (g['document_id'], mod), labs=labs, observations=obs, events=ev)
        json.dump(dict(schema='cohort-atlas-gold/1', name='OiOi held-out synthetic v1 (%s)' % mod, documents=[doc]),
                  open(os.path.join(d, g['document_id'] + '.json'), 'w'), ensure_ascii=False, indent=1)
print('ok')
