// b3: evaluation, gold standard, MedGemma fact validation, date shift on import, readable QC messages.

import XCTest
@testable import CohortCore

final class EvaluationTests: XCTestCase {
    func item(_ doc: String, _ key: String, _ v: String) -> EvalItem { EvalItem(documentId: doc, key: key, value: v, engine: "rule-1.1") }

    func testCompareClassifiesExactCorrectedMissedAdded() {
        let ex = [item("d1", "lab:900001", "12.30 ng/mL"), item("d1", "lab:900002", "5.1 g/L"), item("d1", "event:diagnosis", "肺腺癌"),
                  item("d1", "event:diagnosis", "胸腔积液"), item("d1", "lab:900009", "1.0 mmol/L")]
        let ref = [item("d1", "lab:900001", "12.3 ng/ml"), item("d1", "lab:900002", "51 g/L"), item("d1", "event:diagnosis", "右侧胸腔积液"),
                   item("d1", "event:diagnosis", "肺腺癌"), item("d1", "event:allergy", "青霉素")]
        let rows = ExtractionEvaluator.compare(extracted: ex, reference: ref)
        func n(_ o: EvalOutcome) -> Int { rows.filter { $0.outcome == o }.count }
        XCTAssertEqual(n(.exact), 2)          // CEA (12.30 = 12.3, unit case-insensitive), 肺腺癌
        XCTAssertEqual(n(.corrected), 2)      // protein 5.1 → 51, 胸腔积液 → 右侧胸腔积液
        XCTAssertEqual(n(.missed), 1)         // allergy
        XCTAssertEqual(n(.added), 1)          // lab 900009 not in reference
        let s = ExtractionEvaluator.summarize(rows)
        XCTAssertEqual(s.first?.key, "*")
        XCTAssertEqual(s.first?.total, 6)
        XCTAssertEqual(s.first?.recall ?? 0, 2.0 / 5.0, accuracy: 1e-9)
        XCTAssertEqual(s.first?.precision ?? 0, 2.0 / 5.0, accuracy: 1e-9)
        let csv = ExtractionEvaluator.accuracyCSV(s)
        XCTAssertTrue(csv.contains("field_key,field_label,exact,corrected,missed,added"))
        XCTAssertTrue(csv.contains("*,ALL,2,2,1,1,6"))
    }

    func testDocumentsWithoutReferenceAreSkipped() {
        let rows = ExtractionEvaluator.compare(extracted: [item("d1", "lab:1", "1"), item("d2", "lab:1", "1")], reference: [item("d1", "lab:1", "1")])
        XCTAssertEqual(rows.count, 1)
    }

