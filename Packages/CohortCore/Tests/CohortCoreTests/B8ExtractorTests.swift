// b8 extractor generalisations, each on invented synthetic input (own layouts and values; never taken from the
// held-out set in work/synth-heldout): N-column lab tables, header lines printed without colons, specimen from the
// report title (pleural fluid vs serum twins), unit inside the item name, more sampling-time formats, and OCR
// decimal loss sent to review.

import XCTest
@testable import CohortCore

final class B8ExtractorTests: XCTestCase {
    let parser = LabReportParser()

    func frag(_ t: String, _ x: Double, _ y: Double, _ w: Double = 0.07, conf: Double = 1) -> TextFragment {
        TextFragment(text: t, box: SourceBox(x: x, y: y, width: w, height: 0.018), confidence: conf)
    }

    // MARK: layout

    /// Three side-by-side blocks, each with its own header: every block comes out as its own run of rows.
    func testThreeColumnTableIsSplitIntoThreeBlocks() {
        var f: [TextFragment] = []
        let starts = [0.03, 0.36, 0.69]
        for x in starts {
            f += [frag("项目", x, 0.10, 0.06), frag("结果", x + 0.12, 0.10, 0.05), frag("单位", x + 0.19, 0.10, 0.05), frag("参考区间", x + 0.25, 0.10, 0.06)]
        }
        let rows: [[(String, String, String, String)]] = [
            [("白细胞计数", "6.8", "10^9/L", "3.5-9.5"), ("肌酐", "71", "μmol/L", "57-111"), ("C反应蛋白", "15.2", "mg/L", "0-10")],
            [("白蛋白", "33.1", "g/L", "40-55"), ("丙氨酸氨基转移酶", "22", "U/L", "9-50"), ("癌胚抗原", "2.1", "ng/mL", "0-5")],
        ]
        for (r, row) in rows.enumerated() {
            let y = 0.14 + Double(r) * 0.03
            for (c, cell) in row.enumerated() {
                let x = starts[c]
                f += [frag(cell.0, x, y, 0.10), frag(cell.1, x + 0.12, y, 0.04), frag(cell.2, x + 0.19, y, 0.05), frag(cell.3, x + 0.25, y, 0.06)]
            }
        }
        let lines = RowAssembler.rows(f, page: 1)
        let texts = lines.map(\.text)
        // each block: its header copy + its 2 rows, block after block
        XCTAssertEqual(texts.count, 9, texts.joined(separator: " | "))
        XCTAssertTrue(texts[1].hasPrefix("白细胞计数") && texts[2].hasPrefix("白蛋白"), texts.joined(separator: " | "))
        XCTAssertTrue(texts[4].hasPrefix("肌酐") && texts[5].hasPrefix("丙氨酸氨基转移酶"), texts.joined(separator: " | "))
        XCTAssertTrue(texts[7].hasPrefix("C反应蛋白") && texts[8].hasPrefix("癌胚抗原"), texts.joined(separator: " | "))
        let report = parser.parse(pages: [PageText(page: 1, lines: lines, source: .pdfText)])
        let ids = Set(report.rows.compactMap(\.item?.id))
        XCTAssertEqual(report.rows.count, 6, report.rows.map(\.lineText).joined(separator: " | "))
        XCTAssertTrue(ids.isSuperset(of: [900041, 900019, 900042, 900018, 900060, 900001]), "\(ids)")
    }

    /// The two-column case keeps working through the generalised split.
    func testTwoColumnTableStillSplits() {
        var f: [TextFragment] = []
        for x in [0.04, 0.52] { f += [frag("No", x, 0.1, 0.03), frag("项目", x + 0.05, 0.1), frag("结果", x + 0.2, 0.1), frag("单位", x + 0.3, 0.1)] }
        f += [frag("1", 0.04, 0.14, 0.02), frag("白蛋白", 0.09, 0.14), frag("38.2", 0.24, 0.14, 0.04), frag("g/L", 0.34, 0.14, 0.04),
              frag("2", 0.52, 0.14, 0.02), frag("肌酐", 0.57, 0.14), frag("64", 0.72, 0.14, 0.03), frag("μmol/L", 0.82, 0.14, 0.06)]
        let texts = RowAssembler.rows(f, page: 1).map(\.text)
        XCTAssertEqual(texts.count, 4, texts.joined(separator: " | "))
        XCTAssertTrue(texts[1].contains("白蛋白") && !texts[1].contains("肌酐"))
        XCTAssertTrue(texts[3].contains("肌酐"))
    }

    // MARK: header lines

    func testHeaderWithoutColonsIsMetadataNotARow() {
        let page = PageText.plain("""
        姓名 测试甲  性别 女  年龄 61岁
        送检科室 胸外科  标本类型 胸腔积液  标本编号 880417
        总蛋白 41.6 g/L
        葡萄糖 3.12 mmol/L
        """)
        let r = parser.parse(pages: [page])
        XCTAssertEqual(r.rows.count, 2, r.rows.map(\.lineText).joined(separator: " | "))
        XCTAssertEqual(r.specimen, .pleuralFluid)
        XCTAssertEqual(r.orderDept, "胸外科")
        XCTAssertFalse(r.reportNumberRaw.isEmpty)
        // pleural specimen → fluid twins, not the serum items
        XCTAssertEqual(r.rows.first { $0.rawName == "总蛋白" }?.item?.id, 900014)
        XCTAssertEqual(r.rows.first { $0.rawName == "葡萄糖" }?.item?.id, 900016)
    }

