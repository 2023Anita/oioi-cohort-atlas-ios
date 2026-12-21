// b27 一键抽取 / 全部重新抽取 / 模板删除 — the pure parts. Synthetic data only.
import XCTest
@testable import CohortCore

final class B27Tests: XCTestCase {
    private func doc(_ id: String, patient: String?, extracted: Bool) -> Document {
        var d = Document(id: id, projectId: "p", patientId: patient, fileName: "\(id).pdf", storedPath: "Files/\(id).pdf", kind: .inpatientRecord,
                         pageCount: 2, sha256: id)
        if extracted { d.extractedAt = Date(timeIntervalSince1970: 1_800_000_000) }
        return d
    }

    func testPlanCountsWhatOneTapReads() {
        let docs = [doc("a", patient: "P1", extracted: false), doc("b", patient: "P1", extracted: true),
                    doc("c", patient: nil, extracted: false), doc("d", patient: "P2", extracted: false), doc("e", patient: "P2", extracted: false)]
        let p = OneTapExtractPlan(documents: docs, hidden: ["e"])
        XCTAssertEqual(p.toExtract, ["a", "d"], "patient + not read, a record being deleted is left out")
        XCTAssertEqual(p.waitingForPatient, 1, "待归档 cannot be read yet")
        XCTAssertEqual(p.all, ["a", "b", "d"], "全部重新抽取: every record with a patient")
        XCTAssertEqual(p.extracted, 1)
        XCTAssertFalse(p.allExtracted)
        let done = OneTapExtractPlan(documents: [doc("b", patient: "P1", extracted: true)])
        XCTAssertTrue(done.allExtracted, "全部已抽取")
        XCTAssertFalse(done.isEmpty)
        XCTAssertTrue(OneTapExtractPlan(documents: []).isEmpty)
    }

    func testProgressPosition() {
        XCTAssertEqual(OneTapProgress.position(finished: 0, total: 5).n, 1)
        XCTAssertEqual(OneTapProgress.position(finished: 2, total: 5).n, 3)
        XCTAssertEqual(OneTapProgress.position(finished: 5, total: 5).n, 5, "never past N")
        XCTAssertEqual(OneTapProgress.position(finished: 0, total: 0).n, 0)
    }

    func testReextractLeavesDecidedValuesAlone() {
        func v(_ key: String, _ status: ReviewStatus, origin: CollectionMethod = .extracted, doc: String? = "d1", value: String? = "1", missing: MissingCode? = nil) -> FieldValue {
            FieldValue(projectId: "p", patientId: "P1", fieldKey: key, value: value, missing: missing, origin: origin, sourceDocumentId: doc, reviewStatus: status)
        }
        let values = [v("accepted", .accepted), v("edited", .edited), v("rejected", .rejected), v("manual", .accepted, origin: .manual, doc: nil),
                      v("pendingSame", .pending), v("pendingOther", .pending, doc: "d2"), v("coded", .pending, value: nil, missing: .notDone),
                      FieldValue(projectId: "p", patientId: "P2", fieldKey: "otherPatient", value: "9", origin: .extracted, reviewStatus: .accepted)]
        let first = ReextractTargets.settled(values: values, patientId: "P1", documentId: "d1", reextract: false)
        XCTAssertEqual(first, ["accepted", "edited", "rejected", "manual", "pendingSame", "pendingOther", "coded"], "first extraction: as before b27")
        let again = ReextractTargets.settled(values: values, patientId: "P1", documentId: "d1", reextract: true)
        XCTAssertEqual(again, ["accepted", "edited", "rejected", "manual", "pendingOther"],
                       "re-extraction re-reads only this record's own pending values (and gaps)")
        XCTAssertTrue(ReextractTargets.isDecided(v("x", .accepted)))
        XCTAssertFalse(ReextractTargets.isDecided(v("x", .pending)))
    }

    func testSchedulerCancelDropsWaitingRecords() {
        var s = ExtractionScheduler()
        for id in ["a", "b", "c", "d"] { s.enqueue(id, wantsModel: true) }
        XCTAssertEqual(s.nextQuick(), "a")
        s.quickFinished("a", ok: true, needsModel: true)
        XCTAssertEqual(s.nextQuick(), "b")                       // b's rules are running
        let dropped = s.cancelWaiting()
        XCTAssertEqual(dropped, ["c", "d"])
        XCTAssertNil(s.nextQuick(), "nothing new starts")
        XCTAssertEqual(s.nextModel(), .skip("a"), "a keeps its quick result, its model step is skipped")
        s.quickFinished("b", ok: true, needsModel: true)
        XCTAssertEqual(s.nextModel(), .skip("b"))
        XCTAssertTrue(s.isIdle)
        // A new 一键抽取 afterwards starts clean, and a cancelled record can be queued again.
        s.startOverIfIdle()
        XCTAssertTrue(s.enqueue("c", wantsModel: false))
        XCTAssertEqual(s.nextQuick(), "c")
    }

    func testTemplateDeletionRules() {
        let builtIn = TemplateLibrary.builtIn.first!
        XCTAssertFalse(TemplateDeletion.canDelete(builtIn), "内置示例模板不能删")
        var mine = builtIn
        mine.id = NewID.make(); mine.source = .user
        XCTAssertTrue(TemplateDeletion.canDelete(mine))
        mine.source = .imported
        XCTAssertTrue(TemplateDeletion.canDelete(mine))
        XCTAssertNil(TemplateDeletion.selectionAfterDelete(selected: mine.id, deleted: mine.id), "chosen one deleted → default")
        XCTAssertEqual(TemplateDeletion.selectionAfterDelete(selected: "other", deleted: mine.id), "other")
        XCTAssertNil(TemplateDeletion.selectionAfterDelete(selected: nil, deleted: mine.id))
    }
}
