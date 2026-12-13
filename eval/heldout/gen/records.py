# -*- coding: utf-8 -*-
"""Held-out set — free-text clinical records (入院记录 / 病程记录 / 麻醉+手术记录 / 转科记录 / 出院小结), SYNTHETIC.
Every fact printed in a record is registered in the document's gold at the moment it is written (Rec.* helpers),
so gold = exactly what the page shows."""
import datetime as dt
from concepts import C
from labs import pick, fmt

# generic, brand, dose, route, freq
MEDS = {
    'cefop': ('头孢哌酮舒巴坦', '舒普深', '3g', 'ivgtt', 'q12h', '钠'),
    'pip': ('哌拉西林他唑巴坦', '特治星', '4.5g', 'ivgtt', 'q8h', '钠'),
    'moxi': ('莫西沙星', '拜复乐', '0.4g', 'ivgtt', 'qd', ''),
    'mero': ('美罗培南', '美平', '1g', 'ivgtt', 'q8h', ''),
    'vanco': ('万古霉素', '稳可信', '1g', 'ivgtt', 'q12h', ''),
    'ceftri': ('头孢曲松', '罗氏芬', '2g', 'ivgtt', 'qd', '钠'),
    'inh': ('异烟肼', '', '0.3g', 'po', 'qd', '片'),
    'rif': ('利福平', '', '0.45g', 'po', 'qd', '胶囊'),
    'pza': ('吡嗪酰胺', '', '1.5g', 'po', 'qd', '片'),
    'emb': ('乙胺丁醇', '', '0.75g', 'po', 'qd', '片'),
    'bicy': ('双环醇', '百赛诺', '25mg', 'po', 'tid', '片'),
    'gefi': ('吉非替尼', '易瑞沙', '250mg', 'po', 'qd', '片'),
    'osim': ('奥希替尼', '泰瑞沙', '80mg', 'po', 'qd', '片'),
    'peme': ('培美曲塞', '力比泰', '0.8g', 'ivgtt', 'd1', '二钠'),
    'carbo': ('卡铂', '伯尔定', '0.4g', 'ivgtt', 'd1', ''),
    'cis': ('顺铂', '', '40mg', 'ivgtt', 'd1-3', ''),
    'pacli': ('紫杉醇', '泰素', '240mg', 'ivgtt', 'd1', ''),
    'etop': ('依托泊苷', '', '0.1g', 'ivgtt', 'd1-3', ''),
    'letro': ('来曲唑', '弗隆', '2.5mg', 'po', 'qd', '片'),
    'furo': ('呋塞米', '速尿', '20mg', 'iv', 'bid', ''),
    'spiro': ('螺内酯', '安体舒通', '20mg', 'po', 'qd', '片'),
    'sacu': ('沙库巴曲缬沙坦', '诺欣妥', '50mg', 'po', 'bid', '钠片'),
    'meto': ('美托洛尔', '倍他乐克', '23.75mg', 'po', 'qd', '缓释片'),
    'ambro': ('氨溴索', '沐舒坦', '30mg', 'ivgtt', 'bid', ''),
    'nac': ('乙酰半胱氨酸', '富露施', '0.6g', 'po', 'bid', '泡腾片'),
    'omep': ('奥美拉唑', '洛赛克', '40mg', 'ivgtt', 'qd', '钠'),
    'lmwh': ('低分子肝素钙', '速碧林', '0.4ml', 'ih', 'qd', ''),
    'enox': ('依诺肝素', '克赛', '4000IU', 'ih', 'qd', '钠'),
    'amlo': ('氨氯地平', '络活喜', '5mg', 'po', 'qd', '片'),
    'metf': ('二甲双胍', '格华止', '0.5g', 'po', 'tid', '片'),
    'aspart': ('门冬胰岛素', '诺和锐', '6U', 'ih', 'tid', ''),
    'atorva': ('阿托伐他汀', '立普妥', '20mg', 'po', 'qn', '钙片'),
    'asa': ('阿司匹林', '拜阿司匹灵', '100mg', 'po', 'qd', '肠溶片'),
    'riva': ('利伐沙班', '拜瑞妥', '15mg', 'po', 'qd', '片'),
    'ne': ('去甲肾上腺素', '', '0.15μg/(kg·min)', '泵入', '持续', ''),
    'dexm': ('右美托咪定', '艾贝宁', '0.4μg/(kg·h)', '泵入', '持续', ''),
    'mp': ('甲泼尼龙', '甲强龙', '40mg', 'iv', 'qd', '琥珀酸钠'),
    'prop': ('丙泊酚', '得普利麻', '120mg', 'iv', 'st', ''),
    'sufe': ('舒芬太尼', '', '10μg', 'iv', 'st', ''),
    'remi': ('瑞芬太尼', '瑞捷', '0.1μg/(kg·min)', '泵入', '术中', ''),
    'roc': ('罗库溴铵', '爱可松', '40mg', 'iv', 'st', ''),
    'sevo': ('七氟烷', '凯特力', '1.5%-2%', '吸入', '术中', ''),
    'lido': ('利多卡因', '', '100mg', '局部浸润', 'st', ''),
    'mida': ('咪达唑仑', '', '2mg', 'iv', 'st', ''),
    'sugam': ('舒更葡糖钠', '布瑞亭', '200mg', 'iv', 'st', ''),
    'dexa': ('地塞米松', '', '5mg', 'iv', 'st', ''),
    'onda': ('昂丹司琼', '', '4mg', 'iv', 'st', ''),
    'pare': ('帕瑞昔布', '特耐', '40mg', 'iv', 'st', '钠'),
}
ALLERGY_BLOCK = {'青霉素': {'pip'}, '头孢呋辛': {'cefop', 'ceftri'}, '左氧氟沙星': {'moxi'}, '阿司匹林': {'asa'}}
ROUTE_ZH = {'ivgtt': '静滴', 'po': '口服', 'ih': '皮下注射', 'iv': '静推'}
FREQ_ZH = {'qd': '每日一次', 'bid': '每日两次', 'tid': '每日三次', 'q8h': '每8小时一次', 'q12h': '每12小时一次', 'qn': '每晚一次'}


