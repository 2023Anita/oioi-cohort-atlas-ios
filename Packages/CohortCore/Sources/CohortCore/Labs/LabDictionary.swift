// OiOi Cohort Atlas · built-in item dictionary (d_labitems + d_items style) + synonym matching.
// Lab item ids 900001+ and observation item ids 910001+ are built-in and never reused (the first release used
// 50001…, inside MIMIC's d_labitems range; `ItemIDs.migrate` maps them). `mimicItemId` is filled only where
// mimic-code's own mapping names the same fluid and analyte. LOINC codes are filled only where the mapping is
// unambiguous for serum/plasma; body-fluid items deliberately carry none (LOINC differs by fluid and method
// and must be confirmed by the user's lab). Synonyms grow with use: user-added synonyms live in the store.

import Foundation

public struct LabDictionary: Sendable {
    public private(set) var items: [LabItem]
    private var index: [String: Int] = [:]
    /// Unit and drug synonyms (and the item synonyms already folded into `items`), see `SynonymTable`.
    public internal(set) var synonymTable = SynonymTable(entries: [])

    public init(items: [LabItem]) {
        self.items = items
        rebuild()
    }

    /// Version of the built-in dictionary (recorded in frozen dataset versions).
    public static let version = "2026.12-5"

    /// Built-in items plus the bundled synonym table (P1).
    public static let builtIn = LabDictionary.builtInWithoutSynonymTable.applying(.builtIn)
    /// Built-in items only — what b4 matched with (used to show what the synonym table adds).
    public static let builtInWithoutSynonymTable = LabDictionary(items: LabDictionary.builtInItems + LabDictionary.builtInObservationItems)

    /// Items whose values are lab results / observations; deprecated items are left out of pickers.
    public var labItems: [LabItem] { items.filter { $0.domain.isLab && $0.deprecatedBy == nil } }
    public var observationItems: [LabItem] { items.filter { !$0.domain.isLab && $0.deprecatedBy == nil } }

    private mutating func rebuild() {
        index = [:]
        for item in items {
            // "淋巴细胞百分比(LYMPH%)": Chinese name followed by the abbreviation, as most Chinese reports print it.
            for s in [item.name, item.nameZh, item.abbreviation, item.nameZh + item.abbreviation] + item.synonyms {
                let k = TextNorm.key(s)
                if !k.isEmpty, index[k] == nil { index[k] = item.id }
            }
        }
    }

    public func item(id: Int) -> LabItem? { items.first { $0.id == id } }

    /// Add a synonym learned from review ("癌胚抗原(化学发光)" → CEA).
    public mutating func addSynonym(_ raw: String, to itemId: Int) {
        guard let i = items.firstIndex(where: { $0.id == itemId }) else { return }
        if !items[i].synonyms.contains(raw) { items[i].synonyms.append(raw) }
        rebuild()
    }

    public mutating func add(_ item: LabItem) {
        items.removeAll { $0.id == item.id }
        items.append(item)
        rebuild()
    }

