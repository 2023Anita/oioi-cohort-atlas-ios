// P1 (b5): synonym table, field labels / revisions, template library, variable catalog / codebook.

import XCTest
@testable import CohortCore

final class SynonymTests: XCTestCase {
    func line(_ t: String, _ y: Double) -> TextLine {
        TextLine(text: t, page: 1, box: SourceBox(x: 0.05, y: y, width: 0.8, height: 0.02), confidence: 1)
    }

    /// A synthetic liver-function report printed with common hospital spellings.
    var report: PageText {
        PageText(page: 1, lines: [
            line("标本类型：血清", 0.1),
            line("1 谷丙转氨酶 35 U/L 9-50", 0.2),
            line("2 谷草转氨酶 52 ↑ 单位/升 15-40", 0.23),
            line("3 肌酐(酶法) 88 微摩尔/升 57-111", 0.26),
            line("4 白蛋白(溴甲酚绿法) 38.2 克/升 40-55", 0.29),
        ], source: .pdfText)
    }

    func testSynonymsImproveRuleMatching() {
        let without = LabReportParser(dictionary: .builtInWithoutSynonymTable).parse(pages: [report])
        let with = LabReportParser(dictionary: .builtIn).parse(pages: [report])
        let mappedWithout = without.rows.filter { $0.item != nil }.count
        let mappedWith = with.rows.filter { $0.item != nil }.count
        XCTAssertEqual(with.rows.count, 4)
        XCTAssertEqual(mappedWith, 4, "every row maps to an item with the synonym table")
        XCTAssertLessThan(mappedWithout, mappedWith, "the bundled synonyms add matches")
        XCTAssertEqual(with.rows.first { $0.rawName.contains("谷丙") }?.item?.id, 900060)
        XCTAssertEqual(with.rows.first { $0.rawName.contains("谷草") }?.item?.id, 900061)
        // Chinese unit spellings become canonical units (so conversion and QC work).
        XCTAssertEqual(with.rows.first { $0.rawName.contains("谷草") }?.unit, "U/L")
        XCTAssertEqual(with.rows.first { $0.rawName.contains("肌酐") }?.unit, "μmol/L")
        XCTAssertEqual(with.rows.first { $0.rawName.contains("白蛋白") }?.unit, "g/L")
        XCTAssertEqual(with.rows.first { $0.rawName.contains("白蛋白") }?.refLow, 40)
    }

    func testLatinAbbreviationMustEndItsWord() {
        XCTAssertNil(LabDictionary.builtIn.match("李凡他试验(Rivalta)"), "ALT is not inside Rivalta")
        XCTAssertEqual(LabDictionary.builtIn.match("血清ALT测定")?.item.id, 900060)
        XCTAssertEqual(LabDictionary.builtIn.match("CEA定量(发光)")?.item.id, 900001)
    }

    func testUserSynonymOverridesAndDisables() {
        let user = SynonymEntry(kind: .labItem, term: "转氨酶甲", target: "900060")
        let off = SynonymEntry(kind: .labItem, term: "谷丙转氨酶", target: "900060", enabled: false)
        let table = SynonymTable.merged(stored: [user, off])
        let dict = LabDictionary.builtInWithoutSynonymTable.applying(table)
        XCTAssertEqual(dict.match("转氨酶甲")?.item.id, 900060)
        XCTAssertNotEqual(dict.match("谷丙转氨酶")?.confidence ?? 0, 0.98, "a switched-off built-in no longer matches exactly")
        XCTAssertEqual(table.entries.filter { $0.mergeKey == off.mergeKey }.count, 1, "one row per term")
        XCTAssertEqual(table.entries.first { $0.mergeKey == off.mergeKey }?.enabled, false)
    }

    func testDrugAndUnitSynonyms() {
        let d = LabDictionary.builtIn
        XCTAssertEqual(d.canonicalDrug("罗氏芬"), "头孢曲松")
        XCTAssertEqual(d.canonicalDrug("注射用头孢曲松钠 2g"), "头孢曲松")
        XCTAssertEqual(d.canonicalDrug("甲强龙"), "甲泼尼龙")
        XCTAssertEqual(d.canonicalDrug("阿莫西林"), "阿莫西林", "unknown drugs stay as printed")
        XCTAssertEqual(d.canonicalUnit("毫摩尔/升"), "mmol/L")
        XCTAssertEqual(d.canonicalUnit("umol/l"), "μmol/L")
        XCTAssertEqual(LabDictionary.builtInWithoutSynonymTable.canonicalUnit("毫摩尔/升"), "毫摩尔/升")
    }

