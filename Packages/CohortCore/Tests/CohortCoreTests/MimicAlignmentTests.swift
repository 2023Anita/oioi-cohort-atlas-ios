import XCTest
@testable import CohortCore

/// MIMIC-IV alignment (P0): raw values + value kinds, time precision and time basis, report = specimen grouping,
/// unified item dictionary + observations, outcomes, ICU episodes, versioned hour-window rules, prediction cutoff,
/// transfer import and the export columns that carry all of it.
final class MimicAlignmentTests: XCTestCase {
    let d0 = DayMath.parse("2025-01-10 08:00")!
    func t(_ days: Double, _ hours: Double = 0) -> Date { d0.addingTimeInterval(days * 86_400 + hours * 3600) }

    // MARK: values

    func testResultValueParserKeepsKindAndParts() {
        let n = ResultValueParser.parse("12.3↑")
        XCTAssertEqual(n.kind, .numeric); XCTAssertEqual(n.value, 12.3); XCTAssertEqual(n.flag, .high)
        let c = ResultValueParser.parse("<0.5")
        XCTAssertEqual(c.kind, .censored); XCTAssertEqual(c.comparator, .lt); XCTAssertEqual(c.value, 0.5)
        XCTAssertEqual(ResultValueParser.parse("≥35").comparator, .ge)
        let tt = ResultValueParser.parse("1:320")
        XCTAssertEqual(tt.kind, .titer); XCTAssertEqual(tt.value, 320); XCTAssertEqual(tt.valueText, "1:320")
        XCTAssertEqual(ResultValueParser.parse("1：80").value, 80, "full-width colon")
        let g = ResultValueParser.parse("++")
        XCTAssertEqual(g.kind, .semiQuantitative); XCTAssertEqual(g.value, 2)
        XCTAssertEqual(ResultValueParser.parse("3+").value, 3)
        XCTAssertEqual(ResultValueParser.parse("±").value, 0.5)
        XCTAssertEqual(ResultValueParser.parse("(+++)").value, 3)
        XCTAssertEqual(ResultValueParser.parse("阴性(-)").kind, .qualitative)
        XCTAssertEqual(ResultValueParser.parse("阴性(-)").valueText, "阴性")
        XCTAssertEqual(ResultValueParser.parse("弱阳性").valueText, "弱阳性")
        XCTAssertEqual(ResultValueParser.parse("+").kind, .qualitative)
        XCTAssertEqual(ResultValueParser.parse("见附页").kind, .text)
        // Facts built from parts get a literal and a kind.
        let l = LabResult(patientId: "p", rawName: "CEA", comparator: .lt, value: 0.5)
        XCTAssertEqual(l.valueRaw, "<0.5"); XCTAssertEqual(l.valueKind, .censored)
        let q = LabResult(patientId: "p", rawName: "ANA", valueText: "1:320")
        XCTAssertEqual(q.valueKind, .titer)
        let titre = LabResult(patientId: "p", rawName: "x", value: 320, valueText: "1:320", valueKind: .titer)
        XCTAssertEqual(titre.displayValue, "1:320")
        XCTAssertFalse(LabResult(patientId: "p", rawName: "x", comparator: .lt, value: 1).isPlainNumber)
    }

    func testTimePrecisionParsingAndKnownBy() {
        XCTAssertEqual(DayMath.parseWithPrecision("2024-03-02 08:30")?.precision, .minute)
        XCTAssertEqual(DayMath.parseWithPrecision("2024-03-02")?.precision, .day)
        XCTAssertEqual(DayMath.parseWithPrecision("2024年3月2日")?.precision, .day)
        XCTAssertEqual(DayMath.parseWithPrecision("2024-03")?.precision, .month)
        XCTAssertNil(DayMath.parseWithPrecision("soon"))
        let day = DayMath.parse("2024-03-02")!
        XCTAssertEqual(DayMath.iso(TimePrecision.day.latest(day)), "2024-03-02 23:59")
        XCTAssertEqual(DayMath.iso(day, precision: .day), "2024-03-02")
        XCTAssertEqual(DayMath.iso(day, precision: .month), "2024-03")
        // Report-only, date-only lab: placed by report time, known by the end of that day.
        let l = LabResult(patientId: "p", rawName: "x", value: 1, reportedAt: day, reportedPrecision: .day)
        XCTAssertEqual(l.timeBasis, .report)
        XCTAssertEqual(l.timelinePrecision, .day)
        XCTAssertEqual(l.knownBy.map { DayMath.iso($0) }, "2024-03-02 23:59")
        XCTAssertEqual(LabResult(patientId: "p", rawName: "x", value: 1, sampledAt: day, reportedAt: day.addingTimeInterval(3600)).timeBasis, .sample)
        XCTAssertEqual(TimePrecision.coarsest([.minute, .day, .hour]), .day)
        XCTAssertEqual(TimePrecision.guess(day), .day)
        XCTAssertEqual(TimePrecision.guess(day.addingTimeInterval(60)), .minute)
    }

    // MARK: report = specimen

