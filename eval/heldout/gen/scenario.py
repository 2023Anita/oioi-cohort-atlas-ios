# -*- coding: utf-8 -*-
"""Held-out set — patients, timelines and lab values (SYNTHETIC).  Seed is fixed; nothing is read from the tuning
set or from any real record."""
import random, math, datetime as dt
from concepts import C, PANELS

SEED = 'OIOI-HELDOUT-2026-12-13-v1'

AETIOLOGY = [  # key, final diagnosis wording, count
    ('adeno', '肺腺癌伴胸膜转移', 8), ('tb', '结核性胸膜炎', 7), ('empyema', '脓胸', 5), ('hf', '慢性心力衰竭', 4),
    ('meso', '恶性胸膜间皮瘤', 2), ('breast', '乳腺癌胸膜转移', 2), ('squam', '肺鳞状细胞癌', 1), ('sclc', '小细胞肺癌', 1)]
ICU_AET = {'empyema': 3, 'hf': 2, 'adeno': 2, 'tb': 1}   # ICU transfers per aetiology (8 total)

HOSPITALS = [  # name, lab template, record font, record style
    dict(code='H1', name='示范区中心医院', lab='L1', font='NS', style='A'),
    dict(code='H2', name='虚拟县第二人民医院', lab='L2', font='ZC', style='B'),
    dict(code='H3', name='测试医科大学附属第三医院', lab='L3', font='NS', style='A'),
    dict(code='H4', name='样例市胸科医院', lab='L4', font='ZC', style='B'),
    dict(code='H5', name='模拟市人民医院', lab='L6', font='NS', style='C'),
]
SURN = '赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦尤许何吕施张孔曹严华金魏陶姜'
GIVEN = '伟芳娜敏静丽强磊军洋勇艳杰娟涛明超秀霞平刚桂英华建国志红'
COMORB = [('高血压病2级', 'htn'), ('高血压病3级（很高危）', 'htn'), ('2型糖尿病', 'dm'), ('慢性阻塞性肺疾病', 'copd'),
          ('冠状动脉粥样硬化性心脏病', 'cad'), ('心房颤动', 'af'), ('慢性肾脏病3期', 'ckd'), ('脑梗死个人史', 'stroke')]
ALLERGENS = [('青霉素', ['青霉素', '青霉素类']), ('头孢呋辛', ['头孢呋辛（西力欣）']), ('磺胺类药物', ['磺胺类药物', '磺胺']),
             ('碘造影剂', ['碘造影剂', '碘对比剂']), ('阿司匹林', ['阿司匹林']), ('左氧氟沙星', ['左氧氟沙星（可乐必妥）'])]


def draw_value(rng, c, aet, icu=False):
    m = c['model']
    mean, sd, lo, hi = m
    for k in (('icu' if icu else None), aet):
        if k and k in c['alt']:
            mean, sd = c['alt'][k]
            hi = max(hi, mean + 4 * sd); lo = min(lo, max(mean - 4 * sd, lo * 0.5 if lo > 0 else lo))
            break
    if sd > 0.6 * mean and mean > 0:   # skewed → log-normal with the same mean / sd
        s2 = math.log(1 + (sd / mean) ** 2)
        v = math.exp(rng.gauss(math.log(mean) - s2 / 2, math.sqrt(s2)))
    else:
        v = rng.gauss(mean, sd)
    return min(max(v, lo), hi)


def make_patients():
    rng = random.Random(SEED)
    aets = [a for a, _, n in AETIOLOGY for _ in range(n)]
    rng.shuffle(aets)
    icu_left = dict(ICU_AET)
    pts = []
    for i, aet in enumerate(aets):
        pid = 'HO-%03d' % (i + 1)
        r = random.Random(SEED + '|' + pid)
        sex = 'F' if aet == 'breast' else r.choice('MMF')
        age = r.randint(28, 58) if aet == 'tb' else r.randint(52, 86)
        icu = False
        if icu_left.get(aet, 0) > 0 and r.random() < 0.75:
            icu = True; icu_left[aet] -= 1
        pts.append(dict(pid=pid, aet=aet, sex=sex, age=age, icu=icu, rng=r))
    # top up ICU count to 8 deterministically
    for p in pts:
        if sum(q['icu'] for q in pts) >= 8: break
        if not p['icu'] and icu_left.get(p['aet'], 0) > 0:
            p['icu'] = True; icu_left[p['aet']] -= 1
    for p in pts:
        build_course(p)
    return pts


