// b19 (proposal-b14-fixes.md A–D + 优化建议 v2): 原图定位 of model values (no false highlight), consistency check,
// one card for a value and the fact it came from, 其他化验 / 未用的观察记录 out of the main queue, the batch-confirm rule,
// the identity display of an identity-admin device (masking, search), the change-list template draft with its token cap,
// the designer timing estimate and the review trace. Synthetic data only.

import XCTest
@testable import CohortCore

final class B19Tests: XCTestCase {
    let pid = "proj"

    // MARK: page fixtures

    /// A lab report row "癌胚抗原  CEA  1.04  ng/mL  0-5" as three cells, and a narrative line.
    private func labPage() -> PageText {
        let row = [TextFragment(text: "癌胚抗原", box: SourceBox(x: 0.10, y: 0.30, width: 0.10, height: 0.02)),
                   TextFragment(text: "CEA", box: SourceBox(x: 0.22, y: 0.30, width: 0.05, height: 0.02)),
                   TextFragment(text: "1.04", box: SourceBox(x: 0.40, y: 0.30, width: 0.05, height: 0.02)),
                   TextFragment(text: "ng/mL", box: SourceBox(x: 0.50, y: 0.30, width: 0.06, height: 0.02)),
                   TextFragment(text: "0-5", box: SourceBox(x: 0.62, y: 0.30, width: 0.04, height: 0.02))]
        let date = [TextFragment(text: "采样时间：2025-04-28 10:20", box: SourceBox(x: 0.10, y: 0.80, width: 0.30, height: 0.02))]
        let other = [TextFragment(text: "白细胞计数 WBC 1.04", box: SourceBox(x: 0.10, y: 0.40, width: 0.30, height: 0.02))]
        return PageText(page: 1, lines: RowAssembler.rows(row + other + date, page: 1), source: .pdfText)
    }

    /// A vitals grid: header 体温(℃) 脉搏 呼吸 血压; two rows.
    private func gridPage() -> PageText {
        func f(_ t: String, _ x: Double, _ y: Double, _ w: Double = 0.05) -> TextFragment { TextFragment(text: t, box: SourceBox(x: x, y: y, width: w, height: 0.015)) }
        let frs = [f("日期", 0.10, 0.20), f("体温(℃)", 0.20, 0.20, 0.06), f("脉搏(次/分)", 0.30, 0.20, 0.08), f("呼吸(次/分)", 0.40, 0.20, 0.08),
                   f("血压(mmHg)", 0.50, 0.20, 0.09),
                   f("09-16", 0.10, 0.23), f("38.4", 0.20, 0.23, 0.03), f("82", 0.30, 0.23, 0.02), f("18", 0.40, 0.23, 0.02), f("130/63", 0.50, 0.23, 0.05),
                   f("09-17", 0.10, 0.26), f("36.8", 0.20, 0.26, 0.03), f("18", 0.30, 0.26, 0.02), f("20", 0.40, 0.26, 0.02), f("125/81", 0.50, 0.26, 0.05)]
        return PageText(page: 2, lines: RowAssembler.rows(frs, page: 2), source: .ocr)
    }

