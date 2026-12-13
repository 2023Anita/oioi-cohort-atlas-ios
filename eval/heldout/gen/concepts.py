# -*- coding: utf-8 -*-
"""Held-out synthetic set (HO-xxx) — concept table.  Independent of work/synth-tools (tuning set).

Each concept: key, Chinese names (variants as different LIS systems print them), codes (LIS item codes),
unit (as printed, variants), reference (low, high) — may be sex-specific, decimals, app dictionary id (target
vocabulary of the app, None when the app has no item), specimen, and a value model (mean, sd, lo, hi) with
per-aetiology overrides.  Values are SYNTHETIC."""

# specimen codes: serum / wholeBlood / plasma / pleuralFluid / arterialBlood
C = {}


def concept(key, names, codes, units, ref, dec, app, spec, model, qual=None, ref_f=None, alt=None):
    C[key] = dict(key=key, names=names, codes=codes, units=units, ref=ref, ref_f=ref_f, dec=dec, app=app,
                  spec=spec, model=model, qual=qual, alt=alt or {})


# ---- blood count (whole blood)
concept('WBC', ['白细胞计数', '白细胞', 'WBC计数'], ['WBC'], ['10^9/L', '×10^9/L', '10*9/L'], (3.5, 9.5), 2, 900041, 'wholeBlood',
        (7.2, 2.2, 2.1, 25.0), alt={'empyema': (16.5, 4.0), 'icu': (14.0, 5.0), 'tb': (6.4, 1.6)})
concept('NEUT%', ['中性粒细胞百分比', '中性粒细胞比率', '中性粒细胞%'], ['NEUT%', 'NE%', 'GRA%'], ['%'], (40, 75), 1, None, 'wholeBlood',
        (64, 9, 35, 95), alt={'empyema': (86, 5), 'icu': (85, 6)})
concept('LYMPH%', ['淋巴细胞百分比', '淋巴细胞比率', '淋巴细胞%'], ['LYMPH%', 'LY%', 'LYM%'], ['%'], (20, 50), 1, 900043, 'wholeBlood',
        (24, 8, 3, 55), alt={'empyema': (8, 3), 'icu': (7, 3)})
concept('MONO%', ['单核细胞百分比', '单核细胞比率', '单核细胞%'], ['MONO%', 'MO%', 'MON%'], ['%'], (3, 10), 1, 900044, 'wholeBlood',
        (7.0, 2.0, 1.0, 16))
concept('EOS%', ['嗜酸性粒细胞百分比', '嗜酸细胞比率'], ['EOS%', 'EO%'], ['%'], (0.4, 8.0), 1, None, 'wholeBlood', (2.0, 1.3, 0.0, 9))
concept('BASO%', ['嗜碱性粒细胞百分比', '嗜碱细胞比率'], ['BASO%', 'BA%'], ['%'], (0.0, 1.0), 1, None, 'wholeBlood', (0.4, 0.2, 0.0, 1.5))
concept('NEUT#', ['中性粒细胞绝对值', '中性粒细胞数'], ['NEUT#', 'NE#'], ['10^9/L', '×10^9/L'], (1.8, 6.3), 2, None, 'wholeBlood',
        (4.6, 1.8, 0.8, 22), alt={'empyema': (14.0, 3.5), 'icu': (12.0, 4.0)})
concept('LYMPH#', ['淋巴细胞绝对值', '淋巴细胞数'], ['LYMPH#', 'LY#'], ['10^9/L', '×10^9/L'], (1.1, 3.2), 2, None, 'wholeBlood',
        (1.5, 0.5, 0.2, 3.8))
concept('RBC', ['红细胞计数', '红细胞'], ['RBC'], ['10^12/L', '×10^12/L'], (4.3, 5.8), 2, None, 'wholeBlood', (4.3, 0.5, 2.6, 5.9),
        ref_f=(3.8, 5.1))