class Rec:
    def __init__(self, p, doc_type, title, date):
        self.p, self.doc_type, self.title, self.date = p, doc_type, title, date
        self.sections = []   # (heading, text)
        self.labs, self.obs, self.events = [], [], []
        self.r = p['rng']
        self.style = p['hospital']['style']

    def sec(self, head, text):
        self.sections.append((head, text))

    # ---- facts
    def med(self, key, form=None, when=None):
        g, brand, dose, route, freq, salt = MEDS[key]
        r = self.r
        form = form or r.choice(['generic', 'generic_brand', 'brand', 'zh'] if brand else ['generic', 'generic_salt', 'zh'])
        if form == 'brand' and brand: name = brand
        elif form == 'generic_brand' and brand: name = '%s%s（%s）' % (g, salt if r.random() < 0.5 else '', brand)
        elif form == 'generic_salt': name = g + salt
        else: name = g
        if form == 'zh' and route in ROUTE_ZH:
            s = '%s %s %s，%s' % (name, dose, ROUTE_ZH[route], FREQ_ZH.get(freq, freq))
        else:
            s = '%s %s %s %s' % (name, dose, route, freq)
        if route == 'ivgtt' and r.random() < 0.35:
            s = r.choice(['NS 100ml+', '0.9%NS 250ml+', 'GS 100ml+']) + s
        self.events.append(dict(kind='medication', name=g, printed=name, brand=brand, dose=dose, route=route, freq=freq))
        return s

    def dx(self, name, printed=None):
        self.events.append(dict(kind='diagnosis', name=name, printed=printed or name))
        return printed or name

    def proc(self, name, printed=None):
        self.events.append(dict(kind='procedure', name=name, printed=printed or name))
        return printed or name

    def path(self, name, printed):
        self.events.append(dict(kind='pathology', name=name, printed=printed))
        return printed

    def allergy(self, name, printed):
        self.events.append(dict(kind='allergy', name=name, printed=printed))
        return printed

    def vital(self, key, v, when, fmtkind='abbr'):
        ids = {'T': (910001, '℃'), 'HR': (910002, '次/分'), 'RR': (910003, '次/分'), 'SBP': (910004, 'mmHg'),
               'DBP': (910005, 'mmHg'), 'SPO2': (910006, '%'), 'DRAIN': (940001, 'ml')}
        app, unit = ids[key]
        self.obs.append(dict(item=key, app_item_id=app, value=('%.1f' % v) if key == 'T' else str(int(v)), unit=unit,
                             date=when.strftime('%Y-%m-%d')))

    def vitals_line(self, when, T, HR, RR, SBP, DBP, SPO2, form=None):
        r = self.r
        form = form or r.choice(['abbr', 'zh', 'mixed'])
        for k, v in (('T', T), ('HR', HR), ('RR', RR), ('SBP', SBP), ('DBP', DBP), ('SPO2', SPO2)):
            self.vital(k, v, when)
        if form == 'abbr':
            return 'T %.1f℃，P %d次/分，R %d次/分，BP %d/%dmmHg，SpO2 %d%%' % (T, HR, RR, SBP, DBP, SPO2)
        if form == 'zh':
            return '体温%.1f℃，脉搏%d次/分，呼吸%d次/分，血压%d/%dmmHg，指脉氧饱和度%d%%' % (T, HR, RR, SBP, DBP, SPO2)
        return 'T:%.1f°C  P:%d bpm  R:%d次/min  BP:%d/%d mmHg  SpO2:%d%%' % (T, HR, RR, SBP, DBP, SPO2)

    def lab(self, ls, key, label=None):
        """Quote a lab value from a lab set in prose; registers gold (context=narrative)."""
        kind, v = ls['vals'][key]
        if kind == 'missing': return None
        c = C[key]
        label = label or pick(c['codes'] + c['names'][:1], self.p['pid'], self.doc_type, key)
        if kind == 'qual':
            s = '%s %s' % (label, v); val, num, unit = v, None, ''
        else:
            val = fmt(v, c['dec']); num = float(val)
            unit = pick(c['units'], self.p['pid'], key, 'n')
            unit_p = unit.replace('10^9/L', '×10^9/L').replace('××', '×') if self.r.random() < 0.5 else unit
            s = '%s %s%s' % (label, val, unit_p)
            unit = unit_p
        self.labs.append(dict(concept=key, app_item_id=c['app'], printed_name=label, value_raw=val, value_num=num,
                              value_kind='qualitative' if num is None else 'numeric', comparator='', unit=unit,
                              specimen=c['spec'], sample_at=ls['at'].strftime('%Y-%m-%d %H:%M'), context='narrative'))
        return s