    func pages(_ lines: [String]) -> [PageText] { [.plain(lines.joined(separator: "\n"))] }

    func testOneReportIsOneSpecimenWithHashedReportNumberAndPriority() {
        let reports = DemoData.reports()
        let engine = RuleEngine()
        let out1 = engine.extractSync(ExtractionInput(documentId: "d1", patientId: "p1", kind: .labReport, pages: pages(reports[0].lines), fields: []), projectId: "proj")
        XCTAssertEqual(out1.specimens.count, 1)
        let sp = out1.specimens[0]
        XCTAssertEqual(out1.labs.count, 4)
        XCTAssertTrue(out1.labs.allSatisfy { $0.specimenId == sp.id }, "every row of one report shares the specimen")
        XCTAssertTrue(sp.reportNo.hasPrefix("RPT-"))
        XCTAssertFalse(sp.reportNo.contains("R20260302"), "the printed number is never stored")
        XCTAssertEqual(sp.reportNo, ReportNumber.deidentify("R20260302-0007", salt: "proj"))
        XCTAssertNotEqual(sp.reportNo, ReportNumber.deidentify("R20260302-0007", salt: "other"), "salted per project")
        XCTAssertEqual(sp.priority, .routine)
        XCTAssertEqual(sp.orderDept, "呼吸科")
        XCTAssertEqual(sp.type, .serum)
        XCTAssertEqual(sp.collectedPrecision, .minute)
        let cea = out1.labs[0]
        XCTAssertEqual(cea.itemId, 900001)
        XCTAssertEqual(cea.valueRaw, "12.35 ↑")
        XCTAssertEqual(cea.valueKind, .numeric)
        XCTAssertEqual(cea.ruleVersion, RuleEngine.parserVersion)
        XCTAssertNotNil(cea.extractedAt)

        // ESR + temperature report: stat, and the temperature row goes to the observation table.
        let out3 = engine.extractSync(ExtractionInput(documentId: "d3", patientId: "p2", kind: .labReport, pages: pages(reports[2].lines), fields: []), projectId: "proj")
        XCTAssertEqual(out3.specimens.first?.priority, .stat)
        XCTAssertFalse(out3.labs.contains { $0.itemId == ItemIDs.temperature })
        let temp = try? XCTUnwrap(out3.observations.first { $0.itemId == ItemIDs.temperature })
        XCTAssertEqual(temp?.value, 38.4)
        XCTAssertEqual(temp?.unit, "°C")
        XCTAssertEqual(temp?.observedAt.map { DayMath.iso($0) }, "2026-04-11 06:55")
        XCTAssertEqual(temp?.sourceDocumentId, "d3")

        // Censored literal kept.
        let out2 = engine.extractSync(ExtractionInput(documentId: "d2", patientId: "p1", kind: .labReport, pages: pages(reports[1].lines), fields: []), projectId: "proj")
        let pfcea = out2.labs.first { $0.itemId == 900002 }
        XCTAssertEqual(pfcea?.valueRaw, "<0.50")
        XCTAssertEqual(pfcea?.valueKind, .censored)
    }

    func testDateOnlyReportsAndTitreAndGradeRows() {
        let lines = ["检验报告单", "条码: 88001234  报告日期: 2024-03-02", "项目 结果 单位 参考范围",
                     "结核抗体 1:320", "尿蛋白 ++", "C反应蛋白 12.1 mg/L 0-10"]
        let out = RuleEngine().extractSync(ExtractionInput(documentId: "d", patientId: "p", kind: .labReport, pages: pages(lines), fields: []), projectId: "x")
        XCTAssertNil(out.labs.first?.sampledAt)
        XCTAssertEqual(out.labs.first?.reportedPrecision, .day)
        XCTAssertEqual(out.labs.first?.timeBasis, .report)
        XCTAssertFalse(out.specimens[0].reportNo.isEmpty)
        let titre = out.labs.first { $0.rawName == "结核抗体" }
        XCTAssertEqual(titre?.valueKind, .titer); XCTAssertEqual(titre?.value, 320); XCTAssertEqual(titre?.valueRaw, "1:320")
        let grade = out.labs.first { $0.rawName == "尿蛋白" }
        XCTAssertEqual(grade?.valueKind, .semiQuantitative); XCTAssertEqual(grade?.value, 2)
        XCTAssertEqual(out.labs.first { $0.itemId == 900042 }?.valueKind, .numeric)
    }

    // MARK: dictionary