    func testConfirmedReferenceFromReview() {
        let doc = "doc"
        var a = LabResult(patientId: "p", itemId: 900001, rawName: "CEA", value: 12.3, unit: "ng/mL", sourceDocumentId: doc, method: .rule, reviewStatus: .accepted)
        a.reviewStatus = .accepted
        let b = LabResult(patientId: "p", itemId: 900002, rawName: "TP", value: 51, unit: "g/L", sourceDocumentId: doc, method: .rule, reviewStatus: .edited)
        let c = LabResult(patientId: "p", itemId: 900003, rawName: "X", value: 1, unit: "", sourceDocumentId: doc, method: .rule, reviewStatus: .rejected)
        let manual = LabResult(patientId: "p", itemId: 900004, rawName: "ADA", value: 45, unit: "U/L", sourceDocumentId: doc, method: .manual, reviewStatus: .accepted)
        let run = ExtractionRun(projectId: "x", documentId: doc, engine: "rule-1.1", pageCount: 1, textSource: "pdfText", characterCount: 100,
                                readSeconds: 0.2, ruleSeconds: 0.01, totalSeconds: 0.25,
                                items: [item(doc, "lab:900001", "12.3 ng/mL"), item(doc, "lab:900002", "5.1 g/L"), item(doc, "lab:900003", "1")])
        let r = ExtractionEvaluator.evaluate(runs: [run], documents: [], labs: [a, b, c, manual], events: [], observations: [], values: [], reference: .confirmed)
        let all = r.summary[0]
        XCTAssertEqual([all.exact, all.corrected, all.missed, all.added], [1, 1, 1, 1])
        XCTAssertEqual(r.latency?.documents, 1)
        XCTAssertEqual(r.latency?.meanSeconds ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertTrue(ExtractionEvaluator.latencyCSV(r.runs).contains("0.250"))
    }

    func testPendingDocumentIsLeftOut() {
        let doc = "doc"
        let a = LabResult(patientId: "p", itemId: 900001, rawName: "CEA", value: 12.3, unit: "ng/mL", sourceDocumentId: doc, method: .rule, reviewStatus: .accepted)
        let b = LabResult(patientId: "p", itemId: 900002, rawName: "TP", value: 51, unit: "g/L", sourceDocumentId: doc, method: .rule, reviewStatus: .pending)
        let run = ExtractionRun(projectId: "x", documentId: doc, engine: "rule", pageCount: 1, textSource: "ocr", characterCount: 1,
                                readSeconds: 0, ruleSeconds: 0, totalSeconds: 1, items: [item(doc, "lab:900001", "12.3 ng/mL")])
        let r = ExtractionEvaluator.evaluate(runs: [run], documents: [], labs: [a, b], events: [], observations: [], values: [], reference: .confirmed)
        XCTAssertTrue(r.rows.isEmpty)
        XCTAssertEqual(r.pendingDocuments, [doc])
    }

    func testGoldStandardImportAndCompare() throws {
        let json = """
        {"schema":"cohort-atlas-gold/1","name":"synthetic-30","documents":[
          {"file":"SYN-001_lab.pdf","labs":[{"item":"CEA","specimen":"serum","value":"12.3","unit":"ng/mL"},{"name":"胸水ADA","result":45,"unit":"U/L"}],
           "diagnoses":["右侧胸腔积液"],"allergies":["青霉素"],"fields":{"final_label":"malignant"}},
          {"file_name":"missing.pdf","labs":[]}]}
        """
        let gold = try GoldStandard.parse(Data(json.utf8))
        XCTAssertEqual(gold.documents.count, 2)
        XCTAssertEqual(gold.name, "synthetic-30")
        let doc = Document(projectId: "x", patientId: "p", fileName: "syn-001_LAB.pdf", storedPath: "", kind: .labReport, pageCount: 1, sha256: "abc", ocrText: "", textSource: .pdfText)
        let m = gold.items(for: [doc], dictionary: .builtIn)
        XCTAssertEqual(m.matched, [doc.id])
        XCTAssertEqual(m.unmatchedFiles, ["missing.pdf"])
        XCTAssertEqual(m.items.count, 5)
        let cea = try XCTUnwrap(LabDictionary.builtIn.match("CEA", specimenHint: .serum)?.item.id)
        XCTAssertTrue(m.items.contains { $0.key == "lab:\(cea)" && $0.value == "12.3 ng/mL" })
        XCTAssertTrue(m.items.contains { $0.key == "event:allergy" })
        XCTAssertTrue(m.items.contains { $0.key == "field:final_label" && $0.value == "malignant" })
        XCTAssertThrowsError(try GoldStandard.parse(Data("{}".utf8)))
        // Synthetic test-set format: one document per file, facts as "mentions" (several per fact).
        let one = """
        {"synthetic":true,"document_id":"SYN-001-D01","file":"pdf/SYN-001-D01_lab.pdf","sha256":"ABC","mentions":[
          {"target_id":"L1","attr":"value","kind":"lab","item_key":"cea","app_item_id":900001,"value_raw":"12.3","unit":"ng/mL"},
          {"target_id":"L1","attr":"time","kind":"lab","item_key":"cea","app_item_id":900001,"value_raw":"12.3","unit":"ng/mL"},
          {"target_id":"E1","kind":"event","event_kind":"allergy","substance":"青霉素"},
          {"target_id":"E2","kind":"event","event_kind":"cytology","conclusion":"找到腺癌细胞"},
          {"target_id":"X-A1","kind":"encounter"}]}
        """
        let g1 = try GoldStandard.parse(Data(one.utf8))
        XCTAssertEqual(g1.documents.first?.file, "SYN-001-D01_lab.pdf")
        XCTAssertEqual(g1.documents.first?.labs.count, 1)
        XCTAssertEqual(g1.documents.first?.events.map(\.kind), [.allergy, .pathology])
        let merged = GoldStandard.merge([g1, gold])
        XCTAssertEqual(merged.documents.count, 3)
        let again = try GoldStandard.parse(merged.json())
        XCTAssertEqual(again.documents.count, 3)
        XCTAssertEqual(again.documents.first?.events.count, 2)
        let shaDoc = Document(projectId: "x", patientId: "p", fileName: "renamed.pdf", storedPath: "", kind: .labReport, pageCount: 1, sha256: "abc", ocrText: "", textSource: .pdfText)
        XCTAssertEqual(g1.items(for: [shaDoc], dictionary: .builtIn).matched, [shaDoc.id], "matched by SHA-256")
        XCTAssertThrowsError(try GoldStandard.parse(Data("nope".utf8)))
    }
}

final class ModelFactsTests: XCTestCase {
    let pages = [PageText(page: 1, lines: [
        TextLine(text: "出院诊断：1. 右侧胸腔积液 2. 肺腺癌", page: 1, box: SourceBox(x: 0.1, y: 0.2, width: 0.5, height: 0.02)),
        TextLine(text: "过敏史：青霉素过敏", page: 1, box: SourceBox(x: 0.1, y: 0.3, width: 0.4, height: 0.02)),
        TextLine(text: "出院带药：吉非替尼 250mg 口服 qd", page: 1, box: SourceBox(x: 0.1, y: 0.4, width: 0.6, height: 0.02)),
        TextLine(text: "胸水CEA 12.3 ng/mL", page: 1, box: SourceBox(x: 0.1, y: 0.5, width: 0.4, height: 0.02)),
    ], source: .ocr)]