    func testModelDrugNamesMapToGeneric() {
        let response = """
        {"diagnoses":[],"procedures":[],"allergies":[],"lab_corrections":[],
         "medications":[{"text":"罗氏芬","dose":"2g","route":"静滴","frequency":"qd","evidence":"罗氏芬 2g 静滴 qd","page":1,"confidence":0.9}]}
        """
        let r = ModelFacts.parse(response, pages: [PageText(page: 1, lines: [line("罗氏芬 2g 静滴 qd", 0.2)], source: .pdfText)], labs: [],
                                 patientId: "p", documentId: "d", modelVersion: "m")
        XCTAssertEqual(r.events.first?.name, "头孢曲松")
        XCTAssertEqual(r.events.first?.detail["printedName"], "罗氏芬")
    }

    func testSynonymsImproveEvaluationAlignment() {
        // Engine output frozen before the synonyms were added: the ALT row was unmapped, units and drugs as printed.
        let extracted = [EvalItem(documentId: "d", key: "lab:?谷丙转氨酶", value: "35 单位/升"),
                         EvalItem(documentId: "d", key: "lab:900019", value: "88 微摩尔/升"),
                         EvalItem(documentId: "d", key: "event:medication", value: "罗氏芬")]
        let reference = [EvalItem(documentId: "d", key: "lab:900060", value: "35 U/L"),
                         EvalItem(documentId: "d", key: "lab:900019", value: "88 μmol/L"),
                         EvalItem(documentId: "d", key: "event:medication", value: "头孢曲松")]
        let before = ExtractionEvaluator.summarize(ExtractionEvaluator.compare(extracted: extracted, reference: reference)).first!
        let after = ExtractionEvaluator.summarize(ExtractionEvaluator.compare(extracted: extracted, reference: reference, dictionary: .builtIn)).first!
        XCTAssertEqual(before.exact, 0)
        XCTAssertEqual(after.exact, 3)
        XCTAssertEqual(after.precision, 1)
        XCTAssertEqual(after.recall, 1)
        XCTAssertGreaterThan(after.f1 ?? 0, before.f1 ?? 0)
    }
}

final class CatalogTests: XCTestCase {
    func testLabelsFallBackPerLanguage() {
        var f = FieldDefinition(projectId: "p", key: "pf_ada", fieldNumber: 1001, label: "胸水 ADA", labelEn: "Pleural fluid ADA")
        XCTAssertEqual(f.label(for: "ja"), "Pleural fluid ADA")
        XCTAssertEqual(f.label(for: "zh-Hant"), "胸水 ADA")
        f.labels = ["ja": "胸水 ADA（日）", "de": "Pleura-ADA", "zh-Hant": "胸水 ADA（繁）"]
        XCTAssertEqual(f.label(for: "ja"), "胸水 ADA（日）")
        XCTAssertEqual(f.label(for: "de"), "Pleura-ADA")
        XCTAssertEqual(f.label(for: "zh-Hant"), "胸水 ADA（繁）")
        XCTAssertEqual(f.label(for: "zh-Hans"), "胸水 ADA")
        XCTAssertEqual(f.label(for: "en"), "Pleural fluid ADA")
    }

    func testOldJSONWithoutP1KeysDecodes() throws {
        let json = #"{"id":"x","projectId":"p","key":"k","fieldNumber":1001,"group":"","label":"L","labelEn":"","type":"number","unit":"","requirement":"optional","condition":"","definition":"","collection":"manual","repeated":false,"sortOrder":1}"#
        let f = try JSONDecoder().decode(FieldDefinition.self, from: Data(json.utf8))
        XCTAssertEqual(f.revision, 1)
        XCTAssertEqual(f.labels, [:])
        XCTAssertFalse(f.isDeprecated)
    }

    func testFingerprintIgnoresOrderButNotDefinition() {
        let a = FieldDefinition(projectId: "p", key: "k", fieldNumber: 1001, label: "L", type: .number, unit: "U/L")
        var b = a; b.sortOrder = 9
        XCTAssertEqual(a.definitionFingerprint, b.definitionFingerprint)
        b.unit = "mmol/L"
        XCTAssertNotEqual(a.definitionFingerprint, b.definitionFingerprint)
        XCTAssertEqual(FieldRevision.changes(from: a, to: b), ["unit"])
        var c = a; c.extractionHint = "化验单右上角"
        XCTAssertEqual(FieldRevision.changes(from: a, to: c), ["hint"])
        let rev = FieldRevision(field: c, actor: "t", note: "edited")
        XCTAssertEqual(rev.field?.extractionHint, "化验单右上角")
    }

