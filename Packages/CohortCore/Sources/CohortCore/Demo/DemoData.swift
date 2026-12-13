// OiOi Cohort Atlas · demo mode: entirely synthetic patients and three synthetic lab reports.
// Nothing here is, or is derived from, real patient data. Used for App Review and first-run exploration;
// every demo object is marked (project.isDemo, study codes "DEMO-…", report header "示例 · 合成数据").

import Foundation

public struct DemoReport: Sendable {
    public var fileName: String
    public var title: String
    /// Lines drawn on the PDF page (the app renders them with UIGraphicsPDFRenderer so PDFKit gets a text layer).
    public var lines: [String]
    public var patientIndex: Int
    public init(fileName: String, title: String, lines: [String], patientIndex: Int) {
        self.fileName = fileName; self.title = title; self.lines = lines; self.patientIndex = patientIndex
    }
}

public struct DemoDataset: Sendable {
    public var project: Project
    public var fields: [FieldDefinition]
    public var rules: [DerivationRule]
    public var patients: [Patient]
    public var encounters: [Encounter]
    public var transfers: [Transfer]
    public var events: [ClinicalEvent]
    public var labs: [LabResult]
    public var values: [FieldValue]
    public var reports: [DemoReport]
    /// One per synthetic lab report (labs sharing a patient, sample time and specimen type).
    public var specimens: [Specimen] = []
    /// Temperature, drainage, weight / height, ECOG.
    public var observations: [ClinicalObservation] = []
}