concept('HGB', ['血红蛋白', '血红蛋白浓度'], ['HGB', 'Hb'], ['g/L'], (130, 175), 0, None, 'wholeBlood', (128, 17, 72, 170),
        ref_f=(115, 150))
concept('HCT', ['红细胞压积', '红细胞比积'], ['HCT'], ['%', 'L/L'], (40, 50), 1, None, 'wholeBlood', (39, 5, 22, 52), ref_f=(35, 45))
concept('MCV', ['平均红细胞体积'], ['MCV'], ['fL', 'fl'], (82, 100), 1, None, 'wholeBlood', (90, 5, 70, 105))
concept('PLT', ['血小板计数', '血小板'], ['PLT'], ['10^9/L', '×10^9/L'], (125, 350), 0, None, 'wholeBlood', (245, 80, 40, 620))

# ---- inflammation
concept('CRP', ['C反应蛋白', 'C-反应蛋白'], ['CRP'], ['mg/L'], (0, 10), 1, 900042, 'serum', (18, 15, 0.6, 120),
        alt={'empyema': (165, 60), 'icu': (140, 60), 'tb': (42, 20), 'hf': (9, 6)})
concept('PCT', ['降钙素原'], ['PCT'], ['ng/mL', 'ng/ml'], (0, 0.05), 2, None, 'serum', (0.06, 0.04, 0.01, 0.3),
        alt={'empyema': (3.8, 2.5), 'icu': (6.5, 4.0)})
concept('ESR', ['红细胞沉降率', '血沉'], ['ESR'], ['mm/h', 'mm/1h'], (0, 15), 0, 900040, 'wholeBlood', (38, 20, 2, 120),
        ref_f=(0, 20), alt={'tb': (62, 22), 'hf': (14, 8)})

# ---- chemistry (serum)
concept('ALT', ['丙氨酸氨基转移酶', '谷丙转氨酶'], ['ALT', 'GPT'], ['U/L', 'IU/L'], (9, 50), 0, 900060, 'serum', (24, 12, 5, 260),
        ref_f=(7, 40))
concept('AST', ['天门冬氨酸氨基转移酶', '谷草转氨酶', '天冬氨酸氨基转移酶'], ['AST', 'GOT'], ['U/L', 'IU/L'], (15, 40), 0, 900061, 'serum',
        (26, 11, 8, 210), ref_f=(13, 35))
concept('TBIL', ['总胆红素'], ['TBIL', 'T-BIL'], ['μmol/L', 'umol/L'], (0, 21), 1, None, 'serum', (11, 5, 2.5, 60))
concept('TP', ['总蛋白'], ['TP'], ['g/L'], (65, 85), 1, 900015, 'serum', (66, 6, 48, 84))
concept('ALB', ['白蛋白', '清蛋白'], ['ALB'], ['g/L'], (40, 55), 1, 900018, 'serum', (35, 5, 21, 48))
concept('UREA', ['尿素', '尿素氮'], ['UREA', 'BUN'], ['mmol/L'], (3.1, 8.0), 2, None, 'serum', (5.6, 2.0, 1.8, 24))
concept('CREA', ['肌酐'], ['CREA', 'Cr', 'CRE'], ['μmol/L', 'umol/L'], (57, 111), 0, 900019, 'serum', (72, 20, 35, 320), ref_f=(41, 81),
        alt={'hf': (118, 35), 'icu': (126, 50)})
concept('GLU', ['葡萄糖', '血糖'], ['GLU'], ['mmol/L'], (3.9, 6.1), 2, 900017, 'serum', (5.8, 1.3, 3.2, 16))
concept('LDH', ['乳酸脱氢酶'], ['LDH', 'LD'], ['U/L'], (120, 250), 0, 900013, 'serum', (215, 70, 110, 900))
concept('K', ['钾'], ['K', 'K+'], ['mmol/L'], (3.5, 5.3), 2, None, 'serum', (4.0, 0.45, 2.8, 6.0))
concept('NA', ['钠'], ['Na', 'Na+'], ['mmol/L'], (137, 147), 1, None, 'serum', (138, 3.5, 124, 150))
concept('CL', ['氯'], ['Cl', 'Cl-'], ['mmol/L'], (99, 110), 1, None, 'serum', (101, 3.5, 88, 114))
concept('CA', ['钙'], ['Ca', 'CA2+'], ['mmol/L'], (2.11, 2.52), 2, None, 'serum', (2.20, 0.12, 1.8, 2.7))

