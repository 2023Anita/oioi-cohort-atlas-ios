// b11: sidebar work-order groups, the 下一步 board, review auto-advance, the 10-second undo window and global
// search. Synthetic data only.

import XCTest
@testable import CohortCore

final class B11WorkflowTests: XCTestCase {
    /// Every app section exactly once (none removed), in work order 收集 → 整理 → 分析 → 发布.
    func testGroupsCoverEverySectionOnce() {
        let app = ["today", "inbox", "overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort", "versions", "export", "evaluation", "sharing"]
        let all = WorkflowLayout.allSections
        XCTAssertEqual(all.count, Set(all).count, "no section twice")
        XCTAssertEqual(Set(all + WorkflowLayout.folded), Set(app), "no section missing or invented")
        XCTAssertTrue(Set(all).isDisjoint(with: WorkflowLayout.folded), "b20: 核对 / 缺失 are in 待处理, not the sidebar")
        XCTAssertEqual(WorkflowGroup.allCases, [.collect, .organize, .analyze, .publish])
        XCTAssertEqual(WorkflowGroup.collect.sections, ["patients", "documents"])
        XCTAssertEqual(WorkflowGroup.organize.sections, ["qc", "evaluation"])
        XCTAssertEqual(WorkflowGroup.analyze.sections, ["cohort", "fields"])
        XCTAssertEqual(WorkflowGroup.publish.sections, ["versions", "export", "sharing"])
        XCTAssertNil(WorkflowLayout.group(of: "overview"))
        XCTAssertEqual(WorkflowLayout.top, ["today", "inbox", "overview"], "b15: 今天 + 待处理 above the groups")
        XCTAssertEqual(WorkflowLayout.group(of: "qc"), .organize)
    }

    func testNextStepBoard() {
        let pid = "p"
        let fields = [FieldDefinition(projectId: pid, key: "age", fieldNumber: 1001, label: "年龄", requirement: .required),
                      FieldDefinition(projectId: pid, key: "bmi", fieldNumber: 1002, label: "BMI", requirement: .required)]
        let pts = (1...3).map { Patient(projectId: pid, studyCode: "S01-000\($0)", dateShiftDays: 0) }
        let vals = [FieldValue(projectId: pid, patientId: pts[0].id, fieldKey: "age", value: "60", origin: .manual)]
        let stats = MissingAnalysis.analyze(fields: fields, patients: pts, values: vals)
        var b = NextStepBoard(pendingReview: 4, missing: stats, lastExportAt: nil, changedSinceExport: false)
        XCTAssertEqual(b.topMissingKey, "bmi", "most unexplained gaps")
        XCTAssertEqual(b.topMissingCount, 3)
        XCTAssertTrue(b.needsAttention(.review))
        XCTAssertFalse(b.needsAttention(.export), "nothing to export while values wait for review")
        XCTAssertEqual(b.ordered, [.review, .missing, .export])
        b = NextStepBoard(pendingReview: 0, missing: [], lastExportAt: Date(), changedSinceExport: false)
        XCTAssertNil(b.topMissingKey)
        XCTAssertEqual(b.ordered, [.review, .missing, .export], "all calm: work order")
        XCTAssertFalse(b.needsAttention(.export))
        b = NextStepBoard(pendingReview: 0, missing: [], lastExportAt: Date(), changedSinceExport: true)
        XCTAssertEqual(b.ordered.first, .export, "changed since the last export")
        XCTAssertEqual(NextStepBoard(pendingReview: -2, missing: [], lastExportAt: nil, changedSinceExport: false).pendingReview, 0)
    }