    func testCatalogCoverageAndCodebook() {
        let fields = StudyTemplates.pleuralWang(projectId: "p")
        let rules = StudyTemplates.pleuralWangRules(projectId: "p")
        let pats = (1...4).map { Patient(projectId: "p", studyCode: "C01-\($0)", sex: .female, dateShiftDays: 0, sourceRecordId: "") }
        var vals = [FieldValue(projectId: "p", patientId: pats[0].id, fieldKey: "pf_ada", value: "45.2"),
                    FieldValue(projectId: "p", patientId: pats[1].id, fieldKey: "pf_ada", value: "12"),
                    FieldValue(projectId: "p", patientId: pats[2].id, fieldKey: "pf_ada", missing: .notDone),
                    FieldValue(projectId: "p", patientId: pats[0].id, fieldKey: "sex", value: "female"),
                    FieldValue(projectId: "p", patientId: pats[1].id, fieldKey: "sex", value: "女性?")]
        vals.append(FieldValue(projectId: "p", patientId: pats[0].id, fieldKey: "pf_ada", instance: 1, value: "30"))
        let cat = VariableCatalog.build(fields: fields, rules: rules, patients: pats, values: vals)
        let ada = cat.first { $0.field.key == "pf_ada" }!
        XCTAssertEqual(ada.coverage.patients, 4)
        XCTAssertEqual(ada.coverage.patientsWithValue, 2)
        XCTAssertEqual(ada.coverage.values, 3)
        XCTAssertEqual(ada.coverage.missingCoded[.notDone], 1)
        XCTAssertEqual(ada.coverage.patientsByInstance, [0: 2, 1: 1])
        XCTAssertEqual(ada.coverage.median, 30)
        XCTAssertTrue(ada.instanceRule.hasPrefix("repeated"))
        XCTAssertTrue(ada.timeRule.contains("wang.pf_ada v1"))
        let sex = cat.first { $0.field.key == "sex" }!
        XCTAssertEqual(sex.coverage.codeCounts["female"], 1)
        XCTAssertEqual(sex.coverage.codeCounts["?"], 1)
        let md = VariableCatalog.markdown(cat, projectName: "合成")
        XCTAssertTrue(md.contains("### F1006 · 胸水 ADA"))
        XCTAssertTrue(md.contains("2 of 4 patients (50.0%)"))
        XCTAssertTrue(md.contains("| female | 女 / Female | 1 |"))
        let csv = CSV.parse(String(VariableCatalog.csv(cat).drop { $0 == "\u{FEFF}" }))
        XCTAssertEqual(csv.first, VariableCatalog.csvHeader)
        XCTAssertEqual(csv.count, fields.count + 1)
        let row = csv.first { $0.count > 1 && $0[1] == "pf_ada" }!
        XCTAssertEqual(row[VariableCatalog.csvHeader.firstIndex(of: "patients_with_value")!], "2")
        XCTAssertEqual(row[VariableCatalog.csvHeader.firstIndex(of: "coverage")!], "50.0%")
    }
}

final class TemplateTests: XCTestCase {
    func testBundledTemplatesAreValidAndRoundTrip() throws {
        for t in TemplateLibrary.builtIn {
            XCTAssertNoThrow(try t.validate(), t.id)
            let back = try ProjectTemplate.decode(t.json())
            XCTAssertEqual(back.id, t.id)
            XCTAssertEqual(back.fields.map(\.key), t.fields.map(\.key))
            XCTAssertEqual(back.fields.map(\.fieldNumber), t.fields.map(\.fieldNumber))
            XCTAssertEqual(back.rules.map(\.ruleKey), t.rules.map(\.ruleKey))
            XCTAssertEqual(back.fields.map(\.labels), t.fields.map(\.labels))
            for lang in ["en", "ja", "de", "zh-Hant"] { XCTAssertFalse(t.displayName(lang).isEmpty) }
            // Every field has a label in all 5 languages (falls back only when identical).
            for f in t.fields { for l in ["ja", "de", "zh-Hant"] { XCTAssertFalse((f.labels[l] ?? "").isEmpty, "\(t.id) \(f.key) \(l)") } }
            // Synthetic designs only: no institution names.
            let text = String(decoding: t.json(), as: UTF8.self)
            XCTAssertFalse(text.contains("常熟"))
            XCTAssertFalse(text.contains("医院"))
        }
        let periop = TemplateLibrary.perioperative
        XCTAssertTrue(periop.fields.contains { $0.key == "asa_class" && $0.codingTable?.codes.count == 6 })
        XCTAssertTrue(periop.rules.contains { $0.targetFieldKey == "preop_alt" && $0.labItemIds == [900060] })
    }