def d_(t, style):
    if style == 'A': return t.strftime('%Y-%m-%d')
    if style == 'B': return '%d年%d月%d日' % (t.year, t.month, t.day)
    return t.strftime('%Y/%m/%d')


def dt_(t, style):
    if style == 'A': return t.strftime('%Y-%m-%d %H:%M')
    if style == 'B': return '%d年%d月%d日%d时%02d分' % (t.year, t.month, t.day, t.hour, t.minute)
    return t.strftime('%Y/%m/%d %H:%M')


AD_DX = {'adeno': '肺腺癌', 'tb': '结核性胸膜炎', 'empyema': '脓胸', 'hf': '慢性心力衰竭', 'meso': '恶性胸膜间皮瘤',
         'breast': '乳腺癌胸膜转移', 'squam': '肺鳞状细胞癌', 'sclc': '小细胞肺癌'}


def labsets(p, panel=None, icu=None):
    return [l for l in p['labsets'] if (panel is None or l['panel'] in (panel if isinstance(panel, tuple) else (panel,)))
            and (icu is None or l['icu'] == icu)]


def treatment_plan(p):
    a, al = p['aet'], (p['allergy'][0] if p['allergy'] else None)
    blocked = ALLERGY_BLOCK.get(al, set())
    if a == 'empyema': meds = [m for m in ['cefop', 'pip', 'moxi', 'ceftri'] if m not in blocked][:1] + (['mero', 'vanco'] if p['icu'] else [])
    elif a == 'tb': meds = ['inh', 'rif', 'pza', 'emb', 'bicy']
    elif a == 'hf': meds = ['furo', 'spiro', 'sacu', 'meto']
    elif a == 'adeno': meds = [p['rng'].choice(['gefi', 'osim', 'peme'])] + (['carbo'] if False else [])
    elif a == 'meso': meds = ['peme', 'cis']
    elif a == 'breast': meds = ['letro']
    elif a == 'squam': meds = ['pacli', 'carbo']
    else: meds = ['etop', 'cis']
    if a == 'adeno' and meds[0] == 'peme': meds.append('carbo')
    sup = [m for m in ['ambro', 'nac', 'omep', p['rng'].choice(['lmwh', 'enox'])] if p['rng'].random() < 0.6]
    com = []
    for _, k in p['comorb']:
        com += {'htn': ['amlo'], 'dm': [p['rng'].choice(['metf', 'aspart'])], 'cad': [m for m in ['atorva', 'asa'] if m not in blocked],
                'af': ['riva']}.get(k, [])
    return meds, sup, com


