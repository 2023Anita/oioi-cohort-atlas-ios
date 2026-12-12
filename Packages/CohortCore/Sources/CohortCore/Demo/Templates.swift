// OiOi Cohort Atlas · built-in study templates and the app's language list.

import Foundation

public enum AppLanguages {
    /// zh-Hans is the primary language; picker order follows this list.
    public static let all = ["zh-Hans", "en", "ja", "de", "zh-Hant"]
    public static let nativeNames: [String: String] = [
        "zh-Hans": "简体中文", "en": "English", "ja": "日本語", "de": "Deutsch", "zh-Hant": "繁體中文",
    ]
}

public enum StudyTemplates {
    public static let pleuralWangKey = "pleural_wang_v1"

    /// Analysis-ready catalog for validating the Wang score in malignant pleural effusion
    /// (Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924): five indicators derived from the fact
    /// layer around the index thoracentesis, plus demographics and the reference diagnosis.
    public static func pleuralWang(projectId: String) -> [FieldDefinition] {
        let yn = CodingTable(name: "yes_no", codes: [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")])
        let sex = CodingTable(name: "sex", codes: [Code(code: "male", label: "男", labelEn: "Male"), Code(code: "female", label: "女", labelEn: "Female")])
        let label = CodingTable(name: "final_label", codes: [Code(code: "malignant", label: "恶性", labelEn: "Malignant"),
                                                             Code(code: "nonmalignant", label: "非恶性", labelEn: "Non-malignant"),
                                                             Code(code: "indeterminate", label: "未定", labelEn: "Indeterminate")])
        var n = 1000
        func f(_ key: String, _ label: String, _ en: String, _ type: FieldType, unit: String = "", coding: CodingTable? = nil,
               req: Requirement = .required, def: String, coll: CollectionMethod, lab: Int? = nil, sp: SpecimenType? = nil,
               min: Double? = nil, max: Double? = nil, group: String) -> FieldDefinition {
            n += 1
            return FieldDefinition(projectId: projectId, key: key, fieldNumber: n, group: group, label: label, labelEn: en, type: type,
                                   unit: unit, codingTable: coding, requirement: req, definition: def, collection: coll,
                                   minValue: min, maxValue: max, labItemId: lab, specimen: sp, sortOrder: n)
        }
        return [
            f("age_years", "年龄", "Age", .integer, unit: "岁", def: "索引胸穿当日的整岁年龄。", coll: .imported, min: 0, max: 120, group: "基线"),
            f("sex", "性别", "Sex", .categorical, coding: sex, def: "病历记载的性别。", coll: .imported, group: "基线"),
            f("index_thoracentesis_date", "索引胸穿日期", "Index thoracentesis date", .datetime,
              def: "首次合格诊断性胸腔穿刺的时间（第 0 天，日期已按患者平移）。", coll: .extracted, group: "基线"),
            f("temp_max", "体温（最高）", "Body temperature (max)", .number, unit: "°C",
              def: "索引胸穿前后 3 天内最高体温。", coll: .derived, lab: ItemIDs.temperature, min: 34, max: 43, group: "Wang 评分"),
            f("esr", "血沉", "ESR", .number, unit: "mm/h", def: "索引胸穿前后 3 天内最近一次红细胞沉降率。", coll: .derived, lab: 900040, sp: .wholeBlood, min: 0, max: 150, group: "Wang 评分"),
            f("pf_ada", "胸水 ADA", "Pleural fluid ADA", .number, unit: "U/L", def: "索引胸水标本的腺苷脱氨酶活性。", coll: .derived, lab: 900010, sp: .pleuralFluid, min: 0, max: 500, group: "Wang 评分"),
            f("pf_cea", "胸水 CEA", "Pleural fluid CEA", .number, unit: "ng/mL", def: "索引胸水标本的癌胚抗原。", coll: .derived, lab: 900002, sp: .pleuralFluid, group: "Wang 评分"),
            f("serum_cea", "血清 CEA", "Serum CEA", .number, unit: "ng/mL", def: "索引胸穿前后 3 天内最近一次血清癌胚抗原，优先胸穿前。", coll: .derived, lab: 900001, sp: .serum, group: "Wang 评分"),
            f("pf_ldh", "胸水 LDH", "Pleural fluid LDH", .number, unit: "U/L", req: .recommended, def: "索引胸水标本的乳酸脱氢酶。", coll: .derived, lab: 900012, sp: .pleuralFluid, group: "补充指标"),
            f("prior_malignancy", "既往恶性肿瘤史", "Prior malignancy", .categorical, coding: yn, req: .recommended, def: "索引胸穿前已确诊的恶性肿瘤。", coll: .extracted, group: "基线"),
            f("final_label", "最终裁定", "Reference diagnosis", .categorical, coding: label, def: "按细胞学 / 病理 / 随访裁定的胸水病因。", coll: .manual, group: "参考诊断"),
            f("followup_days", "末次随访天数", "Days to last follow-up", .integer, unit: "天", req: .recommended, def: "索引胸穿至末次随访的天数。", coll: .manual, min: 0, max: 3650, group: "参考诊断"),
        ]
    }

    public static func pleuralWangRules(projectId: String) -> [DerivationRule] {
        [
            DerivationRule(projectId: projectId, targetFieldKey: "temp_max", labItemIds: [ItemIDs.temperature],
                           windowBeforeDays: 3, windowAfterDays: 3, selection: .max, decimals: 1, ruleKey: "wang.temp_max",
                           definitionText: "索引胸穿前后 3 个日历日内体温（观察表）的最高值，°F 换算为 °C。",
                           reference: "Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924", plausibleFilter: true),
            DerivationRule(projectId: projectId, targetFieldKey: "esr", labItemIds: [900040], windowBeforeDays: 3, windowAfterDays: 3, ruleKey: "wang.esr", reference: "Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924"),
            DerivationRule(projectId: projectId, targetFieldKey: "pf_ada", labItemIds: [900010], specimen: .pleuralFluid, windowBeforeDays: 1, windowAfterDays: 1, ruleKey: "wang.pf_ada", reference: "Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924"),
            DerivationRule(projectId: projectId, targetFieldKey: "pf_cea", labItemIds: [900002], specimen: .pleuralFluid, windowBeforeDays: 1, windowAfterDays: 1, ruleKey: "wang.pf_cea", reference: "Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924"),
            DerivationRule(projectId: projectId, targetFieldKey: "serum_cea", labItemIds: [900001], specimen: .serum, windowBeforeDays: 3, windowAfterDays: 3, ruleKey: "wang.serum_cea", reference: "Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924"),
            DerivationRule(projectId: projectId, targetFieldKey: "pf_ldh", labItemIds: [900012], specimen: .pleuralFluid, windowBeforeDays: 1, windowAfterDays: 1, ruleKey: "wang.pf_ldh", reference: "Wang et al., EBioMedicine 2020, doi:10.1016/j.ebiom.2020.102924"),
        ]
    }

    /// Ward-stay variables (MIMIC icustays style): ICU admitted, number of ICU stays, ICU length of stay, plus two
    /// lab variables scoped to stays — max CRP in the first 24 h of ICU and first WBC during the 呼吸科 stay.
    /// Field numbers continue after `after`.
    public static func stayVariables(projectId: String, after: Int = 1100) -> (fields: [FieldDefinition], rules: [DerivationRule]) {
        let yn = CodingTable(name: "yes_no", codes: [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")])
        var n = after
        func f(_ key: String, _ label: String, _ en: String, _ type: FieldType, unit: String = "", coding: CodingTable? = nil,
               def: String, lab: Int? = nil, min: Double? = nil, max: Double? = nil) -> FieldDefinition {
            n += 1
            return FieldDefinition(projectId: projectId, key: key, fieldNumber: n, group: "住院与 ICU", label: label, labelEn: en, type: type,
                                   unit: unit, codingTable: coding, requirement: .recommended, definition: def, collection: .derived,
                                   minValue: min, maxValue: max, labItemId: lab, sortOrder: n)
        }
        let fields = [
            f("icu_admitted", "是否入 ICU", "ICU admission", .categorical, coding: yn,
              def: "全部住院中是否有 ICU 病区停留（按转科记录）；无转科记录者为缺失。"),
            f("icu_stay_count", "ICU 住院次数", "Number of ICU stays", .integer, unit: "次", def: "ICU 病区停留的次数（每次转入算一次）。", min: 0, max: 20),
            f("icu_los_days", "ICU 住院天数", "ICU length of stay", .number, unit: "天",
              def: "各次 ICU 停留时长之和（天，保留 2 位小数）；未入 ICU 记为不适用（NA）。", min: 0, max: 365),
            f("crp_icu_24h_max", "入 ICU 24 小时内 CRP 最高值", "Max CRP, first 24 h of ICU", .number, unit: "mg/L",
              def: "首次转入 ICU 后 24 小时内 C 反应蛋白的最高值。", lab: 900042, min: 0, max: 500),
            f("wbc_resp_first", "呼吸科期间首次白细胞", "First WBC during 呼吸科 stay", .number, unit: "10^9/L",
              def: "在呼吸科病区停留期间首次白细胞计数。", lab: 900041, min: 0, max: 200),
            f("crp_icu_d1_max", "ICU 首日 CRP 最高值", "Max CRP, ICU day 1 (−6 h…+24 h)", .number, unit: "mg/L",
              def: "首次入 ICU 时间前 6 小时至后 24 小时内 C 反应蛋白最高值（MIMIC first_day_lab 窗口）。", lab: 900042, min: 0, max: 500),
            f("in_hospital_death", "院内死亡", "In-hospital death", .categorical, coding: yn,
              def: "任一次住院以死亡出院（出院去向为死亡或记录了死亡时间）；去向未知者为缺失。"),
            f("discharge_ama", "自动出院", "Discharge against medical advice", .categorical, coding: yn,
              def: "任一次住院以自动出院（离院）结束；单独统计，不并入回家。"),
        ]
        let rules = [
            DerivationRule(projectId: projectId, targetFieldKey: "icu_admitted", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, stayMeasure: .icuAdmitted, ruleKey: "icustay_detail.icu_admitted",
                           reference: "MIMIC-IV icustays (derived from transfers); mimic-code icustay_detail.sql"),
            DerivationRule(projectId: projectId, targetFieldKey: "icu_stay_count", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, stayMeasure: .icuStayCount, ruleKey: "icustay_detail.icu_stay_count",
                           reference: "MIMIC-IV icustays: consecutive ICU transfers merged into one stay"),
            DerivationRule(projectId: projectId, targetFieldKey: "icu_los_days", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, decimals: 2, stayMeasure: .icuLengthOfStayDays, ruleKey: "icustay_detail.los_icu_total",
                           reference: "MIMIC-IV icustays.los"),
            DerivationRule(projectId: projectId, targetFieldKey: "crp_icu_24h_max", labItemIds: [900042], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, selection: .max, scope: .firstHoursOfICU(24), ruleKey: "icu.crp_first24h_max"),
            DerivationRule(projectId: projectId, targetFieldKey: "wbc_resp_first", labItemIds: [900041], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, selection: .first, scope: .department("呼吸科"), ruleKey: "stay.wbc_resp_first"),
            DerivationRule(projectId: projectId, targetFieldKey: "crp_icu_d1_max", labItemIds: [900042], anchor: .icuAdmission,
                           selection: .max, ruleKey: "first_day_lab.crp_max",
                           definitionText: "首次 ICU 入科时间 −6 h 至 +24 h 内 CRP 最高值；仅有日期的结果按当天计入并标为日精度。",
                           reference: "mimic-code concepts/firstday/first_day_lab.sql", windowUnit: .hour, windowBeforeHours: 6,
                           windowAfterHours: 24, plausibleFilter: true),
            DerivationRule(projectId: projectId, targetFieldKey: "in_hospital_death", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, stayMeasure: .inHospitalDeath, ruleKey: "outcome.in_hospital_death",
                           reference: "MIMIC-IV admissions.hospital_expire_flag"),
            DerivationRule(projectId: projectId, targetFieldKey: "discharge_ama", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                           windowAfterDays: nil, stayMeasure: .dischargeAgainstAdvice, ruleKey: "outcome.discharge_ama",
                           reference: "MIMIC-IV admissions.discharge_location (AGAINST ADVICE)"),
        ]
        return (fields, rules)
    }

    public static let pleuralWangQC = QCConfig(
        logic: [LogicRule(ifField: "final_label", equals: "malignant", thenField: "followup_days", expect: .present)],
        temporal: [], lowConfidence: 0.8)
}
