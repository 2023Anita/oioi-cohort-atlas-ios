import XCTest
@testable import CohortCore

final class LabTests: XCTestCase {
    let parser = LabReportParser()

    func testDictionaryMatchesSpecimenTwins() {
        let d = LabDictionary.builtIn
        XCTAssertEqual(d.match("癌胚抗原(CEA)")?.item.id, 900001)
        XCTAssertEqual(d.match("胸水CEA")?.item.id, 900002)
        XCTAssertEqual(d.match("CEA", specimenHint: .pleuralFluid)?.item.id, 900002)
        XCTAssertEqual(d.match("ＣＥＡ")?.item.id, 900001, "full-width")
        XCTAssertEqual(d.match("腺苷脱氨酶")?.item.id, 900010, "ADA defaults to pleural fluid in this dictionary")
        XCTAssertEqual(d.match("血沉")?.item.id, 900040)
        XCTAssertEqual(d.match("糖类抗原CA19-9")?.item.id, 900004)
        XCTAssertNil(d.match("完全不认识的项目"))
    }

    func testUnitConversion() throws {
        XCTAssertEqual(try XCTUnwrap(Units.convert(90, from: "mg/dL", to: "mmol/L", itemId: 900017)), 4.995, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(Units.convert(1, from: "mg/dL", to: "μmol/L", itemId: 900019)), 88.4, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(Units.convert(4.1, from: "g/dL", to: "g/L")), 41, accuracy: 1e-9)
        XCTAssertEqual(Units.convert(3, from: "ng/ml", to: "μg/L"), 3)
        XCTAssertEqual(Units.convert(3, from: "ug/L", to: "ng/mL"), 3)
        XCTAssertEqual(Units.convert(40, from: "IU/L", to: "U/L"), 40)
        XCTAssertEqual(try XCTUnwrap(Units.convert(100.4, from: "°F", to: "℃")), 38, accuracy: 0.01)
        XCTAssertEqual(Units.convert(7.2, from: "x10^9/L", to: "10*9/L"), 7.2)
        XCTAssertEqual(try XCTUnwrap(Units.convert(7200, from: "/μL", to: "10^9/L")), 7.2, accuracy: 1e-9)
        XCTAssertNil(Units.convert(5, from: "mmol/L", to: "mg/dL"), "molar ↔ mass needs the analyte")
        XCTAssertNil(Units.convert(5, from: "U/L", to: "ng/mL"))
        XCTAssertEqual(Units.normalize("µmol/l"), "μmol/L")
    }

    func testParsesDemoReportsCompletely() {
        let reports = DemoData.reports()
        let r1 = parser.parse(pages: [.plain(reports[0].lines.joined(separator: "\n"))])
        XCTAssertEqual(r1.specimen, .serum)
        XCTAssertEqual(r1.sampledAt.map { DayMath.iso($0) }, "2026-03-02 07:40")
        XCTAssertEqual(r1.reportedAt.map { DayMath.iso($0) }, "2026-03-02 15:12")
        XCTAssertEqual(r1.rows.count, 4)
        let cea = r1.rows[0]
        XCTAssertEqual(cea.item?.id, 900001)
        XCTAssertEqual(cea.value, 12.35)
        XCTAssertEqual(cea.flag, .high)
        XCTAssertEqual(cea.unit, "ng/mL")
        XCTAssertEqual(cea.refLow, 0); XCTAssertEqual(cea.refHigh, 5)
        XCTAssertGreaterThan(cea.confidence, 0.85)
        XCTAssertEqual(r1.rows[1].item?.id, 900003)
        XCTAssertEqual(r1.rows[1].flag, .high)
        XCTAssertEqual(r1.rows[2].item?.id, 900005)
        XCTAssertEqual(r1.rows[2].flag, .high, "derived from the range when not printed")

        let r2 = parser.parse(pages: [.plain(reports[1].lines.joined(separator: "\n"))])
        XCTAssertEqual(r2.specimen, .pleuralFluid)
        let byItem = Dictionary(r2.rows.compactMap { r in r.item.map { ($0.id, r) } }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byItem[900010]?.value, 9.6)
        XCTAssertEqual(byItem[900002]?.comparator, .lt)
        XCTAssertEqual(byItem[900002]?.value, 0.5)
        XCTAssertEqual(byItem[900012]?.flag, .high)
        XCTAssertEqual(byItem[900014]?.unit, "g/L")
        XCTAssertEqual(byItem[900016]?.value, 5.1)

        let r3 = parser.parse(pages: [.plain(reports[2].lines.joined(separator: "\n"))])
        XCTAssertEqual(r3.specimen, .wholeBlood)
        XCTAssertEqual(r3.rows.first { $0.item?.id == 900040 }?.value, 38)
        XCTAssertEqual(r3.rows.first { $0.item?.id == ItemIDs.temperature }?.value, 38.4)
        XCTAssertEqual(r3.rows.first { $0.item?.id == 900042 }?.flag, .high)
        XCTAssertEqual(r3.rows.first { $0.item?.id == 900041 }?.unit, "10^9/L")
    }

