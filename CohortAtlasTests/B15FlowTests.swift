// b15 hosted tests: the app model's one 待处理 number, saving from the 修正卡 with 撤销, and the patient deep link
// (focus + 回到队列). Synthetic demo data in an in-memory database.

import XCTest
@testable import CohortAtlas
import CohortCore

final class B15FlowTests: XCTestCase {
    @MainActor func testOneNumberSaveUndoAndDeepLink() throws {
        let m = AppModel(preview: true)
        let q = m.workQueue
        XCTAssertGreaterThan(q.total, 0)
        XCTAssertEqual(q.total, q.count(.review) + q.count(.missing) + q.count(.conflict))
        XCTAssertFalse(q.items(nil).contains { $0.findings.contains { $0.kind == .unreviewedLowConfidence } },
                       "QC's low-confidence finding is the review item itself")

        // Fill a gap from the card, then 撤销.
        let gap = try XCTUnwrap(q.missing.first)
        let pid = try XCTUnwrap(gap.patientId), key = try XCTUnwrap(gap.fieldKey)
        let f = try XCTUnwrap(m.field(key))
        XCTAssertNil(m.currentValue(patientId: pid, fieldKey: key)?.value)
        XCTAssertTrue(m.saveFix(patientId: pid, field: f, value: nil, missing: .notDone))
        XCTAssertEqual(m.currentValue(patientId: pid, fieldKey: key)?.missing, .notDone)
        XCTAssertEqual(m.workQueue.total, q.total - 1, "a coded gap is answered: one less, everywhere")
        XCTAssertNil(m.workQueue.item(id: gap.id))
        XCTAssertNotNil(m.undoOffer, "已保存 · 撤销 bar")
        XCTAssertEqual(m.undoOffer?.message, L("fix.saved"))
        XCTAssertEqual(m.lastWork?.patientId, pid, "继续上次 remembers it")
        m.performUndo()
        XCTAssertNil(m.undoOffer)
        let after = m.currentValue(patientId: pid, fieldKey: key)
        XCTAssertNil(after?.missing, "the gap is open again")
        XCTAssertTrue((after?.value ?? "").isEmpty)
        XCTAssertEqual(m.workQueue.total, q.total)
        XCTAssertNotNil(m.workQueue.item(id: gap.id))

        // Deep link: patient page focused on the variable, 回到队列 reopens the card at the item.
        let focus = try XCTUnwrap(PatientFocus.from(m.workQueue, itemId: gap.id, bucket: .missing))
        m.openPatient(focus)
        XCTAssertEqual(m.section, .patients)
        XCTAssertEqual(m.patientFocus?.anchor, PatientFocus.anchor(fieldKey: key))
        XCTAssertEqual(m.patientFocus?.n, 1)
        m.returnToQueue(from: focus)
        XCTAssertEqual(m.section, .inbox)
        XCTAssertEqual(m.inboxOpenItem, gap.id)
        XCTAssertNil(m.patientFocus)
    }

    @MainActor func testMissingCodeReadsUnchecked() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(bundle.localizedString(forKey: "missing.ND", value: nil, table: "Localizable"), "未查",
                       "ND is 未查 everywhere (user, 2026-12-15)")
        XCTAssertEqual(MissingCode.notDone.labelZh, "未查")
    }
}
