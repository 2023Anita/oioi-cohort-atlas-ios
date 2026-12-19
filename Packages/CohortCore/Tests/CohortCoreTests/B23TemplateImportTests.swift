// b23 从文件导入模板: REDCap Data Dictionary CSV, CDISC ODM 1.3 XML and the app's project template JSON, recognised
// by content; units read from the Field Note / Field Label brackets; preview counts; only-append merge.
// Fixtures: the 2026-12-19 test pack (44 synthetic fields) and its ODM 1.3 equivalent. Synthetic data only.

import XCTest
@testable import CohortCore

final class B23TemplateImportTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/b23/" + name, withExtension: nil)
                                ?? Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/b23"))
        return try Data(contentsOf: url)
    }
    let csvName = "redcap-data-dictionary_pleural-test-44.csv"
    let odmName = "odm-1.3_pleural-test-44.xml"
    let jsonName = "cohort-template_pleural-test-44.cohort-template.json"

    func testDetectByContent() throws {
        XCTAssertEqual(TemplateFileImport.detect(try fixture(csvName)), .redcapCSV)
        XCTAssertEqual(TemplateFileImport.detect(try fixture(odmName)), .odmXML)
        XCTAssertEqual(TemplateFileImport.detect(try fixture(jsonName)), .appTemplate)
        XCTAssertEqual(TemplateFileImport.detect(Data(#"[{"name":"x","type":"text"}]"#.utf8)), .fieldDictionaryJSON)
        XCTAssertNil(TemplateFileImport.detect(Data("a,b,c\n1,2,3\n".utf8)))
        XCTAssertNil(TemplateFileImport.detect(Data("<html><body/></html>".utf8)))
        XCTAssertThrowsError(try TemplateFileImport.preview(Data("hello".utf8), fileName: "x.txt")) {
            XCTAssertEqual($0 as? TemplateFileImportError, .unrecognized)
        }
    }

    func testREDCapTestPack44FieldsUnitsCodes() throws {
        let p = try TemplateFileImport.preview(try fixture(csvName), fileName: csvName)
        XCTAssertEqual(p.format, .redcapCSV)
        XCTAssertEqual(p.fieldCount, 44)
        XCTAssertTrue(p.issues.isEmpty, "\(p.issues)")
        XCTAssertEqual(p.template.name, "redcap-data-dictionary_pleural-test-44")
        XCTAssertEqual(p.template.source, .imported)
        let f = Dictionary(uniqueKeysWithValues: p.template.fields.map { ($0.key, $0) })
        // Units from the label brackets; the label keeps the name only.
        XCTAssertEqual(f["wbc"]?.label, "白细胞计数"); XCTAssertEqual(f["wbc"]?.unit, "10^9/L")
        XCTAssertEqual(f["age_years"]?.label, "年龄"); XCTAssertEqual(f["age_years"]?.unit, "岁")
        XCTAssertEqual(f["heart_rate"]?.unit, "次/分")
        XCTAssertEqual(f["temp_admit"]?.unit, "°C")
        XCTAssertEqual(f["spo2"]?.unit, "%")
        XCTAssertEqual(f["pf_wbc"]?.unit, "10^6/L")
        XCTAssertEqual(f["nt_probnp"]?.label, "NT-proBNP"); XCTAssertEqual(f["nt_probnp"]?.unit, "pg/mL")
        XCTAssertEqual(f["pf_ph"]?.unit, ""); XCTAssertEqual(f["pf_ph"]?.label, "胸水pH")
        XCTAssertEqual(f["tspot"]?.label, "T-SPOT.TB")
        XCTAssertEqual(p.withUnit, 24)
        // Types, codes, ranges, required.
        XCTAssertEqual(p.withCodes, 16)
        XCTAssertEqual(f["sex"]?.type, .categorical)
        XCTAssertEqual(f["sex"]?.codingTable?.codes.map(\.code), ["male", "female"])
        XCTAssertEqual(f["sex"]?.codingTable?.codes.map(\.label), ["男", "女"])
        XCTAssertEqual(f["ana_titer"]?.codingTable?.codes.map(\.code), ["neg", "1:80", "1:160", "1:320", "1:640"])
        XCTAssertEqual(f["admit_date"]?.type, .date)
        XCTAssertEqual(f["age_years"]?.type, .integer)
        XCTAssertEqual(f["wbc"]?.type, .number)
        XCTAssertEqual(f["age_years"]?.minValue, 0); XCTAssertEqual(f["age_years"]?.maxValue, 120)
        XCTAssertEqual(f["serum_glu"]?.minValue, 0.5)
        XCTAssertEqual(f["wbc"]?.requirement, .required); XCTAssertEqual(f["hb"]?.requirement, .optional)
        XCTAssertTrue(f["wbc"]?.definition.contains("入院后首次血常规") == true)
        XCTAssertEqual(p.typeCounts.map(\.count).reduce(0, +), 44)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: p.typeCounts.map { ($0.type, $0.count) }),
                       [.integer: 9, .number: 16, .categorical: 16, .date: 3])
        XCTAssertEqual(Set(p.template.fields.map(\.fieldNumber)).count, 44)
        // The field dictionary path reads units too now (was missing before b23).
        let d = try FieldDictionaryLoader.load(redcapCSV: String(decoding: try fixture(csvName), as: UTF8.self), projectId: "p")
        XCTAssertEqual(d.fields.first { $0.key == "crp" }?.unit, "mg/L")
        XCTAssertEqual(d.fields.first { $0.key == "crp" }?.projectId, "p")
    }

    func testODMEquivalentOfTheTestPack() throws {
        let o = try TemplateFileImport.preview(try fixture(odmName), fileName: odmName)
        XCTAssertEqual(o.format, .odmXML)
        XCTAssertEqual(o.fieldCount, 44)
        XCTAssertTrue(o.issues.isEmpty, "\(o.issues)")
        XCTAssertEqual(o.template.name, "胸腔积液真机测试 · 44 字段（合成，ODM）")
        XCTAssertEqual(o.groups.map(\.name), ["基线与病史", "入院查体", "血液检验", "胸水检查", "诊断与转归"])
        XCTAssertEqual(o.groups.map(\.count).reduce(0, +), 44)
        let f = Dictionary(uniqueKeysWithValues: o.template.fields.map { ($0.key, $0) })
        XCTAssertEqual(f["wbc"]?.unit, "10^9/L"); XCTAssertEqual(f["wbc"]?.label, "白细胞计数"); XCTAssertEqual(f["wbc"]?.labelEn, "WBC")
        XCTAssertEqual(f["sex"]?.codingTable?.codes.map(\.code), ["male", "female"])
        XCTAssertEqual(f["sex"]?.codingTable?.codes.map(\.labelEn), ["Male", "Female"])
        XCTAssertEqual(f["esr"]?.requirement, .required)
        XCTAssertEqual(f["serum_glu"]?.minValue, 0.5); XCTAssertEqual(f["serum_glu"]?.maxValue, 100)

        // Same 44 fields as the REDCap CSV: names, order, types, units, codes, ranges, required.
        let c = try TemplateFileImport.preview(try fixture(csvName), fileName: csvName)
        XCTAssertEqual(Set(o.template.fields.map(\.key)), Set(c.template.fields.map(\.key)))
        for cf in c.template.fields {
            let of = try XCTUnwrap(f[cf.key])
            XCTAssertEqual(of.type, cf.type, cf.key)
            XCTAssertEqual(of.unit, cf.unit, cf.key)
            XCTAssertEqual(of.label, cf.label, cf.key)
            XCTAssertEqual(of.codingTable?.codes.map(\.code), cf.codingTable?.codes.map(\.code), cf.key)
            XCTAssertEqual(of.codingTable?.codes.map(\.label), cf.codingTable?.codes.map(\.label), cf.key)
            XCTAssertEqual(of.minValue, cf.minValue, cf.key); XCTAssertEqual(of.maxValue, cf.maxValue, cf.key)
            XCTAssertEqual(of.requirement, cf.requirement, cf.key)
        }
        // And the same units as the app's own template of the test pack.
        let j = try TemplateFileImport.preview(try fixture(jsonName), fileName: jsonName)
        XCTAssertEqual(j.format, .appTemplate); XCTAssertEqual(j.fieldCount, 44)
        for jf in j.template.fields { XCTAssertEqual(f[jf.key]?.unit, jf.unit, jf.key) }
    }

    func testREDCapSkippedRowsAndOddTypes() throws {
        let csv = """
        Variable / Field Name,Form Name,Section Header,Field Type,Field Label,"Choices, Calculations, OR Slider Labels",Field Note,Text Validation Type OR Show Slider Number,Text Validation Min,Text Validation Max,Identifier?,Branching Logic (Show field only if...),Required Field?
        record_id,demo,,text,Record ID,,,,,,,,
        intro,demo,基线,descriptive,<b>说明文字</b>,,,,,,,,
        consent_pdf,demo,,file,知情同意书,,,,,,,,
        bmi,demo,,calc,BMI,[weight]/([height]*[height]),,,,,,,
        comorb,demo,,checkbox,合并症,"1, 高血压 | 2, 糖尿病",,,,,,,
        smoker,demo,,yesno,吸烟,,,,,,,,y
        pain,demo,,slider,疼痛评分,0 | 5 | 10,,,,,,,
        crp,demo,,text,CRP,,单位：mg/L；入院首次,number,,,,[smoker] = '1',
        sbp,demo,,text,收缩压,,mmHg,integer,50,260,,,
        age,demo,,text,年龄（如 65 岁）,,,integer,,,,,
        crp,demo,,text,CRP again,,,,,,,,
        weird,demo,,matrixthing,奇怪类型,,,,,,,,
        """
        let p = try TemplateFileImport.preview(Data(csv.utf8), fileName: "demo.csv")
        XCTAssertEqual(p.template.fields.map(\.key), ["record_id", "comorb", "smoker", "pain", "crp", "sbp", "age", "weird"])
        let f = Dictionary(uniqueKeysWithValues: p.template.fields.map { ($0.key, $0) })
        XCTAssertEqual(f["crp"]?.unit, "mg/L"); XCTAssertEqual(f["crp"]?.definition, "单位：mg/L；入院首次")
        XCTAssertEqual(f["crp"]?.condition, "[smoker] = '1'")
        XCTAssertEqual(f["sbp"]?.unit, "mmHg"); XCTAssertEqual(f["sbp"]?.definition, "")
        XCTAssertEqual(f["age"]?.label, "年龄（如 65 岁）"); XCTAssertEqual(f["age"]?.unit, "")
        XCTAssertEqual(f["smoker"]?.type, .boolean); XCTAssertEqual(f["smoker"]?.codingTable?.codes.map(\.code), ["1", "0"])
        XCTAssertEqual(f["pain"]?.type, .integer)
        XCTAssertEqual(f["comorb"]?.type, .categorical); XCTAssertEqual(f["comorb"]?.codingTable?.codes.count, 2)
        XCTAssertEqual(f["comorb"]?.group, "demo")
        XCTAssertEqual(f["weird"]?.type, .text)
        XCTAssertEqual(p.skipped.map(\.reason), [.descriptive, .fileUpload, .calculated, .duplicate])
        XCTAssertEqual(p.skipped.map(\.item), ["3", "4", "5", "12"])
        XCTAssertEqual(p.notes.map(\.reason), [.checkboxAsSingle, .unknownType])
    }

    func testODMCalculatedMissingCodeListAndTranslations() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ODM xmlns="http://www.cdisc.org/ns/odm/v1.3" ODMVersion="1.3.2" FileOID="X" FileType="Snapshot">
         <Study OID="S"><GlobalVariables><StudyName>Demo ODM</StudyName><StudyDescription>d</StudyDescription><ProtocolName>p</ProtocolName></GlobalVariables>
          <BasicDefinitions><MeasurementUnit OID="U1" Name="milligram per litre"><Symbol><TranslatedText xml:lang="en">mg/L</TranslatedText></Symbol></MeasurementUnit></BasicDefinitions>
          <MetaDataVersion OID="M" Name="m">
           <FormDef OID="F" Name="f" Repeating="No"><ItemGroupRef ItemGroupOID="G2" Mandatory="No"/><ItemGroupRef ItemGroupOID="G1" Mandatory="No"/></FormDef>
           <ItemGroupDef OID="G1" Name="LB" Repeating="No"><Description><TranslatedText xml:lang="en">Labs</TranslatedText><TranslatedText xml:lang="zh">化验</TranslatedText></Description>
            <ItemRef ItemOID="I.CRP" Mandatory="Yes"/><ItemRef ItemOID="I.BMI" Mandatory="No" MethodOID="MT.BMI"/><ItemRef ItemOID="I.GONE" Mandatory="No"/></ItemGroupDef>
           <ItemGroupDef OID="G2" Name="DM" Repeating="No">
            <ItemRef ItemOID="I.SEX" Mandatory="No"/><ItemRef ItemOID="I.RACE" Mandatory="No"/></ItemGroupDef>
           <ItemDef OID="I.CRP" Name="CRP" DataType="float"><Question><TranslatedText xml:lang="en">C-reactive protein</TranslatedText><TranslatedText xml:lang="zh">C反应蛋白</TranslatedText><TranslatedText xml:lang="ja">CRP（日本語）</TranslatedText></Question>
            <MeasurementUnitRef MeasurementUnitOID="U1"/><RangeCheck Comparator="GE" SoftHard="Soft"><CheckValue>0</CheckValue></RangeCheck></ItemDef>
           <ItemDef OID="I.BMI" Name="BMI" DataType="float"/>
           <ItemDef OID="I.SEX" Name="SEX" DataType="text"><Question><TranslatedText>Sex</TranslatedText></Question><CodeListRef CodeListOID="CL.SEX"/></ItemDef>
           <ItemDef OID="I.RACE" Name="RACE" DataType="text"><Question><TranslatedText>Race</TranslatedText></Question><CodeListRef CodeListOID="CL.NOPE"/></ItemDef>
           <ItemDef OID="I.ORPHAN" Name="ORPHAN" DataType="text"/>
           <CodeList OID="CL.SEX" Name="sex" DataType="text"><EnumeratedItem CodedValue="M"/><EnumeratedItem CodedValue="F"/></CodeList>
          </MetaDataVersion></Study></ODM>
        """
        let p = try TemplateFileImport.preview(Data(xml.utf8), fileName: "demo.xml")
        XCTAssertEqual(p.template.name, "Demo ODM")
        XCTAssertEqual(p.template.fields.map(\.key), ["sex", "race", "crp"], "FormDef order: G2 before G1")
        XCTAssertEqual(p.groups.map(\.name), ["DM", "化验"])
        let f = Dictionary(uniqueKeysWithValues: p.template.fields.map { ($0.key, $0) })
        XCTAssertEqual(f["crp"]?.label, "C反应蛋白"); XCTAssertEqual(f["crp"]?.labelEn, "C-reactive protein")
        XCTAssertEqual(f["crp"]?.labels["ja"], "CRP（日本語）")
        XCTAssertEqual(f["crp"]?.unit, "mg/L"); XCTAssertEqual(f["crp"]?.minValue, 0); XCTAssertEqual(f["crp"]?.requirement, .required)
        XCTAssertEqual(f["sex"]?.codingTable?.codes.map(\.code), ["M", "F"]); XCTAssertEqual(f["sex"]?.label, "Sex")
        XCTAssertEqual(f["race"]?.type, .text)
        XCTAssertEqual(p.skipped.map(\.reason), [.calculated, .missingItem, .missingItem])
        XCTAssertEqual(p.skipped.map(\.item), ["I.BMI", "I.GONE", "I.ORPHAN"])
        XCTAssertEqual(p.notes.map(\.reason), [.missingCodeList])
        XCTAssertThrowsError(try TemplateFileImport.preview(Data("<ODM><Study>".utf8), fileName: "bad.xml"))
    }

    func testPlanOnlyAppendsWhatIsMissing() throws {
        let p = try TemplateFileImport.preview(try fixture(csvName), fileName: csvName)
        let existing = [
            FieldDefinition(projectId: "p", key: "sex", fieldNumber: 1001, label: "性别（本院）", type: .text),
            FieldDefinition(projectId: "p", key: "leukocytes", fieldNumber: 1002, label: "白细胞计数", type: .number),
            FieldDefinition(projectId: "p", key: "other", fieldNumber: 1003, label: "其它", type: .text),
        ]
        let plan = p.plan(existing: existing)
        XCTAssertEqual(plan.present, 2, "sex by name, wbc by label")
        XCTAssertEqual(plan.add.count, 42)
        XCTAssertFalse(plan.add.contains { $0.key == "sex" || $0.key == "wbc" })
        XCTAssertEqual(p.plan(existing: []).add.count, 44)
    }

    func testUnitHeuristics() {
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "血沉(mm/h)").unit, "mm/h")
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "胸水CEA（ng/mL）").label, "胸水CEA")
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "吸烟量（包年）").unit, "包年")
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "ANA（1:80）").unit, "")
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "分期（I–IV）").unit, "")
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "备注（请写明来源）").unit, "")
        XCTAssertEqual(TemplateFileImport.splitUnit(label: "（mg）").unit, "")
        XCTAssertEqual(TemplateFileImport.unit(inNote: "Unit: mmol/L, fasting"), "mmol/L")
        XCTAssertEqual(TemplateFileImport.unit(inNote: "入院首次"), "")
    }
}