public enum DemoData {
    public static func make(seed: UInt64 = 2026_12_12, patientCount: Int = 24, now: Date = Date(timeIntervalSince1970: 1_765_500_000)) -> DemoDataset {
        var rng = SeededRNG(seed: seed)
        let project = Project(name: "演示 · 胸腔积液 Wang 评分（合成数据）", summary: "Synthetic demo cohort — no real patients.",
                              ethicsApprovalRef: "DEMO", centerCode: "DEMO", templateKey: StudyTemplates.pleuralWangKey,
                              createdAt: now, isDemo: true, dateShiftPolicy: .alreadyShifted)
        let stayVars = StudyTemplates.stayVariables(projectId: project.id)
        let fields = StudyTemplates.pleuralWang(projectId: project.id) + stayVars.fields
        let rules = StudyTemplates.pleuralWangRules(projectId: project.id) + stayVars.rules
        var admissions: [(patient: Patient, encounter: Encounter, admit: Date, tap: Date, index: Int)] = []
        var patients: [Patient] = [], encounters: [Encounter] = [], events: [ClinicalEvent] = []
        var labs: [LabResult] = [], values: [FieldValue] = []
        var observations: [ClinicalObservation] = []

        for i in 1...patientCount {
            let malignant = Double.random(in: 0...1, using: &rng) < 0.45
            let sex: Sex = Bool.random(using: &rng) ? .male : .female
            let age = Int.random(in: malignant ? 48...86 : 22...80, using: &rng)
            let p = Patient(projectId: project.id, studyCode: Deidentifier.studyCode(prefix: "DEMO", index: i, width: 3), sex: sex,
                            birthYear: 2026 - age, dateShiftDays: 0, sourceRecordId: "D\(i)", createdAt: now)
            patients.append(p)
            let admit = now.addingTimeInterval(-Double(Int.random(in: 30...700, using: &rng)) * 86_400)
            let enc = Encounter(patientId: p.id, admitAt: admit, dischargeAt: admit.addingTimeInterval(9 * 86_400), department: "呼吸科")
            encounters.append(enc)
            let tap = admit.addingTimeInterval(Double(Int.random(in: 1...3, using: &rng)) * 86_400 + 10 * 3600)
            admissions.append((p, enc, admit, tap, i))
            events.append(ClinicalEvent(patientId: p.id, encounterId: enc.id, kind: .procedure, rawText: "行右侧胸腔穿刺术",
                                        name: "胸腔穿刺术", startAt: tap, detail: ["side": "右侧"], isIndexEvent: true,
                                        method: .manual, reviewStatus: .accepted))

            func lab(_ item: Int, _ v: Double, _ unit: String, dayOffset: Double, cmp: ValueComparator = .eq, conf: Double = 0.95, sp: SpecimenType) {
                labs.append(LabResult(patientId: p.id, encounterId: enc.id, specimen: sp, itemId: item,
                                      rawName: LabDictionary.builtIn.item(id: item)?.nameZh ?? "", comparator: cmp,
                                      value: (v * 100).rounded() / 100, unit: unit,
                                      sampledAt: tap.addingTimeInterval(dayOffset * 86_400), method: .rule, confidence: conf,
                                      reviewStatus: conf >= 0.9 ? .accepted : .pending))
            }
            // Wang score inputs with plausible synthetic distributions.
            if Double.random(in: 0...1, using: &rng) > 0.1 {
                // Temperature is an observation (vital sign), not a lab result.
                let t = malignant ? Double.random(in: 36.3...37.4, using: &rng) : Double.random(in: 36.8...39.2, using: &rng)
                observations.append(ClinicalObservation(patientId: p.id, encounterId: enc.id, itemId: ItemIDs.temperature,
                                                observedAt: tap.addingTimeInterval(-0.5 * 86_400), value: (t * 100).rounded() / 100,
                                                unit: "°C", method: .rule, confidence: 0.95, reviewStatus: .accepted))
            }
            if Double.random(in: 0...1, using: &rng) > 0.3 {
                lab(900040, malignant ? Double.random(in: 8...45, using: &rng) : Double.random(in: 20...90, using: &rng), "mm/h", dayOffset: -1, sp: .wholeBlood)
            }
            lab(900010, malignant ? Double.random(in: 4...18, using: &rng) : Double.random(in: 25...80, using: &rng), "U/L", dayOffset: 0, sp: .pleuralFluid)
            if Double.random(in: 0...1, using: &rng) > 0.15 {
                let v = malignant ? Double.random(in: 2...400, using: &rng) : Double.random(in: 0.5...3, using: &rng)
                if v < 0.6 { lab(900002, 0.5, "ng/mL", dayOffset: 0, cmp: .lt, sp: .pleuralFluid) } else { lab(900002, v, "ng/mL", dayOffset: 0, sp: .pleuralFluid) }
            }
            if Double.random(in: 0...1, using: &rng) > 0.35 {
                lab(900001, malignant ? Double.random(in: 2...60, using: &rng) : Double.random(in: 0.6...4, using: &rng), "ng/mL",
                    dayOffset: Double(Int.random(in: -2...2, using: &rng)), conf: Double.random(in: 0.6...0.99, using: &rng), sp: .serum)
            }
            lab(900012, malignant ? Double.random(in: 180...900, using: &rng) : Double.random(in: 120...2400, using: &rng), "U/L", dayOffset: 0, sp: .pleuralFluid)

            values.append(FieldValue(projectId: project.id, patientId: p.id, fieldKey: "age_years", value: String(age), origin: .imported))
            values.append(FieldValue(projectId: project.id, patientId: p.id, fieldKey: "sex", value: sex.rawValue, origin: .imported))
            values.append(FieldValue(projectId: project.id, patientId: p.id, fieldKey: "index_thoracentesis_date", value: DayMath.iso(tap), origin: .extracted))
            if Double.random(in: 0...1, using: &rng) > 0.2 {
                values.append(FieldValue(projectId: project.id, patientId: p.id, fieldKey: "final_label",
                                         value: malignant ? "malignant" : "nonmalignant", origin: .manual))
                if Double.random(in: 0...1, using: &rng) > 0.25 {
                    values.append(FieldValue(projectId: project.id, patientId: p.id, fieldKey: "followup_days",
                                             value: String(Int.random(in: 30...720, using: &rng)), origin: .manual))
                }
            }
            if i % 7 == 0 {
                values.append(FieldValue(projectId: project.id, patientId: p.id, fieldKey: "prior_malignancy", missing: .notRecorded, origin: .manual))
            }
        }

        // Ward stays (separate RNG so the Wang-score data above stay as they were). Every admission has a 呼吸科 stay;
        // patients 1, 5, 9 … go 急诊 → 呼吸科 → ICU → 呼吸科 after the index thoracentesis; patients 6, 12, 18, 24 have an
        // earlier admission (patient 12's with an ICU stay). CRP / WBC samples fall inside the stays.
        var rng2 = SeededRNG(seed: seed ^ 0x5741_5244)
        var transfers: [Transfer] = []
        func stayLab(_ p: Patient, _ item: Int, _ v: Double, _ unit: String, _ sp: SpecimenType, at: Date) {
            labs.append(LabResult(patientId: p.id, specimen: sp, itemId: item, rawName: LabDictionary.builtIn.item(id: item)?.nameZh ?? "",
                                  value: (v * 10).rounded() / 10, unit: unit, sampledAt: at, method: .rule, confidence: 0.97,
                                  reviewStatus: .accepted))
        }
        for a in admissions {
            let (p, enc, admit, tap) = (a.patient, a.encounter, a.admit, a.tap)
            let h = 3600.0
            stayLab(p, 900041, Double.random(in: 4...14, using: &rng2), "10^9/L", .wholeBlood, at: admit.addingTimeInterval(6 * h))
            if a.index % 4 == 1 {
                let icuIn = tap.addingTimeInterval(86_400 + Double(Int.random(in: 0...8, using: &rng2)) * h)
                let icuOut = icuIn.addingTimeInterval(Double(Int.random(in: 48...96, using: &rng2)) * h)
                transfers += [
                    Transfer(encounterId: enc.id, patientId: p.id, department: "急诊科", inAt: admit, outAt: admit.addingTimeInterval(4 * h), createdAt: now),
                    Transfer(encounterId: enc.id, patientId: p.id, department: "呼吸科", inAt: admit.addingTimeInterval(4 * h), outAt: icuIn, createdAt: now),
                    Transfer(encounterId: enc.id, patientId: p.id, department: "重症医学科 ICU", inAt: icuIn, outAt: icuOut, createdAt: now),
                    Transfer(encounterId: enc.id, patientId: p.id, department: "呼吸科", inAt: icuOut, createdAt: now),
                ]
                for hours in [2.0, 20, 40] {
                    stayLab(p, 900042, Double.random(in: 40...260, using: &rng2), "mg/L", .serum, at: icuIn.addingTimeInterval(hours * h))
                }
                stayLab(p, 900041, Double.random(in: 10...24, using: &rng2), "10^9/L", .wholeBlood, at: icuIn.addingTimeInterval(3 * h))
                events.append(ClinicalEvent(patientId: p.id, kind: .procedure, rawText: "转入重症医学科", name: "转入 ICU", startAt: icuIn,
                                            method: .rule, confidence: 0.95, reviewStatus: .accepted))
            } else {
                transfers.append(Transfer(encounterId: enc.id, patientId: p.id, department: "呼吸科", inAt: admit, createdAt: now))
            }
            if a.index % 6 == 0 {
                let prior = admit.addingTimeInterval(-Double(Int.random(in: 120...200, using: &rng2)) * 86_400)
                let prev = Encounter(patientId: p.id, admitAt: prior, dischargeAt: prior.addingTimeInterval(7 * 86_400), department: "呼吸科")
                encounters.append(prev)
                if a.index == 12 {
                    transfers += [
                        Transfer(encounterId: prev.id, patientId: p.id, department: "呼吸科", inAt: prior, outAt: prior.addingTimeInterval(2 * 86_400), createdAt: now),
                        Transfer(encounterId: prev.id, patientId: p.id, department: "RICU", inAt: prior.addingTimeInterval(2 * 86_400),
                                 outAt: prior.addingTimeInterval(4 * 86_400 + 6 * h), createdAt: now),
                        Transfer(encounterId: prev.id, patientId: p.id, department: "呼吸科", inAt: prior.addingTimeInterval(4 * 86_400 + 6 * h), createdAt: now),
                    ]
                    stayLab(p, 900042, 132, "mg/L", .serum, at: prior.addingTimeInterval(2 * 86_400 + 5 * h))
                } else {
                    transfers.append(Transfer(encounterId: prev.id, patientId: p.id, department: "呼吸科", inAt: prior, createdAt: now))
                }
                stayLab(p, 900041, Double.random(in: 8...16, using: &rng2), "10^9/L", .wholeBlood, at: prior.addingTimeInterval(3 * h))
                stayLab(p, 900042, Double.random(in: 20...90, using: &rng2), "mg/L", .serum, at: prior.addingTimeInterval(86_400))
            }
        }
        // Outcomes, admission source and extra observations (third RNG: the data above stay as they were).
        var rng3 = SeededRNG(seed: seed ^ 0x4F55_5443)
        for a in admissions {
            guard let i = encounters.firstIndex(where: { $0.id == a.encounter.id }) else { continue }
            var e = encounters[i]
            let icuPatient = a.index % 4 == 1
            e.admitSource = icuPatient ? .emergency : .outpatient
            e.admitType = icuPatient ? .emergency : .elective
            switch a.index {
            case 5:  e.dischargeDisposition = .died; e.deathAt = e.dischargeAt
            case 9:  e.dischargeDisposition = .againstAdvice      // 自动出院, kept apart from home
            case 17: e.dischargeDisposition = .transferHospital
            default: e.dischargeDisposition = .home
            }
            encounters[i] = e.normalized()
            var p = a.patient
            let discharge = e.dischargeAt ?? a.admit
            if a.index == 5 {
                p.deathDate = DayMath.utc.startOfDay(for: discharge); p.deathSource = .hospitalRecord
            } else if a.index == 13 {
                p.deathDate = DayMath.utc.startOfDay(for: discharge.addingTimeInterval(61 * 86_400)); p.deathSource = .followUpCall
                p.lastKnownAliveDate = DayMath.utc.startOfDay(for: discharge.addingTimeInterval(30 * 86_400))
            } else {
                p.lastKnownAliveDate = DayMath.utc.startOfDay(for: discharge.addingTimeInterval(Double(Int.random(in: 30...300, using: &rng3)) * 86_400))
            }
            if let j = patients.firstIndex(where: { $0.id == p.id }) { patients[j] = p }
            // Admission weight / height, ECOG, and daily pleural drainage after the index tap.
            let h = Double(Int.random(in: 150...182, using: &rng3))
            observations.append(ClinicalObservation(patientId: p.id, itemId: 920001, observedAt: DayMath.utc.startOfDay(for: a.admit),
                                            timePrecision: .day, value: h, unit: "cm", method: .manual, reviewStatus: .accepted))
            observations.append(ClinicalObservation(patientId: p.id, itemId: 920002, observedAt: DayMath.utc.startOfDay(for: a.admit),
                                            timePrecision: .day, value: Double(Int.random(in: 45...85, using: &rng3)), unit: "kg",
                                            method: .manual, reviewStatus: .accepted))
            let ecog = Int.random(in: 0...3, using: &rng3)
            observations.append(ClinicalObservation(patientId: p.id, itemId: 930001, observedAt: a.admit.addingTimeInterval(3 * 3600),
                                            valueRaw: "ECOG \(ecog)", valueKind: .numeric, value: Double(ecog),
                                            method: .manual, reviewStatus: .accepted))
            for day in 0..<3 {
                let day0 = DayMath.utc.startOfDay(for: a.tap).addingTimeInterval(Double(day) * 86_400)
                let ml = Double(Int.random(in: 1...16, using: &rng3) * 50)
                observations.append(ClinicalObservation(patientId: p.id, itemId: 940001, observedAt: day0, timePrecision: .day,
                                                valueRaw: "\(Num.text(ml)) mL", valueKind: .numeric, value: ml, unit: "mL/d",
                                                method: .manual, reviewStatus: .accepted))
            }
        }

        let placed = StayAssignment.assign(labs: labs, events: events, documents: [], observations: observations,
                                           resolver: StayResolver(encounters: encounters, transfers: transfers))
        labs = placed.labs
        events = placed.events
        observations = placed.observations

        // One specimen per synthetic report: labs of one patient with the same sample time and specimen type.
        var specimens: [Specimen] = []
        let icuStayIds = Set(transfers.filter(\.isICU).map(\.id))
        var reportIndex = 0
        for (_, group) in Dictionary(grouping: labs.indices, by: { i in
            "\(labs[i].patientId)|\(labs[i].sampledAt.map { Int($0.timeIntervalSince1970 / 60) } ?? -1)|\(labs[i].specimen.rawValue)"
        }).sorted(by: { $0.key < $1.key }) {
            guard let first = group.first else { continue }
            reportIndex += 1
            let l = labs[first]
            let sp = Specimen(patientId: l.patientId, encounterId: l.encounterId, type: l.specimen, collectedAt: l.sampledAt,
                              reportNo: ReportNumber.deidentify("DEMO-RPT-\(reportIndex)", salt: project.id),
                              reportedAt: l.sampledAt?.addingTimeInterval(5 * 3600), orderDept: "呼吸科",
                              priority: l.transferId.map(icuStayIds.contains) == true ? .stat : .routine,
                              method: .rule, modelVersion: "demo", confidence: 1, reviewStatus: .accepted)
            specimens.append(sp)
            for i in group {
                labs[i].specimenId = sp.id
                labs[i].reportedAt = sp.reportedAt
                labs[i].reportedPrecision = sp.reportedAt == nil ? nil : .minute
            }
        }

        let ctx = DerivationContext(patients: patients, labs: labs, events: events, encounters: encounters, values: values,
                                    transfers: transfers, observations: observations)
        for r in rules { values += DerivationEngine.run(r, ctx).map(\.value) }

        return DemoDataset(project: project, fields: fields, rules: rules, patients: patients, encounters: encounters, transfers: transfers,
                           events: events, labs: labs, values: values, reports: reports(), specimens: specimens,
                           observations: observations)
    }

