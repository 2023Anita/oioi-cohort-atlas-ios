# -*- coding: utf-8 -*-
"""Held-out synthetic test set generator (HO-001 … HO-030).  python3 hogen.py OUT_DIR
Writes text-layer PDFs + gold JSON.  Page images (scan / photo) are made by degrade.py from these PDFs.
Independent from work/synth-tools (tuning set): different code, seed, fonts (Noto Sans SC VF / ZCOOL XiaoWei via
reportlab), layouts L1–L6, record templates.  SYNTHETIC ONLY."""
import os, sys, json, hashlib, csv
from reportlab.pdfgen import canvas
from scenario import make_patients, SEED
from labs import draw_lab, page_size, pick
from records import records_for
from render_util import T, line, wrap, PAGE

OUT = sys.argv[1] if len(sys.argv) > 1 else 'out'


def sha(path):
    return hashlib.sha256(open(path, 'rb').read()).hexdigest()


def new_canvas(path, size):
    c = canvas.Canvas(path, pagesize=size, invariant=1, pageCompression=1)
    c.setAuthor('OiOi held-out synthetic generator'); c.setTitle(os.path.basename(path))
    return c


def lab_docs(p):
    """Group lab sets into documents: mostly one report per PDF; at L3/L6 hospitals two reports drawn at the same
    time may share a 2-page PDF (LIS batch print)."""
    docs, i, sets = [], 0, p['labsets']
    while i < len(sets):
        ls = sets[i]
        style = p['hospital']['lab']
        if ls['panel'] == 'gas' and pick([True, True, False], p['pid'], ls['no']):
            style = 'L5'
        if (style in ('L3', 'L6') and i + 1 < len(sets) and sets[i + 1]['at'].date() == ls['at'].date()
                and sets[i + 1]['panel'] != 'gas' and pick([True, False], p['pid'], i)):
            docs.append((style, [ls, sets[i + 1]])); i += 2
        else:
            docs.append((style, [ls])); i += 1
    return docs


def render_record(path, p, R):
    font = p['hospital']['font']
    W, H = PAGE['A4']
    c = new_canvas(path, PAGE['A4'])
    page = [1]
    lines_out = []

    def head():
        T(c, W / 2, H - 46, p['hospital']['name'], font, 15, center=True)
        T(c, W / 2, H - 68, R.title, font, 13, center=True)
        T(c, 50, H - 92, '姓名：%s  性别：%s  年龄：%d岁  科室：%s  床号：%s  住院号：%s' % (
            p['name'], '男' if p['sex'] == 'M' else '女', p['age'], '重症医学科' if R.doc_type == 'icu_transfer_note' else '呼吸与危重症医学科',
            p['bed'], p['mrn']), font, 9)
        line(c, 45, H - 99, W - 45, H - 99, 0.7)
        T(c, 50, 30, '合成测试数据（SYNTHETIC · held-out · 非真实病历）    第%d页' % page[0], font, 7.5)
        return H - 122
    y = head()
    size, lh = 10.5, 17
    inline = R.style == 'B'
    for h, txt in R.sections:
        paras = []
        if h and inline:
            paras = [(h + '：' + txt.split('\n')[0], 0)] + [(t, 2) for t in txt.split('\n')[1:]]
        else:
            if h: paras.append(('【%s】' % h if R.style == 'C' else h + '：', -1))
            paras += [(t, 2) for t in txt.split('\n')]
        for text, indent in paras:
            sz = 11 if indent == -1 else size
            for ln in wrap(text, font, sz, W - 100 - (0 if indent <= 0 else 21)):
                if y < 60:
                    c.showPage(); page[0] += 1; y = head()
                T(c, 50 + (21 if indent > 0 else 0), y, ln, font, sz)
                lines_out.append((page[0], ln))
                y -= lh
        y -= 4
    c.save()
    return page[0], lines_out