def admission_note(p):
    R = Rec(p, 'admission_note', '入院记录', p['admit'])
    r, s = p['rng'], p['hospital']['style']
    side = p['side']
    weeks = r.randint(1, 6)
    R.sec('主诉', '%s%s%d%s，加重%d天。' % (r.choice(['胸闷、气促', '咳嗽伴胸痛', '活动后气喘', '发热伴胸痛']),
                                     '' if r.random() < 0.5 else '反复', weeks, r.choice(['周', '周余']), r.randint(2, 7)))
    hpi = '患者%d周前无明显诱因出现%s，%s。' % (weeks, r.choice(['胸闷气促', '干咳、胸痛', '活动耐量下降']),
                                        r.choice(['伴低热，Tmax 38.2℃，夜间盗汗', '无咯血，无畏寒寒战', '伴纳差、体重下降约3kg']))
    hpi += '外院胸部CT示%s侧胸腔积液，%s。' % (side, r.choice(['未予特殊处理', '予抗感染治疗3天症状无明显缓解']))
    hpi += '今为进一步诊治收住我科。病程中神清，精神%s，胃纳%s，二便如常。' % (r.choice(['可', '欠佳']), r.choice(['差', '一般']))
    R.sec('现病史', hpi)
    past = '既往' + ('、'.join(c[0] for c in p['comorb']) + '病史' if p['comorb'] else '体健') + '。'
    if p['aet'] != 'tb':
        past += '否认肝炎、结核等传染病史。'
    if p['aet'] == 'breast':
        past += '5年前行左乳腺癌改良根治术。'
    R.sec('既往史', past)
    if p['allergy']:
        name, printed = p['allergy']
        pr = r.choice(printed)
        R.sec('过敏史', r.choice(['对%s过敏，表现为皮疹。', '自述%s过敏史。', '%s过敏（全身瘙痒）。']) % R.allergy(name, pr))
    else:
        R.sec('过敏史', r.choice(['否认食物、药物过敏史。', '否认药物过敏史。', '无已知药物过敏。']))
    T = r.choice([36.6, 36.8, 37.2, 37.6, 38.1, 38.4]); HR = r.randint(76, 112); RR = r.randint(18, 26)
    SBP, DBP, SP = r.randint(104, 158), r.randint(60, 94), r.randint(88, 97)
    exam = R.vitals_line(p['admit'], T, HR, RR, SBP, DBP, SP) + '。神清，'
    exam += '%s侧呼吸音%s，叩诊浊音，未闻及明显干湿啰音。心律%s，各瓣膜区未闻及杂音。双下肢%s水肿。' % (
        side, r.choice(['低', '减弱', '消失']), '绝对不齐' if any(c[1] == 'af' for c in p['comorb']) else '齐',
        '凹陷性' if p['aet'] == 'hf' else '无')
    R.sec('体格检查', exam)
    aux = []
    first = [l for l in labsets(p, ('cbc', 'cbc_crp')) if l['at'] <= p['admit'] + dt.timedelta(hours=24)]
    if first:
        ls = first[0]
        parts = [R.lab(ls, k) for k in ('WBC', 'NEUT%', 'HGB', 'PLT') if k in ls['vals']]
        aux.append('血常规（%s）：%s' % (d_(ls['at'], s), '，'.join(x for x in parts if x)))
    tm = [l for l in labsets(p, 'tm') if l['reported'] <= p['admit'] + dt.timedelta(hours=48)]
    if tm and r.random() < 0.6:
        ls = tm[0]
        parts = [R.lab(ls, k) for k in ('CEA', 'CA125') if k in ls['vals']]
        aux.append('肿瘤标志物：%s' % '，'.join(x for x in parts if x))
    aux.append('胸部CT（外院）：%s侧胸腔积液%s。' % (side, r.choice(['，邻近肺组织受压', '，纵隔淋巴结稍大', ''])))
    R.sec('辅助检查', '；'.join(aux))
    dxl = ['1.' + R.dx('%s侧胸腔积液' % side, '%s侧胸腔积液（性质待查）' % side)]
    if p['aet'] == 'empyema': dxl.append('%d.%s' % (len(dxl) + 1, R.dx('肺部感染')))
    if p['aet'] == 'hf': dxl.append('%d.%s' % (len(dxl) + 1, R.dx('慢性心力衰竭', '慢性心力衰竭急性加重')))
    for c_, _ in p['comorb']:
        dxl.append('%d.%s' % (len(dxl) + 1, R.dx(c_)))
    R.sec('初步诊断', '\n'.join(dxl))
    R.sec('', '记录医师：住院医师%s    %s' % (pick('甲乙丙丁戊', p['pid'], 'adm'), dt_(p['admit'] + dt.timedelta(hours=3), s)))
    return R