    /// Three synthetic lab reports with deliberately varied layouts (serum tumour markers; pleural fluid
    /// biochemistry with a censored value; ESR + temperature). Each says it is synthetic.
    public static func reports() -> [DemoReport] {
        let banner = "示例 · 合成数据 · 非真实患者 / SYNTHETIC DEMO — NOT A REAL PATIENT"
        return [
            DemoReport(fileName: "demo_serum_tumour_markers.pdf", title: "OiOi 演示医院 检验报告单", lines: [
                banner,
                "研究编号: DEMO-001    科室: 呼吸科    标本类型: 血清",
                "采样时间: 2026-03-02 07:40    报告时间: 2026-03-02 15:12",
                "报告单号: R20260302-0007    类别: 常规",
                "No  项目            结果      单位     参考范围",
                "1   癌胚抗原(CEA)    12.35 ↑   ng/mL    0-5.0",
                "2   糖类抗原125      86.1 H    U/mL     0-35",
                "3   CYFRA21-1        4.2       ng/mL    0-3.3",
                "4   神经元特异性烯醇化酶  11.8  ng/mL   0-16.3",
            ], patientIndex: 1),
            DemoReport(fileName: "demo_pleural_fluid.pdf", title: "OiOi 演示医院 胸水生化", lines: [
                banner,
                "研究编号: DEMO-001    标本: 胸水",
                "采集时间: 2026-03-03 10:20    审核时间: 2026-03-03 16:05",
                "检验项目        结果       单位    参考范围",
                "胸水腺苷脱氨酶   9.6        U/L     0-45",
                "胸水CEA          <0.50      ng/mL   0-5",
                "胸水乳酸脱氢酶   412 ↑      U/L     0-245",
                "胸水总蛋白       41.2       g/L",
                "胸水葡萄糖       5.1        mmol/L",
            ], patientIndex: 1),
            DemoReport(fileName: "demo_esr_temperature.pdf", title: "OiOi Demo Hospital · Laboratory", lines: [
                banner,
                "Study code: DEMO-002   Specimen: whole blood",
                "Collected: 2026-04-11 06:55   Reported: 2026-04-11 09:30   【急】",
                "Test            Result    Units    Reference range",
                "ESR             38 H      mm/h     0-20",
                "WBC             9.8       10^9/L   3.5-9.5",
                "CRP             23.6 ↑    mg/L     0-10",
                "Body temperature 38.4     °C",
            ], patientIndex: 2),
        ]
    }
}
