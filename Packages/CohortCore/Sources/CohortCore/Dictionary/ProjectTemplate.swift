// OiOi Cohort Atlas · project templates (P1 template library).
// A template is a portable study design: field catalog (with Field IDs, labels in 5 languages, coding tables,
// ranges, extraction hints), derivation rules, QC rules and optional synonyms. It holds no patient data.
// JSON schema "oioi-cohort-atlas/project-template" v1 — what "Export template" writes and "Import" reads.
// Two templates ship with the app (synthetic examples, no real hospital data): pleural effusion (Wang score +
// ward-stay variables) and a generic perioperative / anaesthesia template.

import Foundation

public struct ProjectTemplate: Codable, Sendable, Hashable, Identifiable {
    public static let schema = "oioi-cohort-atlas/project-template"
    public static let schemaVersion = 1

    public enum Source: String, Codable, Sendable, CaseIterable { case builtIn, user, imported }

    public var schema: String
    public var schemaVersion: Int
    /// Stable id ("builtin.pleural_effusion", or a new id for user templates).
    public var id: String
    /// Name in zh-Hans; `names` holds the other languages ("en", "ja", "de", "zh-Hant").
    public var name: String
    public var names: [String: String]
    public var summary: String
    public var summaries: [String: String]
    public var source: Source
    public var createdAt: Date
    public var appVersion: String
    /// Field definitions with an empty projectId; Field IDs and keys are kept as designed.
    public var fields: [FieldDefinition]
    /// Derivation rules (targetFieldKey refers to `fields`).
    public var rules: [DerivationRule]
    public var qc: QCConfig
    /// Synonyms the design relies on (added to the device's table when the template is applied).
    public var synonyms: [SynonymEntry]

    public init(id: String = NewID.make(), name: String, names: [String: String] = [:], summary: String = "",
                summaries: [String: String] = [:], source: Source = .user, createdAt: Date = Date(), appVersion: String = "",
                fields: [FieldDefinition], rules: [DerivationRule] = [], qc: QCConfig = QCConfig(), synonyms: [SynonymEntry] = []) {
        self.schema = Self.schema; self.schemaVersion = Self.schemaVersion
        self.id = id; self.name = name; self.names = names; self.summary = summary; self.summaries = summaries
        self.source = source; self.createdAt = createdAt; self.appVersion = appVersion
        self.fields = fields.map { var f = $0; f.projectId = ""; return f }
        self.rules = rules.map { var r = $0; r.projectId = ""; return r }
        self.qc = qc; self.synonyms = synonyms
    }

    enum CodingKeys: String, CodingKey {
        case schema, schemaVersion, id, name, names, summary, summaries, source, createdAt, appVersion, fields, rules, qc, synonyms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? Self.schema
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? NewID.make()
        name = try c.decode(String.self, forKey: .name)
        names = try c.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        summaries = try c.decodeIfPresent([String: String].self, forKey: .summaries) ?? [:]
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .imported
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        fields = try c.decode([FieldDefinition].self, forKey: .fields)
        rules = try c.decodeIfPresent([DerivationRule].self, forKey: .rules) ?? []
        qc = try c.decodeIfPresent(QCConfig.self, forKey: .qc) ?? QCConfig()
        synonyms = try c.decodeIfPresent([SynonymEntry].self, forKey: .synonyms) ?? []
    }

    public func displayName(_ language: String) -> String { Self.pick(name, names, language) }
    public func displaySummary(_ language: String) -> String { Self.pick(summary, summaries, language) }

    static func pick(_ zh: String, _ other: [String: String], _ language: String) -> String {
        if language.hasPrefix("zh-Hant") { return other["zh-Hant"] ?? zh }
        if language.hasPrefix("zh") { return zh }
        return other[String(language.prefix(2))] ?? other["en"] ?? zh
    }

    // MARK: JSON

    public enum TemplateError: Error, Equatable {
        case unreadable
        case wrongSchema(String)
        case newerSchema(Int)
        case noFields
        case duplicateKey(String)
        case duplicateFieldId(Int)
        case ruleForUnknownField(String)
    }

