# -*- coding: utf-8 -*-
"""Held-out set — lab report rendering.  Six layouts NOT used in the tuning set:
 L1 bordered grid, A4 portrait, LIS code column, flag column ↑/↓, ref "3.50-9.50"
 L2 two columns side by side, unbordered, A5 landscape, flag appended to the result "12.35 H", ref "3.5~9.5" / "<5.0"
 L3 units inside the item cell "白细胞计数 WBC (10^9/L)", no unit column, arrow glued to the value "12.35↑", ref "(3.5-9.5)"
 L4 three bands across an A4 landscape page, 7.5 pt, outer frame only, H/L column, ref "3.5--9.5" / "≤5.0"
 L5 blood-gas analyser printout (narrow receipt page), LIS codes only (pH, pCO2, pO2, sO2, cHCO3-, BE(B), cLac), "[7.350 - 7.450]"
 L6 three-line table, A5 portrait, status words 偏高/偏低, full-width tilde "3.50～9.50", sex-specific "男:57～111"
All SYNTHETIC."""
import zlib
from concepts import C, PANELS
from render_util import T, line, rect, PAGE

SPEC_CODE = {'全血': 'wholeBlood', '血清': 'serum', '血浆': 'plasma', '胸水': 'pleuralFluid', '动脉血': 'arterialBlood'}


def pick(seq, *salt):
    return seq[zlib.crc32('|'.join(map(str, salt)).encode()) % len(seq)]


def fmt(v, dec):
    if dec is None: return str(v)
    return ('%.' + str(dec) + 'f') % v


def ref_of(c, sex):
    if c['ref'] is None or isinstance(c['ref'], str): return None
    return c['ref_f'] if (sex == 'F' and c['ref_f']) else c['ref']


def ref_text(c, sex, style):
    if isinstance(c['ref'], str): return c['ref']
    r = ref_of(c, sex)
    if r is None: return ''
    lo, hi = r
    d = c['dec'] if c['dec'] is not None else 1
    if style == 'L1': return '%s-%s' % (fmt(lo, d), fmt(hi, d))
    if style == 'L2': return ('<%s' % fmt(hi, max(d - 1, 0) if d > 1 else d)) if lo == 0 else '%s~%s' % (fmt(lo, max(d - 1, 0) if d > 1 else d), fmt(hi, max(d - 1, 0) if d > 1 else d))
    if style == 'L3': return '(%g-%g)' % (lo, hi)
    if style == 'L4': return ('≤%s' % fmt(hi, 1 if d else 0)) if lo == 0 else '%s--%s' % (fmt(lo, 1 if d else 0), fmt(hi, 1 if d else 0))
    if style == 'L5': return '[%s - %s]' % (fmt(lo, d), fmt(hi, d))
    if style == 'L6':
        s = ('<%g' % hi) if lo == 0 else '%s～%s' % (fmt(lo, d), fmt(hi, d))
        if c['ref_f']: s = ('男:' if sex == 'M' else '女:') + s
        return s
    return '%g-%g' % (lo, hi)


CENSOR = {'PCT': ('<', 0.05), 'CEA': ('<', 1.0), 'PF_CEA': ('<', 1.0), 'DD': ('<', 0.22), 'NTBNP': ('>', 35000), 'CA199': ('<', 2.0)}


def row_gold(p, ls, key, style, hosp):
    """Printed strings + gold for one result row."""
    c = C[key]
    kind, v = ls['vals'][key]
    sex = p['sex']
    name = pick(c['names'], hosp, key)
    code = pick(c['codes'], hosp, key, 'code')
    if style == 'L5':   # analyser prints its own codes
        code = {'PH': 'pH', 'PCO2': 'pCO2', 'PO2': 'pO2', 'SAO2': 'sO2', 'HCO3': 'cHCO3-', 'BE': 'BE(B)', 'LAC': 'cLac'}[key]
    unit = pick(c['units'], hosp, key, 'unit')
    g = dict(concept=key, app_item_id=c['app'], printed_name=name, printed_code=code, unit=unit,
             specimen=c['spec'], ref_printed=ref_text(c, sex, style), flag=None, flag_printed='')
    r = ref_of(c, sex)
    g['ref_low'], g['ref_high'] = (r if r else (None, None))
    if kind == 'missing':
        g.update(value_raw=v, value_num=None, comparator='', value_kind='missing')
        return g
    if kind == 'qual':
        g.update(value_raw=v, value_num=None, comparator='', value_kind='qualitative')
        return g
    s = fmt(v, c['dec'])
    num = float(s)
    cmp = ''
    if key in CENSOR and pick([True, True, False], hosp, key, 'cens'):
        op, lim = CENSOR[key]
        if (op == '<' and num < lim) or (op == '>' and num > lim):
            cmp = op; num = lim; s = op + fmt(lim, c['dec'])
    g.update(value_raw=s, value_num=num, comparator=cmp, value_kind='censored' if cmp else 'numeric')
    if r:
        lo, hi = r
        if num > hi: g['flag'] = 'H'
        elif num < lo and lo > 0: g['flag'] = 'L'
    sym = {'L1': ('↑', '↓'), 'L2': ('H', 'L'), 'L3': ('↑', '↓'), 'L4': ('H', 'L'), 'L5': ('↑', '↓'), 'L6': ('偏高', '偏低')}[style]
    if g['flag']: g['flag_printed'] = sym[0] if g['flag'] == 'H' else sym[1]
    return g


