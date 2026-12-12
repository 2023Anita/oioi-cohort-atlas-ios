import XCTest
@testable import CohortCore

func fixture(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/" + name, withExtension: nil)
                            ?? Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

final class TabularTests: XCTestCase {
    func testSHA256KnownVectors() {
        XCTAssertEqual(SHA256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(String(repeating: "a", count: 1000)).count, 64)
    }

    func testCSVRoundTripQuotesNewlinesBOM() {
        let rows = [["a", "b,c", "say \"hi\""], ["多行\n文本", "", " lead"], ["<0.5", "12.3", "男"]]
        let text = CSV.write(rows, bom: true)
        XCTAssertTrue(text.hasPrefix("\u{FEFF}"))
        XCTAssertEqual(CSV.parse(text), rows)
    }

    func testCSVDetectsSemicolonAndTab() {
        XCTAssertEqual(CSV.parse("a;b;c\n1;2;3\n"), [["a", "b", "c"], ["1", "2", "3"]])
        XCTAssertEqual(CSV.parse("a\tb\r\n1\t2\r\n"), [["a", "b"], ["1", "2"]])
    }

    func testZipStoredRoundTrip() throws {
        let entries = [ZipEntry(name: "a.txt", data: Data("hello".utf8)), ZipEntry(name: "目录/b.xml", data: Data("<x>中文</x>".utf8))]
        let zipped = Zip.write(entries)
        let back = try Zip.read(zipped)
        XCTAssertEqual(back.map(\.name), ["a.txt", "目录/b.xml"])
        XCTAssertEqual(String(decoding: back[1].data, as: UTF8.self), "<x>中文</x>")
        XCTAssertEqual(CRC32.checksum(Array("123456789".utf8)), 0xCBF4_3926)
        // Deterministic bytes.
        XCTAssertEqual(Zip.write(entries), zipped)
    }

    func testReadDeflatedXLSXWithIdentifierColumns() throws {
        let t = try XLSX.table(fixture("synthetic_master_table.xlsx"))
        XCTAssertEqual(t.header.first, "编号")
        XCTAssertEqual(t.rows.count, 3)
        XCTAssertEqual(t.rows[0][column(t, "血清CEA")], "<0.5")
        XCTAssertEqual(t.rows[2][column(t, "胸水ADA")], "未做")
        let ids = Deidentifier.identifierColumns(t)
        XCTAssertEqual(Set(ids.map { t.header[$0.column] }), ["姓名", "身份证号", "联系电话"])
    }

    func testReadSupplementTemplateInlineStringsAndHintRow() throws {
        let sheets = try XLSX.read(fixture("pleural_supplement_template.xlsx"))
        XCTAssertEqual(sheets.map(\.name), ["填写说明", "病例索引", "评分检验", "诊断与随访", "第二中心资料", "总表表头对照", "字段字典"])
        let idx = Table.fromGrid(try XCTUnwrap(sheets.first { $0.name == "病例索引" }).grid, name: "病例索引")
        XCTAssertEqual(idx.header.first, "中心编码")
        XCTAssertEqual(idx.header.count, 14)
        XCTAssertTrue(idx.rows.isEmpty, "the 必填/建议 hint row is not data")
    }

    func testWriteXLSXThenRead() throws {
        let t = Table(name: "data", header: ["study_code", "pf_ada", "sex"], rows: [["DEMO-001", "12.5", "男"], ["007", "<0.5", "女"]])
        let data = XLSX.write([t, Table(name: "codebook", header: ["k"], rows: [["v"]])])
        let back = try XLSX.read(data)
        XCTAssertEqual(back.map(\.name), ["data", "codebook"])
        XCTAssertEqual(Table.fromGrid(back[0].grid), Table(name: "", header: t.header, rows: t.rows))
    }

    func testRefillTemplateKeepsOtherSheetsAndValidations() throws {
        let tpl = try fixture("pleural_supplement_template.xlsx")
        let (out, unmatched) = try XLSX.refill(template: tpl, sheetName: "病例索引", rows: [
            ["中心编码": "C01", "原表或筛查记录编号": "12", "性别": "男", "年龄（岁）": "63", "不存在的列": "x"],
            ["中心编码": "C01", "原表或筛查记录编号": "13", "性别": "女"],
        ])
        XCTAssertEqual(unmatched, ["不存在的列"])
        if let dir = ProcessInfo.processInfo.environment["COHORT_DUMP"] {   // external check with openpyxl / LibreOffice
            try out.write(to: URL(fileURLWithPath: dir).appendingPathComponent("refilled.xlsx"))
            try XLSX.write([Table(name: "数据", header: ["a", "b"], rows: [["1", "中文"]])]).write(to: URL(fileURLWithPath: dir).appendingPathComponent("written.xlsx"))
        }
        let sheets = try XLSX.read(out)
        let grid = try XCTUnwrap(sheets.first { $0.name == "病例索引" }).grid
        // Header row 6, hint row 7 → data from Excel row 8 (grid index 7), column B.
        XCTAssertEqual(grid[7][1], "C01")
        XCTAssertEqual(grid[7][2], "12")
        XCTAssertEqual(grid[7][12], "男")
        XCTAssertEqual(grid[7][11], "63")
        XCTAssertEqual(grid[8][2], "13")
        XCTAssertEqual(grid[6][1], "必填", "hint row untouched")
        // Data validations of the sheet are still in the XML.
        let entries = try Zip.read(out)
        let orig = try Zip.read(tpl)
        let path = try XCTUnwrap(sheets.first { $0.name == "病例索引" }).path
        let newXML = String(decoding: try XCTUnwrap(entries.first { $0.name == path }).data, as: UTF8.self)
        let oldXML = String(decoding: try XCTUnwrap(orig.first { $0.name == path }).data, as: UTF8.self)
        XCTAssertEqual(newXML.components(separatedBy: "<dataValidation ").count, oldXML.components(separatedBy: "<dataValidation ").count)
        // Other sheets byte-identical.
        for e in orig where e.name != path {
            XCTAssertEqual(entries.first { $0.name == e.name }?.data, e.data, e.name)
        }
    }

    func testLegacyXLSIsRejectedClearly() {
        XCTAssertThrowsError(try XLSX.read(Data([0xD0, 0xCF, 0x11, 0xE0, 0, 0]))) { XCTAssertEqual($0 as? XLSXError, .legacyXLS) }
    }

    private func column(_ t: Table, _ name: String) -> Int { t.column(name)! }
}