    func testItemIdsLeaveMimicRangesAndMapOptionally() {
        let d = LabDictionary.builtIn
        for item in d.items {
            XCTAssertFalse((50_000...59_999).contains(item.id), "\(item.id) inside MIMIC d_labitems range")
            XCTAssertFalse((220_000...230_000).contains(item.id), "\(item.id) inside MIMIC d_items range")
            XCTAssertTrue(ItemIDs.builtInLab.contains(item.id) || ItemIDs.builtInObservation.contains(item.id))
            XCTAssertEqual(item.domain.isLab, ItemIDs.builtInLab.contains(item.id), "labs and observations have their own ranges")
        }
        XCTAssertEqual(Set(d.items.map(\.id)).count, d.items.count)
        XCTAssertEqual(d.item(id: 900019)?.mimicItemId, 50912, "creatinine ↔ MIMIC 50912")
        XCTAssertEqual(d.item(id: 900042)?.mimicItemId, 50889)
        XCTAssertNil(d.item(id: 900010)?.mimicItemId, "pleural ADA has no MIMIC item")
        XCTAssertEqual(d.item(id: ItemIDs.temperature)?.domain, .vital)
        XCTAssertEqual(d.item(id: ItemIDs.temperature)?.mimicItemId, 223762)
        XCTAssertFalse(d.labItems.contains { $0.id == ItemIDs.temperature }, "temperature left the lab dictionary")
        XCTAssertTrue(d.observationItems.contains { $0.id == 940001 && $0.domain == .drainage })
        XCTAssertTrue(d.observationItems.contains { $0.id == 930001 && $0.domain == .score })
        XCTAssertEqual(ItemIDs.migrate(50001), 900001)
        XCTAssertEqual(ItemIDs.migrate(50050), ItemIDs.temperature)
        XCTAssertEqual(ItemIDs.migrate(90003), 990004)
        XCTAssertEqual(ItemIDs.migrate(900001), 900001)
        XCTAssertEqual(d.match("体温")?.item.id, ItemIDs.temperature)
        XCTAssertEqual(d.match("胸腔引流量")?.item.id, 940001)
        XCTAssertFalse(SpecimenType.selectable.contains(.bodyTemperature))
        XCTAssertEqual(Units.normalize("次/分"), "/min")
        XCTAssertEqual(Units.convert(500, from: "mL", to: "mL/d"), 500)
    }

    // MARK: ICU episodes