    func testLocateSameLineLabelAndNeverWithoutLabel() throws {
        let pages = [labPage()]
        let cea = try XCTUnwrap(SourceLocator.locate(LocateQuery(values: ["1.04"], labels: SourceLocator.labels(itemId: 900001)), pages: pages))
        XCTAssertEqual(cea.page, 1)
        XCTAssertEqual(cea.basis, .sameLine)
        XCTAssertTrue(cea.lineText.contains("癌胚抗原"), "the CEA row, not the WBC 1.04 line")
        XCTAssertEqual(cea.box.y, 0.30, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(cea.box.x + cea.box.width, 0.44, "the highlight reaches the value cell")
        // The value printed only next to another item's label, or with no label at all → not located (whole page).
        XCTAssertNil(SourceLocator.locate(LocateQuery(values: ["1.04"], labels: ["血红蛋白", "Hb"]), pages: pages))
        XCTAssertNil(SourceLocator.locate(LocateQuery(values: ["9.99"], labels: ["癌胚抗原"]), pages: pages))
        // A date / time is not a value: "10:20" never gives 20, "2025-04-28" never gives 28.
        XCTAssertNil(SourceLocator.locate(LocateQuery(values: ["20"], labels: ["采样时间"]), pages: pages))
    }

    /// An item code between the name and the value ("CYFRA21-1", "CA125", "(LYMPH#)") is part of the name; a real
    /// number between them still blocks the match.
    func testLocateAcrossItemCodes() throws {
        func line(_ t: String, _ y: Double) -> TextFragment { TextFragment(text: t, box: SourceBox(x: 0.1, y: y, width: 0.6, height: 0.02)) }
        let page = PageText(page: 1, lines: RowAssembler.rows([line("2 细胞角蛋白19片段 CYFRA21-1 101.50 ng/mL", 0.2),
                                                                line("淋巴细胞绝对值(LYMPH#) 2.71 ×10^9/L 1.1-3.2", 0.3),
                                                                line("癌胚抗原 5.2 3.8 ng/mL", 0.4)], page: 1), source: .pdfText)
        XCTAssertNotNil(SourceLocator.locate(LocateQuery(values: ["101.50"], labels: ["细胞角蛋白19片段"]), pages: [page]))
        XCTAssertNotNil(SourceLocator.locate(LocateQuery(values: ["2.71"], labels: ["淋巴细胞绝对值"]), pages: [page]))
        XCTAssertNil(SourceLocator.locate(LocateQuery(values: ["3.8"], labels: ["癌胚抗原"]), pages: [page]), "another number in between")
    }

    func testLocateGridColumnAndPressurePair() throws {
        let pages = [gridPage()]
        let t = try XCTUnwrap(SourceLocator.locate(LocateQuery(values: ["38.4"], labels: SourceLocator.labels(itemId: 910001)), pages: pages))
        XCTAssertEqual(t.basis, .columnHeader)
        XCTAssertEqual(t.box.x, 0.20, accuracy: 0.01)
        // 18 is a pulse on 09-17 and a respiration on 09-16: a pulse query lands in the pulse column only.
        let p = try XCTUnwrap(SourceLocator.locate(LocateQuery(values: ["18"], labels: SourceLocator.labels(itemId: 910002)), pages: pages))
        XCTAssertEqual(p.box.x, 0.30, accuracy: 0.01)
        XCTAssertEqual(p.box.y, 0.26, accuracy: 0.005)
        // Diastolic 63 is the second number of 130/63; a diastolic query never lands on a systolic 125.
        let d = try XCTUnwrap(SourceLocator.locate(LocateQuery(values: ["63"], labels: SourceLocator.labels(itemId: 910005), pairSecond: true), pages: pages))
        XCTAssertEqual(d.box.y, 0.23, accuracy: 0.005)
        XCTAssertNil(SourceLocator.locate(LocateQuery(values: ["125"], labels: SourceLocator.labels(itemId: 910005), pairSecond: true), pages: pages))
        // Narrative chart shorthand and a coded label with digits.
        let narrative = PageText.plain("入院T:37.0°C，P 86次/分，BP 130/63mmHg。CA125:71.0U/mL↑，CYFRA21-1:9.24μg/L", page: 3)
        XCTAssertNotNil(SourceLocator.locate(LocateQuery(values: ["37.0"], labels: SourceLocator.labels(itemId: 910001)), pages: [narrative]))
        XCTAssertNotNil(SourceLocator.locate(LocateQuery(values: ["63"], labels: SourceLocator.labels(itemId: 910005), pairSecond: true), pages: [narrative]))
        XCTAssertNotNil(SourceLocator.locate(LocateQuery(values: ["71.0"], labels: ["糖类抗原125", "CA125"]), pages: [narrative]))
        XCTAssertNotNil(SourceLocator.locate(LocateQuery(values: ["9.24"], labels: ["CYFRA21-1"]), pages: [narrative]))
        XCTAssertNil(SourceLocator.locate(LocateQuery(values: ["125"], labels: ["CA125"]), pages: [narrative]), "the 125 of CA125 is the name")
    }

    func testConsistencyIncludingUnitConversion() {
        XCTAssertEqual(ValueConsistency.check(extracted: "1.04", unit: "ng/mL", printed: "1.04↑", printedUnit: "").state, .same)
        XCTAssertEqual(ValueConsistency.check(extracted: "1.04", unit: "ng/mL", printed: "1.O4", printedUnit: "").state, .differs)
        XCTAssertEqual(ValueConsistency.check(extracted: "<0.50", unit: "", printed: "<0.50", printedUnit: "").state, .same)
        XCTAssertEqual(ValueConsistency.check(extracted: "0.50", unit: "", printed: "<0.50", printedUnit: "").state, .differs, "comparator counts")
        // Glucose 7.2 mmol/L printed, 129.7 mg/dL stored.
        let c = ValueConsistency.check(extracted: "129.7", unit: "mg/dL", printed: "7.2", printedUnit: "mmol/L", itemId: 900016)
        XCTAssertTrue(c.isConsistent, "\(c.state)")
        XCTAssertEqual(ValueConsistency.check(extracted: "阳性", unit: "", printed: "阳性(+)", printedUnit: "").state, .same)
        XCTAssertEqual(ValueConsistency.unitAfter("91.3", in: "胸水ADA91.3u/L↑"), "u/L")
    }

    // MARK: queue

    private struct QFix {
        var fields: [FieldDefinition]; var patients: [Patient]; var values: [FieldValue]; var labs: [LabResult]; var obs: [ClinicalObservation]
    }

    private func queueFixture() -> QFix {
        let fields = [FieldDefinition(projectId: pid, key: "serum_cea", fieldNumber: 1008, label: "血清 CEA", type: .number, unit: "ng/mL",
                                      requirement: .required, collection: .derived, labItemId: 900001, specimen: .serum),
                      FieldDefinition(projectId: pid, key: "temp_max", fieldNumber: 1004, label: "体温（最高）", type: .number, unit: "°C",
                                      requirement: .required, collection: .derived, labItemId: 910001)]
        let p = Patient(projectId: pid, studyCode: "DEMO-008")
        let cea = LabResult(patientId: p.id, specimen: .serum, itemId: 900001, rawName: "癌胚抗原", value: 1.04, unit: "ng/mL",
                            sourceDocumentId: "doc1", sourcePage: 1, sourceBox: SourceBox(x: 0.1, y: 0.3, width: 0.4, height: 0.02),
                            method: .rule, confidence: 0.95, valueRaw: "1.04")
        let alt = LabResult(patientId: p.id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L", sourceDocumentId: "doc1",
                            sourcePage: 1, sourceBox: SourceBox(x: 0.1, y: 0.4, width: 0.4, height: 0.02), method: .rule, confidence: 0.95)
        let v = FieldValue(projectId: pid, patientId: p.id, fieldKey: "serum_cea", value: "1.04", origin: .derived, sourceFactId: cea.id,
                           confidence: 1, reviewStatus: .pending, derivedByRuleKey: "wang.serum_cea", derivedByRuleVersion: 1)
        let temp = ClinicalObservation(patientId: p.id, itemId: 910001, valueRaw: "38.4", value: 38.4, unit: "°C", sourceDocumentId: "doc2",
                                       sourcePage: 2, sourceBox: SourceBox(x: 0.2, y: 0.23, width: 0.03, height: 0.015), method: .rule, confidence: 0.9)
        let pulse = ClinicalObservation(patientId: p.id, itemId: 910002, valueRaw: "82", value: 82, unit: "/min", sourceDocumentId: "doc2",
                                        method: .rule, confidence: 0.9)
        return QFix(fields: fields, patients: [p], values: [v], labs: [cea, alt], obs: [temp, pulse])
    }

    private func build(_ f: QFix, legacy: Bool = false) -> WorkQueue {
        WorkQueue.build(fields: f.fields, patients: f.patients, values: f.values, labs: f.labs, events: [], observations: f.obs, qc: [],
                        missing: [], legacy: legacy)
    }

    func testValueAndItsLabAreOneCardAndUnusedFactsLeaveTheQueue() throws {
        let f = queueFixture()
        let legacy = build(f, legacy: true)
        XCTAssertEqual(legacy.review.count, 5, "b18: value + CEA row + ALT row + temperature + pulse")
        let q = build(f)
        XCTAssertEqual(q.review.count, 2, "b19: F1008 血清 CEA (with 癌胚抗原 folded in) + temperature (used by temp_max)")
        let item = try XCTUnwrap(q.review.first { $0.fieldKey == "serum_cea" })
        XCTAssertEqual(item.linked, .lab(f.labs[0].id))
        XCTAssertEqual(item.documentId, "doc1", "a derived value opens its lab's record")
        XCTAssertFalse(q.review.contains { $0.subject == .lab(f.labs[0].id) }, "癌胚抗原 is not a second row")
        XCTAssertEqual(q.otherLabs.map(\.subject), [.lab(f.labs[1].id)], "ALT: no variable uses it → 其他化验")
        XCTAssertEqual(q.unusedObservations.map(\.subject), [.observation(f.obs[1].id)], "pulse: 未用的观察记录")
        XCTAssertEqual(q.total, 2, "the badge counts the main queue only")
        XCTAssertNotNil(q.item(id: q.otherLabs[0].id), "an 其他化验 row can still be opened")
        // Narrowed to the patient / the record (病历详情 → N 项待核对 →).
        XCTAssertEqual(q.filtered(.document("doc2")).review.count, 1)
        XCTAssertEqual(q.filtered(.patient("someone-else")).total, 0)
        XCTAssertEqual(q.reviewCount(.document("doc1")), 1)
    }

    func testEvidenceSourceTagAndBatchRule() throws {
        let f = queueFixture()
        let q = build(f)
        let ctx = ReviewContext(fields: f.fields, values: f.values, labs: f.labs, observations: f.obs, events: [])
        let item = try XCTUnwrap(q.review.first { $0.fieldKey == "serum_cea" })
        let e = try XCTUnwrap(ReviewEvidence.of(item, in: ctx))
        XCTAssertEqual(e.fromFact?.name, "癌胚抗原")
        XCTAssertEqual(e.fromFact?.value, "1.04")
        XCTAssertEqual(e.fromFact?.unit, "ng/mL")
        XCTAssertEqual(e.tag, .derived)
        XCTAssertTrue(e.isLocated)
        XCTAssertTrue(e.consistency.isConsistent)
        XCTAssertEqual(ReviewBatch.eligible(q.review, in: ctx, threshold: 0.8).count, 2, "rule-read, highlighted, printed = extracted")
        // A model value, a value not found on its page and a value that disagrees with its print stay one by one.
        var g = f
        g.labs[0].method = .model
        XCTAssertFalse(ReviewBatch.isEligible(build(g).review.first { $0.fieldKey == "serum_cea" }!, in: ReviewContext(fields: g.fields, values: g.values, labs: g.labs, observations: g.obs, events: []), threshold: 0.8))
        var h = f
        h.obs[0].sourceBox = nil
        let hq = build(h)
        XCTAssertFalse(ReviewBatch.isEligible(hq.review.first { $0.subject == .observation(h.obs[0].id) }!, in: ReviewContext(fields: h.fields, values: h.values, labs: h.labs, observations: h.obs, events: []), threshold: 0.8))
        var k = f
        k.labs[0].valueRaw = "1.O4"
        let kq = build(k)
        let kctx = ReviewContext(fields: k.fields, values: k.values, labs: k.labs, observations: k.obs, events: [])
        let ke = try XCTUnwrap(ReviewEvidence.of(kq.review.first { $0.fieldKey == "serum_cea" }!, in: kctx))
        XCTAssertEqual(ke.consistency.state, .differs, "printed 1.O4 vs extracted 1.04 → yellow, both shown")
        XCTAssertFalse(ReviewBatch.isEligible(kq.review.first { $0.fieldKey == "serum_cea" }!, in: kctx, threshold: 0.8))
        // A value read from an observation whose print keeps its unit ("36.8℃") agrees with it and may be batched.
        var o = f
        o.obs[0].valueRaw = "38.4°C"
        let tv = FieldValue(projectId: pid, patientId: f.patients[0].id, fieldKey: "temp_max", value: "38.4", origin: .extracted,
                            sourceFactId: o.obs[0].id, sourceDocumentId: "doc2", confidence: 0.9, reviewStatus: .pending, updatedBy: RuleFieldFiller.version)
        o.values.append(tv)
        let oq = build(o)
        let octx = ReviewContext(fields: o.fields, values: o.values, labs: o.labs, observations: o.obs, events: [])
        let tItem = try XCTUnwrap(oq.review.first { $0.subject == .value(tv.id) })
        XCTAssertEqual(ReviewEvidence.of(tItem, in: octx)?.consistency.state, .same, "printed 38.4°C = value 38.4")
        XCTAssertTrue(ReviewBatch.isEligible(tItem, in: octx, threshold: 0.8))
        // A model answer without a fact: source tag 大模型.
        let mv = FieldValue(projectId: pid, patientId: f.patients[0].id, fieldKey: "serum_cea", value: "1.75", origin: .extracted,
                            sourceDocumentId: "doc1", confidence: 0.78, reviewStatus: .pending, updatedBy: "medgemma-2")
        XCTAssertEqual(SourceTag.of(mv, fact: nil), .model)
        let rv = FieldValue(projectId: pid, patientId: f.patients[0].id, fieldKey: "serum_cea", value: "1.75", origin: .extracted,
                            sourceDocumentId: "doc1", confidence: 0.85, reviewStatus: .pending, updatedBy: RuleFieldFiller.version)
        XCTAssertEqual(SourceTag.of(rv, fact: nil), .rule)
    }

    func testSourceAttachLocatesModelValuesAndNeverGuesses() {
        let field = FieldDefinition(projectId: pid, key: "serum_cea", fieldNumber: 1008, label: "血清 CEA", type: .number, unit: "ng/mL", labItemId: 900001)
        let esr = FieldDefinition(projectId: pid, key: "esr", fieldNumber: 1005, label: "血沉", type: .number, unit: "mm/h", labItemId: 900040)
        var out = ExtractionOutput(fieldValues: [
            FieldValue(projectId: pid, patientId: "p", fieldKey: "serum_cea", value: "1.04", origin: .extracted, sourceDocumentId: "d", confidence: 0.78, reviewStatus: .pending),
            FieldValue(projectId: pid, patientId: "p", fieldKey: "esr", value: "43", origin: .extracted, sourceDocumentId: "d", confidence: 0.7, reviewStatus: .pending),
        ], engine: "test")
        let r = SourceAttach.locate(&out, pages: [labPage()], fields: [field, esr])
        XCTAssertEqual(r.located, 1); XCTAssertEqual(r.notLocated, 1)
        XCTAssertEqual(out.fieldValues[0].sourcePage, 1)
        XCTAssertNotNil(out.fieldValues[0].sourceBox)
        XCTAssertNil(out.fieldValues[1].sourceBox, "血沉 43 is not printed: no box (the card shows the whole page)")
    }

    // MARK: identity

    func testIdentityDisplayStaysInTheVaultMaskedAndSearchable() throws {
        let fp = IdentityFingerprinter(keys: .generate())
        let probe = fp.probe(IdentityFields(nationalId: nil, admissionNumber: "SY9000777", name: "张三", sex: "M", birthDate: "1961-01-02"),
                             medicalRecordNumberEnabled: false)
        XCTAssertEqual(probe.display?.name, "张三")
        XCTAssertEqual(probe.display?.admissionNumbers, ["SY9000777"])
        var v = IdentityVault(projectId: pid, owner: IdentityAdmin(deviceId: "dev", displayName: "me", isOwner: true))
        v.register(probe, patientId: "p1", studyCode: "DEMO-004", encounterId: "e1")
        let p2 = fp.probe(IdentityFields(admissionNumber: "SY9000901", name: "张三"), medicalRecordNumberEnabled: false)
        v.register(p2, patientId: "p1", studyCode: "DEMO-004", encounterId: "e2")
        XCTAssertEqual(v.display(patientId: "p1")?.admissionNumbers, ["SY9000777", "SY9000901"], "再上传: the second admission adds its number")
        XCTAssertEqual(v.admissionNumber(patientId: "p1", encounterId: "e2"), "SY9000901")
        XCTAssertEqual(v.search("张三"), ["p1"])
        XCTAssertEqual(v.search("901"), ["p1"])
        XCTAssertEqual(v.search("李四"), [])
        XCTAssertEqual(IdentityDisplay.maskName("张三"), "张*")
        XCTAssertEqual(IdentityDisplay.maskName("欧阳娜娜"), "欧***")
        XCTAssertEqual(IdentityDisplay.maskNumber("SY9000777"), "******777")
        // A vault written before b19 (no display) still decodes.
        let old = #"{"patientId":"p","studyCode":"C","medicalRecordNumbers":[],"auxiliary":[],"admissions":[{"fingerprint":"f"}],"registeredAt":0}"#
        let row = try JSONDecoder().decode(PatientIdentity.self, from: Data(old.utf8))
        XCTAssertNil(row.display)
        XCTAssertNil(row.admissions.first?.number)
    }

    // MARK: template designer

    func testTemplateDraftIsAChangeListUnderTheTokenCap() throws {
        let req = TemplateDesignRequest(description: "肺腺癌 EGFR 突变患者接受靶向治疗后的耐药研究")
        let base = TemplateBase.pick(req)
        XCTAssertEqual(base.id, "common")
        XCTAssertEqual(TemplateBase.pick(TemplateDesignRequest(description: "恶性胸腔积液的诊断模型")).id, TemplateLibrary.pleuralId)
        XCTAssertEqual(TemplateBase.pick(TemplateDesignRequest(description: "老年患者术后谵妄与麻醉方式")).id, TemplateLibrary.periopId)
        let p = TemplateDesignPrompt.designChanges(req, base: base.fields)
        XCTAssertTrue(p.user.contains(TemplateDesignPrompt.baseMarker))
        XCTAssertTrue(p.system.contains("only the properties that change"))
        XCTAssertEqual(TemplateDesignPrompt.answerTokenCap, 1_200)
        XCTAssertEqual(TemplateDesignPrompt.watchdogSeconds, 180)
        let answer = ScriptedTemplateModel().respond(system: p.system, user: p.user)
        let d = try TemplateBase.draft(base: base.fields, answer: answer)
        XCTAssertTrue(d.changes.allSatisfy { $0.op == .add })
        XCTAssertTrue(d.fields.contains { $0.key == "egfr_mutation" })
        XCTAssertTrue(d.fields.contains { $0.key == "admission_date" }, "base fields stay")
        XCTAssertEqual(Set(d.fields.map(\.key)).count, d.fields.count)
        XCTAssertEqual(d.fields.map(\.fieldNumber), Array(TemplateDraftParser.firstFieldNumber..<(TemplateDraftParser.firstFieldNumber + d.fields.count)))
        // The B16 UI fixture's request (designer-input) gives a draft with the EGFR field too.
        let ui = TemplateDesignRequest(description: "肺腺癌 EGFR 靶向耐药队列，看免疫治疗肺炎", studyType: .retrospectiveCohort, outcomes: "3 级以上免疫相关性肺炎")
        let uiBase = TemplateBase.pick(ui)
        let uiP = TemplateDesignPrompt.designChanges(ui, base: uiBase.fields)
        let uiDraft = try TemplateBase.draft(base: uiBase.fields, answer: ScriptedTemplateModel().respond(system: uiP.system, user: uiP.user))
        print("B19UIDRAFT base=\(uiBase.id) keys=\(uiDraft.fields.map(\.key).joined(separator: ","))")
        XCTAssertTrue(uiDraft.fields.contains { $0.key == "egfr_mutation" }, "B16UITests designer-input")
        // The answer is a change list: far below the old 5 000-token full dictionary.
        XCTAssertLessThan(answer.count, TemplateDesignPrompt.json(["fields": []]).count + 4 * 1_200 * 4)
    }

    func testDesignTimingMedianAndEstimate() {
        var t = DesignTiming()
        XCTAssertNil(t.p50)
        XCTAssertNil(t.estimate(units: 10_000, secondsPerUnit: nil), "first run: 正在测速")
        for s in [40.0, 90, 60] { t.record(s) }
        XCTAssertEqual(t.p50, 60)
        XCTAssertEqual(t.estimate(units: 10_000, secondsPerUnit: nil), 60)
        XCTAssertEqual(t.estimate(units: 10_000, secondsPerUnit: 0.005), 50, "measured extraction speed wins")
        for _ in 0..<30 { t.record(1) }
        XCTAssertEqual(t.seconds.count, 20)
    }

    func testReviewTraceCountsOriginalViewed() {
        let a = [AuditEntry(projectId: pid, actor: "王", action: .verify, entity: "fieldValue", entityId: "v1", note: ReviewTrace.note(sawOriginal: true, batch: false)),
                 AuditEntry(projectId: pid, actor: "李", action: .verify, entity: "labResult", entityId: "l1", note: ReviewTrace.note(sawOriginal: false, batch: true)),
                 AuditEntry(projectId: pid, actor: "王", action: .verify, entity: "labResult", entityId: "l2", note: "")]
        let t = ReviewTrace.from(a)
        XCTAssertEqual(t.confirmed, 2); XCTAssertEqual(t.withOriginal, 1); XCTAssertEqual(t.reviewers, 2)
        XCTAssertEqual(t.rate, 0.5)
        XCTAssertTrue(t.readmeLine.contains("50 %"))
    }

    /// 抽检: 10 % of the batch, at least 3 and at most 5 cards; the trace counts batch / one-by-one and the spot checks.
    func testBatchSpotCheckSizeAndTrace() {
        XCTAssertEqual([1, 2, 3, 12, 30, 31, 45, 200].map(ReviewAudit.sampleSize), [1, 2, 3, 3, 3, 4, 5, 5])
        let items = (0..<40).map { WorkItem(id: "v\($0)", bucket: .review, subject: .value("v\($0)")) }
        let s = ReviewAudit.sample(items)
        XCTAssertEqual(s.count, 4)
        XCTAssertEqual(Set(s.map(\.id)).count, 4)
        XCTAssertTrue(Set(s.map(\.id)).isSubset(of: Set(items.map(\.id))))
        let pid = "p"
        let a = [AuditEntry(projectId: pid, actor: "王", action: .verify, entity: "fieldValue", entityId: "v1", note: ReviewTrace.note(sawOriginal: true, batch: true)),
                 AuditEntry(projectId: pid, actor: "王", action: .verify, entity: "fieldValue", entityId: "v2", note: ReviewTrace.note(sawOriginal: true, batch: false)),
                 AuditEntry(projectId: pid, actor: "王", action: .verify, entity: "reviewBatch", entityId: "b1", note: ReviewTrace.auditNote(samples: 3, errors: 0, batch: 12)),
                 AuditEntry(projectId: pid, actor: "王", action: .verify, entity: "reviewBatch", entityId: "b2", note: ReviewTrace.auditNote(samples: 2, errors: 1, batch: 30))]
        let t = ReviewTrace.from(a)
        XCTAssertEqual(t.confirmed, 2)
        XCTAssertEqual(t.batchConfirmed, 1)
        XCTAssertEqual(t.oneByOne, 1)
        XCTAssertEqual(t.auditSessions, 2)
        XCTAssertEqual(t.auditSamples, 5)
        XCTAssertEqual(t.auditErrors, 1)
        XCTAssertEqual(t.auditErrorRate ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertTrue(t.readmeLine.contains("Spot checks: 2 batch(es), 5 cards"), t.readmeLine)
        XCTAssertTrue(t.readmeLine.contains("error rate 20.0 %"), t.readmeLine)
    }
}