def progress_note(p):
    R = Rec(p, 'progress_note', '病程记录', p['admit'])
    r, s = p['rng'], p['hospital']['style']
    meds, sup, com = treatment_plan(p)
    entries = []
    t1 = p['admit'] + dt.timedelta(hours=r.randint(2, 5))
    txt = '患者因“%s侧胸腔积液”入院。' % p['side']
    if p['aet'] in ('empyema',):
        txt += '予' + R.med(meds[0]) + '抗感染，'
    if sup:
        txt += '予' + '、'.join(R.med(m) for m in sup[:2]) + '对症支持，'
    txt += '完善相关检查，择期行胸腔穿刺。'
    entries.append((t1, '首次病程记录', txt))
    tap = p['tap']
    vol = r.choice([400, 600, 750, 800, 1000])
    color = labsets(p, 'pf_rt')[0]['vals']['PF_COLOR'][1] if labsets(p, 'pf_rt') else '淡黄色'
    txt = '今日在B超定位下行%s侧%s，抽出%s胸水约%dml，送检胸水常规、生化、肿瘤标志物及脱落细胞学。操作顺利，患者无不适。' % (
        p['side'], R.proc('胸腔穿刺术', r.choice(['胸腔穿刺术', '胸穿'])), color, vol)
    if p['drain']:
        txt = txt.replace('操作顺利', '并留置' + R.proc('胸腔闭式引流术', r.choice(['胸腔闭式引流管', '中心静脉导管行胸腔闭式引流'])) + '，操作顺利')
    entries.append((tap, '操作记录', txt))
    for k in range(r.randint(1, 3)):
        t = (tap + dt.timedelta(days=k + 1)).replace(hour=r.randint(8, 10), minute=r.randint(0, 59))
        T = r.choice([36.5, 36.8, 37.1, 37.4, 37.9, 38.3])
        txt = '%s查房：患者诉胸闷%s。查体：' % (r.choice(['主治医师', '副主任医师', '主任医师']), r.choice(['较前好转', '同前', '稍缓解']))
        R.vital('T', T, t)
        txt += r.choice(['Tmax %.1f℃，', 'T %.1f℃，', '体温%.1f℃，']) % T
        txt += '%s侧呼吸音低，余同前。' % p['side']
        if p['drain'] and r.random() < 0.8:
            v = r.choice([180, 260, 350, 420, 650])
            R.vital('DRAIN', v, t)
            txt += '胸腔引流管通畅，24h引流出%s液体%dml。' % (color, v)
        if k == 0:
            pb = labsets(p, 'pf_bio')
            if pb:
                q = [R.lab(pb[0], kk, lab_) for kk, lab_ in (('PF_ADA', '胸水ADA'), ('PF_LDH', '胸水LDH'), ('PF_TP', '胸水TP')) if kk in pb[0]['vals']]
                q = [x for x in q if x]
                if q: txt += '胸水生化回报：' + '，'.join(q) + '。'
        if k == 1:
            rep = [l for l in labsets(p, ('cbc', 'cbc_crp')) if l['reported'] < t]
            if len(rep) > 1:
                ls = rep[-1]
                q = [R.lab(ls, kk) for kk in ('WBC', 'CRP', 'HGB') if kk in ls['vals']]
                q = [x for x in q if x]
                if q: txt += '复查' + '，'.join(q) + '。'
        if k == 0 and p['aet'] not in ('empyema',):
            txt += '治疗上' + '，'.join(R.med(m) for m in meds[:2]) + '。'
        entries.append((t, '日常病程记录', txt))
    for t, head, txt in entries:
        R.sec(dt_(t, s) + '  ' + head, txt)
    return R