    public func json() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return (try? e.encode(self)) ?? Data()
    }

    /// Read and check a template file: right schema, at least one field, unique keys and Field IDs, rules only
    /// for fields in the template. Ids are refreshed so an import never collides with a stored row.
    public static func decode(_ data: Data) throws -> ProjectTemplate {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TemplateError.unreadable }
        if let s = obj["schema"] as? String, s != schema { throw TemplateError.wrongSchema(s) }
        if let v = obj["schemaVersion"] as? Int, v > schemaVersion { throw TemplateError.newerSchema(v) }
        guard var t = try? d.decode(ProjectTemplate.self, from: data) else { throw TemplateError.unreadable }
        try t.validate()
        t.fields = t.fields.map { var f = $0; f.id = NewID.make(); f.projectId = ""; return f }
        t.rules = t.rules.map { var r = $0; r.id = NewID.make(); r.projectId = ""; return r }
        return t
    }

    public func validate() throws {
        guard !fields.isEmpty else { throw TemplateError.noFields }
        var keys = Set<String>(), numbers = Set<Int>()
        for f in fields {
            guard keys.insert(f.key).inserted else { throw TemplateError.duplicateKey(f.key) }
            guard numbers.insert(f.fieldNumber).inserted else { throw TemplateError.duplicateFieldId(f.fieldNumber) }
        }
        for r in rules where !keys.contains(r.targetFieldKey) { throw TemplateError.ruleForUnknownField(r.targetFieldKey) }
    }

    // MARK: use

    /// Fields and rules for a new project (fresh ids, project id set, revision 1, not deprecated).
    public func instantiate(projectId: String) -> (fields: [FieldDefinition], rules: [DerivationRule], qc: QCConfig) {
        let fs = fields.enumerated().map { i, f -> FieldDefinition in
            var f = f
            f.id = NewID.make(); f.projectId = projectId; f.revision = 1; f.deprecatedAt = nil; f.deprecationNote = ""
            if f.sortOrder == 0 { f.sortOrder = i + 1 }
            return f
        }
        let rs = rules.map { r -> DerivationRule in
            var r = r
            r.id = NewID.make(); r.projectId = projectId; r.version = 1; r.createdAt = Date(); r.supersedes = nil
            return r
        }
        return (fs, rs, qc)
    }

    /// Save a project's design as a template (deprecated fields left out; no values, patients or documents).
    public static func from(name: String, summary: String = "", fields: [FieldDefinition], rules: [DerivationRule], qc: QCConfig,
                            appVersion: String = "") -> ProjectTemplate {
        let active = fields.filter { !$0.isDeprecated }
        let keys = Set(active.map(\.key))
        return ProjectTemplate(name: name, summary: summary, source: .user, appVersion: appVersion,
                               fields: active.map { var f = $0; f.revision = 1; return f },
                               rules: rules.filter { keys.contains($0.targetFieldKey) },
                               qc: QCConfig(logic: qc.logic.filter { keys.contains($0.ifField) && keys.contains($0.thenField) },
                                            temporal: qc.temporal.filter { keys.contains($0.earlierField) && keys.contains($0.laterField) },
                                            lowConfidence: qc.lowConfidence))
    }
}

/// Result of applying a template to an existing project.
public struct TemplateApplySummary: Sendable, Hashable {
    public var fieldsAdded: Int
    public var fieldsUpdated: Int
    public var fieldsUnchanged: Int
    public var rulesAdded: Int
    public var qcRulesAdded: Int
    public var synonymsAdded: Int
    public init(fieldsAdded: Int = 0, fieldsUpdated: Int = 0, fieldsUnchanged: Int = 0, rulesAdded: Int = 0, qcRulesAdded: Int = 0,
                synonymsAdded: Int = 0) {
        self.fieldsAdded = fieldsAdded; self.fieldsUpdated = fieldsUpdated; self.fieldsUnchanged = fieldsUnchanged
        self.rulesAdded = rulesAdded; self.qcRulesAdded = qcRulesAdded; self.synonymsAdded = synonymsAdded
    }
}