# ---- tumour markers (serum)
concept('CEA', ['癌胚抗原'], ['CEA'], ['ng/mL', 'ng/ml', 'μg/L'], (0, 5), 2, 900001, 'serum', (2.4, 1.2, 0.3, 6),
        alt={'adeno': (38, 45), 'breast': (14, 10)})
concept('CA125', ['糖类抗原125', '癌抗原125', 'CA125抗原'], ['CA125', 'CA-125'], ['U/mL', 'U/ml'], (0, 35), 1, 900003, 'serum',
        (52, 40, 5, 600), alt={'meso': (180, 90), 'adeno': (160, 120), 'hf': (95, 50)})
concept('CA199', ['糖类抗原19-9', '糖类抗原199'], ['CA19-9', 'CA199'], ['U/mL'], (0, 37), 1, 900004, 'serum', (14, 9, 0.8, 90),
        alt={'adeno': (46, 40)})
concept('CYFRA', ['细胞角蛋白19片段', '细胞角质蛋白19片段'], ['CYFRA21-1', 'CYFRA211'], ['ng/mL'], (0, 3.3), 2, 900005, 'serum',
        (2.6, 1.4, 0.5, 30), alt={'squam': (12, 6), 'adeno': (5.8, 3.5)})
concept('NSE', ['神经元特异性烯醇化酶'], ['NSE'], ['ng/mL'], (0, 16.3), 2, 900006, 'serum', (12.5, 3.5, 4, 120), alt={'sclc': (68, 30)})
concept('NTBNP', ['N末端B型利钠肽原', 'N端脑钠肽前体'], ['NT-proBNP', 'NTproBNP'], ['pg/mL'], (0, 125), 0, None, 'serum',
        (160, 120, 20, 900), alt={'hf': (6200, 3500)})

# ---- pleural fluid
concept('PF_COLOR', ['颜色', '外观颜色'], ['COL'], [''], None, None, None, 'pleuralFluid', None,
        qual={'default': ['淡黄色', '黄色', '草黄色'], 'empyema': ['黄色', '黄白色'], 'adeno': ['血性', '淡红色', '黄色'],
              'meso': ['淡红色', '黄色']})
concept('PF_CLAR', ['透明度'], ['TRA'], [''], None, None, None, 'pleuralFluid', None,
        qual={'default': ['清亮', '微浑', '浑浊'], 'empyema': ['浑浊'], 'hf': ['清亮']})
concept('PF_RIV', ['李凡他试验', '黏蛋白定性', '李凡他(Rivalta)试验'], ['RIV'], [''], '阴性', None, None, 'pleuralFluid', None,
        qual={'default': ['阳性(+)', '阳性(++)', '弱阳性'], 'hf': ['阴性(-)']})
concept('PF_SG', ['比重'], ['SG'], [''], None, 3, None, 'pleuralFluid', (1.022, 0.004, 1.010, 1.030), alt={'hf': (1.012, 0.002)})
concept('PF_NC', ['有核细胞计数', '白细胞计数(胸水)', '有核细胞'], ['NC', 'WBC-BF'], ['10^6/L', '×10^6/L'], (0, 500), 0, 900030,
        'pleuralFluid', (1450, 700, 120, 4800), alt={'empyema': (24000, 9000), 'hf': (420, 160)})
concept('PF_RBC', ['红细胞计数(胸水)', '红细胞'], ['RBC-BF'], ['10^6/L', '×10^6/L'], None, 0, None, 'pleuralFluid',
        (3200, 2500, 50, 90000), alt={'adeno': (36000, 20000)})
