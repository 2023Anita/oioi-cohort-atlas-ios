// b13 (P0-4): de-identification gaps — spaced labels, table layout without a colon, spaces inside names — and the
// stored file name (文档类型_日期_序号). Synthetic names and numbers only.

import XCTest
@testable import CohortCore

final class B13DeidTests: XCTestCase {
    private func scrubbed(_ s: String) -> String { Deidentifier.scrub(s).text }

    func testSpacedLabel() {
        let s = scrubbed("姓 名：张三  性别：男")
        XCTAssertFalse(s.contains("张三"), s)
        XCTAssertTrue(s.contains("性别：男"), s)
        let t = scrubbed("姓　名：李四")              // ideographic space
        XCTAssertFalse(t.contains("李四"), t)
        let u = scrubbed("住 院 号：ZY2024000123  科室：呼吸科")
        XCTAssertFalse(u.contains("ZY2024000123"), u)
        XCTAssertTrue(u.contains("科室：呼吸科"), u)
    }

    func testTableLayoutWithoutColon() {
        let s = scrubbed("姓名 张三 性别 男 年龄 45岁")
        XCTAssertFalse(s.contains("张三"), s)
        XCTAssertTrue(s.contains("性别 男"), s)
        let t = scrubbed("姓名\t王五")
        XCTAssertFalse(t.contains("王五"), t)
        let u = scrubbed("住院号 | 2024000123")
        XCTAssertFalse(u.contains("2024000123"), u)
        let v = scrubbed("出生日期 1958-03-12  门诊号 MZ88812")
        XCTAssertFalse(v.contains("1958-03-12"), v)
        XCTAssertFalse(v.contains("MZ88812"), v)
        let w = scrubbed("床号 12")
        XCTAssertFalse(w.contains("12"), w)
    }

    func testTableHeaderRowIsNotAValue() {
        // A header row: every label is followed by another label — nothing is removed.
        let header = "姓名 性别 年龄 科室 住院号"
        let (s, n) = Deidentifier.scrub(header)
        XCTAssertEqual(s, header)
        XCTAssertEqual(n, 0)
        // Clinical words stay.
        let lab = "白细胞计数 6.5 10^9/L 参考范围 3.5-9.5"
        XCTAssertEqual(scrubbed(lab), lab)
    }

    func testSpacesInsideNames() {
        let a = scrubbed("姓名：张 三")
        XCTAssertFalse(a.contains("三"), a)
        XCTAssertFalse(a.contains("张"), a)
        let b = scrubbed("姓名：欧阳 明 远  性别：女")
        XCTAssertFalse(b.contains("欧阳"), b); XCTAssertFalse(b.contains("明"), b); XCTAssertFalse(b.contains("远"), b)
        XCTAssertTrue(b.contains("性别：女"), b)
        let c = scrubbed("患者姓名：阿卜杜·热合曼 年龄：60岁")
        XCTAssertFalse(c.contains("阿卜杜"), c); XCTAssertFalse(c.contains("热合曼"), c)
        XCTAssertTrue(c.contains("年龄：60岁"), c)
        let d = scrubbed("姓名 张 三 性别 男")
        XCTAssertFalse(d.contains("张"), d); XCTAssertFalse(d.contains("三"), d)
        XCTAssertTrue(d.contains("性别 男"), d)
        // A name never swallows the next label written right after it.
        let e = scrubbed("姓名：周沐辰 性别：男")
        XCTAssertTrue(e.contains("性别：男"), e)
        XCTAssertFalse(e.contains("沐辰"), e)
    }

    func testOldCasesStillCovered() {
        let (s, n) = Deidentifier.scrub("姓名：张三  住院号: 123456 身份证 999999194912310025 电话13800000001 CEA 3.2")
        XCTAssertFalse(s.contains("张三")); XCTAssertFalse(s.contains("123456")); XCTAssertFalse(s.contains("1949"))
        XCTAssertFalse(s.contains("13800000001")); XCTAssertTrue(s.contains("CEA 3.2"))
        XCTAssertGreaterThanOrEqual(n, 4)
        XCTAssertFalse(scrubbed("Name: Zhang San").contains("Zhang"))
    }

    func testStoredFileName() {
        let d = DayMath.parse("2026-12-14 09:30")!
        XCTAssertEqual(DocumentNaming.storedName(kind: .labReport, date: d, sequence: 3, language: "zh-Hans"), "化验单_2026-12-14_003.pdf")
        XCTAssertEqual(DocumentNaming.storedName(kind: .admissionNote, date: d, sequence: 12, language: "en"), "AdmissionNote_2026-12-14_012.pdf")
        XCTAssertTrue(DocumentNaming.isStoredName("化验单_2026-12-14_003.pdf"))
        XCTAssertTrue(DocumentNaming.isStoredName("Document_2026-12-14_1000.pdf"))
        XCTAssertFalse(DocumentNaming.isStoredName("张三_入院记录.pdf"))
        XCTAssertFalse(DocumentNaming.isStoredName("IMG_2031.HEIC"))
        // Every language has a label for every kind, and none of them carries a path separator.
        for lang in ["zh-Hans", "zh-Hant", "en", "ja", "de"] {
            for k in DocumentKind.allCases {
                let n = DocumentNaming.storedName(kind: k, date: d, sequence: 1, language: lang)
                XCTAssertTrue(DocumentNaming.isStoredName(n), n)
                XCTAssertFalse(n.contains("/"))
            }
        }
    }
}