    /// Match a raw item name. Exact key first, then the specimen-aware prefix rules ("胸水CEA" → pleural CEA),
    /// then containment of an abbreviation (≥ 3 chars) — returns the item and a confidence.
    public func match(_ rawName: String, specimenHint: SpecimenType? = nil) -> (item: LabItem, confidence: Double)? {
        let k = TextNorm.ocrFixed(TextNorm.key(rawName))
        guard !k.isEmpty else { return nil }
        let fluidPrefixes = ["胸水", "胸腔积液", "pleural", "pf"]
        let isFluid = fluidPrefixes.contains { k.hasPrefix($0) } || specimenHint == .pleuralFluid
        let stripped = fluidPrefixes.reduce(k) { acc, p in acc.hasPrefix(p) ? String(acc.dropFirst(p.count)) : acc }
            .replacingOccurrences(of: "血清", with: "")

        func prefer(_ id: Int) -> LabItem? {
            guard let it = item(id: id) else { return nil }
            // Oxygen saturation printed on a blood specimen (blood gas) is the lab item SaO2, not the SpO2 vital sign.
            if it.id == 910006, specimenHint == .wholeBlood || specimenHint == .plasma || specimenHint == .serum, let lab = item(id: 900050) { return lab }
            // Same analyte exists for serum and pleural fluid: pick the one matching the specimen.
            // Twins share the abbreviation, or the fluid item is "胸水" + the blood item's Chinese name
            // (淋巴细胞百分比 LYMPH% ↔ 胸水淋巴细胞百分比 PF-LYM%).
            func isTwin(_ a: LabItem, _ b: LabItem) -> Bool {
                a.abbreviation == b.abbreviation || a.nameZh == "胸水" + b.nameZh || b.nameZh == "胸水" + a.nameZh
            }
            if isFluid, it.specimen != .pleuralFluid, let twin = items.first(where: { $0.specimen == .pleuralFluid && isTwin($0, it) }) { return twin }
            // An item matched as fluid by its own name stays fluid unless the report says blood / serum / plasma.
            if !isFluid, it.specimen == .pleuralFluid, specimenHint == .serum || specimenHint == .plasma || specimenHint == .wholeBlood,
               let twin = items.first(where: { $0.specimen != .pleuralFluid && isTwin($0, it) }) {
                return twin
            }
            return it
        }
        if let id = index[k], let it = prefer(id) { return (it, 0.98) }
        if let id = index[stripped], let it = prefer(id) { return (it, 0.92) }
        // On a pleural-fluid report "淋巴细胞百分比" is the fluid item "胸水淋巴细胞百分比".
        if isFluid, let id = index["胸水" + stripped], let it = item(id: id), it.specimen == .pleuralFluid { return (it, 0.9) }
        // Containment: the raw name includes a known abbreviation or Chinese name ("癌胚抗原定量" ⊃ "癌胚抗原").
        var best: (LabItem, Int)?
        for item in items {
            for s in [item.abbreviation, item.nameZh] + item.synonyms {
                let sk = TextNorm.key(s)
                guard sk.count >= 3 || (sk.unicodeScalars.first.map { $0.value > 0x2E80 } ?? false && sk.count >= 2) else { continue }
                guard k.contains(sk), sk.count > (best?.1 ?? 0) else { continue }
                // A Latin abbreviation must end its word: "ALT" is not inside "Rivalta" (李凡他试验).
                if sk.unicodeScalars.allSatisfy({ $0.isASCII }), !Self.endsWord(sk, in: k) { continue }
                best = (item, sk.count)
            }
        }
        if let (it, _) = best, let p = prefer(it.id) { return (p, 0.75) }
        return nil
    }

    /// Some occurrence of `part` in `text` is not followed by another Latin letter.
    static func endsWord(_ part: String, in text: String) -> Bool {
        var start = text.startIndex
        while let r = text.range(of: part, range: start..<text.endIndex) {
            guard r.upperBound < text.endIndex else { return true }
            let next = text[r.upperBound]
            if !(next.isASCII && next.isLetter) { return true }
            start = text.index(after: r.lowerBound)
        }
        return false
    }

    // MARK: built-ins

