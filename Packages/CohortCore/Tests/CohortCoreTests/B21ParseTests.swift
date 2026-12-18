// b21 (work/proposal-b21-missing-marker.md §6): model answers with a value and a missing code, a leading colon, values
// that are missing words, and the specimen check. Synthetic data only (SYN-011-D12 is a synthetic record from
// work/synth-reports; no held-out data).
import XCTest
@testable import CohortCore

final class B21ParseTests: XCTestCase {
    static func fields() -> [FieldDefinition] {
        let sex = CodingTable(name: "性别", codes: [Code(code: "1", label: "男", labelEn: "Male"), Code(code: "2", label: "女", labelEn: "Female")])
        var n = 2100
        func f(_ key: String, _ label: String, _ type: FieldType, unit: String = "", codes: CodingTable? = nil,
               sp: SpecimenType? = nil) -> FieldDefinition {
            n += 1
            // English label = the abbreviation printed in the record (the locator looks for it next to the number).
            let en = ["wbc": "WBC", "hgb": "Hb", "crp": "CRP", "esr": "ESR"][key] ?? ""
            return FieldDefinition(projectId: "p", key: key, fieldNumber: n, label: label, labelEn: en, type: type, unit: unit, codingTable: codes,
                                   collection: .extracted, specimen: sp)
        }
        return [
            f("age_years", "年龄", .integer, unit: "岁"), f("sex", "性别", .categorical, codes: sex),
            f("wbc", "血白细胞计数 WBC", .number, unit: "10^9/L"), f("hgb", "血红蛋白 Hb", .number, unit: "g/L"),
            f("crp", "C反应蛋白 CRP", .number, unit: "mg/L"), f("esr", "红细胞沉降率（血沉）ESR", .number, unit: "mm/h"),
            f("serum_cea", "血清癌胚抗原 CEA", .number, unit: "ng/mL", sp: .serum),
            f("pf_ada", "胸水腺苷脱氨酶 ADA", .number, unit: "U/L", sp: .pleuralFluid),
            f("pf_cea", "胸水癌胚抗原 CEA", .number, unit: "ng/mL"),
            f("pf_ldh", "胸水乳酸脱氢酶 LDH", .number, unit: "U/L"), f("pf_tp", "胸水总蛋白 TP", .number, unit: "g/L"),
            f("titer", "抗体滴度", .text), f("pct", "降钙素原", .number, unit: "ng/mL"), f("be", "碱剩余", .number, unit: "mmol/L"),
            f("note", "备注", .text),
        ]
    }
    let fs = B21ParseTests.fields()
    func one(_ item: String, src: String = "年龄：64岁 WBC 7.15 Hb 155 CRP 12.0 ESR 9 降钙素原 <0.5 碱剩余 -3.2 抗体滴度 1:320 性别：男") -> LLMExtraction.Candidate? {
        LLMExtraction.parse(#"{"f":["# + item + "]}", fields: fs, sourceText: src).first
    }

    // 1. value + ND → the value, ≤ 0.6, flagged.
    func testValueWithMissingCodeKeepsTheValue() throws {
        let c = try XCTUnwrap(one(#"{"k":"age_years","v":":64","m":"ND","e":"年龄：64岁","c":1}"#))
        XCTAssertEqual(c.value, "64"); XCTAssertNil(c.missing)
        XCTAssertEqual(c.confidence, 0.6); XCTAssertEqual(c.flags, [.alsoMarkedMissing])
    }

    // 2. leading colon, no code → a clean number, confidence not pressed to 0.2.
    func testLeadingColonNumber() throws {
        let c = try XCTUnwrap(one(#"{"k":"wbc","v":":7.15","m":null,"e":"WBC 7.15","c":0.9}"#))
        XCTAssertEqual(c.value, "7.15"); XCTAssertEqual(c.confidence, 0.9); XCTAssertTrue(c.flags.isEmpty)
    }

    // 3. full-width / Chinese colon, spaces, '='.
    func testOtherLeadingMarks() {
        XCTAssertEqual(one(#"{"k":"crp","v":"：12.0","e":"CRP 12.0","c":1}"#)?.value, "12")
        XCTAssertEqual(one(#"{"k":"esr","v":" : 9","e":"ESR 9","c":1}"#)?.value, "9")
        XCTAssertEqual(one(#"{"k":"hgb","v":"=155","e":"Hb 155","c":1}"#)?.value, "155")
        XCTAssertEqual(one(#"{"k":"hgb","v":"＝155","e":"Hb 155","c":1}"#)?.value, "155")
        XCTAssertEqual(LLMExtraction.cleanModelValue("、；,64"), "64")
    }

    // 4. categorical with a colon or the label, and ND.
    func testCategorical() {
        XCTAssertEqual(one(#"{"k":"sex","v":":1","m":"ND","e":"性别：男","c":1}"#)?.value, "1")
        XCTAssertEqual(one(#"{"k":"sex","v":"男","m":"ND","e":"性别：男","c":1}"#)?.value, "1")
        XCTAssertEqual(one(#"{"k":"sex","v":"男","m":"ND","e":"性别：男","c":1}"#)?.flags, [.alsoMarkedMissing])
    }

    // 5. pure missing.
    func testPureMissing() {
        XCTAssertEqual(one(#"{"k":"crp","v":null,"m":"ND","e":"","c":0.5}"#)?.missing, .notDone)
        XCTAssertEqual(one(#"{"k":"crp","v":"","m":"NR","e":"","c":0.5}"#)?.missing, .notRecorded)
        XCTAssertEqual(one(#"{"k":"crp","v":"null","m":"NR","e":"","c":0.5}"#)?.missing, .notRecorded, "a JSON null written as text")
        XCTAssertNil(one(#"{"k":"crp","v":null,"m":null,"e":"","c":0.5}"#), "nothing said → nothing kept")
        XCTAssertNil(one(#"{"k":"crp","v":"null","m":null,"e":"","c":0.5}"#))
    }

    // 6. the value is a missing word → that code (was dropped before b21).
    func testMissingWordsAreKept() {
        XCTAssertEqual(one(#"{"k":"crp","v":"未记录","m":null,"e":"","c":0.5}"#)?.missing, .notRecorded)
        XCTAssertEqual(one(#"{"k":"crp","v":":未查","m":null,"e":"","c":0.5}"#)?.missing, .notDone)
        XCTAssertEqual(one(#"{"k":"crp","v":"不详","e":"","c":0.5}"#)?.missing, .notRecorded)
        XCTAssertEqual(one(#"{"k":"crp","v":"未知","e":"","c":0.5}"#)?.missing, .notRecorded)
        XCTAssertEqual(one(#"{"k":"note","v":"未提及","e":"","c":0.5}"#)?.missing, .notRecorded)
        XCTAssertNil(one(#"{"k":"crp","v":"不详","e":"","c":0.5}"#)?.value)
        // Table import keeps its own words: 不详 is not a code there.
        XCTAssertNil(MissingCode.parse("不详"))
        XCTAssertEqual(TableImporter.normalize("不详", for: fs[4]).2, .notANumber)
    }

    // 7. unreadable text: with a code → the code; without → raw text, 0.2, as before.
    func testUnreadableText() {
        let a = one(#"{"k":"crp","v":"见报告","m":"NR","e":"CRP 12.0","c":0.9}"#)
        XCTAssertEqual(a?.missing, .notRecorded); XCTAssertNil(a?.value)
        let b = one(#"{"k":"crp","v":"见报告","m":null,"e":"CRP 12.0","c":0.9}"#)
        XCTAssertEqual(b?.value, "见报告"); XCTAssertEqual(b?.confidence, 0.2); XCTAssertNil(b?.missing)
    }

    // 8. titres, censored and negative values untouched; lower-case / spaced codes understood.
    func testNoCollateralDamage() {
        XCTAssertEqual(one(#"{"k":"titer","v":"1:320","e":"抗体滴度 1:320","c":0.9}"#)?.value, "1:320")
        XCTAssertEqual(one(#"{"k":"pct","v":"<0.5","e":"降钙素原 <0.5","c":0.9}"#)?.value, "<0.5")
        XCTAssertEqual(one(#"{"k":"be","v":"-3.2","e":"碱剩余 -3.2","c":0.9}"#)?.value, "-3.2")
        XCTAssertEqual(one(#"{"k":"crp","v":null,"m":"nd","e":"","c":0.5}"#)?.missing, .notDone)
        XCTAssertEqual(one(#"{"k":"crp","v":null,"m":" ND ","e":"","c":0.5}"#)?.missing, .notDone)
        XCTAssertNil(one(#"{"k":"crp","v":null,"m":"maybe","e":"","c":0.5}"#))
        XCTAssertEqual(Num.parse("1:320"), nil, "Num.parse unchanged")
        XCTAssertNil(Num.parse(":64"), "Num.parse unchanged (the colon is handled on the model path only)")
    }

    // 9. merge: a recovered value beats another chunk's missing code, either order.
    func testMergeKeepsTheValue() {
        let pages = [PageText.plain("年龄：64岁", page: 1), PageText.plain("无", page: 2)]
        let input = ExtractionInput(documentId: "d", patientId: "pt", kind: .inpatientRecord, pages: pages, fields: fs)
        let call = ModelCall(kind: .fields, pages: [1, 2], fieldKeys: ["age_years"], labIds: [], system: "", user: "", schemaJSON: nil, maxTokens: 300)
        for order in [[0, 1], [1, 0]] {
            var out = ExtractionOutput(engine: "rule")
            let answers = [#"{"f":[{"k":"age_years","v":":64","m":"ND","e":"年龄：64岁","c":1}]}"#, #"{"f":[{"k":"age_years","v":null,"m":"NR","e":"","c":0.9}]}"#]
            for i in order { ModelPlanner.apply(answers[i], call: call, input: input, fields: fs, out: &out, projectId: "p", modelVersion: "mg", dictionary: .builtIn) }
            let v = out.fieldValues.filter { $0.fieldKey == "age_years" }
            XCTAssertEqual(v.count, 1); XCTAssertEqual(v.first?.value, "64"); XCTAssertNil(v.first?.missing)
            XCTAssertEqual(v.first?.modelFlags, [.alsoMarkedMissing])
            XCTAssertEqual(v.first.map { ModelValueFlag.base($0.updatedBy) }, "mg")
        }
    }

    // 10. end to end: SYN-011-D12 (synthetic discharge summary), MedGemma's answer cut at the token limit.
    static let d12 = """
    示例市第一人民医院
    出 院 小 结
    性别：男
    年龄：64岁
    入院诊断：1.右侧胸腔积液 性质待查；2.肺部肿瘤？
    诊疗经过：入院后完善相关检查：血常规：WBC 7.15*10^9/L，N%56.9%，Hb 155g/l；CRP 11.9mg/
    L↑；ESR9mm/1h；肿瘤标志物：血CEA14.04ng/ml↑，CYFRA21-1:9.24ng/mL↑，NSE
    11.21ng/
    ml，CA125:71.0U/mL↑；胸水常规：血性，李凡他试验阳性(+)，有核细胞 1002×10^6/L，淋巴细胞
    68%；胸水生化：胸水TP48.2g/l，胸水LDH505U/L，胸水ADA18.0U/L，胸水GLU 4.01mmol/l；胸水
    CEA 208.01μg/L；T-SPOT.TB 结果阴性；
    合成测试数据（SYNTHETIC，非真实病历）
    """
    static let d12Answer = #"{"diagnoses":[],"procedures":[],"medications":[],"allergies":[],"lab_corrections":[],"f":[{"k":"age_years","v":":64","m":"ND","e":"年龄：64岁","c":1.0},{"k":"sex","v":":1","m":"ND","e":"性别：男","c":1.0},{"k":"wbc","v":":7.15","m":"ND","e":"WBC 7.15*10^9/L","c":1.0},{"k":"hgb","v":":155","m":"ND","e":"Hb 155g/l","c":1.0},{"k":"crp","v":":11.9","m":"ND","e":"CRP 11.9mg/L↑","c":1.0},{"k":"esr","v":":9","m":"ND","e":"ESR9mm/1h","c":1.0},{"k":"serum_cea","v":":14.04","m":"ND","e":"血CEA14.04ng/ml↑","c":1.0},{"k":"pf_ada","v":":18.0","m":"ND","e":"胸水ADA18.0U/L","c":1.0},{"k":"pf_cea","v":":208.01","m":"ND","e":"胸水CEA 208.01μg/L","#

    func testTruncatedD12AnswerEndToEnd() {
        let pages = [PageText.plain(Self.d12, page: 1)]
        let input = ExtractionInput(documentId: "d12", patientId: "pt", kind: .inpatientRecord, pages: pages, fields: fs)
        let keys = ["age_years", "sex", "wbc", "hgb", "crp", "esr", "serum_cea", "pf_ada", "pf_cea", "pf_ldh", "pf_tp"]
        let call = ModelCall(kind: .fields, pages: [1], fieldKeys: keys, labIds: [], system: "", user: "", schemaJSON: nil, maxTokens: 600)
        var out = ExtractionOutput(engine: "rule")
        ModelPlanner.apply(Self.d12Answer, call: call, input: input, fields: fs, out: &out, projectId: "p", modelVersion: "medgemma", dictionary: .builtIn)
        let got = Dictionary(out.fieldValues.map { ($0.fieldKey, $0) }, uniquingKeysWith: { a, _ in a })
        let want = ["age_years": "64", "sex": "1", "wbc": "7.15", "hgb": "155", "crp": "11.9", "esr": "9", "serum_cea": "14.04", "pf_ada": "18", "pf_cea": "208.01"]
        XCTAssertEqual(got.count, 9, "the cut-off pf_cea is repaired; pf_ldh / pf_tp were never written")
        for (k, v) in want {
            XCTAssertEqual(got[k]?.value, v, k); XCTAssertNil(got[k]?.missing, k)
            XCTAssertLessThanOrEqual(got[k]?.confidence ?? 1, 0.6, k)
            XCTAssertEqual(got[k]?.modelFlags, [.alsoMarkedMissing], k)
            XCTAssertEqual(got[k]?.reviewStatus, .pending, k)
        }
        // Clean numbers can be found on the page again (before b21 ":7.15" had nothing to look for).
        let r = SourceAttach.locate(&out, pages: pages, fields: fs)
        XCTAssertGreaterThanOrEqual(r.located, 3)
        for k in ["wbc", "hgb", "crp"] { XCTAssertNotNil(out.fieldValues.first { $0.fieldKey == k }?.sourceBox, "\(k) highlighted") }
    }

    // Specimen check (risk 2): a serum value in a pleural-fluid field, and the other way round.
    func testSpecimenMismatch() {
        let serumPage = PageText.plain("检验报告单\n临床诊断：右侧胸腔积液 性质待查\n标本类型：血清\n序号\n项目名称\n1\n腺苷脱氨酶 ADA\n17.5\nU/L", page: 1)
        let pleuralPage = PageText.plain("检验报告单\n标本类型：胸水\n1\n腺苷脱氨酶 ADA\n17.5\nU/L", page: 2)
        let pfAda = fs.first { $0.key == "pf_ada" }!, pfLdh = fs.first { $0.key == "pf_ldh" }!, serumCea = fs.first { $0.key == "serum_cea" }!
        XCTAssertTrue(SpecimenCheck.mismatch(field: pfAda, evidence: "腺苷脱氨酶 ADA 17.5", pages: [serumPage]))
        XCTAssertTrue(SpecimenCheck.mismatch(field: pfLdh, evidence: "乳酸脱氢酶 LDH 183", pages: [PageText.plain("标本类型：血清\n乳酸脱氢酶 LDH\n183", page: 1)]), "specimen from the label 胸水…")
        XCTAssertFalse(SpecimenCheck.mismatch(field: pfAda, evidence: "腺苷脱氨酶 ADA 17.5", pages: [pleuralPage]))
        XCTAssertFalse(SpecimenCheck.mismatch(field: pfAda, evidence: "腺苷脱氨酶 ADA 17.5", pages: [serumPage, pleuralPage]), "found under 胸水 too → no note")
        XCTAssertFalse(SpecimenCheck.mismatch(field: pfAda, evidence: "ADA 17.5", pages: [PageText.plain("ADA 17.5", page: 1)]), "no specimen line → no note")
        XCTAssertTrue(SpecimenCheck.mismatch(field: serumCea, evidence: "胸水CEA 208.01", pages: [PageText.plain("胸水CEA 208.01", page: 1)]))
        XCTAssertFalse(SpecimenCheck.mismatch(field: serumCea, evidence: "血CEA14.04", pages: [PageText.plain("血CEA14.04", page: 1)]))
        XCTAssertFalse(SpecimenCheck.mismatch(field: fs[2], evidence: "WBC 7.15", pages: [serumPage]), "a field without a specimen is not checked")
        // Through apply: ≤ 0.3, flagged, never in a batch.
        let input = ExtractionInput(documentId: "d20", patientId: "pt", kind: .labReport, pages: [serumPage], fields: fs)
        let call = ModelCall(kind: .fields, pages: [1], fieldKeys: ["pf_ada"], labIds: [], system: "", user: "", schemaJSON: nil, maxTokens: 300)
        var out = ExtractionOutput(engine: "rule")
        ModelPlanner.apply(#"{"f":[{"k":"pf_ada","v":":17.5","m":null,"e":"腺苷脱氨酶 ADA 17.5","c":1}]}"#, call: call, input: input, fields: fs, out: &out,
                           projectId: "p", modelVersion: "mg", dictionary: .builtIn)
        let v = out.fieldValues.first
        XCTAssertEqual(v?.value, "17.5"); XCTAssertEqual(v?.confidence, 0.3); XCTAssertEqual(v?.modelFlags, [.specimenMismatch])
    }

    // Flags in updatedBy: round trip, cleared by a person's edit, kept out of evaluation engine names and batches.
    func testFlagsRoundTripAndBatch() throws {
        XCTAssertEqual(ModelValueFlag.tag("mg", []), "mg")
        let t = ModelValueFlag.tag("mg", [.specimenMismatch, .alsoMarkedMissing, .alsoMarkedMissing])
        XCTAssertEqual(t, "mg#b21:sp,vm"); XCTAssertEqual(Set(ModelValueFlag.of(t)), [.alsoMarkedMissing, .specimenMismatch])
        XCTAssertEqual(ModelValueFlag.base(t), "mg"); XCTAssertEqual(ModelValueFlag.tag(t, [.alsoMarkedMissing]), "mg#b21:vm")
        var v = FieldValue(projectId: "p", patientId: "pt", fieldKey: "wbc", value: "7.15", origin: .extracted, confidence: 0.6, reviewStatus: .pending, updatedBy: t)
        XCTAssertEqual(SourceTag.of(v, fact: nil), .model)
        XCTAssertEqual(EvalItems.from({ var o = ExtractionOutput(engine: "x"); o.fieldValues = [v]; return o }(), documentId: "d").first?.engine, "mg")
        v.origin = .manual; XCTAssertTrue(v.modelFlags.isEmpty)
    }

    // 11. table import unchanged.
    func testTableImportUnchanged() {
        XCTAssertEqual(MissingCode.parse("未做"), .notDone)
        XCTAssertEqual(MissingCode.parse("-92"), .notRecorded)
        let r = TableImporter.normalize(":64", for: fs[0])
        XCTAssertEqual(r.0, ":64"); XCTAssertEqual(r.2, .notANumber, "table cells keep their own rules")
        XCTAssertEqual(TableImporter.normalize("64", for: fs[0]).0, "64")
    }
}