// MARK: - Bundled templates

public enum TemplateLibrary {
    public static let pleuralId = "builtin.pleural_effusion"
    public static let periopId = "builtin.periop_anesthesia"

    public static var builtIn: [ProjectTemplate] { [pleuralEffusion, perioperative] }

    public static func builtIn(id: String) -> ProjectTemplate? { builtIn.first { $0.id == id } }

    /// Pleural effusion (synthetic example): the Wang-score catalog + ward-stay / outcome variables.
    public static var pleuralEffusion: ProjectTemplate {
        let wang = StudyTemplates.pleuralWang(projectId: "")
        let stay = StudyTemplates.stayVariables(projectId: "", after: 1100)
        let fields = (wang + stay.fields).map(withLabels)
        return ProjectTemplate(
            id: pleuralId, name: "胸腔积液（合成示例）",
            names: ["en": "Pleural effusion (synthetic example)", "ja": "胸水（合成サンプル）", "de": "Pleuraerguss (synthetisches Beispiel)",
                    "zh-Hant": "胸腔積液（合成範例）"],
            summary: "Wang 评分验证所需的 12 个变量（胸水 ADA / CEA、血清 CEA、血沉、体温等，按索引胸穿派生）+ 住院 / ICU / 结局变量。示例设计，不含任何患者数据。",
            summaries: ["en": "The 12 variables for validating the Wang score (pleural ADA / CEA, serum CEA, ESR, temperature …, derived around the index thoracentesis) plus admission / ICU / outcome variables. Example design, no patient data.",
                        "ja": "Wang スコア検証用の 12 変数（胸水 ADA／CEA、血清 CEA、赤沈、体温など。指標胸腔穿刺を基準に派生）＋入院・ICU・転帰変数。設計例で、患者データは含みません。",
                        "de": "Die 12 Variablen zur Validierung des Wang-Scores (Pleura-ADA / -CEA, Serum-CEA, BSG, Temperatur …, um die Index-Pleurapunktion abgeleitet) plus Aufnahme-, ICU- und Outcome-Variablen. Beispieldesign ohne Patientendaten.",
                        "zh-Hant": "Wang 評分驗證所需的 12 個變量（胸水 ADA／CEA、血清 CEA、血沉、體溫等，按索引胸穿派生）＋住院／ICU／結局變量。範例設計，不含任何患者資料。"],
            source: .builtIn, createdAt: Date(timeIntervalSince1970: 1_797_120_000),
            fields: fields, rules: StudyTemplates.pleuralWangRules(projectId: "") + stay.rules, qc: StudyTemplates.pleuralWangQC)
    }