    func testReportTitleGivesTheSpecimen() {
        let fluid = parser.parse(pages: [PageText.plain("""
        示例医院 胸水生化检验报告单
        乳酸脱氢酶 1260 U/L
        总蛋白 47.0 g/L
        """)])
        XCTAssertEqual(fluid.specimen, .pleuralFluid)
        XCTAssertEqual(fluid.rows.first { $0.rawName == "乳酸脱氢酶" }?.item?.id, 900012)
        XCTAssertEqual(fluid.rows.first { $0.rawName == "总蛋白" }?.item?.id, 900014)

        let serum = parser.parse(pages: [PageText.plain("""
        血清生化检验报告
        乳酸脱氢酶 210 U/L 120-250
        血糖 5.4 mmol/L 3.9-6.1
        """)])
        XCTAssertEqual(serum.specimen, .serum)
        XCTAssertEqual(serum.rows.first { $0.rawName == "乳酸脱氢酶" }?.item?.id, 900013)
        XCTAssertEqual(serum.rows.first { $0.rawName == "血糖" }?.item?.id, 900017)
    }

    func testResultRowWithFluidWordIsNotATitle() {
        let r = parser.parse(pages: [PageText.plain("胸水总蛋白 39.5 g/L")])
        XCTAssertEqual(r.rows.count, 1)
        XCTAssertEqual(r.rows.first?.item?.id, 900014)
    }

    // MARK: unit in the item name

    func testUnitPrintedInsideTheItemName() {
        let r = parser.parse(pages: [PageText.plain("""
        白蛋白(g/L) 36.4 40.0-55.0
        白细胞计数 WBC (10^9/L) 11.2↑ 3.5-9.5
        CEA(化学发光) 3.1 ng/mL 0-5
        """)])
        XCTAssertEqual(r.rows.count, 3)
        let alb = r.rows.first { $0.item?.id == 900018 }
        XCTAssertEqual(alb?.unit, "g/L")
        XCTAssertEqual(alb?.value, 36.4)
        XCTAssertEqual(alb?.refLow, 40.0)
        let wbc = r.rows.first { $0.item?.id == 900041 }
        XCTAssertEqual(wbc?.value, 11.2)
        XCTAssertFalse(wbc?.unit.isEmpty ?? true)
        XCTAssertEqual(wbc?.flag, .high)
        // a bracket that is not a unit stays in the name and the unit column still wins
        let cea = r.rows.first { $0.unit == "ng/mL" }
        XCTAssertNotNil(cea)
        XCTAssertTrue(cea?.rawName.contains("化学发光") ?? false)
    }

    // MARK: sampling time

    func testMoreSamplingTimeFormats() {
        XCTAssertEqual(DayMath.parseWithPrecision("2024-7-5 9:05")?.precision, .minute)
        XCTAssertEqual(DayMath.parseWithPrecision("2024-7-5 9:05").map { DayMath.iso($0.date) }, "2024-07-05 09:05")
        XCTAssertEqual(DayMath.parseWithPrecision("2024/11/30 23:41:07").map { DayMath.iso($0.date) }, "2024-11-30 23:41")
        XCTAssertEqual(DayMath.parseWithPrecision("2024.2.9").map { DayMath.iso($0.date, time: false) }, "2024-02-09")
        XCTAssertNil(DayMath.parseWithPrecision("2024-13-40"))
        let r = parser.parse(pages: [PageText.plain("""
        采样日期：2024-7-5 9:05
        肌酐 70 μmol/L 57-111
        """)])
        XCTAssertEqual(r.sampledAt.map { DayMath.iso($0) }, "2024-07-05 09:05")
    }

    func testAnalyserTimeIsTheFallbackSamplingTime() {
        let slip = parser.parse(pages: [PageText.plain("""
        动脉血气分析
        测定时间: 2024/03/08 14:22:51
        pH 7.31 7.35-7.45
        """)])
        XCTAssertEqual(slip.sampledAt.map { DayMath.iso($0) }, "2024-03-08 14:22")
        let both = parser.parse(pages: [PageText.plain("""
        采样时间: 2024-03-08 14:05
        测定时间: 2024-03-08 14:22
        pH 7.31 7.35-7.45
        """)])
        XCTAssertEqual(both.sampledAt.map { DayMath.iso($0) }, "2024-03-08 14:05")
    }

    // MARK: OCR decimal loss

    func testOCRDecimalLossIsSentToReview() {
        let ocr = TextLine(text: "白蛋白 351 g/L 40.0-55.0", page: 1, confidence: 0.92)
        let row = parser.parseRow(ocr.text, line: ocr, specimenHint: nil)
        XCTAssertEqual(row?.value, 351)          // never rewritten
        XCTAssertTrue(row?.implausible ?? false)
        XCTAssertLessThanOrEqual(row?.confidence ?? 1, 0.5)

        // A truly high tumour marker (no decimal-shift fit) is not flagged.
        let cea = TextLine(text: "癌胚抗原 860 ng/mL 0.0-5.0", page: 1, confidence: 0.92)
        XCTAssertFalse(parser.parseRow(cea.text, line: cea, specimenHint: nil)?.implausible ?? true)
        // The PDF text layer is exact: no flag.
        let pdf = TextLine(text: "白蛋白 351 g/L 40.0-55.0", page: 1, confidence: 1)
        XCTAssertFalse(parser.parseRow(pdf.text, line: pdf, specimenHint: nil)?.implausible ?? true)
        // A value with its decimal point is fine.
        let ok = TextLine(text: "白蛋白 35.1 g/L 40.0-55.0", page: 1, confidence: 0.92)
        XCTAssertFalse(parser.parseRow(ok.text, line: ok, specimenHint: nil)?.implausible ?? true)
    }
}
