// b15 (v5 step 1): one 待处理 queue — review + gaps + conflicts counted once (QC's unreviewed-low-confidence is the
// review item itself, a QC finding about a waiting item is folded into it), the deep-link focus for the patient
// page, the evidence snippet of the 修正卡 and its session stepping. Synthetic data only.

import XCTest
@testable import CohortCore

final class B15WorkQueueTests: XCTestCase {
    let pid = "proj"

    private func fixture() -> (fields: [FieldDefinition], patients: [Patient], values: [FieldValue], labs: [LabResult]) {
        let fields = [
            FieldDefinition(projectId: pid, key: "age", fieldNumber: 1001, label: "年龄", type: .integer, requirement: .required, minValue: 0, maxValue: 120),
            FieldDefinition(projectId: pid, key: "pf_ldh", fieldNumber: 1009, label: "胸水 LDH", type: .number, unit: "U/L", requirement: .required),
            FieldDefinition(projectId: pid, key: "note", fieldNumber: 1020, label: "备注", type: .text, requirement: .optional),
        ]
        let pts = (1...4).map { Patient(projectId: pid, studyCode: "DEMO-00\($0)", dateShiftDays: 0) }
        let values = [
            // Pending extracted value with low confidence and out of range → one review item (not three).
            FieldValue(projectId: pid, patientId: pts[0].id, fieldKey: "age", value: "160", origin: .extracted, confidence: 0.5, reviewStatus: .pending),
            FieldValue(projectId: pid, patientId: pts[1].id, fieldKey: "age", value: "64", origin: .manual),
            FieldValue(projectId: pid, patientId: pts[2].id, fieldKey: "age", value: nil, missing: .notDone, origin: .manual),
            // Accepted but out of range → a QC review item of its own.
            FieldValue(projectId: pid, patientId: pts[3].id, fieldKey: "age", value: "130", origin: .manual),
            FieldValue(projectId: pid, patientId: pts[1].id, fieldKey: "pf_ldh", value: "486", origin: .manual),
        ]
        let labs = [LabResult(patientId: pts[1].id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L",
                              method: .rule, confidence: 0.6)]
        return (fields, pts, values, labs)
    }

    private func queue(conflicts: [WorkConflict] = [], extraQC: [QCIssue] = []) -> (WorkQueue, [Patient], [QCIssue]) {
        let f = fixture()
        let stats = MissingAnalysis.analyze(fields: f.fields, patients: f.patients, values: f.values)
        let qc = QCEngine.run(fields: f.fields, values: f.values, labs: f.labs, config: QCConfig(), patients: f.patients) + extraQC
        // b19: the ALT row's item is used by no variable, so the b19 queue keeps it under 其他化验; these b15 checks run on
        // the b15 queue (`legacy`), B19Tests cover the b19 folding.
        let q = WorkQueue.build(fields: f.fields, patients: f.patients, values: f.values, labs: f.labs, events: [], observations: [],
                                qc: qc, missing: stats, conflicts: conflicts, legacy: true)
        return (q, f.patients, qc)
    }

    func testMergedCountsCountEachThingOnce() {
        let (q, pts, qc) = queue()
        // QC itself reports the low-confidence value AND the low-confidence lab — the queue must not count them again.
        XCTAssertTrue(qc.contains { $0.kind == .unreviewedLowConfidence && $0.patientId == pts[0].id })
        XCTAssertTrue(qc.contains { $0.kind == .unreviewedLowConfidence && $0.factId != nil })
        // Review: pending value (age 160, with its range finding folded in), pending ALT lab, accepted 130 out of range.
        XCTAssertEqual(q.review.count, 3)
        let pending = q.review.first { $0.subject == .value(fixtureValueId(q, pts[0].id)) }
        XCTAssertNotNil(pending)
        XCTAssertEqual(pending?.findings.map(\.kind), [.outOfRange], "range finding folded into the waiting value")
        XCTAssertEqual(pending?.severity, .error)
        XCTAssertFalse(q.items(nil).contains { item in item.findings.contains { $0.kind == .unreviewedLowConfidence } })
        XCTAssertTrue(q.review.contains { if case .qc = $0.subject { return $0.patientId == pts[3].id }; return false })
        // Missing: pf_ldh required, 3 of 4 lack it (one has 486); age: patient 3 has ND (an answer, not a gap);
        // the optional note is not work.
        XCTAssertEqual(q.missing.count, 3)
        XCTAssertEqual(q.missingGroups.map(\.fieldKey), ["pf_ldh"])
        XCTAssertEqual(q.missingGroups.first?.patientIds.count, 3)
        XCTAssertEqual(q.conflicts.count, 0)
        XCTAssertEqual(q.total, 6, "one number = review + missing + conflicts")
        XCTAssertEqual(q.total, q.count(.review) + q.count(.missing) + q.count(.conflict))
        XCTAssertEqual(q.items(nil).count, q.total)
        XCTAssertEqual(Set(q.items(nil).map(\.id)).count, q.total, "no item twice")
        // Errors first among review items.
        XCTAssertEqual(q.review.first?.severity, .error)
    }