def anesthesia_record(p):
    t = p['tap'] + dt.timedelta(days=p['rng'].randint(1, 3))
    t = t.replace(hour=p['rng'].randint(8, 14), minute=p['rng'].randint(0, 59))
    R = Rec(p, 'anesthesia_record', '麻醉记录单', t)
    r, s = p['rng'], p['hospital']['style']
    ga = r.random() < 0.6
    R.sec('基本信息', '手术日期：%s  ASA分级：%s级  体重：%dkg' % (d_(t, s), r.choice(['Ⅱ', 'Ⅲ']), r.randint(48, 82)))
    R.sec('术前诊断', R.dx('%s侧胸腔积液' % p['side'], '%s侧胸腔积液（性质待查）' % p['side']))
    R.sec('拟施手术', R.proc('内科胸腔镜检查', r.choice(['内科胸腔镜检查', '内科胸腔镜'])) + '+' + R.proc('胸膜活检术'))
    if p['allergy']:
        R.sec('过敏史', R.allergy(p['allergy'][0], p['allergy'][1][0]))
    else:
        R.sec('过敏史', '无')
    if ga:
        R.sec('麻醉方式', '静吸复合全身麻醉，' + R.proc('气管插管', r.choice(['气管插管', '双腔支气管插管'])))
        drugs = ['mida', 'sufe', 'prop', 'roc', 'sevo', 'remi'] + (['dexa', 'onda'] if r.random() < 0.6 else []) + ['sugam']
    else:
        R.sec('麻醉方式', '局部麻醉+静脉镇静（MAC）')
        drugs = ['lido', 'mida', 'sufe'] + (['dexm'] if r.random() < 0.5 else [])
    R.sec('麻醉用药', '；'.join(R.med(d, form=r.choice(['generic', 'brand', 'generic_brand'])) for d in drugs) + '。')
    T = 36.4; HR = r.randint(62, 96); SBP, DBP, SP = r.randint(100, 140), r.randint(55, 85), r.randint(95, 100)
    R.vital('HR', HR, t); R.vital('SBP', SBP, t); R.vital('DBP', DBP, t); R.vital('SPO2', SP, t)
    R.sec('术中情况', '麻醉诱导平稳，术中BP %d/%dmmHg，HR %d次/分，SpO2 %d%%。输注乳酸钠林格液%dml，出血约%dml，尿量%dml。' % (
        SBP, DBP, HR, SP, r.choice([300, 500, 800]), r.choice([5, 10, 20]), r.choice([0, 100, 200])))
    if p['aet'] in ('adeno', 'meso', 'breast', 'squam', 'sclc'):
        R.sec('术后诊断', R.dx('%s侧胸膜病变' % p['side'], '%s侧胸膜多发结节（待病理）' % p['side']))
    else:
        R.sec('术后诊断', R.dx('%s侧胸膜炎' % p['side'], '%s侧胸膜炎性改变（待病理）' % p['side']))
    if ga: R.sec('术后镇痛', R.med('pare') + '。')
    R.sec('', '麻醉医师：麻醉医师%s   手术医师：%s' % (pick('ABC', p['pid']), pick('DEF', p['pid'])))
    return R