    public static let builtInItems: [LabItem] = [
        // Tumour markers
        LabItem(id: 900001, name: "Carcinoembryonic antigen", nameZh: "癌胚抗原", abbreviation: "CEA",
                synonyms: ["血清CEA", "血清癌胚抗原", "CEA定量", "癌胚抗原测定", "癌胚抗原(CEA)", "癌胚抗原（CEA）", "Carcinoembryonic Ag", "癌胚抗原定量"],
                loinc: "2039-6", unit: "ng/mL", specimen: .serum, category: "tumour_marker", plausibleLow: 0, plausibleHigh: 100_000, mimicItemId: 50900, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900002, name: "Pleural fluid carcinoembryonic antigen", nameZh: "胸水癌胚抗原", abbreviation: "CEA",
                synonyms: ["胸水CEA", "胸腔积液CEA", "胸水癌胚抗原", "PF CEA", "pleural CEA"],
                unit: "ng/mL", specimen: .pleuralFluid, category: "tumour_marker", plausibleLow: 0, plausibleHigh: 100_000),
        LabItem(id: 900003, name: "Cancer antigen 125", nameZh: "糖类抗原125", abbreviation: "CA125",
                synonyms: ["CA-125", "CA 125", "糖类抗原CA125", "癌抗原125"], loinc: "10334-1",
                unit: "U/mL", specimen: .serum, category: "tumour_marker", plausibleLow: 0, plausibleHigh: 100_000, mimicItemId: 50892, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900004, name: "Carbohydrate antigen 19-9", nameZh: "糖类抗原19-9", abbreviation: "CA19-9",
                synonyms: ["CA199", "CA 19-9", "糖类抗原CA19-9", "糖类抗原199"], loinc: "24108-3",
                unit: "U/mL", specimen: .serum, category: "tumour_marker", plausibleLow: 0, plausibleHigh: 100_000, mimicItemId: 51579, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900005, name: "Cytokeratin 19 fragment", nameZh: "细胞角蛋白19片段", abbreviation: "CYFRA21-1",
                synonyms: ["CYFRA 21-1", "CYFRA211", "细胞角蛋白19", "角蛋白19片段"],
                unit: "ng/mL", specimen: .serum, category: "tumour_marker", plausibleLow: 0, plausibleHigh: 10_000),
        LabItem(id: 900006, name: "Neuron-specific enolase", nameZh: "神经元特异性烯醇化酶", abbreviation: "NSE",
                synonyms: ["神经元烯醇化酶"], unit: "ng/mL", specimen: .serum, category: "tumour_marker", plausibleLow: 0, plausibleHigh: 10_000),
        // Pleural fluid biochemistry
        LabItem(id: 900010, name: "Pleural fluid adenosine deaminase", nameZh: "胸水腺苷脱氨酶", abbreviation: "ADA",
                synonyms: ["胸水ADA", "胸腔积液ADA", "腺苷脱氨酶", "PF ADA", "pleural ADA", "ADA活性"],
                unit: "U/L", specimen: .pleuralFluid, category: "fluid_chemistry", plausibleLow: 0, plausibleHigh: 2_000),
        LabItem(id: 900011, name: "Adenosine deaminase", nameZh: "血清腺苷脱氨酶", abbreviation: "ADA",
                synonyms: ["血清ADA"], unit: "U/L", specimen: .serum, category: "chemistry", plausibleLow: 0, plausibleHigh: 500),
        LabItem(id: 900012, name: "Pleural fluid lactate dehydrogenase", nameZh: "胸水乳酸脱氢酶", abbreviation: "LDH",
                synonyms: ["胸水LDH", "胸腔积液LDH", "胸水乳酸脱氢酶", "PF LDH"],
                unit: "U/L", specimen: .pleuralFluid, category: "fluid_chemistry", plausibleLow: 0, plausibleHigh: 50_000, mimicItemId: 51054, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900013, name: "Lactate dehydrogenase", nameZh: "乳酸脱氢酶", abbreviation: "LDH",
                synonyms: ["LD", "血清LDH", "乳酸脱氢酶测定"], loinc: "2532-0",
                unit: "U/L", specimen: .serum, category: "chemistry", plausibleLow: 0, plausibleHigh: 50_000, mimicItemId: 50954, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900014, name: "Pleural fluid total protein", nameZh: "胸水总蛋白", abbreviation: "TP",
                synonyms: ["胸水TP", "胸水蛋白", "胸水总蛋白定量"], unit: "g/L", specimen: .pleuralFluid,
                category: "fluid_chemistry", plausibleLow: 0, plausibleHigh: 120, mimicItemId: 51059, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900015, name: "Total protein", nameZh: "总蛋白", abbreviation: "TP",
                synonyms: ["血清总蛋白", "总蛋白测定"], loinc: "2885-2", unit: "g/L", specimen: .serum,
                category: "chemistry", plausibleLow: 10, plausibleHigh: 150, mimicItemId: 50976, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900016, name: "Pleural fluid glucose", nameZh: "胸水葡萄糖", abbreviation: "GLU",
                synonyms: ["胸水糖", "胸水GLU", "胸水葡萄糖测定"], unit: "mmol/L", specimen: .pleuralFluid,
                category: "fluid_chemistry", plausibleLow: 0, plausibleHigh: 60, mimicItemId: 51053, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900017, name: "Glucose", nameZh: "葡萄糖", abbreviation: "GLU",
                synonyms: ["血糖", "空腹血糖", "血清葡萄糖", "GLU-空腹"], loinc: "2345-7", unit: "mmol/L",
                specimen: .serum, category: "chemistry", plausibleLow: 0.5, plausibleHigh: 100, mimicItemId: 50931, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900018, name: "Albumin", nameZh: "白蛋白", abbreviation: "ALB",
                synonyms: ["血清白蛋白", "白蛋白测定"], loinc: "1751-7", unit: "g/L", specimen: .serum,
                category: "chemistry", plausibleLow: 5, plausibleHigh: 80, mimicItemId: 50862, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900019, name: "Creatinine", nameZh: "肌酐", abbreviation: "CREA",
                synonyms: ["Cr", "血肌酐", "肌酐测定", "SCr"], loinc: "2160-0", unit: "μmol/L", specimen: .serum,
                category: "chemistry", plausibleLow: 5, plausibleHigh: 3_000, mimicItemId: 50912, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        // Pleural fluid routine
        LabItem(id: 900030, name: "Pleural fluid nucleated cell count", nameZh: "胸水有核细胞计数", abbreviation: "PF-WBC",
                synonyms: ["胸水白细胞计数", "有核细胞计数", "胸水细胞总数"], unit: "10^6/L", specimen: .pleuralFluid,
                category: "fluid_routine", plausibleLow: 0, plausibleHigh: 1_000_000, mimicItemId: 52391, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900031, name: "Pleural fluid lymphocyte percentage", nameZh: "胸水淋巴细胞百分比", abbreviation: "PF-LYM%",
                synonyms: ["胸水淋巴细胞比例", "单个核细胞百分比", "淋巴细胞%"], unit: "%", specimen: .pleuralFluid,
                category: "fluid_routine", plausibleLow: 0, plausibleHigh: 100, mimicItemId: 51446, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        // Haematology / inflammation
        LabItem(id: 900040, name: "Erythrocyte sedimentation rate", nameZh: "红细胞沉降率", abbreviation: "ESR",
                synonyms: ["血沉", "红细胞沉降率测定", "魏氏法血沉"], loinc: "4537-7", unit: "mm/h", specimen: .wholeBlood,
                category: "haematology", plausibleLow: 0, plausibleHigh: 200, mimicItemId: 51288, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900041, name: "White blood cell count", nameZh: "白细胞计数", abbreviation: "WBC",
                synonyms: ["白细胞", "白细胞总数"], loinc: "6690-2", unit: "10^9/L", specimen: .wholeBlood,
                category: "haematology", plausibleLow: 0, plausibleHigh: 500, mimicItemId: 51301, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        LabItem(id: 900042, name: "C-reactive protein", nameZh: "C反应蛋白", abbreviation: "CRP",
                synonyms: ["C-反应蛋白", "超敏C反应蛋白", "hs-CRP"], loinc: "1988-5", unit: "mg/L", specimen: .serum,
                category: "inflammation", plausibleLow: 0, plausibleHigh: 1_000, mimicItemId: 50889, mappingSource: "mimic-code d_labitems_to_loinc.csv"),
        // Blood differential (b7: CBC percentages printed next to the counts; OCR often reads "%" as "96")
        LabItem(id: 900043, name: "Lymphocyte percentage", nameZh: "淋巴细胞百分比", abbreviation: "LYMPH%",
                synonyms: ["LYM%", "LY%", "淋巴细胞比率", "淋巴细胞百分率", "淋巴细胞百分比(LYMPH%)", "Lymphocytes %"], loinc: "736-9",
                unit: "%", specimen: .wholeBlood, category: "haematology", plausibleLow: 0, plausibleHigh: 100),
        LabItem(id: 900044, name: "Monocyte percentage", nameZh: "单核细胞百分比", abbreviation: "MONO%",
                synonyms: ["MON%", "MO%", "单核细胞比率", "单核细胞百分率", "单核细胞%", "单核细胞百分比(MONO%)", "Monocytes %"], loinc: "5905-5",
                unit: "%", specimen: .wholeBlood, category: "haematology", plausibleLow: 0, plausibleHigh: 100),
        // Liver enzymes (P1; the bundled synonym table maps 谷丙转氨酶 / 谷草转氨酶 etc. to these)
        LabItem(id: 900060, name: "Alanine aminotransferase", nameZh: "丙氨酸氨基转移酶", abbreviation: "ALT",
                synonyms: ["ALT", "丙氨酸氨基转移酶(ALT)", "丙氨酸氨基转移酶（ALT）"], loinc: "1742-6", unit: "U/L", specimen: .serum,
                category: "chemistry", plausibleLow: 0, plausibleHigh: 20_000),
        LabItem(id: 900061, name: "Aspartate aminotransferase", nameZh: "天门冬氨酸氨基转移酶", abbreviation: "AST",
                synonyms: ["AST", "天门冬氨酸氨基转移酶(AST)", "天门冬氨酸氨基转移酶（AST）"], loinc: "1920-8", unit: "U/L", specimen: .serum,
                category: "chemistry", plausibleLow: 0, plausibleHigh: 20_000),
        // Blood gas
        LabItem(id: 900050, name: "Arterial oxygen saturation", nameZh: "动脉血氧饱和度", abbreviation: "SaO2",
                synonyms: ["血氧饱和度 SaO2", "血氧饱和度(SaO2)", "SaO2", "动脉血氧饱和度(SaO2)", "氧饱和度 SO2"], loinc: "2708-6",
                unit: "%", specimen: .wholeBlood, category: "blood_gas", plausibleLow: 20, plausibleHigh: 100),
    ]

    // MARK: built-in observation items (vitals, measurements, scores, drainage)
    // MIMIC d_items ids from mimic-code concepts/measurement/vitalsign.sql (220045 HR, 220179/220180 NIBP, 220210 RR,
    // 220277 SpO2, 223762 temperature °C), height.sql (226730 height cm), weight_durations.sql (226512 admit weight).

    public static let builtInObservationItems: [LabItem] = [
        LabItem(id: 910001, name: "Body temperature", nameZh: "体温", abbreviation: "TEMP",
                synonyms: ["T", "体温", "最高体温", "体温(℃)", "腋温", "Temperature", "Body temp"], unit: "°C", specimen: .unknown,
                category: "vital_sign", plausibleLow: 30, plausibleHigh: 44, domain: .vital, mimicItemId: 223762,
                mappingSource: "mimic-code vitalsign.sql"),
        LabItem(id: 910002, name: "Heart rate", nameZh: "心率", abbreviation: "HR",
                synonyms: ["脉搏", "心率(次/分)", "Pulse"], unit: "/min", specimen: .unknown,
                category: "vital_sign", plausibleLow: 0, plausibleHigh: 300, domain: .vital, mimicItemId: 220045,
                mappingSource: "mimic-code vitalsign.sql"),
        LabItem(id: 910003, name: "Respiratory rate", nameZh: "呼吸频率", abbreviation: "RR",
                synonyms: ["呼吸(次/分)", "Resp rate"], unit: "/min", specimen: .unknown,
                category: "vital_sign", plausibleLow: 0, plausibleHigh: 80, domain: .vital, mimicItemId: 220210,
                mappingSource: "mimic-code vitalsign.sql"),
        LabItem(id: 910004, name: "Systolic blood pressure", nameZh: "收缩压", abbreviation: "SBP",
                synonyms: ["收缩压(mmHg)", "Systolic BP"], unit: "mmHg", specimen: .unknown,
                category: "vital_sign", plausibleLow: 30, plausibleHigh: 300, domain: .vital, mimicItemId: 220179,
                mappingSource: "mimic-code vitalsign.sql"),
        LabItem(id: 910005, name: "Diastolic blood pressure", nameZh: "舒张压", abbreviation: "DBP",
                synonyms: ["舒张压(mmHg)", "Diastolic BP"], unit: "mmHg", specimen: .unknown,
                category: "vital_sign", plausibleLow: 10, plausibleHigh: 200, domain: .vital, mimicItemId: 220180,
                mappingSource: "mimic-code vitalsign.sql"),
        LabItem(id: 910006, name: "Oxygen saturation (pulse oximetry)", nameZh: "血氧饱和度", abbreviation: "SpO2",
                synonyms: ["SPO2", "指脉氧", "经皮血氧饱和度", "SaO2(指脉)"], unit: "%", specimen: .unknown,
                category: "vital_sign", plausibleLow: 30, plausibleHigh: 100, domain: .vital, mimicItemId: 220277,
                mappingSource: "mimic-code vitalsign.sql"),
        LabItem(id: 920001, name: "Height", nameZh: "身高", abbreviation: "HT",
                synonyms: ["身长", "Height (cm)"], unit: "cm", specimen: .unknown,
                category: "anthropometry", plausibleLow: 40, plausibleHigh: 250, domain: .measurement, mimicItemId: 226730,
                mappingSource: "mimic-code height.sql"),
        LabItem(id: 920002, name: "Weight", nameZh: "体重", abbreviation: "WT",
                synonyms: ["Weight (kg)", "入院体重"], unit: "kg", specimen: .unknown,
                category: "anthropometry", plausibleLow: 2, plausibleHigh: 400, domain: .measurement, mimicItemId: 226512,
                mappingSource: "mimic-code weight_durations.sql (admit weight)"),
        LabItem(id: 920003, name: "Body mass index", nameZh: "体重指数", abbreviation: "BMI",
                synonyms: ["BMI", "体质指数"], unit: "kg/m2", specimen: .unknown,
                category: "anthropometry", plausibleLow: 8, plausibleHigh: 100, domain: .measurement),
        LabItem(id: 930001, name: "ECOG performance status", nameZh: "ECOG 体力评分", abbreviation: "ECOG",
                synonyms: ["ECOG评分", "ECOG PS", "PS评分"], unit: "", specimen: .unknown,
                category: "performance_status", plausibleLow: 0, plausibleHigh: 5, domain: .score, valueType: .coded),
        LabItem(id: 930002, name: "Karnofsky performance status", nameZh: "KPS 评分", abbreviation: "KPS",
                synonyms: ["KPS", "卡氏评分"], unit: "", specimen: .unknown,
                category: "performance_status", plausibleLow: 0, plausibleHigh: 100, domain: .score, valueType: .coded),
        LabItem(id: 940001, name: "Pleural drainage volume (per day)", nameZh: "胸腔引流量（日）", abbreviation: "PL-DRAIN",
                synonyms: ["胸腔引流量", "胸腔闭式引流量", "引流量", "胸水引流量"], unit: "mL/d", specimen: .unknown,
                category: "drainage", plausibleLow: 0, plausibleHigh: 10_000, domain: .drainage),
    ]
}