    private func fixtureValueId(_ q: WorkQueue, _ patientId: String) -> String {
        for item in q.review { if case .value(let id) = item.subject, item.patientId == patientId { return id } }
        return ""
    }

    func testConflictsComeFirstAndSyncConflictsShowBothValues() {
        let (base, pts, _) = queue()
        let c = WorkConflict(id: "c1", entity: "fieldValue", patientId: pts[1].id, fieldKey: "pf_ldh", localValue: "32.4", incomingValue: "23.4",
                             localAuthor: "王医生", incomingAuthor: "李医生", localAt: Date(timeIntervalSince1970: 10), incomingAt: Date(timeIntervalSince1970: 5),
                             detectedAt: Date(timeIntervalSince1970: 20))
        let dup = [QCIssue(kind: .duplicateConflict, severity: .error, patientId: pts[2].id, factId: "l1", detail: "values=1/2"),
                   QCIssue(kind: .duplicateConflict, severity: .error, patientId: pts[2].id, factId: "l2", detail: "values=1/2")]
        let (q, _, _) = queue(conflicts: [c], extraQC: dup)
        XCTAssertEqual(q.conflicts.count, 2, "sync conflict + one item for the duplicated lab (two findings)")
        XCTAssertEqual(q.conflicts.first?.subject, .syncConflict("c1"))
        XCTAssertEqual(q.conflictDetails["c1"]?.incomingAuthor, "李医生")
        if case .qcGroup(let ids) = q.conflicts[1].subject { XCTAssertEqual(ids.count, 2) } else { XCTFail("grouped duplicate") }
        XCTAssertEqual(q.total, base.total + 2)
        XCTAssertEqual(q.first?.subject, .syncConflict("c1"), "先处理 = a conflict")
        XCTAssertEqual(q.items(nil).first?.bucket, .conflict)
        XCTAssertEqual(q.items(nil)[2].bucket, .missing, "then gaps, then review")
        XCTAssertEqual(q.items(nil).last?.bucket, .review)
    }

    /// b15 fix: same severity → study code, variable, id — the order does not depend on the order QC reports in.
    func testOrderIsStableWhateverTheQCOrder() {
        let f = fixture()
        let stats = MissingAnalysis.analyze(fields: f.fields, patients: f.patients, values: f.values)
        let pts = f.patients
        let issues = [
            QCIssue(kind: .duplicateConflict, severity: .error, patientId: pts[3].id, factId: "a1", detail: "x"),
            QCIssue(kind: .duplicateConflict, severity: .error, patientId: pts[3].id, factId: "a2", detail: "x"),
            QCIssue(kind: .duplicateConflict, severity: .error, patientId: pts[0].id, factId: "b1", detail: "y"),
            QCIssue(kind: .duplicateConflict, severity: .error, patientId: pts[0].id, factId: "b2", detail: "y"),
            QCIssue(kind: .temporal, severity: .warning, patientId: pts[2].id, detail: "t"),
            QCIssue(kind: .temporal, severity: .warning, patientId: pts[1].id, detail: "t"),
        ]
        func build(_ qc: [QCIssue]) -> [String] {
            WorkQueue.build(fields: f.fields, patients: pts, values: [], labs: [], events: [], observations: [], qc: qc,
                            missing: stats).conflicts.map { $0.patientId ?? "" }
        }
        let a = build(issues), b = build(issues.reversed())
        XCTAssertEqual(a, b, "same list whatever the QC order")
        XCTAssertEqual(a, [pts[0].id, pts[3].id, pts[1].id, pts[2].id], "errors first, then by study code")
    }