    func testReviewAutoAdvance() {
        let order = ["a", "b", "c", "d"]
        XCTAssertEqual(ReviewNavigator.next(after: "b", order: order, pending: ["a", "c", "d"]), "c")
        XCTAssertEqual(ReviewNavigator.next(after: "d", order: order, pending: ["a"]), "a", "wraps to an earlier pending item")
        XCTAssertNil(ReviewNavigator.next(after: "c", order: order, pending: []), "document done")
        XCTAssertEqual(ReviewNavigator.next(after: nil, order: order, pending: ["c"]), "c")
        XCTAssertEqual(ReviewNavigator.next(after: "zz", order: order, pending: ["b", "c"]), "b")
        XCTAssertEqual(ReviewNavigator.step(from: "d", order: order), "a")
        XCTAssertEqual(ReviewNavigator.step(from: nil, order: order), "a")
        XCTAssertNil(ReviewNavigator.step(from: "a", order: []))
    }

    func testUndoWindow() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let w = UndoWindow(startedAt: t0)
        XCTAssertEqual(UndoWindow.seconds, 10)
        XCTAssertTrue(w.isOpen(at: t0))
        XCTAssertTrue(w.isOpen(at: t0.addingTimeInterval(9.9)))
        XCTAssertFalse(w.isOpen(at: t0.addingTimeInterval(10)))
        XCTAssertFalse(w.isOpen(at: t0.addingTimeInterval(-1)))
        XCTAssertEqual(w.secondsLeft(at: t0.addingTimeInterval(0.2)), 10)
        XCTAssertEqual(w.secondsLeft(at: t0.addingTimeInterval(9.5)), 1)
        XCTAssertEqual(w.secondsLeft(at: t0.addingTimeInterval(11)), 0)
    }

    func testGlobalSearch() {
        let pid = "p"
        let pts = [Patient(projectId: pid, studyCode: "S01-0002", dateShiftDays: 0), Patient(projectId: pid, studyCode: "S01-0010", dateShiftDays: 0),
                   Patient(projectId: pid, studyCode: "C02-0001", dateShiftDays: 0)]
        let fields = [FieldDefinition(projectId: pid, key: "serum_cea", fieldNumber: 1007, label: "血清 CEA", labelEn: "Serum CEA",
                                      labels: ["ja": "血清 CEA", "de": "Serum-CEA"]),
                      FieldDefinition(projectId: pid, key: "age_years", fieldNumber: 1001, label: "年龄", labelEn: "Age")]
        let docs = [Document(projectId: pid, fileName: "S01-0002_血常规.pdf", storedPath: "x", kind: .labReport, pageCount: 1, sha256: "1"),
                    Document(projectId: pid, fileName: "IMG_0001.HEIC", storedPath: "y", kind: .labReport, pageCount: 1, sha256: "2")]
        let s = GlobalSearch.search("s01 0002", patients: pts, fields: fields, documents: docs)
        XCTAssertEqual(s.first?.kind, .patient)
        XCTAssertEqual(s.first?.title, "S01-0002")
        XCTAssertEqual(s.first?.rank, 0)
        XCTAssertTrue(s.contains { $0.kind == .document && $0.title.hasPrefix("S01-0002") }, "document name found too")
        XCTAssertFalse(s.contains { $0.title == "S01-0010" })
        XCTAssertEqual(GlobalSearch.search("ＣＥＡ", patients: pts, fields: fields, documents: docs).map(\.targetId), ["serum_cea"], "full-width")
        XCTAssertEqual(GlobalSearch.search("1007", patients: pts, fields: fields, documents: docs).map(\.targetId), ["serum_cea"], "Field ID")
        XCTAssertEqual(GlobalSearch.search("age", patients: pts, fields: fields, documents: docs, language: "en").first?.title, "Age")
        XCTAssertEqual(GlobalSearch.search("Serum-CEA", patients: pts, fields: fields, documents: docs).count, 1, "other-language label")
        XCTAssertEqual(GlobalSearch.search("img", patients: pts, fields: fields, documents: docs).map(\.kind), [.document])
        XCTAssertTrue(GlobalSearch.search("   ", patients: pts, fields: fields, documents: docs).isEmpty)
        XCTAssertEqual(GlobalSearch.search("s01", patients: pts, fields: fields, documents: docs, limit: 1).filter { $0.kind == .patient }.count, 1)
    }
}