def build_course(p):
    r = p['rng']
    p['hospital'] = HOSPITALS[r.randrange(len(HOSPITALS))]
    p['name'] = r.choice(SURN) + '某' + r.choice(GIVEN)
    p['mrn'] = r.choice(['ZY', 'H', '']) + str(r.randint(1000000, 9999999))
    p['bed'] = str(r.randint(1, 48)) + r.choice(['', '床', '+'])
    p['side'] = r.choice(['右', '右', '左', '双'])
    start = dt.datetime(2024, 1, 8) + dt.timedelta(days=r.randint(0, 880))
    p['admit'] = start.replace(hour=r.randint(8, 20), minute=r.randint(0, 59))
    los = r.randint(9, 24) + (8 if p['icu'] else 0)
    p['discharge'] = (p['admit'] + dt.timedelta(days=los)).replace(hour=r.randint(9, 16), minute=r.randint(0, 59))
    p['los'] = los
    p['tap'] = (p['admit'] + dt.timedelta(days=r.randint(1, 2))).replace(hour=r.randint(9, 16), minute=r.randint(0, 59))
    p['comorb'] = r.sample(COMORB, r.randint(0, 3)) if p['age'] > 45 else []
    if p['aet'] == 'hf' and not any(c[1] in ('cad', 'htn') for c in p['comorb']):
        p['comorb'].append(('冠状动脉粥样硬化性心脏病', 'cad'))
    a = r.random()
    p['allergy'] = r.choice(ALLERGENS) if a < 0.35 else None
    p['scope'] = p['aet'] in ('adeno', 'meso', 'breast', 'squam') or (p['aet'] == 'tb' and r.random() < 0.6)
    p['drain'] = p['aet'] in ('empyema',) or r.random() < 0.35
    if p['icu']:
        d = r.randint(3, 6)
        p['icu_in'] = (p['admit'] + dt.timedelta(days=d)).replace(hour=r.randint(0, 23), minute=r.randint(0, 59))
        p['icu_out'] = (p['icu_in'] + dt.timedelta(days=r.randint(3, 7))).replace(hour=r.randint(9, 17), minute=r.randint(0, 59))
    # lab draws: (panel, datetime, icu?)
    draws = []
    d0 = p['admit'] + dt.timedelta(hours=r.randint(10, 16))
    d0 = d0.replace(hour=r.choice([6, 7, 8]), minute=r.randint(0, 59)) + dt.timedelta(days=1 if d0.hour > 9 else 0)
    first = [r.choice(['cbc', 'cbc', 'cbc_crp']), 'chem', 'tm', 'coag']
    if r.random() < 0.6: first.append('inflam')
    if r.random() < 0.6: first.append('esr')
    if p['aet'] == 'hf' or r.random() < 0.15: first.append('bnp')
    for k in first: draws.append((k, d0 + dt.timedelta(minutes=r.randint(0, 8)), False))
    for k in ['pf_rt', 'pf_bio'] + (['pf_tm'] if r.random() < 0.85 else []):
        draws.append((k, p['tap'] + dt.timedelta(minutes=r.randint(5, 40)), False))
    dr = (d0 + dt.timedelta(days=r.randint(4, 6))).replace(hour=r.choice([6, 7]), minute=r.randint(0, 59))
    draws.append((r.choice(['cbc', 'cbc_crp']), dr, False))
    if p['icu']:
        g = p['icu_in'] + dt.timedelta(minutes=r.randint(20, 90))
        draws.append(('gas', g, True))
        draws.append(('gas', g + dt.timedelta(hours=r.randint(8, 20)), True))
        draws.append(('cbc_crp' if r.random() < 0.5 else 'cbc', g + dt.timedelta(hours=r.randint(4, 9)), True))
    # cap: keep a realistic but bounded number of lab documents per patient (4-7)
    keep_n = r.randint(4, 7)
    must = [d for d in draws if d[0] in ('pf_bio', 'gas')]
    rest = [d for d in draws if d not in must]
    r.shuffle(rest)
    draws = sorted(must + rest[:max(0, keep_n - len(must))], key=lambda d: d[1])
    p['draws'] = draws
    # values per draw
    p['labsets'] = []
    for k, t, icu in draws:
        vals = {}
        for key in PANELS[k]['items']:
            c = C[key]
            if c['qual']:
                opts = c['qual'].get(p['aet']) or c['qual']['default']
                vals[key] = ('qual', r.choice(opts))
            else:
                vals[key] = ('num', draw_value(r, c, p['aet'], icu))
        # internal consistency: NEUT# ≈ WBC × NEUT%
        if 'NEUT#' in vals and 'WBC' in vals and 'NEUT%' in vals:
            vals['NEUT#'] = ('num', vals['WBC'][1] * vals['NEUT%'][1] / 100)
        if 'LYMPH#' in vals and 'WBC' in vals and 'LYMPH%' in vals:
            vals['LYMPH#'] = ('num', vals['WBC'][1] * vals['LYMPH%'][1] / 100)
        if 'PF_LY' in vals and 'PF_NE' in vals:
            ly = vals['PF_LY'][1]; vals['PF_NE'] = ('num', max(1.0, min(100 - ly - r.uniform(1, 6), vals['PF_NE'][1])))
        if r.random() < 0.08:   # a result not done / pending
            miss = r.choice(list(vals)); vals[miss] = ('missing', r.choice(['--', '未做', '待复查']))
        p['labsets'].append(dict(panel=k, at=t, icu=icu, vals=vals,
                                 received=t + dt.timedelta(minutes=r.randint(15, 70)),
                                 reported=t + dt.timedelta(minutes=r.randint(90, 300) + (1440 if k in ('tm', 'pf_tm') else 0)),
                                 no=str(r.randint(10 ** 11, 10 ** 12 - 1))))
    return p