    func testHiddenItemsLeaveTheCount() {
        let f = fixture()
        let stats = MissingAnalysis.analyze(fields: f.fields, patients: f.patients, values: f.values)
        let q = WorkQueue.build(fields: f.fields, patients: f.patients, values: f.values, labs: f.labs, events: [], observations: [],
                                qc: [], missing: stats, hidden: [f.labs[0].id])
        XCTAssertFalse(q.review.contains { $0.subject == .lab(f.labs[0].id) })
    }

    func testDeepLinkFocusPositionAndAnchor() throws {
        let (q, pts, _) = queue()
        let gaps = q.items(.missing)
        let second = gaps[1]
        let focus = try XCTUnwrap(PatientFocus.from(q, itemId: second.id, bucket: .missing))
        XCTAssertEqual(focus.patientId, second.patientId)
        XCTAssertEqual(focus.fieldKey, "pf_ldh")
        XCTAssertEqual(focus.n, 2)
        XCTAssertEqual(focus.total, 3)
        XCTAssertEqual(focus.anchor, "pv.pf_ldh")
        XCTAssertEqual(focus.origin, .inbox)
        // In 全部 the same item sits after the conflicts (none here), so it is 2 / 6.
        let all = try XCTUnwrap(PatientFocus.from(q, itemId: second.id, bucket: nil))
        XCTAssertEqual(all.n, 2); XCTAssertEqual(all.total, 6)
        XCTAssertNil(PatientFocus.from(q, itemId: "nope", bucket: nil))
        let qcFocus = PatientFocus.inList(patientId: pts[3].id, fieldKey: "age", origin: .qc, index: 0, count: 4)
        XCTAssertEqual(qcFocus.n, 1); XCTAssertEqual(qcFocus.anchor, "pv.age")
        XCTAssertNil(PatientFocus(patientId: "x", fieldKey: nil, origin: .qc).anchor)
    }

    func testEvidenceSnippetHighlightsTheLine() throws {
        let text = """
        OiOi 演示医院 胸水生化
        标本：胸水   采集：第0天 10:20

        胸水腺苷脱氨酶   9.6   U/L  0-45
        胸水乳酸脱氢酶   486 ↑ U/L  0-245
        胸水总蛋白   41.2  g/L
        """
        let s = try XCTUnwrap(EvidenceSnippet.find(in: text, needles: [["乳酸脱氢酶", "486"]], radius: 2))
        XCTAssertEqual(s.lines[s.highlight], "胸水乳酸脱氢酶   486 ↑ U/L  0-245")
        XCTAssertEqual(s.lines.first, "胸水腺苷脱氨酶   9.6   U/L  0-45", "blank line at the edge skipped")
        XCTAssertEqual(s.lines.last, "胸水总蛋白   41.2  g/L")
        // Falls back to the next needle group; case and spacing do not matter.
        let t = try XCTUnwrap(EvidenceSnippet.find(in: "x\nAlt  35 u/l\ny", needles: [["GGT"], ["alt 35"]], radius: 1))
        XCTAssertEqual(t.highlight, 1)
        XCTAssertNil(EvidenceSnippet.find(in: text, needles: [["CEA"]]))
        XCTAssertNil(EvidenceSnippet.find(in: text, needles: [[]]))
    }

    func testSessionStepsOverItemsThatAreDone() {
        let items = ["a", "b", "c", "d"].map { WorkItem(id: $0, bucket: .missing, subject: .gap(patientId: $0, fieldKey: "f")) }
        var s = WorkSession(items: items, startAt: "b")
        XCTAssertEqual(s.n, 2); XCTAssertEqual(s.total, 4)
        XCTAssertEqual(s.step(1, open: ["a", "d"]), 3, "c was saved meanwhile: skip to d")
        XCTAssertEqual(s.step(-1, open: ["a", "d"]), 0)
        s.index = 3
        XCTAssertNil(s.step(1, open: ["a", "b", "c", "d"]), "last card")
        XCTAssertEqual(WorkSession(items: items, startAt: "zz").index, 0)
        XCTAssertNil(WorkSession(items: [], startAt: nil).current)
    }
}