def icu_transfer(p):
    t = p['icu_in']
    R = Rec(p, 'icu_transfer_note', '转入记录（重症医学科）', t)
    r, s = p['rng'], p['hospital']['style']
    R.sec('转入时间', dt_(t, s))
    reason = {'empyema': '高热、血压下降，考虑感染性休克', 'hf': '端坐呼吸、氧合进行性下降', 'adeno': '大量胸腔积液致呼吸衰竭',
              'tb': '药物性肝损伤合并呼吸衰竭'}.get(p['aet'], '病情加重')
    R.sec('转入原因', '患者%s，经%s会诊后转入我科。' % (reason, r.choice(['ICU', '重症医学科'])))
    T = r.choice([37.8, 38.6, 39.1, 36.9]); HR = r.randint(105, 138); RR = r.randint(26, 36)
    SBP, DBP, SP = r.randint(78, 112), r.randint(42, 66), r.randint(82, 92)
    R.sec('入科查体', R.vitals_line(t, T, HR, RR, SBP, DBP, SP) + '。神志%s，双肺呼吸音粗。' % r.choice(['清', '嗜睡', '烦躁']))
    gas = labsets(p, 'gas')
    if gas:
        ls = gas[0]
        q = [R.lab(ls, k, lab_) for k, lab_ in (('PH', 'pH'), ('PCO2', 'PaCO2'), ('PO2', 'PaO2'), ('SAO2', 'SaO2'), ('LAC', 'Lac'))]
        R.sec('辅助检查', '血气分析（%s）：%s。' % (r.choice(['FiO2 40%', '面罩吸氧5L/min', '储氧面罩']), '，'.join(x for x in q if x)))
    dxl = ['1.' + R.dx({'empyema': '感染性休克', 'hf': '急性心力衰竭', 'adeno': 'Ⅰ型呼吸衰竭', 'tb': '药物性肝损伤'}.get(p['aet'], '呼吸衰竭'))]
    if p['aet'] in ('empyema', 'hf', 'tb'):
        dxl.append('2.' + R.dx('Ⅰ型呼吸衰竭' if p['aet'] != 'empyema' else '%s侧脓胸' % p['side']))
    R.sec('转入诊断', '\n'.join(dxl))
    plan = []
    if r.random() < 0.6:
        plan.append('行' + R.proc('气管插管', '经口气管插管') + '、有创机械通气')
    plan.append(R.proc('中心静脉置管术', r.choice(['右颈内静脉置管', '右锁骨下静脉置管', 'CVC置管'])))
    meds = []
    if p['aet'] == 'empyema': meds = ['mero', 'vanco', 'ne']
    elif p['aet'] == 'hf': meds = ['furo', 'ne' if SBP < 90 else 'dexm']
    elif p['aet'] == 'tb': meds = ['bicy', 'mp']
    else: meds = ['mp', 'dexm']
    plan.append('予' + '、'.join(R.med(m) for m in meds))
    R.sec('诊疗计划', '；'.join(plan) + '。')
    return R


