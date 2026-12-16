// b16 core tests (synthetic only): 压缩包导入 (GBK names, nested archives, encrypted, zip bomb, path traversal, size
// limits), 长 PDF 按住院切分 on the synthetic 59-page complex60 chart, document type from page titles, and the
// on-device template designer (parse / repair, change lists, versions with undo, impact on stored data).
// Fixtures: Fixtures/b16 (made by tools/gen_b16_fixtures.py).

import XCTest
@testable import CohortCore

final class B16ArchiveTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/b16/" + name, withExtension: nil)
                                ?? Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/b16"))
        return try Data(contentsOf: url)
    }

    func scan(_ name: String, limits: ArchiveLimits = .standard) throws -> (ArchiveScanResult, [String: Data]) {
        let reader = try ZipArchiveReader(data: try fixture(name))
        var delivered: [String: Data] = [:]
        let r = try ArchiveImporter.scan(reader, limits: limits) { f, d in delivered[f.path] = d }
        return (r, delivered)
    }

    func testGBKNamesWithoutTheUTF8FlagAreDecodedAndJunkIsSkipped() throws {
        let (r, delivered) = try scan("gbk_names.zip")
        let paths = Set(r.files.map(\.path))
        XCTAssertTrue(paths.contains("病历/张三/化验单.pdf"), "GBK name (deflate) decoded: \(paths)")
        XCTAssertTrue(paths.contains("病历/张三/出院小结.pdf"), "GBK name (stored) decoded")
        XCTAssertTrue(paths.contains("病历/李四/入院记录.pdf"), "UTF-8 flagged name")
        XCTAssertTrue(paths.contains("病历/扫描.JPG"), "image kept (case-insensitive extension)")
        XCTAssertEqual(r.files.count, 4)
        XCTAssertEqual(delivered.count, 4)
        XCTAssertTrue(String(decoding: delivered["病历/张三/化验单.pdf"]!, as: UTF8.self).contains("zhangsan lab"))
        let reasons = Dictionary(r.skipped.map { ($0.path, $0.reason) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(reasons["__MACOSX/病历/._入院记录.pdf"], .macMetadata)
        XCTAssertEqual(reasons["病历/.DS_Store"], .hidden)
        XCTAssertEqual(reasons["病历/Thumbs.db"], .hidden)
        XCTAssertEqual(reasons["病历/说明.txt"], .unsupportedType)
        XCTAssertEqual(reasons["病历/空.pdf"], .empty)
        XCTAssertEqual(reasons["病历/假的.pdf"], .unreadable, "a .pdf that is not a PDF")
        // Folder = one-patient hint.
        XCTAssertEqual(r.folders["病历/张三"], 2)
        XCTAssertEqual(r.files.first { $0.fileName == "入院记录.pdf" }?.folder, "病历/李四")
    }

    func testGBKDecodingFallbackOrder() {
        XCTAssertEqual(ArchiveNames.decode(Array("张三.pdf".utf8), utf8Flag: false), "张三.pdf")
        XCTAssertEqual(ArchiveNames.decode([0xD5, 0xC5, 0xC8, 0xFD, 0x2E, 0x70, 0x64, 0x66], utf8Flag: false), "张三.pdf")
        XCTAssertEqual(ArchiveNames.decode(Array("a/b.pdf".utf8), utf8Flag: false), "a/b.pdf")
    }

    func testNestedArchiveIsOpenedOneLevelOnly() throws {
        let (r, _) = try scan("nested.zip")
        let paths = Set(r.files.map(\.path))
        XCTAssertTrue(paths.contains("外层.pdf"))
        XCTAssertTrue(paths.contains("inner.zip/患者A/a.pdf"))
        XCTAssertTrue(paths.contains("inner.zip/患者A/a2.png"))
        XCTAssertFalse(paths.contains { $0.contains("deep.zip/") }, "second level not opened")
        let reasons = Dictionary(r.skipped.map { ($0.path, $0.reason) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(reasons["inner.zip/deep.zip"], .nestedTooDeep)
        XCTAssertEqual(reasons["副本.pdf"], .duplicate, "same bytes as 外层.pdf")
        XCTAssertEqual(r.files.first { $0.fileName == "a.pdf" }?.folder, "inner.zip/患者A")
    }

    func testEncryptedArchiveIsRefused() throws {
        XCTAssertThrowsError(try scan("encrypted.zip")) { XCTAssertEqual($0 as? ArchiveError, .encrypted) }
    }

    func testZipBombIsRefusedBeforeUnpacking() throws {
        var delivered = 0
        let reader = try ZipArchiveReader(data: try fixture("bomb.zip"))
        XCTAssertThrowsError(try ArchiveImporter.scan(reader) { _, _ in delivered += 1 }) {
            XCTAssertEqual($0 as? ArchiveError, .compressionBomb)
        }
        XCTAssertEqual(delivered, 0, "nothing handed out")
    }

    func testTotalAndPerFileLimits() throws {
        // Total over the limit → refused as a whole.
        XCTAssertThrowsError(try scan("gbk_names.zip", limits: ArchiveLimits(maxTotalBytes: 100))) {
            guard case .tooLarge = $0 as? ArchiveError else { return XCTFail("\($0)") }
        }
        // A file over the per-file limit → skipped with its reason, the rest kept.
        let (r, _) = try scan("gbk_names.zip", limits: ArchiveLimits(maxEntryBytes: 60))
        XCTAssertTrue(r.skipped.contains { $0.reason == .tooLarge })
        XCTAssertTrue(r.files.contains { $0.fileName == "扫描.JPG" }, "a small file still comes through")
    }

    func testPathTraversalNamesAreNeverTrusted() throws {
        let (r, _) = try scan("traversal.zip")
        XCTAssertEqual(r.files.map(\.path), ["ok/fine.pdf"])
        XCTAssertEqual(Set(r.skipped.filter { $0.reason == .unsafePath }.map(\.path)),
                       ["../evil.pdf", "ok/../../evil2.pdf", "/abs.pdf", "C:/win.pdf"])
        XCTAssertTrue(ArchiveNames.isUnsafe("a\\..\\b.pdf"))
        XCTAssertFalse(ArchiveNames.isUnsafe("a/b..c.pdf"))
    }

    func testNotAZipAndCorruptEntries() throws {
        XCTAssertThrowsError(try ZipArchiveReader(data: Data("hello".utf8))) { XCTAssertEqual($0 as? ArchiveError, .notZip) }
        var bytes = [UInt8](try fixture("traversal.zip"))
        // Flip a byte inside the stored data of ok/fine.pdf → CRC mismatch → skipped as unreadable.
        let name = Array("ok/fine.pdf".utf8)
        var at = -1
        for i in 0..<(bytes.count - name.count) where Array(bytes[i..<(i + name.count)]) == name { at = i; break }
        XCTAssertGreaterThan(at, 0)
        bytes[at + name.count + 12] ^= 0xFF
        let reader = try ZipArchiveReader(data: Data(bytes))
        let r = try ArchiveImporter.scan(reader) { _, _ in }
        XCTAssertTrue(r.files.isEmpty)
        XCTAssertTrue(r.skipped.contains { $0.path == "ok/fine.pdf" && $0.reason == .unreadable })
    }
}

final class B16SplitTests: XCTestCase {
    static func complex60() throws -> [[String]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/b16/complex60_pages", withExtension: "json")
                                ?? Bundle.module.url(forResource: "complex60_pages", withExtension: "json", subdirectory: "Fixtures/b16"))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(obj?["pages"] as? [[String]])
    }

    func testComplex60IsCutIntoFiveAdmissionsWithTheDocumentedPageRanges() throws {
        let pages = try Self.complex60()
        XCTAssertEqual(pages.count, 59)
        let split = AdmissionSplitter.split(pages: pages)
        XCTAssertEqual(split.segments.map { [$0.firstPage, $0.lastPage] }, [[1, 11], [12, 27], [28, 37], [38, 48], [49, 59]])
        XCTAssertEqual(split.segments.map(\.admitDay), ["2025-03-06", "2026-01-12", "2026-05-18", "2026-07-27", "2026-08-31"])
        XCTAssertEqual(split.segments.map(\.admissionOrdinal), [1, 2, 3, 4, 5])
        XCTAssertTrue(split.isCertain, "doubts: \(split.doubts)")
        // Page 24 (gene report, header with 姓名/性别/出生日期 only) stays in admission 2.
        XCTAssertTrue(split.segments[1].inheritedPages.contains(24))
        XCTAssertEqual(split.locate(originalPage: 24)?.segment, 1)
        XCTAssertEqual(split.locate(originalPage: 24)?.page, 13)
        // Each admission is a whole chart.
        XCTAssertEqual(Set(split.segments.map(\.kind)), [.inpatientRecord])
        XCTAssertEqual(split.segments.map(\.dischargeDay), ["2025-03-21", "2026-02-05", "2026-06-02", "2026-08-07", "2026-09-17"])
    }

    func testDoubtfulCutsComeBackAsASuggestion() throws {
        let pages = try Self.complex60()
        // Remove the headers of pages 11 and 12 (the cut between admissions 1 and 2): the day change is still seen
        // on page 13, but a headerless page sits at the cut.
        var p = pages
        p[10] = ["合成演示医院", "出院小结（续）", "出院诊断：…"]
        p[11] = ["合成演示医院", "入院记录（续）", "主诉：…"]
        let s = AdmissionSplitter.split(pages: p)
        XCTAssertEqual(s.segments.count, 5)
        XCTAssertFalse(s.isCertain)
        XCTAssertTrue(s.doubts.contains(.headerlessPageAtCut))
        // A person moves the cut back to page 12: the confirmed segments use the chosen pages.
        let chosen = AdmissionSplitter.segments(pages: p, starts: [12, 28, 38, 49])
        XCTAssertEqual(chosen.map { [$0.firstPage, $0.lastPage] }, [[1, 11], [12, 27], [28, 37], [38, 48], [49, 59]])
    }

    /// b16 fix: pages whose header is missing but whose body opens with "入院日期 …" (出院小结 / 入院记录) — as in the
    /// app's 切分确认 fixture — are not headers: the cut is still asked about, never applied silently.
    func testBodyAdmissionDayIsNotAHeaderSoTheCutStaysDoubtful() throws {
        var p = try Self.complex60()
        p[10] = ["合成数据 SYNTHETIC", "合成演示医院", "出 院 小 结", "入院日期 2025-03-06   出院日期 2025-03-21", "出院诊断：…"]
        p[11] = ["合成数据 SYNTHETIC", "合成演示医院", "入 院 记 录", "入院日期 2026-01-12", "主诉：咳嗽、气促（合成病例）"]
        XCTAssertFalse(AdmissionSplitter.header(page: 11, lines: p[10]).hasHeader)
        XCTAssertFalse(AdmissionSplitter.header(page: 12, lines: p[11]).hasHeader)
        let s = AdmissionSplitter.split(pages: p)
        XCTAssertTrue(s.isSplit)
        XCTAssertFalse(s.isCertain, "a headerless page sits at the cut: \(s.segments.map { [$0.firstPage, $0.lastPage] })")
        XCTAssertTrue(s.doubts.contains(.headerlessPageAtCut))
        XCTAssertEqual(s.segments.count, 5)
        // The headerless 入院记录 (page 12) opens admission 2: the suggested cut is before it.
        XCTAssertEqual(s.segments.map(\.firstPage), [1, 12, 28, 38, 49])
        // The real running header (name + 住院号 + ID + 入院日期) still counts.
        XCTAssertTrue(AdmissionSplitter.header(page: 1, lines: p[0]).hasHeader)
    }

    /// The same shape as the app's 切分确认 fixture: 5 admissions × 4 pages, the discharge summary of admission 1 and
    /// the first page of admission 2 without their header.
    func testAppFixtureShapeAsksBeforeCutting() {
        let admissions = [("2025-03-06", "2025-03-21", "ZY0418726"), ("2026-01-12", "2026-02-05", "ZY0418726"),
                          ("2026-05-18", "2026-06-02", "ZY0533091"), ("2026-07-27", "2026-08-07", "ZY0533091"),
                          ("2026-08-31", "2026-09-17", "ZY0533091")]
        func chart(doubtful: Bool) -> [[String]] {
            var pages: [[String]] = []
            for (k, a) in admissions.enumerated() {
                let head = ["姓名：沈建明 性别：男 年龄：61岁 出生日期：1964-08-17 科室：肿瘤内科 床号：12",
                            "住院号：\(a.2) 身份证号：999999196408170536 入院日期：\(a.0) 第 \(k + 1) 次住院"]
                let body: [(String, [String])] = [
                    (k == 0 || k == 2 ? "住院病案首页" : "入 院 记 录", ["入院日期 \(a.0)", "主诉：咳嗽、气促（合成病例）"]),
                    ("首次病程记录", ["病例特点：合成数据"]),
                    ("检 验 报 告 单", ["癌胚抗原 CEA   26.4   ng/mL   0-5"]),
                    ("出 院 小 结", ["入院日期 \(a.0)   出院日期 \(a.1)", "出院诊断：1. 右肺腺癌 ⅣB期（合成）"]),
                ]
                for (i, b) in body.enumerated() {
                    let headerless = doubtful && ((k == 0 && i == 3) || (k == 1 && i == 0))
                    pages.append(["合成数据 SYNTHETIC", "合成演示医院", b.0] + (headerless ? [] : head) + b.1)
                }
            }
            return pages
        }
        let certain = AdmissionSplitter.split(pages: chart(doubtful: false))
        XCTAssertTrue(certain.isCertain, "doubts: \(certain.doubts)")
        XCTAssertEqual(certain.segments.map(\.firstPage), [1, 5, 9, 13, 17])
        let doubtful = AdmissionSplitter.split(pages: chart(doubtful: true))
        XCTAssertFalse(doubtful.isCertain)
        XCTAssertTrue(doubtful.doubts.contains(.headerlessPageAtCut))
        XCTAssertEqual(doubtful.segments.count, 5)
        // Suggested cut before the headerless 入院记录 of admission 2 (page 5), the 出院小结 (page 4) stays in admission 1.
        XCTAssertEqual(doubtful.segments.map(\.firstPage), [1, 5, 9, 13, 17])
    }

    func testDifferentPeopleInOneFileAreNotCutSilently() throws {
        let a = ["合成演示医院", "入院记录", "姓名：王甲 性别：男 出生日期：1960-01-02", "住院号：ZY1 身份证号：\(SynthID16.make(birth: "19600102", seq: 11, male: true)) 入院日期：2025-01-01"]
        let b = ["合成演示医院", "入院记录", "姓名：李乙 性别：女 出生日期：1970-03-04", "住院号：ZY2 身份证号：\(SynthID16.make(birth: "19700304", seq: 22, male: false)) 入院日期：2025-02-01"]
        let s = AdmissionSplitter.split(pages: [a, a, b, b])
        XCTAssertEqual(s.segments.count, 2)
        XCTAssertTrue(s.doubts.contains(.differentPerson))
        XCTAssertFalse(s.isCertain)
    }

    func testSingleAdmissionIsNotSplit() throws {
        let pages = Array(try Self.complex60()[0..<11])
        let s = AdmissionSplitter.split(pages: pages)
        XCTAssertFalse(s.isSplit)
        XCTAssertEqual(s.segments.first?.kind, .inpatientRecord)
    }

    func testDocumentKindFromPageTitles() throws {
        let pages = try Self.complex60()
        XCTAssertEqual(DocumentKindDetector.kind(pages: pages), .inpatientRecord, "a 59-page chart is not a 化验单")
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[5]]), .labReport)
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[10]]), .dischargeSummary)
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[1], pages[2]]), .admissionNote)
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[3]]), .progressNote)
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[20]]), .operativeNote)
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[8]]), .pathologyReport)
        XCTAssertEqual(DocumentKindDetector.kind(pages: [pages[0]]), .inpatientRecord, "病案首页")
        // Text-only detection: the heading wins over 参考范围 in the body.
        let discharge = (pages[10] + ["白细胞 6.2 ×10^9/L 参考范围 3.5-9.5"]).joined(separator: "\n")
        XCTAssertEqual(RuleEngine.detectKind(discharge), .dischargeSummary)
        // File names per segment.
        XCTAssertEqual(DocumentNaming.storedName(kind: .inpatientRecord, date: Date(timeIntervalSince1970: 1_797_000_000), sequence: 3, language: "zh-Hans").prefix(5), "住院病历_")
        XCTAssertTrue(DocumentNaming.isStoredName("住院病历_2026-12-16_001.pdf"))
    }

    func testUnknownDocumentKindDecodesAsOther() throws {
        let k = try JSONDecoder().decode([DocumentKind].self, from: Data(#"["labReport","somethingNew","inpatientRecord"]"#.utf8))
        XCTAssertEqual(k, [.labReport, .other, .inpatientRecord])
    }
}

/// Synthetic GB 11643 IDs (area 999999 does not exist).
enum SynthID16 {
    static func make(area: String = "999999", birth: String, seq: Int, male: Bool) -> String {
        var s = seq % 1000
        if (s % 2 == 1) != male { s = (s + 1) % 1000 }
        let body = area + birth + String(format: "%03d", s)
        let w = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let sum = zip(body, w).reduce(0) { $0 + Int(String($1.0))! * $1.1 }
        return body + String(Array("10X98765432")[sum % 11])
    }
}

final class B16TemplateDesignerTests: XCTestCase {
    let model = ScriptedTemplateModel()

    func draft() throws -> [FieldDefinition] {
        let p = TemplateDesignPrompt.design(TemplateDesignRequest(description: "肺腺癌 EGFR 靶向耐药队列，看免疫治疗肺炎",
                                                                 studyType: .retrospectiveCohort, outcomes: "免疫相关性肺炎"))
        return try TemplateDraftParser.parseDesign(model.respond(system: p.system, user: p.user)).fields
    }

    func testDesignPromptAndSchemaAskForFieldsOnly() {
        let p = TemplateDesignPrompt.design(TemplateDesignRequest(description: "肺腺癌 EGFR 靶向耐药队列", studyType: .retrospectiveCohort))
        XCTAssertTrue(p.system.contains("never compute statistics"))
        XCTAssertTrue(p.user.contains("retrospective cohort"))
        let schema = TemplateDesignPrompt.json(TemplateDesignPrompt.designSchema)
        XCTAssertTrue(schema.contains("\"fields\""))
        XCTAssertTrue(schema.contains("categorical"))
        XCTAssertTrue(TemplateDesignPrompt.json(TemplateDesignPrompt.revisionSchema).contains("\"op\""))
    }

    func testScriptedDraftIsValidAndGroupedByForm() throws {
        let fields = try draft()
        XCTAssertNoThrow(try ProjectTemplate(name: "草稿", fields: fields).validate())
        XCTAssertEqual(Set(fields.map(\.key)).count, fields.count)
        XCTAssertEqual(fields.map(\.fieldNumber), Array(1001..<(1001 + fields.count)))
        let groups = TemplateWorkspace.grouped(fields).map(\.group)
        XCTAssertEqual(groups, ["基本信息", "病理与分子", "治疗", "结局", "随访"])
        XCTAssertEqual(fields.first { $0.key == "cip_grade" }?.maxValue, 5)
        XCTAssertEqual(fields.first { $0.key == "egfr_mutation" }?.codingTable?.codes.count, 4)
        XCTAssertEqual(fields.first { $0.key == "cip_occurred" }?.type, .boolean)
    }

    func testParserRepairsWhatTheModelGotWrong() throws {
        let answer = """
        Sure! Here is the dictionary:
        ```json
        {"fields": [
          {"key": "Age (years)", "label": "年龄", "group": "", "type": "int", "unit": "岁", "min": 120, "max": 0},
          {"key": "age_years", "label": "年龄2", "group": "基本信息", "type": "integer"},
          {"key": "stage", "label": "分期", "group": "病理", "type": "categorical", "options": []},
          {"key": "dx_date", "label": "诊断日期", "group": "病理", "type": "datetime", "unit": "d", "min": 1},
          {"key": "", "label": "", "group": "x", "type": "text"},
          {"key": "flag", "label": "是否吸烟", "group": "基本信息", "type": "boolean", "options": [{"code": "Y", "label": "是"}]}
        ]}
        ```
        """
        let (fields, repairs) = try TemplateDraftParser.parseDesign(answer)
        XCTAssertEqual(fields.map(\.key), ["age_years", "age_years_2", "stage", "dx_date", "flag"])
        XCTAssertEqual(fields[0].minValue, 0); XCTAssertEqual(fields[0].maxValue, 120)
        XCTAssertEqual(fields[0].group, TemplateDraftParser.defaultGroup)
        XCTAssertEqual(fields[2].type, .text, "categorical without options → text")
        XCTAssertEqual(fields[3].type, .date); XCTAssertEqual(fields[3].unit, ""); XCTAssertNil(fields[3].minValue)
        XCTAssertEqual(fields[4].codingTable?.codes.map(\.code), ["1", "0"])
        let kinds = Set(repairs.map(\.kind))
        for k: TemplateRepair.Kind in [.keyMadeSafe, .keyMadeUnique, .rangeSwapped, .groupFilled, .optionsMissing, .unitDropped,
                                       .rangeDropped, .noLabelDropped, .booleanCodes, .typeMapped] {
            XCTAssertTrue(kinds.contains(k), "repair \(k)")
        }
        XCTAssertThrowsError(try TemplateDraftParser.parseDesign("I cannot help")) { XCTAssertEqual($0 as? TemplateDesignError, .unreadable) }
        XCTAssertThrowsError(try TemplateDraftParser.parseDesign(#"{"fields": []}"#)) { XCTAssertEqual($0 as? TemplateDesignError, .empty) }
    }

    /// b16 fix (UI test: a switched-off removal still took effect): exactly the ticked changes are applied, one by
    /// one and all-but-one; the version caption count follows.
    func testOnlyTheTickedChangesAreApplied() throws {
        let fields = try draft()
        let p = TemplateDesignPrompt.revise(fields: fields, instruction: "加上 ASA 分级和手术时长，把吸烟改成包年，删除 PD-L1")
        let (changes, _) = try TemplateDraftParser.parseRevision(model.respond(system: p.system, user: p.user), current: fields)
        for c in changes {
            var ws = TemplateWorkspace(fields: fields, note: "草稿")
            XCTAssertTrue(ws.apply(changes, accepted: [c.id], note: c.key))
            let keys = Set(ws.current.map(\.key))
            XCTAssertEqual(keys.contains("asa_class"), c.key == "asa_class")
            XCTAssertEqual(keys.contains("surgery_duration_min"), c.key == "surgery_duration_min")
            XCTAssertEqual(keys.contains("pdl1_tps"), c.key != "pdl1_tps")
            XCTAssertEqual(ws.current.first { $0.key == "smoking_status" }?.unit == "包年", c.key == "smoking_status")
        }
        var ws = TemplateWorkspace(fields: fields, note: "草稿")
        let rejected = try XCTUnwrap(changes.first { $0.op == .remove })
        XCTAssertTrue(ws.apply(changes, accepted: Set(changes.map(\.id)).subtracting([rejected.id]), note: "all but the removal"))
        XCTAssertEqual(ws.current.count, fields.count + 2, "2 added, 1 modified, removal rejected")
        XCTAssertNotNil(ws.current.first { $0.key == "pdl1_tps" })
        XCTAssertFalse(ws.apply(changes, accepted: [], note: "nothing ticked"), "nothing ticked → no new version")
        XCTAssertEqual(ws.versions.count, 2)
    }

    /// b16 fix: the history note of applied changes names only the ticked ones (not the request text), so a rejected
    /// removal of PD-L1 does not show up in it.
    func testVersionNoteListsOnlyTheTickedChanges() throws {
        let fields = try draft()
        let request = "加上 ASA 分级和手术时长，把吸烟改成包年，删除 PD-L1"
        let p = TemplateDesignPrompt.revise(fields: fields, instruction: request)
        let (changes, _) = try TemplateDraftParser.parseRevision(model.respond(system: p.system, user: p.user), current: fields)
        let removal = try XCTUnwrap(changes.first { $0.op == .remove && $0.key == "pdl1_tps" })
        let removedLabel = try XCTUnwrap(removal.before?.label)
        var ws = TemplateWorkspace(fields: fields, note: "模型草稿")
        XCTAssertTrue(ws.apply(changes, accepted: Set(changes.map(\.id)).subtracting([removal.id]), words: .zhHans))
        let note = ws.currentVersion.note
        XCTAssertEqual(ws.currentVersion.number, 2)
        XCTAssertFalse(note.contains("PD-L1"), "rejected removal not in the note: \(note)")
        XCTAssertFalse(note.contains(removedLabel), "rejected removal not in the note: \(note)")
        XCTAssertFalse(note.contains("删除"), "no removal applied: \(note)")
        XCTAssertNotEqual(note, request)
        for c in changes where c.id != removal.id {
            XCTAssertTrue(note.contains(try XCTUnwrap(c.after?.label)), "ticked \(c.key) named: \(note)")
        }
        XCTAssertTrue(note.hasPrefix("添加："), note)
        XCTAssertTrue(note.contains("；修改："), note)
        // Removal alone ticked → only the removal; English labels when asked for.
        let en = TemplateChangeNoteWords(added: "Added: %@", modified: "Changed: %@", removed: "Removed: %@", listSeparator: ", ",
                                         groupSeparator: "; ", fallback: "Accepted changes", englishLabels: true)
        let only = TemplateWorkspace.note(for: changes, accepted: [removal.id], words: en)
        XCTAssertTrue(only.hasPrefix("Removed: "), only)
        XCTAssertFalse(only.contains("Added"), only)
        XCTAssertEqual(TemplateWorkspace.note(for: changes, accepted: [], words: en), "Accepted changes")
    }

    func testRevisionDiffAcceptRejectUndoRedoAndHistory() throws {
        var ws = TemplateWorkspace(fields: try draft(), note: "模型草稿")
        let before = ws.current
        let p = TemplateDesignPrompt.revise(fields: ws.current, instruction: "加上 ASA 分级和手术时长，把吸烟改成包年，删除 PD-L1")
        let (changes, _) = try TemplateDraftParser.parseRevision(model.respond(system: p.system, user: p.user), current: ws.current)
        XCTAssertEqual(changes.map(\.op), [.add, .add, .modify, .remove])
        let smoking = try XCTUnwrap(changes.first { $0.key == "smoking_status" })
        XCTAssertEqual(smoking.after?.type, .number)
        XCTAssertEqual(smoking.after?.unit, "包年")
        XCTAssertTrue(smoking.changedProperties.contains("type"))
        XCTAssertEqual(smoking.after?.fieldNumber, smoking.before?.fieldNumber, "Field ID kept")
        // Accept all but the removal.
        let accepted = Set(changes.filter { $0.op != .remove }.map(\.id))
        XCTAssertTrue(ws.apply(changes, accepted: accepted, note: "加 ASA…"))
        XCTAssertEqual(ws.versions.count, 2)
        XCTAssertNotNil(ws.current.first { $0.key == "asa_class" })
        XCTAssertNotNil(ws.current.first { $0.key == "pdl1_tps" }, "rejected removal not applied")
        XCTAssertEqual(ws.current.first { $0.key == "smoking_status" }?.unit, "包年")
        let asa = try XCTUnwrap(ws.current.first { $0.key == "asa_class" })
        XCTAssertFalse(before.map(\.fieldNumber).contains(asa.fieldNumber), "new Field ID")
        XCTAssertNoThrow(try ProjectTemplate(name: "v2", fields: ws.current).validate())
        // Undo → v1, redo → v2.
        ws.undo(); XCTAssertEqual(ws.current, before); XCTAssertTrue(ws.canRedo)
        ws.redo(); XCTAssertNotNil(ws.current.first { $0.key == "asa_class" })
        // Manual edit = new version; restoring v1 = another version (history kept).
        var f = try XCTUnwrap(ws.current.first { $0.key == "ecog_ps" }); f.label = "ECOG PS（手动）"
        ws.save(field: f, note: "手动编辑 F1004")
        XCTAssertEqual(ws.versions.count, 3)
        ws.restore(version: 1, note: "回到版本 1")
        XCTAssertEqual(ws.versions.count, 4); XCTAssertEqual(ws.current, before)
        // Nothing accepted → no version.
        XCTAssertFalse(ws.apply(changes, accepted: [], note: "空"))
        // Undo then a new change drops the redo tail.
        ws.undo(); ws.remove(key: "death", note: "删除死亡")
        XCTAssertFalse(ws.canRedo)
    }

    func testRevisionDropsUnknownKeysAndTurnsAddOfAnExistingKeyIntoModify() throws {
        let current = try draft()
        let answer = #"{"changes": [{"op": "modify", "key": "no_such", "field": {"label": "X", "type": "text", "group": "g"}}, {"op": "remove", "key": "ghost"}, {"op": "add", "key": "ecog_ps", "field": {"key": "ecog_ps", "label": "ECOG 评分", "group": "基本信息", "type": "integer", "min": 0, "max": 4}}]}"#
        let (changes, repairs) = try TemplateDraftParser.parseRevision(answer, current: current)
        XCTAssertEqual(changes.map(\.op), [.modify])
        XCTAssertEqual(changes.first?.after?.maxValue, 4)
        XCTAssertEqual(repairs.filter { $0.kind == .unknownKeyDropped }.count, 2)
        XCTAssertTrue(repairs.contains { $0.kind == .addExistingAsModify })
    }

    func testNetDiffBetweenStoredFieldsAndTheDraft() throws {
        let stored = try draft()
        var ws = TemplateWorkspace(fields: stored, note: "当前模板")
        let p = TemplateDesignPrompt.revise(fields: ws.current, instruction: "加上 ASA 分级，把吸烟改成包年，删除 ECOG")
        let (changes, _) = try TemplateDraftParser.parseRevision(model.respond(system: p.system, user: p.user), current: ws.current)
        ws.apply(changes, accepted: Set(changes.map(\.id)), note: "x")
        let net = TemplateDiff.between(old: stored, new: ws.current)
        XCTAssertEqual(Set(net.map { "\($0.op.rawValue):\($0.key)" }), ["add:asa_class", "modify:smoking_status", "remove:ecog_ps"])
        XCTAssertTrue(TemplateDiff.between(old: stored, new: stored).isEmpty)
    }

    func testFieldsWithDataNeedASecondConfirmationAndAreDeprecatedNotDeleted() throws {
        let current = try draft()
        let p = TemplateDesignPrompt.revise(fields: current, instruction: "把吸烟改成包年，删除 PD-L1 和 ECOG")
        let (changes, _) = try TemplateDraftParser.parseRevision(model.respond(system: p.system, user: p.user), current: current)
        let all = Set(changes.map(\.id))
        let risks = TemplateChangeImpact.risks(changes, accepted: all, valueCounts: ["smoking_status": 12, "pdl1_tps": 3])
        XCTAssertEqual(Set(risks.map(\.kind)), [.typeChangeWithData, .removeWithData])
        XCTAssertEqual(risks.first { $0.key == "pdl1_tps" }?.valueCount, 3)
        XCTAssertNil(risks.first { $0.key == "ecog_ps" }, "no data → no second question")
        let actions = TemplateChangeImpact.actions(changes, accepted: all, inUse: ["pdl1_tps", "smoking_status"])
        XCTAssertTrue(actions.contains(.deprecate(key: "pdl1_tps")))
        XCTAssertTrue(actions.contains(.delete(key: "ecog_ps")))
    }
}

final class B16TallyTests: XCTestCase {
    /// The UI fixture archive: 2 PDFs (one cut into 5 admissions) + __MACOSX, .DS_Store, a .txt, an empty PDF.
    func testResultCountsEveryFileInTheArchiveSkippedIncluded() {
        let t = ImportTally(queued: 2, duplicatesBeforeReading: 0, archiveSkipped: 4, duplicatesWhileReading: 0, unreadable: 0,
                            done: 2, records: 6)
        XCTAssertEqual(t.found, 6)
        XCTAssertEqual(t.read, 2)
        XCTAssertEqual(t.skipped, 4)
        XCTAssertEqual(t.records, 6)
        XCTAssertTrue(t.isConsistent)
    }

    /// The progress fixture: 12 files to read (7 done), 1 duplicate found up front, 2 left out of the archive.
    func testProgressUsesTheSameDefinition() {
        let t = ImportTally(queued: 12, duplicatesBeforeReading: 1, archiveSkipped: 2, duplicatesWhileReading: 0, unreadable: 0,
                            done: 7, records: 6)
        XCTAssertEqual(t.found, 15)
        XCTAssertEqual(t.skipped, 3)
        XCTAssertEqual(t.pending, 5)
        XCTAssertTrue(t.isConsistent)
    }

    /// A duplicate or an unreadable file found while reading is skipped, not counted twice in 共.
    func testSkipsWhileReadingAreNotCountedTwice() {
        let t = ImportTally(queued: 5, duplicatesBeforeReading: 1, archiveSkipped: 1, duplicatesWhileReading: 1, unreadable: 1,
                            done: 5, records: 3)
        XCTAssertEqual(t.found, 7)
        XCTAssertEqual(t.skipped, 4)
        XCTAssertEqual(t.read, 3)
        XCTAssertTrue(t.isConsistent)
    }
}