    func icuWorld() -> (Patient, Encounter, [Transfer]) {
        let p = Patient(projectId: "x", studyCode: "P")
        let e = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(8))
        return (p, e, [
            Transfer(encounterId: e.id, patientId: p.id, department: "急诊科", inAt: t(0), outAt: t(0, 4)),
            Transfer(encounterId: e.id, patientId: p.id, department: "呼吸科", inAt: t(0, 4), outAt: t(1)),
            Transfer(encounterId: e.id, patientId: p.id, department: "MICU", inAt: t(1), outAt: t(2)),
            Transfer(encounterId: e.id, patientId: p.id, department: "SICU", inAt: t(2), outAt: t(3)),        // contiguous ICU → same episode
            Transfer(encounterId: e.id, patientId: p.id, department: "呼吸科", inAt: t(3), outAt: t(3, 12)),
            Transfer(encounterId: e.id, patientId: p.id, department: "重症医学科", inAt: t(3, 12), outAt: t(5)), // back after 12 h
            Transfer(encounterId: e.id, patientId: p.id, department: "呼吸科", inAt: t(5)),
        ])
    }

    func testICUEpisodesMergeContiguousTransfersAndGapIsARuleParameter() {
        let (p, e, ts) = icuWorld()
        let r = StayResolver(encounters: [e], transfers: ts)
        let eps = r.icuEpisodes(patientId: p.id)
        XCTAssertEqual(eps.count, 2)
        XCTAssertEqual(eps[0].transferIds.count, 2)
        XCTAssertEqual(eps[0].id, ts[2].id, "episode id = first ICU transfer (MIMIC stay_id)")
        XCTAssertEqual(eps[0].firstCareUnit, "MICU"); XCTAssertEqual(eps[0].lastCareUnit, "SICU")
        XCTAssertEqual(eps[0].span.days ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(r.icuEpisodes(patientId: p.id, mergeGapHours: 24).count, 1, "return within 24 h merged when asked")
        XCTAssertEqual(StayStats.icu(r.stays(patientId: p.id)).stayCount, 2)
        XCTAssertEqual(StayStats.icu(r.stays(patientId: p.id)).firstDays ?? 0, 2, accuracy: 1e-9)

        let ctx = DerivationContext(patients: [p], labs: [], events: [], encounters: [e], values: [], transfers: ts)
        var count = DerivationRule(projectId: "x", targetFieldKey: "n", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                                   windowAfterDays: nil, stayMeasure: .icuStayCount)
        XCTAssertEqual(DerivationEngine.run(count, ctx).first?.value.value, "2")
        count.icuMergeGapHours = 24
        XCTAssertEqual(DerivationEngine.run(count, ctx).first?.value.value, "1")
        let first = DerivationRule(projectId: "x", targetFieldKey: "f", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                                   windowAfterDays: nil, decimals: 1, stayMeasure: .firstICULengthOfStayDays)
        XCTAssertEqual(DerivationEngine.run(first, ctx).first?.value.value, "2")
        XCTAssertEqual(DerivationEngine.run(first, ctx).first?.value.timeBasis, .stay)
        XCTAssertEqual(DerivationEngine.anchorDate(for: p, .transferIn(.ed), ctx), t(0))
        XCTAssertEqual(DerivationEngine.anchorDate(for: p, .transferIn(.icu), ctx), t(1))
        XCTAssertEqual(DerivationEngine.anchorDate(for: p, .encounterDischarge, ctx), t(8))
    }

    // MARK: hour windows, versions, time basis

    func testHourWindowAroundICUAdmissionWithPrecision() {
        let (p, e, ts) = icuWorld()
        let icuIn = t(1)
        func crp(_ v: Double, _ hours: Double, precision: TimePrecision = .minute) -> LabResult {
            let at = precision == .day ? DayMath.utc.startOfDay(for: icuIn.addingTimeInterval(hours * 3600)) : icuIn.addingTimeInterval(hours * 3600)
            return LabResult(patientId: p.id, specimen: .serum, itemId: 900042, rawName: "CRP", value: v, unit: "mg/L", sampledAt: at,
                             reviewStatus: .accepted, sampledPrecision: precision)
        }
        let labs = [crp(500, -7), crp(40, -5), crp(90, 23), crp(700, 25), crp(5000, 2)]   // 5000 is implausible (> 1000)
        let ctx = DerivationContext(patients: [p], labs: labs, events: [], encounters: [e], values: [], transfers: ts)
        var rule = DerivationRule(projectId: "x", targetFieldKey: "crp_d1", labItemIds: [900042], anchor: .icuAdmission, selection: .max,
                                  ruleKey: "first_day_lab.crp_max", version: 3, windowUnit: .hour, windowBeforeHours: 6,
                                  windowAfterHours: 24, plausibleFilter: true)
        var v = DerivationEngine.run(rule, ctx).first?.value
        XCTAssertEqual(v?.value, "90", "−7 h and +25 h are outside; the implausible value is filtered out")
        XCTAssertEqual(v?.derivedByRuleKey, "first_day_lab.crp_max")
        XCTAssertEqual(v?.derivedByRuleVersion, 3)
        XCTAssertEqual(v?.timeBasis, .sample)
        XCTAssertEqual(v?.timePrecision, .minute)
        XCTAssertEqual(v?.factTime, icuIn.addingTimeInterval(23 * 3600))
        rule.plausibleFilter = false
        XCTAssertEqual(DerivationEngine.run(rule, ctx).first?.value.value, "5000", "cleaning only when the rule asks")

        // A date-only result on the ICU day counts (day overlaps the window) but is marked day-precise.
        let dayOnly = crp(300, 30, precision: .day)          // date of icuIn + 30 h = next calendar day
        let ctx2 = DerivationContext(patients: [p], labs: labs + [dayOnly], events: [], encounters: [e], values: [], transfers: ts)
        rule.plausibleFilter = true
        v = DerivationEngine.run(rule, ctx2).first?.value
        XCTAssertEqual(v?.value, "300")
        XCTAssertEqual(v?.timePrecision, .day)
        rule.excludeImpreciseTimes = true
        XCTAssertEqual(DerivationEngine.run(rule, ctx2).first?.value.value, "90")
        XCTAssertTrue(rule.summaryZh.contains("小时"))
    }

    func testRuleVersionFingerprintAndTolerantDecoding() throws {
        let r = DerivationRule(projectId: "x", targetFieldKey: "a", labItemIds: [900001])
        var text = r; text.definitionText = "methods"; text.reference = "Light 1972"
        XCTAssertEqual(r.definitionHash, text.definitionHash, "text and citation do not change the definition")
        var win = r; win.windowAfterDays = 5
        XCTAssertNotEqual(r.definitionHash, win.definitionHash)
        XCTAssertEqual(r.ruleKey, "a")
        // A rule JSON written by the first release (no versioning keys) still decodes.
        let legacy = """
        {"id":"r1","projectId":"x","targetFieldKey":"serum_cea","labItemIds":[900001],"anchor":{"indexEvent":{}},
         "windowBeforeDays":3,"windowAfterDays":3,"selection":"nearest","preferBeforeAnchor":true,"instance":0,"censored":"keep"}
        """
        let d = try JSONDecoder().decode(DerivationRule.self, from: Data(legacy.utf8))
        XCTAssertEqual(d.ruleKey, "serum_cea"); XCTAssertEqual(d.version, 1); XCTAssertEqual(d.windowUnit, .day)
        XCTAssertEqual(d.anchor, .indexEvent)
        let round = try JSONDecoder().decode(DerivationRule.self, from: JSONEncoder().encode(win))
        XCTAssertEqual(round, win)
        let recipe = """
        {"id":"e","projectId":"x","name":"old","fields":[{"fieldKey":"a"}],"shape":"long","formats":["csv"],"missingStyle":"code",
         "reviewedOnly":false,"labelRow":false,"createdAt":0}
        """
        XCTAssertNil(try JSONDecoder().decode(ExportRecipe.self, from: Data(recipe.utf8)).predictionCutoff)
    }

    func testPredictionCutoffUsesReportTime() {
        let p = Patient(projectId: "x", studyCode: "P")
        let e = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(5))
        let early = LabResult(patientId: p.id, itemId: 900042, rawName: "CRP", value: 10, unit: "mg/L", sampledAt: t(0, 2), reportedAt: t(0, 30),
                              reviewStatus: .accepted)
        let later = LabResult(patientId: p.id, itemId: 900042, rawName: "CRP", value: 20, unit: "mg/L", sampledAt: t(0, 4), reportedAt: t(0, 6),
                              reviewStatus: .accepted)
        let dateOnly = LabResult(patientId: p.id, itemId: 900042, rawName: "CRP", value: 30, unit: "mg/L",
                                 reportedAt: DayMath.utc.startOfDay(for: t(1)), reviewStatus: .accepted, reportedPrecision: .day)
        let rule = DerivationRule(projectId: "x", targetFieldKey: "crp", labItemIds: [900042], anchor: .none, windowBeforeDays: nil,
                                  windowAfterDays: nil, selection: .first)
        var ctx = DerivationContext(patients: [p], labs: [early, later, dateOnly], events: [], encounters: [e], values: [])
        XCTAssertEqual(DerivationEngine.run(rule, ctx).first?.value.value, "10")
        ctx.cutoff = PredictionCutoff(anchor: .admission, hours: 24)
        XCTAssertEqual(DerivationEngine.run(rule, ctx).first?.value.value, "20", "the first sample was reported after the cutoff")
        ctx.cutoff = PredictionCutoff(anchor: .admission, hours: 36)
        XCTAssertEqual(DerivationEngine.run(rule, ctx).first?.value.value, "10", "reported at + 30 h: known by + 36 h")
        let last = DerivationRule(projectId: "x", targetFieldKey: "crp", labItemIds: [900042], anchor: .none, windowBeforeDays: nil,
                                  windowAfterDays: nil, selection: .last)
        XCTAssertEqual(DerivationEngine.run(last, ctx).first?.value.value, "20", "a date-only report counts as known only at the end of its day")
        ctx.cutoff = PredictionCutoff(anchor: .admission, hours: 48)
        XCTAssertEqual(DerivationEngine.run(last, ctx).first?.value.value, "30")
        XCTAssertEqual(DerivationEngine.run(last, ctx).first?.value.timeBasis, .report)
    }

    // MARK: outcomes

    func testOutcomesNormaliseAndDerive() {
        let p = Patient(projectId: "x", studyCode: "P"), q = Patient(projectId: "x", studyCode: "Q"), r = Patient(projectId: "x", studyCode: "R")
        let died = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(5), deathAt: t(5))
        XCTAssertEqual(died.dischargeDisposition, .died, "a death time implies death")
        XCTAssertEqual(died.inHospitalDeath, true)
        let ama = Encounter(patientId: q.id, admitAt: t(0), dischargeAt: t(3), dischargeDisposition: .againstAdvice)
        XCTAssertEqual(ama.inHospitalDeath, false)
        let unknown = Encounter(patientId: r.id, admitAt: t(0), dischargeAt: t(3))
        XCTAssertNil(unknown.inHospitalDeath)
        let ctx = DerivationContext(patients: [p, q, r], labs: [], events: [], encounters: [died, ama, unknown], values: [])
        let death = DerivationRule(projectId: "x", targetFieldKey: "d", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                                   windowAfterDays: nil, stayMeasure: .inHospitalDeath)
        let out = Dictionary(DerivationEngine.run(death, ctx).map { ($0.value.patientId, $0.value.value) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(out[p.id], "1"); XCTAssertEqual(out[q.id], "0"); XCTAssertNil(out[r.id] ?? nil, "unknown disposition → no value")
        let amaRule = DerivationRule(projectId: "x", targetFieldKey: "a", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                                     windowAfterDays: nil, stayMeasure: .dischargeAgainstAdvice)
        let a = Dictionary(DerivationEngine.run(amaRule, ctx).map { ($0.value.patientId, $0.value.value) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(a[q.id], "1"); XCTAssertEqual(a[p.id], "0")
        let los = DerivationRule(projectId: "x", targetFieldKey: "l", labItemIds: [], anchor: .none, windowBeforeDays: nil,
                                 windowAfterDays: nil, decimals: 1, stayMeasure: .hospitalLengthOfStayDays)
        XCTAssertEqual(DerivationEngine.run(los, ctx).first { $0.value.patientId == q.id }?.value.value, "3")
    }

    func testOutcomeQC() {
        var p = Patient(projectId: "x", studyCode: "P")
        p.lastKnownAliveDate = t(40); p.deathDate = t(20)
        let died = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(5), dischargeDisposition: .died)
        let after = Encounter(patientId: p.id, admitAt: t(10), dischargeAt: t(12))
        let q = Patient(projectId: "x", studyCode: "Q")
        let qDied = Encounter(patientId: q.id, admitAt: t(0), dischargeAt: t(2), deathAt: t(2))
        let issues = QCEngine.outcomeIssues(patients: [p, q], encounters: [died, after, qDied])
        let details = issues.map(\.detail)
        XCTAssertTrue(details.contains("died_without_time"))
        XCTAssertTrue(details.contains("admission_after_death"))
        XCTAssertTrue(details.contains { $0.hasPrefix("alive_after_death") })
        XCTAssertTrue(issues.contains { $0.patientId == q.id && $0.detail == "patient_death_missing" })
        XCTAssertTrue(issues.allSatisfy { $0.kind == .outcomeConsistency })
    }

    // MARK: departments

    func testServiceDepartmentScopeSeparatesBorrowedBeds() {
        let p = Patient(projectId: "x", studyCode: "P")
        let e = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(6))
        let borrowed = Transfer(encounterId: e.id, patientId: p.id, department: "心内科二病区", inAt: t(0), outAt: t(3), serviceDepartment: "呼吸科")
        let own = Transfer(encounterId: e.id, patientId: p.id, department: "呼吸内科", inAt: t(3))
        XCTAssertEqual(borrowed.responsibleDepartment, "呼吸科"); XCTAssertEqual(own.responsibleDepartment, "呼吸内科")
        let labs = [LabResult(patientId: p.id, itemId: 900041, rawName: "WBC", value: 5, unit: "10^9/L", sampledAt: t(1), reviewStatus: .accepted),
                    LabResult(patientId: p.id, itemId: 900041, rawName: "WBC", value: 9, unit: "10^9/L", sampledAt: t(4), reviewStatus: .accepted)]
        let ctx = DerivationContext(patients: [p], labs: labs, events: [], encounters: [e], values: [], transfers: [borrowed, own])
        var r = DerivationRule(projectId: "x", targetFieldKey: "w", labItemIds: [900041], anchor: .none, windowBeforeDays: nil,
                               windowAfterDays: nil, selection: .first, scope: .department("呼吸科"))
        XCTAssertEqual(DerivationEngine.run(r, ctx).first?.value.value, "9", "bed department: only the own ward")
        r.scope = .serviceDepartment("呼吸科")
        XCTAssertEqual(DerivationEngine.run(r, ctx).first?.value.value, "5", "responsible department: the borrowed bed counts")
    }

    // MARK: transfer import

    func testTransferImportFromSpreadsheetColumns() throws {
        let p1 = Patient(projectId: "x", studyCode: "C01-0001", sourceRecordId: "A1")
        let existing = Encounter(patientId: p1.id, admitAt: t(0), dischargeAt: t(10))
        let table = Table(name: "stays", header: ["研究编号", "姓名", "住院次数", "入院时间", "出院时间", "科室", "负责科室", "转入时间", "转出时间"], rows: [
            ["A1", "张三", "1", "2025-01-10 08:00", "2025-01-20 08:00", "呼吸科", "", "2025-01-10 08:00", "2025-01-12 08:00"],
            ["A1", "张三", "1", "2025-01-10 08:00", "2025-01-20 08:00", "重症医学科", "呼吸科", "2025-01-12 08:00", "2025-01-14"],
            ["A1", "张三", "1", "2025-01-10 08:00", "2025-01-20 08:00", "重症医学科", "", "2025-01-12 08:00", ""],   // duplicate
            ["B7", "李四", "1", "2025-02-01", "", "呼吸科", "", "2025-02-01", ""],
            ["B7", "李四", "1", "2025-02-01", "", "急诊", "", "2025-01-31 22:00", "2025-01-30 22:00"],              // out < in
            ["", "", "", "", "", "呼吸科", "", "2025-02-01", ""],
        ])
        let plan = try XCTUnwrap(TransferImporter.plan(table))
        XCTAssertEqual(plan.droppedIdentifierColumns, ["姓名"])
        XCTAssertEqual(table.header[plan.serviceDepartmentColumn!], "负责科室")
        XCTAssertEqual(table.header[plan.departmentColumn], "科室")
        let r = TransferImporter.run(plan, projectId: "x", patients: [p1], encounters: [existing], transfers: [], studyCodePrefix: "C01",
                                     actor: "t", shiftSeed: { 7 })
        XCTAssertEqual(r.transfers.count, 3)
        XCTAssertEqual(r.newPatients.map(\.sourceRecordId), ["B7"])
        XCTAssertEqual(r.newEncounters.count, 1, "A1 joins its existing same-day admission; B7 gets a new one")
        XCTAssertEqual(Set(r.issues.map(\.kind)), [.duplicate, .outBeforeIn, .emptyRecordId])
        let icu = try XCTUnwrap(r.transfers.first { $0.department == "重症医学科" })
        XCTAssertEqual(icu.careUnitType, .icu); XCTAssertEqual(icu.serviceDepartment, "呼吸科")
        XCTAssertEqual(icu.encounterId, existing.id)
        XCTAssertEqual(icu.outPrecision, .day); XCTAssertEqual(icu.inPrecision, .minute)
        XCTAssertEqual(icu.method, .import)
        let b = try XCTUnwrap(r.transfers.first { $0.patientId == r.newPatients[0].id })
        XCTAssertEqual(b.inPrecision, .day)
        XCTAssertEqual(r.newEncounters[0].admitPrecision, .day)

        // Without admission columns: rows join the admission containing them, or a new one spanning them.
        let t2 = Table(name: "s", header: ["record_id", "department", "in_at", "out_at"], rows: [
            ["A1", "ICU", "2025-01-15 09:00", "2025-01-16 09:00"],
            ["A1", "呼吸科", "2025-03-01 09:00", "2025-03-05 09:00"],
            ["A1", "ICU", "2025-03-05 09:00", "2025-03-07 09:00"],
        ])
        let r2 = TransferImporter.run(try XCTUnwrap(TransferImporter.plan(t2)), projectId: "x", patients: [p1], encounters: [existing],
                                      transfers: [], studyCodePrefix: "C01", actor: "t")
        XCTAssertEqual(r2.transfers.filter { $0.encounterId == existing.id }.count, 1)
        XCTAssertEqual(r2.newEncounters.count, 1)
        XCTAssertEqual(r2.newEncounters[0].dischargeAt.map { DayMath.iso($0) }, "2025-03-07 09:00")
        XCTAssertNil(TransferImporter.plan(Table(name: "x", header: ["研究编号", "值"], rows: [])), "needs department and in time")
    }

    // MARK: demo + export

    func testDemoCarriesSpecimensObservationsAndOutcomes() {
        let demo = DemoData.make()
        XCTAssertTrue(demo.labs.allSatisfy { $0.specimenId != nil })
        XCTAssertTrue(demo.labs.allSatisfy { ItemIDs.builtInLab.contains($0.itemId ?? 0) })
        XCTAssertEqual(Set(demo.labs.compactMap(\.specimenId)).count, demo.specimens.count)
        XCTAssertTrue(demo.specimens.contains { $0.priority == .stat })
        XCTAssertGreaterThanOrEqual(demo.observations.filter { $0.itemId == ItemIDs.temperature }.count, 15)
        XCTAssertEqual(demo.observations.filter { $0.itemId == 940001 }.count, demo.patients.count * 3)
        XCTAssertTrue(demo.observations.filter { $0.itemId == 940001 }.allSatisfy { $0.timePrecision == .day })
        XCTAssertEqual(demo.encounters.filter { $0.dischargeDisposition == .againstAdvice }.count, 1)
        XCTAssertEqual(demo.encounters.filter { $0.inHospitalDeath == true }.count, 1)
        XCTAssertEqual(demo.patients.filter { $0.deathDate != nil }.count, 2)
        // Derived values carry rule versions and time bases; temperature now comes from observations.
        let temp = demo.values.filter { $0.fieldKey == "temp_max" }
        XCTAssertFalse(temp.isEmpty)
        XCTAssertTrue(temp.allSatisfy { $0.timeBasis == .observation && $0.derivedByRuleKey == "wang.temp_max" && $0.derivedByRuleVersion == 1 })
        XCTAssertTrue(demo.values.filter { $0.fieldKey == "serum_cea" }.allSatisfy { $0.timeBasis == .sample })
        XCTAssertEqual(demo.values.filter { $0.fieldKey == "in_hospital_death" && $0.value == "1" }.count, 1)
        XCTAssertEqual(demo.values.filter { $0.fieldKey == "discharge_ama" && $0.value == "1" }.count, 1)
        XCTAssertGreaterThan(demo.values.filter { $0.fieldKey == "crp_icu_d1_max" }.count, 0)
        let issues = QCEngine.run(fields: demo.fields, values: demo.values, labs: demo.labs, config: StudyTemplates.pleuralWangQC,
                                  events: demo.events, encounters: demo.encounters, transfers: demo.transfers,
                                  observations: demo.observations, patients: demo.patients)
        XCTAssertFalse(issues.contains { $0.kind == .outcomeConsistency && $0.severity == .error })
    }

    func testExportsCarryTimesStaysAndOutcomeColumns() throws {
        let demo = DemoData.make()
        let ctx = DerivationContext(patients: demo.patients, labs: demo.labs, events: demo.events, encounters: demo.encounters,
                                    values: demo.values, transfers: demo.transfers, observations: demo.observations)
        let keys = ["serum_cea", "crp_icu_24h_max", "temp_max", "in_hospital_death"]
        let input = ExportInput(project: demo.project, fields: demo.fields, patients: demo.patients, values: demo.values, version: nil,
                                context: ctx, rules: demo.rules)
        let long = Exporter.bundle(ExportRecipe(projectId: demo.project.id, name: "l", fields: keys.map { RecipeField(fieldKey: $0) }, shape: .long), input)
        let data = try XCTUnwrap(long.first { $0.name.hasSuffix(".csv") && !$0.name.hasPrefix("codebook") && $0.name != "value_times.csv" && $0.name != "missing_report.csv" })
        let rows = CSV.parse(String(decoding: data.data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: ""))
        let h = rows[0]
        for c in ["fact_time", "time_basis", "time_precision", "rule_key", "rule_version", "encounter_id", "stay_id", "department", "care_unit"] {
            XCTAssertTrue(h.contains(c), c)
        }
        func col(_ r: [String], _ name: String) -> String { r[h.firstIndex(of: name)!] }
        let crp = rows.dropFirst().filter { col($0, "field_key") == "crp_icu_24h_max" }
        XCTAssertFalse(crp.isEmpty)
        XCTAssertTrue(crp.allSatisfy { col($0, "care_unit") == "icu" && !col($0, "stay_id").isEmpty && col($0, "time_basis") == "sample" })
        XCTAssertTrue(crp.allSatisfy { col($0, "rule_key") == "icu.crp_first24h_max" && col($0, "rule_version") == "1" })
        let temp = rows.dropFirst().filter { col($0, "field_key") == "temp_max" }
        XCTAssertTrue(temp.allSatisfy { col($0, "time_basis") == "observation" && !col($0, "encounter_id").isEmpty })
        XCTAssertTrue(long.contains { $0.name == "value_times.csv" })
        XCTAssertTrue(long.contains { $0.name == "codebook_columns.csv" })
        let md = String(decoding: try XCTUnwrap(long.first { $0.name == "codebook.md" }).data, as: UTF8.self)
        for c in ["time_basis", "time_precision", "rule_version", "stay_id", "discharge_disposition", "last_known_alive_date", "icu_episode_id"] {
            XCTAssertTrue(md.contains(c), "codebook explains \(c)")
        }
        let times = CSV.parse(String(decoding: try XCTUnwrap(long.first { $0.name == "value_times.csv" }).data, as: UTF8.self)
            .replacingOccurrences(of: "\u{FEFF}", with: ""))
        XCTAssertEqual(times[0], ["study_code", "field_key", "instance", "array_index", "origin", "fact_time", "time_basis", "time_precision",
                                  "rule_key", "rule_version", "source_fact_id", "review_status"])

        // Admission rows: disposition, death and follow-up columns.
        let enc = StayExport.table(fields: [], patients: demo.patients, values: demo.values, shape: .widePerEncounter, missingStyle: .code,
                                   context: ctx, rules: [:])
        let i = enc.header.firstIndex(of: "discharge_disposition")!
        XCTAssertTrue(enc.rows.contains { $0[i] == "againstAdvice" })
        let j = enc.header.firstIndex(of: "in_hospital_death")!
        XCTAssertEqual(enc.rows.filter { $0[j] == "1" }.count, 1)
        XCTAssertTrue(enc.header.contains("last_known_alive_date"))
        let stays = StayExport.table(fields: [], patients: demo.patients, values: demo.values, shape: .widePerStay, missingStyle: .code,
                                     context: ctx, rules: [:])
        let e = stays.header.firstIndex(of: "icu_episode_id")!, u = stays.header.firstIndex(of: "is_icu")!
        XCTAssertTrue(stays.rows.allSatisfy { ($0[u] == "1") == !$0[e].isEmpty })

        // Prediction cutoff: re-derives rule fields from what was known by admission + 24 h.
        var recipe = ExportRecipe(projectId: demo.project.id, name: "p", fields: [RecipeField(fieldKey: "wbc_resp_first")], shape: .long,
                                  predictionCutoff: PredictionCutoff(anchor: .admission, hours: 1))
        let cut = ExportPreparation.values(recipe: recipe, patients: demo.patients, current: demo.values, context: ctx, version: nil,
                                           projectId: demo.project.id, rules: demo.rules)
        XCTAssertTrue(cut.filter { $0.fieldKey == "wbc_resp_first" }.isEmpty, "WBC at admission + 6 h is reported later than + 1 h")
        recipe.predictionCutoff = PredictionCutoff(anchor: .admission, hours: 24)
        let later = ExportPreparation.values(recipe: recipe, patients: demo.patients, current: demo.values, context: ctx, version: nil,
                                             projectId: demo.project.id, rules: demo.rules)
        XCTAssertFalse(later.filter { $0.fieldKey == "wbc_resp_first" }.isEmpty)
        let readme = String(decoding: try XCTUnwrap(Exporter.bundle(recipe, input).first { $0.name == "README.md" }).data, as: UTF8.self)
        XCTAssertTrue(readme.contains("Prediction cutoff"))
    }

    func testObservationsJoinTimelineAndStays() {
        let (p, e, ts) = icuWorld()
        let o = ClinicalObservation(patientId: p.id, itemId: 940001, observedAt: t(1, 6), value: 400, unit: "mL/d", method: .rule)
        let res = StayAssignment.assign(labs: [], events: [], documents: [], observations: [o], resolver: StayResolver(encounters: [e], transfers: ts))
        XCTAssertEqual(res.observations[0].transferId, ts[2].id)
        XCTAssertEqual(res.changedObservationIds, [o.id])
        let tl = PatientTimeline.build(patientId: p.id, encounters: [e], transfers: ts, labs: [], events: [], documents: [], observations: [o])
        XCTAssertEqual(tl.encounters[0].stays[2].facts.first?.kind, .observation)
        let qc = QCEngine.run(fields: [], values: [], labs: [], config: QCConfig(),
                              observations: [ClinicalObservation(patientId: p.id, itemId: ItemIDs.temperature, observedAt: t(1), value: 52, unit: "°C")])
        XCTAssertTrue(qc.contains { $0.kind == .implausibleLab })
    }
}
