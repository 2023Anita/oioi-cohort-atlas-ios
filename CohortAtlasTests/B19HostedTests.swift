// b19 hosted tests on the b19 fixture (one synthetic patient on an identity-admin device, one lab report page):
//  • the queue: 一键确认 takes only the rule-read, located, agreeing values (CEA, ALT); 肌酐 (printed 77, model 7.7)
//    differs; 钾 (no variable) is in 其他化验, 脉搏 in 未用的观察记录; confirming the batch confirms the lab rows folded
//    into the values and leaves a review trace (with the original shown) for the export README;
//  • the read-only pages: pendingCount per patient / record, the card item for a value on the patient page;
//  • identity: full name + 住院号 by default on the admin device, masked in privacy mode.
// Synthetic data only; in-memory database.

import XCTest
@testable import CohortAtlas
import CohortCore

@MainActor
final class B19HostedTests: XCTestCase {
    private func fixture() throws -> AppModel {
        let m = AppModel(preview: false)
        m.installB19Fixture()
        XCTAssertNil(m.errorMessage, m.errorMessage ?? "")
        _ = try XCTUnwrap(m.snapshot)
        return m
    }

    private func item(_ m: AppModel, field key: String) throws -> WorkItem {
        try XCTUnwrap(m.workQueue.review.first { $0.fieldKey == key }, "queue item for \(key)")
    }

    func testBatchMismatchAndAuditLists() throws {
        let m = try fixture()
        let batch = Set(m.batchItems.compactMap(\.fieldKey))
        // b20 (A8): 入院体温 has a second reading on its page (体温（复测）38.2) → checked one by one, not in the batch.
        XCTAssertEqual(batch, ["serum_cea", "serum_alt"], "only rule-read, located, agreeing values without a competing reading")
        let cr = try item(m, field: "serum_cr")
        XCTAssertEqual(m.reviewEvidence(cr)?.consistency.state, .differs, "printed 77 vs extracted 7.7")
        XCTAssertEqual(m.reviewEvidence(cr)?.tag, .model)
        let cea = try item(m, field: "serum_cea")
        let e = try XCTUnwrap(m.reviewEvidence(cea))
        XCTAssertNotNil(e.box, "located")
        XCTAssertEqual(e.fromFact?.value, "1.04")
        XCTAssertNotNil(cea.linked, "the CEA lab row is folded into the value (one card)")
        XCTAssertEqual(m.workQueue.otherLabs.count, 1, "钾 has no variable")
        XCTAssertEqual(m.workQueue.unusedObservations.count, 1, "脉搏 is used by no variable")
        let folded = try XCTUnwrap(cea.linked)
        XCTAssertFalse(m.workQueue.review.contains { $0.subject == folded }, "no second card for the CEA lab row")

        let before = m.workQueue.review.count
        XCTAssertTrue(m.confirmBatch(m.batchItems))
        XCTAssertEqual(m.workQueue.review.count, before - 2)
        let s = try XCTUnwrap(m.snapshot)
        XCTAssertTrue(s.values.filter { ["serum_cea", "serum_alt"].contains($0.fieldKey) }.allSatisfy { $0.reviewStatus != .pending })
        XCTAssertTrue(s.labs.filter { $0.itemId == 900001 || $0.itemId == 900060 }.allSatisfy { $0.reviewStatus != .pending }, "folded labs confirmed too")
        let trace = try XCTUnwrap(try m.repository?.reviewTrace(projectId: s.project.id))
        XCTAssertGreaterThanOrEqual(trace.confirmed, 2)
        XCTAssertEqual(trace.withOriginal, trace.confirmed, "batch confirmed with the highlights shown")
    }

    func testReadOnlyPagesAndCardItem() throws {
        let m = try fixture()
        let s = try XCTUnwrap(m.snapshot)
        let pid = try XCTUnwrap(s.patients.first?.id)
        let docId = try XCTUnwrap(s.documents.first?.id)
        XCTAssertEqual(m.pendingCount(.patient(pid)), m.workQueue.review.count + m.workQueue.conflicts.count)
        XCTAssertGreaterThan(m.pendingCount(.document(docId)), 0)
        m.inboxFilter = .patient("nobody")
        XCTAssertEqual(m.shownQueue.review.count, 0)
        m.inboxFilter = nil
        // 修改 on the patient page: the queue's own item while it waits.
        let it = m.cardItem(patientId: pid, fieldKey: "serum_cr")
        XCTAssertEqual(it.id, try item(m, field: "serum_cr").id)
        // A variable with no value: the empty slot.
        let gap = m.cardItem(patientId: pid, fieldKey: "nope")
        XCTAssertEqual(gap.bucket, .missing)
    }

    func testIdentityFullByDefaultMaskedInPrivacyMode() throws {
        let m = try fixture()
        let pid = try XCTUnwrap(m.snapshot?.patients.first?.id)
        let old = m.privacyMode
        defer { m.privacyMode = old }
        m.privacyMode = false
        guard m.isIdentityAdmin else { throw XCTSkip("no keychain on this host: identity table not created") }
        let full = try XCTUnwrap(m.identityLine(pid))
        XCTAssertTrue(full.contains("周沐阳"), full)
        XCTAssertTrue(full.contains("ZY202611023"), full)
        m.privacyMode = true
        let masked = try XCTUnwrap(m.identityLine(pid))
        XCTAssertFalse(masked.contains("周沐阳"), masked)
        XCTAssertTrue(masked.contains("周*"), masked)
        XCTAssertFalse(masked.contains("ZY202611023"), masked)
        XCTAssertTrue(m.identitySearch("ZY2026110").contains(pid), "search by 住院号")
    }

    /// 抽检: the batch of 2 (b20 A8) is checked whole (3–5 cards, 10 %, never more than the batch); all taken → the batch
    /// is confirmed, the trace says 批量+抽检.
    func testSpotCheckThenBatch() throws {
        let m = try fixture()
        let r = try XCTUnwrap(m.batchAuditRequest())
        let a = try XCTUnwrap(r.audit)
        XCTAssertEqual(a.all.count, 2)
        XCTAssertEqual(a.sample.count, 2, "every card of a batch smaller than 3")
        XCTAssertEqual(r.items.map(\.id), a.sample.map(\.id))
        for it in a.sample { XCTAssertTrue(m.confirm(it, sawOriginal: true, batch: true)) }
        m.logBatchAudit(samples: a.sample.count, errors: 0, batch: a.all.count)
        XCTAssertTrue(m.confirmBatch([]))
        XCTAssertTrue(m.batchItems.isEmpty)
        let pid = try XCTUnwrap(m.project?.id)
        let t = try XCTUnwrap(try m.repository?.reviewTrace(projectId: pid))
        XCTAssertEqual(t.auditSessions, 1)
        XCTAssertEqual(t.auditSamples, 2)
        XCTAssertEqual(t.auditErrors, 0)
        XCTAssertGreaterThanOrEqual(t.batchConfirmed, 2)
        XCTAssertEqual(t.oneByOne, 0)
    }
}