    func testIdentifyingHeaderLinesAreNeverRows() {
        let text = """
        姓名：张某某  性别：男  年龄：63岁  住院号：A1234567
        床号: 12  科室: 呼吸科
        项目 结果 单位 参考范围
        血清CEA 3.2 ng/mL 0-5
        """
        let r = parser.parse(pages: [.plain(text)])
        XCTAssertEqual(r.rows.count, 1)
        XCTAssertFalse(r.rows.contains { $0.rawName.contains("张") || $0.lineText.contains("A1234567") })
    }

    func testTrickyRowShapes() {
        let text = """
        1、 CA 125   35.2   U/mL   0 - 35
        ADA  45.2H  U/L  0~24
        血糖 98 mg/dL 70-100
        乙肝表面抗原 阴性 阴性
        胸水 CEA ＜0.5 ng/ml 0-5
        """
        let r = parser.parse(pages: [.plain(text)])
        XCTAssertEqual(r.rows.count, 5)
        XCTAssertEqual(r.rows[0].item?.id, 900003); XCTAssertEqual(r.rows[0].value, 35.2); XCTAssertEqual(r.rows[0].refHigh, 35)
        XCTAssertEqual(r.rows[1].flag, .high); XCTAssertEqual(r.rows[1].value, 45.2); XCTAssertEqual(r.rows[1].refHigh, 24)
        XCTAssertEqual(r.rows[2].item?.id, 900017); XCTAssertEqual(r.rows[2].unit, "mg/dL")
        XCTAssertNil(r.rows[3].value); XCTAssertEqual(r.rows[3].valueText, "阴性")
        XCTAssertEqual(r.rows[4].item?.id, 900002); XCTAssertEqual(r.rows[4].comparator, .lt)
    }

    func testRowAssemblerRebuildsTableRows() {
        // Three OCR fragments on one visual row, one on the next; y slightly jittered.
        let f = [
            TextFragment(text: "12.35", box: SourceBox(x: 0.45, y: 0.201, width: 0.06, height: 0.02)),
            TextFragment(text: "癌胚抗原", box: SourceBox(x: 0.10, y: 0.200, width: 0.12, height: 0.02), confidence: 0.8),
            TextFragment(text: "ng/mL", box: SourceBox(x: 0.60, y: 0.199, width: 0.07, height: 0.02)),
            TextFragment(text: "血沉 38 mm/h", box: SourceBox(x: 0.10, y: 0.24, width: 0.3, height: 0.02)),
        ]
        let rows = RowAssembler.rows(f, page: 2)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].text, "癌胚抗原  12.35  ng/mL")
        XCTAssertEqual(rows[0].confidence, 0.8)
        XCTAssertEqual(rows[0].page, 2)
        let parsed = LabReportParser().parse(pages: [PageText(page: 2, lines: rows, source: .ocr)])
        XCTAssertEqual(parsed.rows.first?.item?.id, 900001)
        XCTAssertEqual(parsed.rows.first?.box?.x ?? 0, 0.10, accuracy: 1e-9)
    }

    func testRuleEngineOnNarrativeText() async throws {
        let text = """
        出院记录
        出院诊断：1. 右侧胸腔积液 2. 肺腺癌（cT2N2M1a）
        3. 高血压病2级
        2024-03-02 10:15 在B超定位下行右侧胸腔穿刺术，抽出淡黄色液体 800ml。
        胸水细胞学：找到癌细胞。
        """
        let out = try await RuleEngine().extract(ExtractionInput(documentId: "d1", patientId: "p1", kind: .other,
                                                                  pages: [.plain(text)], fields: []), projectId: "x")
        XCTAssertEqual(out.detectedKind, .dischargeSummary)
        let dx = out.events.filter { $0.kind == .diagnosis }.map(\.rawText)
        XCTAssertEqual(dx, ["右侧胸腔积液", "肺腺癌(cT2N2M1a)", "高血压病2级"], "full-width brackets are normalised")
        let proc = try XCTUnwrap(out.events.first { $0.kind == .procedure })
        XCTAssertEqual(proc.startAt.map { DayMath.iso($0) }, "2024-03-02 10:15")
        XCTAssertEqual(proc.detail["side"], "右侧")
        XCTAssertEqual(out.events.first { $0.kind == .pathology }?.name, "恶性阳性")
        XCTAssertTrue(out.labs.isEmpty)
    }
}