    func testParseValidatesGroundsAndCorrects() {
        let rule = LabResult(patientId: "p", itemId: 900001, rawName: "胸水CEA", value: 123, unit: "ng/mL", sourceDocumentId: "d", sourcePage: 1,
                             method: .rule, confidence: 0.6, reviewStatus: .pending, valueRaw: "123", ruleVersion: "lab-parser-2")
        let ruleDx = ClinicalEvent(patientId: "p", kind: .diagnosis, rawText: "肺腺癌", sourceDocumentId: "d", method: .rule)
        let response = """
        ```json
        {"diagnoses":[{"text":"1. 右侧胸腔积液","evidence":"右侧胸腔积液","page":1,"confidence":0.9},
                      {"text":"肺腺癌","evidence":"肺腺癌","page":1,"confidence":0.9},
                      {"text":"结核性胸膜炎","evidence":"结核性胸膜炎","page":1,"confidence":0.8}],
         "procedures":[],
         "medications":[{"text":"吉非替尼","dose":"250mg","route":"口服","frequency":"qd","evidence":"吉非替尼 250mg 口服 qd","page":1,"confidence":0.85}],
         "allergies":[{"text":"青霉素","evidence":"青霉素过敏","page":1,"confidence":0.95},{"text":"否认食物过敏","evidence":"","confidence":0.5}],
         "lab_corrections":[{"row":1,"item":null,"value":"12.3","unit":"ng/mL","evidence":"胸水CEA 12.3 ng/mL","confidence":0.9},
                            {"row":7,"value":"1","evidence":"x","confidence":0.9}]}
        ```
        """
        let r = ModelFacts.parse(response, pages: pages, labs: [rule], ruleEvents: [ruleDx], patientId: "p", documentId: "d", modelVersion: "medgemma2-e4b-test")
        // 肺腺癌 already found by rules; numbering stripped
        XCTAssertEqual(r.events.filter { $0.kind == .diagnosis }.map(\.name), ["右侧胸腔积液", "结核性胸膜炎"])
        let tb = r.events.first { $0.name == "结核性胸膜炎" }!
        XCTAssertLessThanOrEqual(tb.confidence, 0.3, "evidence not in the document")
        let effusion = r.events.first { $0.name == "右侧胸腔积液" }!
        XCTAssertEqual(effusion.method, .model)
        XCTAssertEqual(effusion.reviewStatus, .pending)
        XCTAssertEqual(effusion.modelVersion, "medgemma2-e4b-test")
        XCTAssertEqual(effusion.sourcePage, 1)
        XCTAssertNotNil(effusion.sourceBox)
        let med = r.events.first { $0.kind == .medication }!
        XCTAssertEqual(med.detail["dose"], "250mg")
        XCTAssertEqual(r.events.filter { $0.kind == .allergy }.map(\.name), ["青霉素"], "negated allergy dropped")
        XCTAssertEqual(r.correctedLabs.count, 1)
        let c = r.correctedLabs[0]
        XCTAssertEqual(c.id, rule.id)
        XCTAssertEqual(c.value, 12.3)
        XCTAssertEqual(c.valueRaw, "123", "OCR literal kept")
        XCTAssertEqual(c.method, .model)
        XCTAssertEqual(c.reviewStatus, .pending)
        XCTAssertTrue(c.ruleVersion.contains(ModelFacts.promptVersion))
        XCTAssertGreaterThanOrEqual(r.dropped, 2)

        var out = ExtractionOutput(labs: [rule], events: [ruleDx], engine: "rule-1.1")
        ModelFacts.merge(r, into: &out)
        XCTAssertEqual(out.labs.first?.value, 12.3)
        XCTAssertEqual(out.events.count, 1 + r.events.count)
        let items = EvalItems.from(out, documentId: "d")
        XCTAssertTrue(items.contains { $0.key == "event:allergy" && $0.engine == "medgemma2-e4b-test" })
    }