    func testDecodeRejectsBadFiles() {
        XCTAssertThrowsError(try ProjectTemplate.decode(Data("nope".utf8)))
        XCTAssertThrowsError(try ProjectTemplate.decode(Data(#"{"schema":"other","name":"x","fields":[]}"#.utf8))) {
            XCTAssertEqual($0 as? ProjectTemplate.TemplateError, .wrongSchema("other"))
        }
        var t = TemplateLibrary.perioperative
        t.fields.append(t.fields[0])
        XCTAssertThrowsError(try ProjectTemplate.decode(t.json())) {
            XCTAssertEqual($0 as? ProjectTemplate.TemplateError, .duplicateKey("age_years"))
        }
        var r = TemplateLibrary.perioperative
        r.rules.append(DerivationRule(projectId: "", targetFieldKey: "nope", labItemIds: [900019]))
        XCTAssertThrowsError(try ProjectTemplate.decode(r.json())) {
            XCTAssertEqual($0 as? ProjectTemplate.TemplateError, .ruleForUnknownField("nope"))
        }
    }

    func testInstantiateAndFromProject() {
        let t = TemplateLibrary.pleuralEffusion
        let inst = t.instantiate(projectId: "p1")
        XCTAssertTrue(inst.fields.allSatisfy { $0.projectId == "p1" && $0.revision == 1 })
        XCTAssertEqual(Set(inst.fields.map(\.id)).count, inst.fields.count)
        XCTAssertTrue(inst.rules.allSatisfy { $0.projectId == "p1" })
        var fields = inst.fields
        fields[0].deprecatedAt = Date()
        let back = ProjectTemplate.from(name: "mine", fields: fields, rules: inst.rules, qc: inst.qc)
        XCTAssertEqual(back.fields.count, inst.fields.count - 1, "deprecated fields are left out")
        XCTAssertTrue(back.fields.allSatisfy { $0.projectId.isEmpty })
        XCTAssertNoThrow(try back.validate())
    }
}

/// MedGemma answers on a real device (b4, iPhone, 2026-12-13) start with a ```json fence; the parser must not depend on
/// the answer being bare JSON.
final class ModelJSONTests: XCTestCase {
    let facts = #"{"diagnoses":[{"text":"恶性胸腔积液","evidence":"恶性胸腔积液","page":1,"confidence":0.9}],"procedures":[],"medications":[],"allergies":[],"lab_corrections":[]}"#

    func testCodeFenceAndLeadingText() throws {
        for answer in ["```json\n\(facts)\n```", "```JSON\n\(facts)\n```\n", "```\n\(facts)\n```",
                       "Here is the JSON:\n```json\n\(facts)\n```\nLet me know {if} you need more.",
                       "Note {draft}: \(facts) done", "  \n\(facts)", "```json\n\(facts)"] {
            let obj = try XCTUnwrap(LLMExtraction.firstJSONObject(in: answer), answer)
            XCTAssertEqual(obj, facts, answer)
        }
        let r = ModelFacts.parse("```json\n\(facts)\n```", pages: [PageText(page: 1, lines: [TextLine(text: "诊断：恶性胸腔积液", page: 1)], source: .pdfText)],
                                 labs: [], patientId: "p", documentId: "d", modelVersion: "m")
        XCTAssertEqual(r.events.first?.name, "恶性胸腔积液")
    }

    func testBracesInsideStringsAndTruncatedAnswers() throws {
        let braces = #"```json{"fields":[{"key":"k","value":"1 {见原文}","evidence":"a } b","page":1,"confidence":0.8}]}```"#
        XCTAssertEqual(LLMExtraction.firstJSONObject(in: braces), #"{"fields":[{"key":"k","value":"1 {见原文}","evidence":"a } b","page":1,"confidence":0.8}]}"#)
        // Cut off at the token limit: complete items are kept, the partial one is dropped.
        let cut = #"```json\n{"diagnoses":[{"text":"结核性胸膜炎","evidence":"结核性胸膜炎","page":1,"confidence":0.8},{"text":"肺"#
        let obj = try XCTUnwrap(LLMExtraction.firstJSONObject(in: cut))
        let d = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(obj.utf8)) as? [String: Any])
        XCTAssertEqual((d["diagnoses"] as? [[String: Any]])?.count, 1)
        XCTAssertNil(LLMExtraction.firstJSONObject(in: "no json here"))
        XCTAssertNil(LLMExtraction.firstJSONObject(in: "```json\n```"))
    }
}