    /// Generic perioperative / anaesthesia template: ASA, surgery and anaesthesia, intra-operative events, pre-op
    /// labs derived around the index operation, post-op complications and outcomes.
    public static var perioperative: ProjectTemplate {
        let yn = CodingTable(name: "yes_no", codes: [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")])
        let sex = CodingTable(name: "sex", codes: [Code(code: "male", label: "男", labelEn: "Male"), Code(code: "female", label: "女", labelEn: "Female")])
        let asa = CodingTable(name: "asa_class", codes: (1...6).map { Code(code: "\($0)", label: "ASA \(romans[$0 - 1])", labelEn: "ASA \(romans[$0 - 1])") })
        let anesthesia = CodingTable(name: "anesthesia_type", codes: [
            Code(code: "GA", label: "全身麻醉", labelEn: "General"), Code(code: "RA", label: "椎管内 / 区域阻滞", labelEn: "Neuraxial / regional"),
            Code(code: "CGRA", label: "全麻复合区域阻滞", labelEn: "General + regional"), Code(code: "MAC", label: "监测麻醉 / 镇静", labelEn: "Monitored anaesthesia care / sedation"),
            Code(code: "LA", label: "局部麻醉", labelEn: "Local")])
        let airway = CodingTable(name: "airway", codes: [
            Code(code: "ETT", label: "气管插管", labelEn: "Endotracheal tube"), Code(code: "SGA", label: "喉罩 / 声门上气道", labelEn: "Supraglottic airway"),
            Code(code: "NONE", label: "无人工气道", labelEn: "No airway device")])
        let urgency = CodingTable(name: "urgency", codes: [
            Code(code: "elective", label: "择期", labelEn: "Elective"), Code(code: "urgent", label: "限期", labelEn: "Urgent"),
            Code(code: "emergency", label: "急诊", labelEn: "Emergency")])
        let specialty = CodingTable(name: "surgical_specialty", codes: [
            Code(code: "general", label: "普外科", labelEn: "General surgery"), Code(code: "ortho", label: "骨科", labelEn: "Orthopaedics"),
            Code(code: "thoracic", label: "胸外科", labelEn: "Thoracic"), Code(code: "uro", label: "泌尿外科", labelEn: "Urology"),
            Code(code: "gyn", label: "妇科", labelEn: "Gynaecology"), Code(code: "neuro", label: "神经外科", labelEn: "Neurosurgery"),
            Code(code: "cardiac", label: "心脏外科", labelEn: "Cardiac"), Code(code: "other", label: "其他", labelEn: "Other")])
        var n = 2000
        func f(_ key: String, _ zh: String, _ en: String, _ ja: String, _ de: String, _ type: FieldType, unit: String = "",
               coding: CodingTable? = nil, req: Requirement = .recommended, def: String, hint: String = "", coll: CollectionMethod,
               lab: Int? = nil, sp: SpecimenType? = nil, min: Double? = nil, max: Double? = nil, group: String) -> FieldDefinition {
            n += 1
            var x = FieldDefinition(projectId: "", key: key, fieldNumber: n, group: group, label: zh, labelEn: en, type: type, unit: unit,
                                    codingTable: coding, requirement: req, definition: def, collection: coll, minValue: min, maxValue: max,
                                    labItemId: lab, specimen: sp, sortOrder: n - 2000, extractionHint: hint)
            x.labels = ["ja": ja, "de": de, "zh-Hant": periopHant[key] ?? zh]
            return x
        }
        let fields: [FieldDefinition] = [
            f("age_years", "年龄", "Age", "年齢", "Alter", .integer, unit: "岁", req: .required, def: "手术当日的整岁年龄。", coll: .imported, min: 0, max: 120, group: "基线"),
            f("sex", "性别", "Sex", "性別", "Geschlecht", .categorical, coding: sex, req: .required, def: "病历记载的性别。", coll: .imported, group: "基线"),
            f("bmi", "体重指数", "Body mass index", "BMI", "Body-Mass-Index", .number, unit: "kg/m2", def: "术前体重(kg) / 身高(m)²。",
              hint: "术前访视单或麻醉记录单的身高、体重", coll: .manual, min: 10, max: 80, group: "基线"),
            f("asa_class", "ASA 分级", "ASA physical status", "ASA 分類", "ASA-Klassifikation", .categorical, coding: asa, req: .required,
              def: "麻醉前评估的 ASA 身体状况分级（急诊另记在手术紧急程度）。", hint: "麻醉记录单 / 术前访视单“ASA”", coll: .extracted, group: "术前评估"),
            f("surgery_date", "手术日期", "Date of surgery", "手術日", "OP-Datum", .datetime, req: .required,
              def: "索引手术开始时间（第 0 天，日期已按患者平移）。在核对页把该手术设为索引事件，派生变量以它为锚点。", hint: "手术记录 / 麻醉记录“手术开始”", coll: .extracted, group: "手术与麻醉"),
            f("surgical_specialty", "手术专科", "Surgical specialty", "診療科", "Fachgebiet", .categorical, coding: specialty, def: "主刀科室。", coll: .manual, group: "手术与麻醉"),
            f("urgency", "手术紧急程度", "Urgency", "緊急度", "Dringlichkeit", .categorical, coding: urgency, req: .required, def: "择期、限期或急诊手术。", coll: .manual, group: "手术与麻醉"),
            f("anesthesia_type", "麻醉方式", "Anaesthesia type", "麻酔法", "Anästhesieverfahren", .categorical, coding: anesthesia, req: .required,
              def: "主要麻醉方式。", hint: "麻醉记录单“麻醉方法”", coll: .extracted, group: "手术与麻醉"),
            f("airway", "气道管理", "Airway management", "気道管理", "Atemwegssicherung", .categorical, coding: airway, req: .conditional,
              def: "全身麻醉时的人工气道。", hint: "麻醉记录单“气管插管 / 喉罩”", coll: .extracted, group: "手术与麻醉"),
            f("anesthesia_minutes", "麻醉时长", "Anaesthesia duration", "麻酔時間", "Anästhesiedauer", .integer, unit: "min",
              def: "麻醉开始至麻醉结束的分钟数。", coll: .manual, min: 0, max: 2880, group: "手术与麻醉"),
            f("surgery_minutes", "手术时长", "Surgery duration", "手術時間", "OP-Dauer", .integer, unit: "min",
              def: "切皮至缝皮的分钟数。", coll: .manual, min: 0, max: 2880, group: "手术与麻醉"),
            f("intraop_hypotension", "术中低血压", "Intra-operative hypotension", "術中低血圧", "Intraoperative Hypotonie", .categorical, coding: yn,
              def: "术中平均动脉压 < 65 mmHg 持续 ≥ 5 分钟（按项目方案可调整）。", hint: "麻醉记录单血压曲线 / 术中用血管活性药", coll: .manual, group: "术中"),
            f("blood_loss_ml", "出血量", "Estimated blood loss", "出血量", "Blutverlust", .integer, unit: "mL", def: "麻醉记录估计出血量。", coll: .extracted, min: 0, max: 20000, group: "术中"),
            f("transfusion", "术中输血", "Intra-operative transfusion", "術中輸血", "Intraoperative Transfusion", .categorical, coding: yn,
              def: "术中输注任何红细胞制品。", coll: .manual, group: "术中"),
            f("preop_creatinine", "术前肌酐", "Pre-operative creatinine", "術前クレアチニン", "Präoperatives Kreatinin", .number, unit: "μmol/L",
              def: "索引手术前 30 天内最近一次血肌酐。", coll: .derived, lab: 900019, sp: .serum, min: 5, max: 3000, group: "术前检验"),
            f("preop_albumin", "术前白蛋白", "Pre-operative albumin", "術前アルブミン", "Präoperatives Albumin", .number, unit: "g/L",
              def: "索引手术前 30 天内最近一次血清白蛋白。", coll: .derived, lab: 900018, sp: .serum, min: 5, max: 80, group: "术前检验"),
            f("preop_glucose", "术前血糖", "Pre-operative glucose", "術前血糖", "Präoperative Glukose", .number, unit: "mmol/L",
              def: "索引手术前 7 天内最近一次血糖。", coll: .derived, lab: 900017, sp: .serum, min: 0.5, max: 60, group: "术前检验"),
            f("preop_wbc", "术前白细胞", "Pre-operative WBC", "術前白血球数", "Präoperative Leukozyten", .number, unit: "10^9/L",
              def: "索引手术前 7 天内最近一次白细胞计数。", coll: .derived, lab: 900041, sp: .wholeBlood, min: 0, max: 200, group: "术前检验"),
            f("preop_alt", "术前 ALT", "Pre-operative ALT", "術前 ALT", "Präoperative ALT", .number, unit: "U/L",
              def: "索引手术前 30 天内最近一次丙氨酸氨基转移酶（谷丙转氨酶）。", coll: .derived, lab: 900060, sp: .serum, min: 0, max: 5000, group: "术前检验"),
            f("postop_crp_max", "术后 3 天 CRP 最高值", "Max CRP, POD 0–3", "術後 3 日間の CRP 最高値", "Max. CRP, POD 0–3", .number, unit: "mg/L",
              def: "索引手术当日至术后第 3 天 C 反应蛋白最高值。", coll: .derived, lab: 900042, sp: .serum, min: 0, max: 1000, group: "术后"),
            f("postop_creatinine_max", "术后 7 天肌酐最高值", "Max creatinine, POD 0–7", "術後 7 日間のクレアチニン最高値", "Max. Kreatinin, POD 0–7", .number, unit: "μmol/L",
              def: "索引手术当日至术后第 7 天血肌酐最高值（与术前肌酐比较可筛查 AKI）。", coll: .derived, lab: 900019, sp: .serum, min: 5, max: 3000, group: "术后"),
            f("ponv_24h", "术后 24 h 恶心呕吐", "PONV within 24 h", "術後 24 時間以内の悪心・嘔吐", "PONV innerhalb 24 h", .categorical, coding: yn,
              def: "术后 24 小时内出现恶心或呕吐（PONV）。", hint: "麻醉后随访记录 / 护理记录", coll: .extracted, group: "术后"),
            f("pain_nrs_max_24h", "术后 24 h 最高疼痛评分", "Max pain (NRS), first 24 h", "術後 24 時間の最大疼痛 NRS", "Max. Schmerz (NRS), 24 h", .integer,
              def: "术后 24 小时内数字评分法（0–10）最高值。", hint: "镇痛随访单 / 护理记录 NRS", coll: .extracted, min: 0, max: 10, group: "术后"),
            f("postop_delirium", "术后谵妄", "Post-operative delirium", "術後せん妄", "Postoperatives Delir", .categorical, coding: yn,
              def: "术后 7 天内经 CAM / CAM-ICU 或病程记录诊断的谵妄。", coll: .extracted, group: "术后"),
            f("icu_admitted", "是否入 ICU", "ICU admission", "ICU 入室", "ICU-Aufnahme", .categorical, coding: yn,
              def: "住院期间是否有 ICU 病区停留（按转科记录）；无转科记录者为缺失。", coll: .derived, group: "结局"),
            f("hospital_los_days", "住院天数", "Hospital length of stay", "在院日数", "Krankenhausverweildauer", .number, unit: "天",
              def: "首次住院入院至出院的天数。", coll: .derived, min: 0, max: 365, group: "结局"),
            f("in_hospital_death", "院内死亡", "In-hospital death", "院内死亡", "Krankenhaussterblichkeit", .categorical, coding: yn,
              def: "住院以死亡结束；去向未知者为缺失。", coll: .derived, group: "结局"),
        ]
        func lab(_ key: String, _ item: Int, before: Int, after: Int, _ sel: Selection, _ ruleKey: String, _ text: String) -> DerivationRule {
            DerivationRule(projectId: "", targetFieldKey: key, labItemIds: [item], specimen: nil, anchor: .indexEvent,
                           windowBeforeDays: before, windowAfterDays: after, selection: sel, ruleKey: ruleKey, definitionText: text,
                           plausibleFilter: true)
        }
        let rules: [DerivationRule] = [
            lab("preop_creatinine", 900019, before: 30, after: 0, .nearest, "periop.preop_creatinine", "索引手术前 30 天至手术当天最近一次血肌酐，优先术前。"),
            lab("preop_albumin", 900018, before: 30, after: 0, .nearest, "periop.preop_albumin", "索引手术前 30 天至手术当天最近一次白蛋白。"),
            lab("preop_glucose", 900017, before: 7, after: 0, .nearest, "periop.preop_glucose", "索引手术前 7 天至手术当天最近一次血糖。"),
            lab("preop_wbc", 900041, before: 7, after: 0, .nearest, "periop.preop_wbc", "索引手术前 7 天至手术当天最近一次白细胞计数。"),
            lab("preop_alt", 900060, before: 30, after: 0, .nearest, "periop.preop_alt", "索引手术前 30 天至手术当天最近一次 ALT。"),
            lab("postop_crp_max", 900042, before: 0, after: 3, .max, "periop.postop_crp_max", "索引手术当天至术后第 3 天 CRP 最高值。"),
            lab("postop_creatinine_max", 900019, before: 0, after: 7, .max, "periop.postop_creatinine_max", "索引手术当天至术后第 7 天血肌酐最高值。"),
            DerivationRule(projectId: "", targetFieldKey: "icu_admitted", labItemIds: [], anchor: .none, windowBeforeDays: nil, windowAfterDays: nil,
                           stayMeasure: .icuAdmitted, ruleKey: "icustay_detail.icu_admitted", reference: "MIMIC-IV icustays"),
            DerivationRule(projectId: "", targetFieldKey: "hospital_los_days", labItemIds: [], anchor: .none, windowBeforeDays: nil, windowAfterDays: nil,
                           decimals: 1, stayMeasure: .hospitalLengthOfStayDays, ruleKey: "outcome.hospital_los", reference: "MIMIC-IV admissions (los_hospital)"),
            DerivationRule(projectId: "", targetFieldKey: "in_hospital_death", labItemIds: [], anchor: .none, windowBeforeDays: nil, windowAfterDays: nil,
                           stayMeasure: .inHospitalDeath, ruleKey: "outcome.in_hospital_death", reference: "MIMIC-IV admissions.hospital_expire_flag"),
        ]
        let qc = QCConfig(logic: [LogicRule(ifField: "anesthesia_type", equals: "GA", thenField: "airway", expect: .present)],
                          temporal: [], lowConfidence: 0.8)
        return ProjectTemplate(
            id: periopId, name: "围术期 / 麻醉（通用）",
            names: ["en": "Perioperative / anaesthesia (generic)", "ja": "周術期・麻酔（汎用）", "de": "Perioperativ / Anästhesie (allgemein)",
                    "zh-Hant": "圍術期／麻醉（通用）"],
            summary: "ASA 分级、麻醉方式、术中低血压与输血、以索引手术为锚点的术前 / 术后检验（肌酐、白蛋白、血糖、白细胞、ALT、CRP）、PONV、疼痛、谵妄与住院结局。在核对页把手术设为索引事件。",
            summaries: ["en": "ASA class, anaesthesia type, intra-operative hypotension and transfusion, pre- / post-operative labs anchored on the index operation (creatinine, albumin, glucose, WBC, ALT, CRP), PONV, pain, delirium and hospital outcomes. Mark the operation as the index event on the review screen.",
                        "ja": "ASA 分類、麻酔法、術中低血圧・輸血、指標手術を基準とした術前／術後検査（クレアチニン、アルブミン、血糖、白血球、ALT、CRP）、PONV、疼痛、せん妄、入院転帰。確認画面で手術を指標イベントに設定してください。",
                        "de": "ASA-Klasse, Anästhesieverfahren, intraoperative Hypotonie und Transfusion, prä- / postoperative Laborwerte um die Index-OP (Kreatinin, Albumin, Glukose, Leukozyten, ALT, CRP), PONV, Schmerz, Delir und Krankenhaus-Outcomes. Die OP im Prüfbildschirm als Indexereignis markieren.",
                        "zh-Hant": "ASA 分級、麻醉方式、術中低血壓與輸血、以索引手術為錨點的術前／術後檢驗（肌酐、白蛋白、血糖、白血球、ALT、CRP）、PONV、疼痛、譫妄與住院結局。在核對頁把手術設為索引事件。"],
            source: .builtIn, createdAt: Date(timeIntervalSince1970: 1_797_120_000), fields: fields, rules: rules, qc: qc)
    }

    static let romans = ["I", "II", "III", "IV", "V", "VI"]

    /// ja / de / zh-Hant labels for the pleural template's fields (keyed by field key).
    static let pleuralLabels: [String: (ja: String, de: String, hant: String)] = [
        "age_years": ("年齢", "Alter", "年齡"), "sex": ("性別", "Geschlecht", "性別"),
        "index_thoracentesis_date": ("指標胸腔穿刺日", "Datum der Index-Pleurapunktion", "索引胸穿日期"),
        "temp_max": ("体温（最高）", "Körpertemperatur (max.)", "體溫（最高）"), "esr": ("赤沈", "BSG", "血沉"),
        "pf_ada": ("胸水 ADA", "Pleura-ADA", "胸水 ADA"), "pf_cea": ("胸水 CEA", "Pleura-CEA", "胸水 CEA"),
        "serum_cea": ("血清 CEA", "Serum-CEA", "血清 CEA"), "pf_ldh": ("胸水 LDH", "Pleura-LDH", "胸水 LDH"),
        "prior_malignancy": ("悪性腫瘍の既往", "Frühere Malignität", "既往惡性腫瘤史"),
        "final_label": ("最終判定", "Referenzdiagnose", "最終裁定"), "followup_days": ("最終追跡までの日数", "Tage bis zur letzten Nachbeobachtung", "末次隨訪天數"),
        "icu_admitted": ("ICU 入室", "ICU-Aufnahme", "是否入 ICU"), "icu_stay_count": ("ICU 入室回数", "Anzahl ICU-Aufenthalte", "ICU 住院次數"),
        "icu_los_days": ("ICU 在室日数", "ICU-Verweildauer", "ICU 住院天數"),
        "crp_icu_24h_max": ("ICU 入室 24 時間以内の CRP 最高値", "Max. CRP, erste 24 h ICU", "入 ICU 24 小時內 CRP 最高值"),
        "wbc_resp_first": ("呼吸器科滞在中の初回白血球数", "Erste Leukozyten auf der Pneumologie", "呼吸科期間首次白血球"),
        "crp_icu_d1_max": ("ICU 初日の CRP 最高値", "Max. CRP, ICU-Tag 1", "ICU 首日 CRP 最高值"),
        "in_hospital_death": ("院内死亡", "Krankenhaussterblichkeit", "院內死亡"), "discharge_ama": ("自己退院", "Entlassung gegen ärztlichen Rat", "自動出院"),
    ]

    static func withLabels(_ f: FieldDefinition) -> FieldDefinition {
        var f = f
        if let l = pleuralLabels[f.key] { f.labels = ["ja": l.ja, "de": l.de, "zh-Hant": l.hant] }
        return f
    }

    /// zh-Hant labels of the perioperative template (OpenCC s2t, generated with tools/fill_zh_hant.py rules).
    static let periopHant: [String: String] = [
        "age_years": "年齡",
        "sex": "性別",
        "bmi": "體重指數",
        "asa_class": "ASA 分級",
        "surgery_date": "手術日期",
        "surgical_specialty": "手術專科",
        "urgency": "手術緊急程度",
        "anesthesia_type": "麻醉方式",
        "airway": "氣道管理",
        "anesthesia_minutes": "麻醉時長",
        "surgery_minutes": "手術時長",
        "intraop_hypotension": "術中低血壓",
        "blood_loss_ml": "出血量",
        "transfusion": "術中輸血",
        "preop_creatinine": "術前肌酐",
        "preop_albumin": "術前白蛋白",
        "preop_glucose": "術前血糖",
        "preop_wbc": "術前白細胞",
        "preop_alt": "術前 ALT",
        "postop_crp_max": "術後 3 天 CRP 最高值",
        "postop_creatinine_max": "術後 7 天肌酐最高值",
        "ponv_24h": "術後 24 h 噁心嘔吐",
        "pain_nrs_max_24h": "術後 24 h 最高疼痛評分",
        "postop_delirium": "術後譫妄",
        "icu_admitted": "是否入 ICU",
        "hospital_los_days": "住院天數",
        "in_hospital_death": "院內死亡",
    ]
}