concept('PF_LY', ['淋巴细胞百分比', '单个核细胞百分比', '淋巴细胞比例'], ['LYMPH%', 'MN%', 'LY%'], ['%'], None, 1, 900031,
        'pleuralFluid', (62, 15, 10, 96), alt={'tb': (88, 5), 'empyema': (12, 6)})
concept('PF_NE', ['中性粒细胞百分比', '多个核细胞百分比'], ['NEUT%', 'PMN%'], ['%'], None, 1, None, 'pleuralFluid', (28, 14, 2, 90),
        alt={'tb': (8, 4), 'empyema': (84, 6)})
concept('PF_TP', ['总蛋白', '蛋白定量'], ['TP'], ['g/L'], None, 1, 900014, 'pleuralFluid', (41, 7, 18, 60), alt={'hf': (21, 5)})
concept('PF_LDH', ['乳酸脱氢酶'], ['LDH'], ['U/L'], None, 0, 900012, 'pleuralFluid', (380, 200, 60, 1800),
        alt={'empyema': (2600, 1200), 'hf': (130, 40)})
concept('PF_GLU', ['葡萄糖'], ['GLU'], ['mmol/L'], None, 2, 900016, 'pleuralFluid', (5.1, 1.3, 0.3, 9), alt={'empyema': (1.1, 0.6)})
concept('PF_ADA', ['腺苷脱氨酶'], ['ADA'], ['U/L'], (0, 25), 1, 900010, 'pleuralFluid', (14, 6, 2, 40), alt={'tb': (62, 18), 'empyema': (55, 25)})
concept('PF_CL', ['氯'], ['Cl'], ['mmol/L'], None, 1, None, 'pleuralFluid', (103, 4, 90, 115))
concept('PF_CEA', ['癌胚抗原'], ['CEA'], ['ng/mL', 'ng/ml'], (0, 5), 2, 900002, 'pleuralFluid', (1.8, 1.0, 0.2, 5),
        alt={'adeno': (210, 220), 'breast': (48, 30)})
concept('PF_CA125', ['糖类抗原125'], ['CA125'], ['U/mL'], None, 1, None, 'pleuralFluid', (680, 400, 60, 5000), alt={'meso': (2600, 1200)})
concept('PF_CYFRA', ['细胞角蛋白19片段'], ['CYFRA21-1'], ['ng/mL'], None, 2, None, 'pleuralFluid', (28, 18, 2, 300),
        alt={'adeno': (140, 90), 'meso': (190, 100)})

# ---- coagulation (plasma)
concept('PT', ['凝血酶原时间'], ['PT'], ['s', '秒'], (9.4, 12.5), 1, None, 'plasma', (11.6, 1.0, 9.5, 18))
concept('INR', ['国际标准化比值'], ['INR', 'PT-INR'], [''], (0.8, 1.2), 2, None, 'plasma', (1.04, 0.09, 0.85, 1.8))
concept('APTT', ['活化部分凝血活酶时间'], ['APTT'], ['s', '秒'], (25.0, 31.3), 1, None, 'plasma', (29.5, 3.0, 22, 48))
concept('FIB', ['纤维蛋白原'], ['FIB', 'FBG'], ['g/L'], (2.0, 4.0), 2, None, 'plasma', (4.1, 1.0, 1.6, 7.8))
concept('DD', ['D-二聚体', 'D二聚体'], ['D-D', 'D-Dimer'], ['mg/L FEU', 'μg/mL FEU', 'mg/L'], (0, 0.55), 2, None, 'plasma',
        (1.2, 0.9, 0.1, 9))