    func testGarbageAndUnchangedCorrections() {
        XCTAssertTrue(ModelFacts.parse("sorry", pages: pages, labs: [], patientId: "p", documentId: "d", modelVersion: "m").events.isEmpty)
        let rule = LabResult(patientId: "p", itemId: 900001, rawName: "胸水CEA", value: 12.3, unit: "ng/mL", method: .rule, reviewStatus: .pending)
        let r = ModelFacts.parse(#"{"lab_corrections":[{"row":1,"value":"12.30","unit":"ng/mL","evidence":"胸水CEA 12.3 ng/mL","confidence":0.9}]}"#,
                                 pages: pages, labs: [rule], patientId: "p", documentId: "d", modelVersion: "m")
        XCTAssertTrue(r.correctedLabs.isEmpty, "same value is not a correction")
    }

    func testPromptAndSchema() throws {
        let rule = LabResult(patientId: "p", rawName: "胸水CEA", value: 123, unit: "ng/mL", sourcePage: 1, method: .rule, valueRaw: "123")
        let p = ModelFacts.prompt(pages: pages, labs: [rule])
        XCTAssertTrue(p.user.contains("1. [p1] 胸水CEA = 123 ng/mL"))
        XCTAssertTrue(p.user.contains("[page 1]"))
        XCTAssertTrue(p.system.contains("not diagnosis"))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(ModelFacts.jsonSchema))
    }
}