def tfmt(t, style):
    if style in ('L1', 'L5'): return t.strftime('%Y-%m-%d %H:%M')
    if style == 'L2': return t.strftime('%Y/%m/%d %H:%M:%S')
    if style == 'L3': return t.strftime('%Y年%m月%d日 %H:%M')
    if style == 'L4': return '%d-%d-%d %d:%02d' % (t.year, t.month, t.day, t.hour, t.minute)
    return t.strftime('%Y.%m.%d %H:%M')


def header_info(p, ls, title):
    dept = '重症医学科' if ls['icu'] else pick(['呼吸与危重症医学科', '呼吸内科', '呼吸科病区'], p['hospital']['code'])
    return dict(name=p['name'], sex='男' if p['sex'] == 'M' else '女', age='%d岁' % p['age'], mrn=p['mrn'], dept=dept,
                bed=p['bed'], spec=PANELS[ls['panel']]['spec'], no=ls['no'], title=title, dx='胸腔积液')


FOOT = '合成测试数据（SYNTHETIC · held-out · 非真实病历）'


def draw_lab(c, p, ls, style, font, hosp_name, page_no, pages):
    """Draw one report page.  Returns gold rows."""
    panel = PANELS[ls['panel']]
    title = pick(panel['title'], p['hospital']['code'], ls['panel'])
    h = header_info(p, ls, title)
    rows = [row_gold(p, ls, k, style, p['hospital']['code']) for k in panel['items']]
    W, H = c._pagesize
    st = lambda t: tfmt(t, style)
    if style == 'L1':
        T(c, W / 2, H - 50, hosp_name, font, 16, center=True)
        T(c, W / 2, H - 72, '检验报告单', font, 13, center=True)
        x0, y = 40, H - 100
        cells = [['姓名', h['name'], '性别', h['sex'], '年龄', h['age'], '病案号', h['mrn']],
                 ['科室', h['dept'], '床号', h['bed'], '标本类型', h['spec'], '标本编号', h['no']],
                 ['送检医生', '医师' + pick('甲乙丙丁', p['pid']), '临床诊断', h['dx'], '检验项目', title, '', '']]
        cw = [52, 78, 52, 40, 52, 60, 52, 129]
        for row in cells:
            x = x0
            for i, s in enumerate(row):
                rect(c, x, y - 16, cw[i], 16)
                if s: T(c, x + 3, y - 12, s, font, 8.5)
                x += cw[i]
            y -= 16
        y -= 14
        cols = [('序号', 30), ('代号', 62), ('项目名称', 140), ('结果', 66), ('提示', 30), ('单位', 70), ('参考区间', 117)]
        x = x0
        for name, w in cols:
            rect(c, x, y - 17, w, 17); T(c, x + 3, y - 12, name, font, 9); x += w
        y -= 17
        for i, g in enumerate(rows):
            vals = [str(i + 1), g['printed_code'], g['printed_name'], g['value_raw'], g['flag_printed'], g['unit'], g['ref_printed']]
            x = x0
            for (name, w), s in zip(cols, vals):
                rect(c, x, y - 16, w, 16)
                if s: T(c, x + 3, y - 12, s, font, 9)
                x += w
            y -= 16
        y -= 20
        T(c, x0, y, '采样时间：' + st(ls['at']) + '    接收时间：' + st(ls['received']) + '    报告时间：' + st(ls['reported']), font, 8.5)
        T(c, x0, y - 16, '检验者：检验员' + pick('ABCD', p['pid']) + '        审核者：主管技师' + pick('EFGH', p['pid']), font, 8.5)
        T(c, x0, 40, '本报告仅对所检标本负责。  ' + FOOT + '   第%d页/共%d页' % (page_no, pages), font, 7.5)
    elif style == 'L2':
        T(c, W / 2, H - 30, hosp_name, font, 13, center=True)
        T(c, W / 2, H - 48, '检 验 报 告 单', font, 11, center=True)
        T(c, 25, H - 68, '姓名：%s   性别：%s   年龄：%s   住院号：%s   科别：%s   床号：%s' % (h['name'], h['sex'], h['age'], h['mrn'], h['dept'], h['bed']), font, 8)
        T(c, 25, H - 81, '标本：%s   条码号：%s   申请项目：%s   临床诊断：%s' % (h['spec'], h['no'], title, h['dx']), font, 8)
        line(c, 20, H - 88, W - 20, H - 88, 0.8)
        half = (len(rows) + 1) // 2
        for side, chunk in enumerate([rows[:half], rows[half:]]):
            x0 = 25 + side * 282
            y = H - 102
            for name, dx in (('项目名称', 0), ('结果', 112), ('参考值', 172), ('单位', 232)):
                T(c, x0 + dx, y, name, font, 8)
            line(c, x0 - 3, y - 4, x0 + 272, y - 4, 0.4)
            y -= 16
            for g in chunk:
                T(c, x0, y, g['printed_name'], font, 8)
                T(c, x0 + 112, y, g['value_raw'] + (' ' + g['flag_printed'] if g['flag_printed'] else ''), font, 8)
                if g['ref_printed']: T(c, x0 + 172, y, g['ref_printed'], font, 8)
                if g['unit']: T(c, x0 + 232, y, g['unit'], font, 8)
                y -= 14
        line(c, 20, 62, W - 20, 62, 0.8)
        T(c, 25, 50, '采集：%s   接收：%s   报告：%s   检验：检验员%s  审核：%s' % (st(ls['at']), st(ls['received']), st(ls['reported']),
                                                               pick('ABCD', p['pid']), pick('EFGH', p['pid'])), font, 7.5)
        T(c, 25, 36, FOOT, font, 7)
    elif style == 'L3':
        rect(c, 40, H - 112, W - 80, 80)
        T(c, 52, H - 52, hosp_name + '  检验科', font, 14)
        T(c, 52, H - 72, '%s 报告' % title, font, 11)
        T(c, 52, H - 90, '姓 名：%s    性 别：%s    年 龄：%s    住院号：%s' % (h['name'], h['sex'], h['age'], h['mrn']), font, 9)
        T(c, 52, H - 104, '科 室：%s    床 号：%s    样本：%s    样本号：%s' % (h['dept'], h['bed'], h['spec'], h['no']), font, 9)
        y = H - 140
        for name, x in (('项目', 52), ('结果', 300), ('参考范围', 400)):
            T(c, x, y, name, font, 10)
        line(c, 40, y - 6, W - 40, y - 6, 0.6)
        y -= 22
        for g in rows:
            label = g['printed_name'] + ' ' + g['printed_code'] + ((' (%s)' % g['unit']) if g['unit'] else '')
            T(c, 52, y, label, font, 9.5)
            T(c, 300, y, g['value_raw'] + g['flag_printed'], font, 9.5)
            if g['ref_printed']: T(c, 400, y, g['ref_printed'], font, 9.5)
            y -= 18
        line(c, 40, y + 6, W - 40, y + 6, 0.6)
        T(c, 52, y - 14, '标本采集时间：' + st(ls['at']), font, 9)
        T(c, 52, y - 30, '标本接收时间：' + st(ls['received']) + '      报告发布时间：' + st(ls['reported']), font, 9)
        T(c, 52, 42, FOOT + '   %d/%d' % (page_no, pages), font, 7.5)
    elif style == 'L4':
        T(c, 40, H - 40, hosp_name + '  检验报告', font, 13)
        T(c, W - 40, H - 40, title, font, 11, right=True)
        T(c, 40, H - 60, '姓名 %s  性别 %s  年龄 %s  住院号 %s  科室 %s  床号 %s  标本 %s  编号 %s' % (
            h['name'], h['sex'], h['age'], h['mrn'], h['dept'], h['bed'], h['spec'], h['no']), font, 8)
        rect(c, 30, 90, W - 60, H - 165, 1.0)
        n = len(rows)
        per = max(1, -(-n // 3)) if n > 4 else n
        for b in range(3):
            chunk = rows[b * per:(b + 1) * per]
            if not chunk: break
            x0 = 38 + b * 262
            y = H - 92
            for name, dx in (('代号', 0), ('项目', 44), ('结果', 128), ('', 172), ('单位', 186), ('参考', 222)):
                if name: T(c, x0 + dx, y, name, font, 7.5)
            y -= 14
            for g in chunk:
                T(c, x0, y, g['printed_code'], font, 7.5)
                T(c, x0 + 44, y, g['printed_name'], font, 7.5)
                T(c, x0 + 128, y, g['value_raw'], font, 7.5)
                if g['flag_printed']: T(c, x0 + 172, y, g['flag_printed'], font, 7.5)
                if g['unit']: T(c, x0 + 186, y, g['unit'], font, 7.5)
                if g['ref_printed']: T(c, x0 + 222, y, g['ref_printed'], font, 7.5)
                y -= 13
        T(c, 40, 72, '采样 %s   接收 %s   报告 %s' % (st(ls['at']), st(ls['received']), st(ls['reported'])), font, 8)
        T(c, 40, 56, '检验者 检验员%s   审核者 %s   %s' % (pick('ABCD', p['pid']), pick('EFGH', p['pid']), FOOT), font, 7.5)
    elif style == 'L5':
        T(c, W / 2, H - 30, '动脉血气分析报告', font, 11, center=True)
        T(c, W / 2, H - 45, '血气分析仪（合成样例）  ' + hosp_name, font, 7, center=True)
        y = H - 66
        for s in ('患者：%s  %s  %s' % (h['name'], h['sex'], h['age']), 'ID：%s   科室：%s' % (h['mrn'], h['dept']),
                  '样本类型：动脉血    样本号：%s' % h['no'][-6:], '测定时间：%s' % st(ls['at']), '体温 37.0 ℃    FiO2 %d %%' % pick([21, 29, 33, 40, 45, 50], ls['no'])):
            T(c, 14, y, s, font, 7.5); y -= 12
        line(c, 10, y + 4, W - 10, y + 4, 0.5)
        y -= 8
        T(c, 14, y, '测量值（37.0 ℃）', font, 8); y -= 14
        for g in rows:
            T(c, 14, y, g['printed_code'], font, 8.5)
            T(c, 70, y, g['value_raw'], font, 8.5)
            if g['unit']: T(c, 112, y, g['unit'], font, 7.5)
            if g['flag_printed']: T(c, 150, y, g['flag_printed'], font, 8.5)
            T(c, 164, y, g['ref_printed'], font, 7)
            y -= 14
        line(c, 10, y + 4, W - 10, y + 4, 0.5)
        T(c, 14, y - 10, '报告时间：' + st(ls['reported']), font, 7)
        T(c, 14, 22, FOOT, font, 5.5)
    elif style == 'L6':
        T(c, W / 2, H - 34, hosp_name, font, 12, center=True)
        T(c, W / 2, H - 50, title + '检验报告', font, 10, center=True)
        T(c, 24, H - 68, '姓名:%s 性别:%s 年龄:%s 住院号:%s 床号:%s' % (h['name'], h['sex'], h['age'], h['mrn'], h['bed']), font, 7.5)
        T(c, 24, H - 80, '科室:%s 标本:%s 标本号:%s 诊断:%s' % (h['dept'], h['spec'], h['no'], h['dx']), font, 7.5)
        line(c, 20, H - 87, W - 20, H - 87, 1.4)
        y = H - 99
        cols = (('检验项目', 0), ('英文', 96), ('结果', 146), ('单位', 196), ('参考范围', 246), ('状态', 334))
        for name, dx in cols: T(c, 24 + dx, y, name, font, 7.5)
        line(c, 20, y - 4, W - 20, y - 4, 0.5)
        y -= 15
        for g in rows:
            for s, (_, dx) in zip([g['printed_name'], g['printed_code'], g['value_raw'], g['unit'], g['ref_printed'], g['flag_printed']], cols):
                if s: T(c, 24 + dx, y, s, font, 7.5)
            y -= 12
        line(c, 20, y + 4, W - 20, y + 4, 1.4)
        T(c, 24, y - 10, '采样时间:%s  报告时间:%s' % (st(ls['at']), st(ls['reported'])), font, 7)
        T(c, 24, 26, FOOT, font, 6.5)
    for g in rows:
        g['page'] = page_no
        g['sample_at'] = ls['at'].strftime('%Y-%m-%d %H:%M')
        g['reported_at'] = ls['reported'].strftime('%Y-%m-%d %H:%M')
        g['context'] = 'table'
    return rows, dict(page=page_no, panel=ls['panel'], title=title, specimen=PANELS[ls['panel']]['spec'],
                      sample_at=ls['at'].strftime('%Y-%m-%d %H:%M'), received_at=ls['received'].strftime('%Y-%m-%d %H:%M'),
                      reported_at=ls['reported'].strftime('%Y-%m-%d %H:%M'), report_no=ls['no'], template=style)


def page_size(style):
    return {'L1': PAGE['A4'], 'L2': PAGE['A5L'], 'L3': PAGE['A4'], 'L4': PAGE['A4L'], 'L5': (260, 520), 'L6': PAGE['A5']}[style]