# ---- arterial blood gas
concept('PH', ['酸碱度', 'pH值'], ['pH'], [''], (7.35, 7.45), 3, None, 'arterialBlood', (7.39, 0.05, 7.18, 7.55))
concept('PCO2', ['二氧化碳分压'], ['PaCO2', 'pCO2'], ['mmHg'], (35, 45), 1, None, 'arterialBlood', (41, 7, 25, 72))
concept('PO2', ['氧分压'], ['PaO2', 'pO2'], ['mmHg'], (83, 108), 1, None, 'arterialBlood', (72, 16, 45, 140))
concept('SAO2', ['血氧饱和度', '氧饱和度'], ['SaO2', 'sO2'], ['%'], (95, 98), 1, 900050, 'arterialBlood', (93.5, 3.0, 80, 99.6))
concept('HCO3', ['实际碳酸氢根', '碳酸氢根'], ['HCO3-', 'cHCO3-'], ['mmol/L'], (22, 27), 1, None, 'arterialBlood', (24, 3, 14, 34))
concept('BE', ['碱剩余', '剩余碱'], ['BE', 'BE(B)'], ['mmol/L'], (-3, 3), 1, None, 'arterialBlood', (-0.8, 3.0, -12, 8))
concept('LAC', ['乳酸'], ['Lac', 'cLac'], ['mmol/L'], (0.5, 1.6), 1, None, 'arterialBlood', (1.6, 0.9, 0.4, 8))

PANELS = {
    'cbc': dict(title=['血常规', '血细胞分析(五分类)', '全血细胞计数+五分类'], spec='全血',
                items=['WBC', 'NEUT%', 'LYMPH%', 'MONO%', 'EOS%', 'BASO%', 'NEUT#', 'LYMPH#', 'RBC', 'HGB', 'HCT', 'MCV', 'PLT']),
    'cbc_crp': dict(title=['血常规+CRP', '血细胞分析+C反应蛋白'], spec='全血',
                    items=['WBC', 'NEUT%', 'LYMPH%', 'MONO%', 'NEUT#', 'RBC', 'HGB', 'PLT', 'CRP']),
    'inflam': dict(title=['感染指标', '降钙素原+CRP'], spec='血清', items=['CRP', 'PCT']),
    'esr': dict(title=['红细胞沉降率', '血沉'], spec='全血', items=['ESR']),
    'chem': dict(title=['肝肾功能+电解质', '生化全套', '生化组合'], spec='血清',
                 items=['ALT', 'AST', 'TBIL', 'TP', 'ALB', 'UREA', 'CREA', 'GLU', 'LDH', 'K', 'NA', 'CL', 'CA']),
    'tm': dict(title=['肿瘤标志物', '肺癌相关肿瘤标志物', '肿瘤标志物组合'], spec='血清', items=['CEA', 'CA125', 'CA199', 'CYFRA', 'NSE']),
    'bnp': dict(title=['NT-proBNP', '心衰标志物'], spec='血清', items=['NTBNP']),
    'pf_rt': dict(title=['胸水常规', '胸腔积液常规', '浆膜腔积液常规'], spec='胸水',
                  items=['PF_COLOR', 'PF_CLAR', 'PF_RIV', 'PF_SG', 'PF_NC', 'PF_RBC', 'PF_LY', 'PF_NE']),
    'pf_bio': dict(title=['胸水生化', '胸腔积液生化', '浆膜腔积液生化'], spec='胸水', items=['PF_TP', 'PF_LDH', 'PF_GLU', 'PF_ADA', 'PF_CL']),
    'pf_tm': dict(title=['胸水肿瘤标志物', '胸腔积液肿瘤标志物'], spec='胸水', items=['PF_CEA', 'PF_CA125', 'PF_CYFRA']),
    'coag': dict(title=['凝血功能', '凝血四项+D-二聚体', '出凝血常规'], spec='血浆', items=['PT', 'INR', 'APTT', 'FIB', 'DD']),
    'gas': dict(title=['血气分析', '动脉血气分析'], spec='动脉血', items=['PH', 'PCO2', 'PO2', 'SAO2', 'HCO3', 'BE', 'LAC']),
}