final class DateShiftTests: XCTestCase {
    func testExtractionOutputShift() throws {
        let t = try XCTUnwrap(DayMath.parse("2024-03-02 10:15"))
        var out = ExtractionOutput(labs: [LabResult(patientId: "p", rawName: "CEA", value: 1, sampledAt: t, reportedAt: t.addingTimeInterval(3600))],
                                   events: [ClinicalEvent(patientId: "p", kind: .procedure, rawText: "胸穿", startAt: t)],
                                   fieldValues: [FieldValue(projectId: "x", patientId: "p", fieldKey: "adm", value: "2024-03-01")],
                                   engine: "rule",
                                   specimens: [Specimen(patientId: "p", type: .serum, collectedAt: t)],
                                   observations: [ClinicalObservation(patientId: "p", itemId: 910001, observedAt: t, valueRaw: "38.2")])
        let f = FieldDefinition(projectId: "x", key: "adm", fieldNumber: 1, label: "入院日期", type: .date)
        DateShift.apply(-40, to: &out, fields: [f])
        XCTAssertEqual(DayMath.iso(out.labs[0].sampledAt!), "2024-01-22 10:15")
        XCTAssertEqual(out.labs[0].reportedAt!.timeIntervalSince(out.labs[0].sampledAt!), 3600, "intervals kept")
        XCTAssertEqual(DayMath.iso(out.events[0].startAt!), "2024-01-22 10:15")
        XCTAssertEqual(DayMath.iso(out.specimens[0].collectedAt!), "2024-01-22 10:15")
        XCTAssertEqual(DayMath.iso(out.observations[0].observedAt!), "2024-01-22 10:15")
        XCTAssertEqual(out.fieldValues[0].value, "2024-01-21")
        XCTAssertEqual(DateShift.shiftText("abc", type: .date, days: 3), "abc")
        XCTAssertEqual(DateShift.shiftText("12", type: .integer, days: 3), "12")
        XCTAssertEqual(DayMath.iso(DateShift.original(out.labs[0].sampledAt!, days: -40)), "2024-03-02 10:15")
    }

    func testTransferImportShiftsByPatient() throws {
        let p = Patient(projectId: "x", studyCode: "P-0001", dateShiftDays: 10, sourceRecordId: "R1")
        let table = Table.fromGrid([["记录编号", "科室", "转入时间", "转出时间"], ["R1", "呼吸科", "2024-03-01 08:00", "2024-03-05 09:00"]])
        let plan = try XCTUnwrap(TransferImporter.plan(table))
        let shifted = TransferImporter.run(plan, projectId: "x", patients: [p], encounters: [], transfers: [], studyCodePrefix: "P", actor: "t",
                                           shiftPolicy: .applyOnImport)
        XCTAssertEqual(DayMath.iso(shifted.transfers[0].inAt), "2024-03-11 08:00")
        XCTAssertEqual(DayMath.iso(shifted.transfers[0].outAt!), "2024-03-15 09:00")
        XCTAssertEqual(DayMath.iso(shifted.newEncounters[0].admitAt!), "2024-03-11 08:00")
        let asRead = TransferImporter.run(plan, projectId: "x", patients: [p], encounters: [], transfers: [], studyCodePrefix: "P", actor: "t")
        XCTAssertEqual(DayMath.iso(asRead.transfers[0].inAt), "2024-03-01 08:00")
    }

    func testTableImportShift() {
        var r = ImportResult(newPatients: [Patient(id: "n", projectId: "x", studyCode: "P-1", dateShiftDays: 5)],
                             values: [FieldValue(projectId: "x", patientId: "n", fieldKey: "d", value: "2024-03-01"),
                                      FieldValue(projectId: "x", patientId: "old", fieldKey: "d", value: "2024-03-01 10:00"),
                                      FieldValue(projectId: "x", patientId: "old", fieldKey: "n", value: "7")],
                             issues: [], rowsRead: 2)
        let fields = [FieldDefinition(projectId: "x", key: "d", fieldNumber: 1, label: "d", type: .datetime),
                      FieldDefinition(projectId: "x", key: "n", fieldNumber: 2, label: "n", type: .integer)]
        DateShift.apply(to: &r, fields: fields, shiftOf: { $0 == "old" ? -1 : nil })
        XCTAssertEqual(r.values.map(\.value), ["2024-03-06", "2024-02-29 10:00", "7"])
    }
}