def discharge_summary(p):
    R = Rec(p, 'discharge_summary', '出院小结', p['discharge'])
    r, s = p['rng'], p['hospital']['style']
    meds, sup, com = treatment_plan(p)
    R.sec('住院信息', '入院日期：%s    出院日期：%s    住院天数：%d天' % (d_(p['admit'], s), d_(p['discharge'], s), p['los']))
    R.sec('入院情况', '因“%s侧胸腔积液”入院。' % p['side'])
    course = '入院后完善检查，%s行%s侧' % (d_(p['tap'], s), p['side']) + R.proc('胸腔穿刺术') + '。'
    pr = labsets(p, 'pf_bio')
    if pr:
        q = [R.lab(pr[0], k, l) for k, l in (('PF_ADA', '胸水ADA'), ('PF_LDH', '胸水LDH'), ('PF_GLU', '胸水葡萄糖')) if k in pr[0]['vals']]
        q = [x for x in q if x]
        if q: course += '胸水生化：' + '，'.join(q) + '。'
    pt = labsets(p, 'pf_tm')
    if pt and 'PF_CEA' in pt[0]['vals']:
        x = R.lab(pt[0], 'PF_CEA', '胸水CEA')
        if x: course += x + '。'
    esr = labsets(p, 'esr')
    if esr:
        x = R.lab(esr[0], 'ESR', r.choice(['血沉', 'ESR']))
        if x: course += x + '。'
    if p['scope']:
        course += '行' + R.proc('内科胸腔镜检查') + '及' + R.proc('胸膜活检术') + '，'
        pathtxt = {'adeno': ('腺癌', '（%s侧壁层胸膜）转移性腺癌，免疫组化：TTF-1(+)，NapsinA(+)，CK7(+)，CK20(-)；EGFR 19外显子缺失突变'),
                   'meso': ('恶性间皮瘤', '（%s侧壁层胸膜）恶性间皮瘤（上皮样型），Calretinin(+)，WT-1(+)，D2-40(+)'),
                   'breast': ('转移性乳腺癌', '（%s侧胸膜）转移性癌，符合乳腺来源，GATA3(+)，ER(+)，PR(+)，HER-2(1+)'),
                   'squam': ('鳞状细胞癌', '（%s侧胸膜）鳞状细胞癌，p40(+)，CK5/6(+)'),
                   'tb': ('肉芽肿性炎', '（%s侧壁层胸膜）肉芽肿性炎伴干酪样坏死，抗酸染色(+)')}.get(p['aet'])
        if pathtxt:
            course += '病理：' + R.path(pathtxt[0], pathtxt[1] % p['side']) + '。'
    elif p['aet'] in ('sclc', 'adeno'):
        course += '胸水脱落细胞学：' + R.path('恶性肿瘤细胞', r.choice(['找到恶性肿瘤细胞', '见癌细胞，倾向小细胞癌' if p['aet'] == 'sclc' else '找到腺癌细胞'])) + '。'
    if p['icu']:
        course += '%s因病情加重转入ICU，%s转回普通病房。' % (d_(p['icu_in'], s), d_(p['icu_out'], s))
    course += '予' + '、'.join(R.med(m) for m in meds[:3]) + '等治疗，症状好转。'
    R.sec('诊疗经过', course)
    final = {'adeno': [('肺腺癌', '%s肺腺癌（cT2aN2M1a IVA期，EGFR 19del）' % p['side'].replace('双', '右')), ('恶性胸腔积液', None)],
             'tb': [('结核性胸膜炎', None), ('%s侧胸腔积液' % p['side'], None)],
             'empyema': [('脓胸', '%s侧脓胸' % p['side']), ('社区获得性肺炎', None)],
             'hf': [('慢性心力衰竭', '慢性心力衰竭急性加重'), ('心功能Ⅳ级', '心功能Ⅳ级（NYHA分级）'), ('双侧胸腔积液', None)],
             'meso': [('恶性胸膜间皮瘤', '恶性胸膜间皮瘤（上皮样型）'), ('恶性胸腔积液', None)],
             'breast': [('乳腺癌胸膜转移', '左乳腺癌术后胸膜转移'), ('恶性胸腔积液', None)],
             'squam': [('肺鳞状细胞癌', None), ('恶性胸腔积液', None)],
             'sclc': [('小细胞肺癌', '小细胞肺癌（广泛期）'), ('恶性胸腔积液', None)]}[p['aet']]
    if p['icu']:
        final.append({'empyema': ('感染性休克', None), 'hf': ('Ⅰ型呼吸衰竭', None), 'adeno': ('Ⅰ型呼吸衰竭', None),
                      'tb': ('药物性肝损伤', None)}.get(p['aet'], ('呼吸衰竭', None)))
    final += [(c_, None) for c_, _ in p['comorb']]
    R.sec('出院诊断', '\n'.join('%d.%s' % (i + 1, R.dx(n, pr_)) for i, (n, pr_) in enumerate(final)))
    if p['allergy'] and r.random() < 0.7:
        R.sec('药物过敏', R.allergy(p['allergy'][0], p['allergy'][1][0]))
    dis = [m for m in meds if MEDS[m][3] == 'po'] + [m for m in com]
    if dis:
        R.sec('出院带药', '\n'.join('%d. %s' % (i + 1, R.med(m)) for i, m in enumerate(dis)))
    R.sec('出院医嘱', '注意休息，%s后门诊复查%s。' % (r.choice(['2周', '1月', '3周']), r.choice(['血常规、肝肾功能', '胸部CT', '胸水B超'])))
    return R


def records_for(p):
    out = [admission_note(p)]
    if p['rng'].random() < 0.8 or p['drain']:
        out.append(progress_note(p))
    if p['scope']:
        out.append(anesthesia_record(p))
    if p['icu']:
        out.append(icu_transfer(p))
    out.append(discharge_summary(p))
    return out