def main():
    os.makedirs(OUT, exist_ok=True)
    pts = make_patients()
    all_docs, summary = [], []
    for p in pts:
        pid = p['pid']
        pdir = os.path.join(OUT, 'pdf', pid); os.makedirs(pdir, exist_ok=True)
        n = 0
        items = []
        for style, sets in lab_docs(p):
            items.append(('lab', min(s['at'] for s in sets), (style, sets)))
        for R in records_for(p):
            items.append(('rec', R.date, R))
        items.sort(key=lambda x: (x[1], x[0]))
        for kind, when, obj in items:
            n += 1
            did = '%s-D%02d' % (pid, n)
            if kind == 'lab':
                style, sets = obj
                fn = '%s_lab_report.pdf' % did
                path = os.path.join(pdir, fn)
                c = new_canvas(path, page_size(style))
                labs, reports = [], []
                for i, ls in enumerate(sets):
                    rows, rep = draw_lab(c, p, ls, style, p['hospital']['font'], p['hospital']['name'], i + 1, len(sets))
                    labs += rows; reports.append(rep)
                    c.showPage()
                c.save()
                g = dict(doc_type='lab_report', template=style, pages=len(sets), lab_reports=reports, labs=labs,
                         observations=[], events=[])
            else:
                R = obj
                fn = '%s_%s.pdf' % (did, R.doc_type)
                path = os.path.join(pdir, fn)
                pages, lines_out = render_record(path, p, R)
                # page of each narrative lab: first line that contains its printed value (for traceability only)
                g = dict(doc_type=R.doc_type, template='REC-' + p['hospital']['style'], pages=pages, lab_reports=[],
                         labs=R.labs, observations=R.obs, events=R.events)
            g.update(schema='oioi-heldout-gold/1', document_id=did, patient_id=pid, hospital=p['hospital']['code'],
                     file_text=fn, sha256_text=sha(path), synthetic=True, generator_seed=SEED,
                     doc_date=when.strftime('%Y-%m-%d'))
            all_docs.append(g)
        summary.append(dict(patient_id=pid, aetiology=p['aet'], sex=p['sex'], age=p['age'], icu=int(p['icu']),
                            hospital=p['hospital']['code'], lab_template=p['hospital']['lab'], record_style=p['hospital']['style'],
                            admit=p['admit'].strftime('%Y-%m-%d %H:%M'), discharge=p['discharge'].strftime('%Y-%m-%d %H:%M'),
                            icu_in=p.get('icu_in').strftime('%Y-%m-%d %H:%M') if p['icu'] else '',
                            icu_out=p.get('icu_out').strftime('%Y-%m-%d %H:%M') if p['icu'] else '',
                            allergy=p['allergy'][0] if p['allergy'] else '', documents=n))
    gd = os.path.join(OUT, 'gold', 'documents'); os.makedirs(gd, exist_ok=True)
    for g in all_docs:
        json.dump(g, open(os.path.join(gd, g['document_id'] + '.json'), 'w'), ensure_ascii=False, indent=1, sort_keys=True)
    with open(os.path.join(OUT, 'gold', 'patients.csv'), 'w', newline='', encoding='utf-8') as f:
        w = csv.DictWriter(f, fieldnames=list(summary[0])); w.writeheader(); w.writerows(summary)
    with open(os.path.join(OUT, 'gold', 'documents.csv'), 'w', newline='', encoding='utf-8') as f:
        w = csv.writer(f)
        w.writerow(['document_id', 'patient_id', 'doc_type', 'template', 'hospital', 'pages', 'labs', 'observations', 'events', 'file_text', 'sha256_text'])
        for g in all_docs:
            w.writerow([g['document_id'], g['patient_id'], g['doc_type'], g['template'], g['hospital'], g['pages'],
                        len([l for l in g['labs'] if l['value_kind'] != 'missing']), len(g['observations']), len(g['events']), g['file_text'], g['sha256_text']])
    print(len(pts), 'patients', len(all_docs), 'documents', sum(g['pages'] for g in all_docs), 'pages')


if __name__ == '__main__':
    main()