final class QCExplainTests: XCTestCase {
    func testReadableMessages() {
        let logic = QCIssue(kind: .logic, severity: .error, patientId: "p", fieldKey: "pathology_type", detail: "if=final_label;equals=malignant;expect=present")
        let m = QCExplain.message(logic, fieldLabel: { $0 == "final_label" ? "最终标签" : "病理类型" }, codeLabel: { _, c in c == "malignant" ? "恶性" : c })
        XCTAssertEqual(m, QCMessage("qc.msg.logicPresent", ["最终标签", "恶性", "病理类型"]))
        let any = QCIssue(kind: .logic, severity: .error, patientId: "p", fieldKey: "b", detail: "if=a;equals=*;expect=absent")
        XCTAssertEqual(QCExplain.message(any).key, "qc.msg.logicAbsentAny")
        let low = QCIssue(kind: .unreviewedLowConfidence, severity: .warning, patientId: "p", detail: "confidence=0.70")
        XCTAssertEqual(QCExplain.message(low), QCMessage("qc.msg.lowConfidence", ["70%"]))
        let range = QCIssue(kind: .outOfRange, severity: .error, patientId: "p", detail: "value=812;max=200")
        XCTAssertEqual(QCExplain.message(range), QCMessage("qc.msg.aboveMax", ["812", "200"]))
        let temporal = QCIssue(kind: .temporal, severity: .error, patientId: "p", detail: "earlier=adm:2024-03-02 10:00;later=dis:2024-03-01")
        XCTAssertEqual(QCExplain.message(temporal), QCMessage("qc.msg.temporal", ["adm", "2024-03-02 10:00", "dis", "2024-03-01"]))
        let outside = QCIssue(kind: .outsideStay, severity: .warning, patientId: "p", detail: "lab;at=2024-03-01 08:00;admission=#2;stay=none")
        XCTAssertEqual(QCExplain.message(outside, factKind: { "[\($0)]" }), QCMessage("qc.msg.outsideStayGap", ["[lab]", "2024-03-01 08:00", "2"]))
        let overlap = QCIssue(kind: .stayTiming, severity: .error, patientId: "p", detail: "呼吸科→ICU;overlap")
        XCTAssertEqual(QCExplain.message(overlap), QCMessage("qc.msg.overlap", ["呼吸科", "ICU"]))
        let dateType = QCIssue(kind: .wrongType, severity: .error, patientId: "p", fieldKey: "adm", detail: "value=3月")
        XCTAssertEqual(QCExplain.message(dateType, fieldType: { _ in .date }).key, "qc.msg.notDate")
        XCTAssertEqual(QCExplain.message(QCIssue(kind: .outcomeConsistency, severity: .info, patientId: "p", detail: "died_without_time")).key, "qc.msg.diedWithoutTime")
        XCTAssertEqual(QCExplain.message(QCIssue(kind: .logic, severity: .error, patientId: "p", detail: "weird")).key, "qc.msg.other")
    }

    /// Every message QCEngine can produce on the demo data maps to a specific key (none falls back to "other").
    func testDemoIssuesAllExplained() {
        let d = DemoData.make()
        let issues = QCEngine.run(fields: d.fields, values: d.values, labs: d.labs, config: StudyTemplates.pleuralWangQC,
                                  events: d.events, documents: [], encounters: d.encounters, transfers: d.transfers,
                                  observations: d.observations, patients: d.patients)
        for i in issues { XCTAssertNotEqual(QCExplain.message(i).key, "qc.msg.other", i.detail) }
        XCTAssertTrue(issues.allSatisfy { QCExplain.keys.contains(QCExplain.message($0).key) })
    }
}
