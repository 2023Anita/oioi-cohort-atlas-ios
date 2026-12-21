// b26: 待处理 at the size the user saw on build 21 (全部 565 · 待核对 108 · 缺失 441 · 冲突-free core part) — what one
// render of the page asked of the core, timed (printed as "B26CORE …"), and the indexed lookups checked against the
// plain ones. Same synthetic shape as the app's b26 UI-test fixture: 60 patients × 12 required variables, 108 values
// waiting for review (each from a pending lab row, half rule-read at 0.95), 171 entered values, 441 gaps, and 50
// accepted lab rows per patient no variable uses (3000 rows). Synthetic data only.

import XCTest
@testable import CohortCore

final class B26InboxPerfTests: XCTestCase {
    struct Data565 {
        var fields: [FieldDefinition] = []
        var patients: [Patient] = []
        var values: [FieldValue] = []
        var labs: [LabResult] = []
    }

    static func make() -> Data565 {
        var d = Data565()
        let pid = "b26"
        let items = [900001, 900002, 900042, 900013, 900017, 900044, 900003, 900004, 900005, 900006, 900007, 900008]
        d.fields = items.enumerated().map { i, item in
            FieldDefinition(projectId: pid, key: "f\(i)", fieldNumber: 2601 + i, label: "变量\(i)", type: .number, unit: "U/L",
                            requirement: .required, collection: .extracted, labItemId: item)
        }
        let at = Date(timeIntervalSince1970: 1_796_000_000)
        for pi in 0..<60 {
            let p = Patient(projectId: pid, studyCode: String(format: "S-%03d", pi + 1))
            d.patients.append(p)
            let doc = "doc\(pi)"
            for j in 0..<50 {
                d.labs.append(LabResult(patientId: p.id, specimen: .serum, itemId: 901000 + j, rawName: "合成项目\(j + 1)", value: Double(j % 9 + 1),
                                        unit: "U/L", sampledAt: at, sourceDocumentId: doc, sourcePage: 1, method: .rule, confidence: 0.95,
                                        reviewStatus: .accepted, valueRaw: "\(j % 9 + 1)"))
            }
            for fi in 0..<12 {
                let k = pi * 12 + fi
                let r = (k * 37) % 720
                let v = 10 + Double((k * 7) % 50) / 10
                if r < 108 {
                    let rule = k % 2 == 0
                    let lab = LabResult(patientId: p.id, specimen: .serum, itemId: items[fi], rawName: "变量\(fi)", value: v, unit: "U/L",
                                        sampledAt: at, sourceDocumentId: doc, sourcePage: 1,
                                        sourceBox: SourceBox(x: 0.5, y: 0.1 + Double(fi) * 0.04, width: 0.1, height: 0.03),
                                        method: rule ? .rule : .model, confidence: rule ? 0.95 : 0.72, valueRaw: Num.text(v))
                    d.labs.append(lab)
                    d.values.append(FieldValue(projectId: pid, patientId: p.id, fieldKey: "f\(fi)", value: Num.text(v), origin: .extracted,
                                               sourceFactId: lab.id, sourceDocumentId: doc, confidence: rule ? 0.95 : 0.72, reviewStatus: .pending))
                } else if r < 279 {
                    d.values.append(FieldValue(projectId: pid, patientId: p.id, fieldKey: "f\(fi)", value: Num.text(v)))
                }
            }
        }
        return d
    }

    static func ms(_ body: () -> Void) -> Double {
        let t0 = Date()
        body()
        return Date().timeIntervalSince(t0) * 1000
    }

    func testInboxRenderCostAt565() {
        let d = Self.make()
        let missing = MissingAnalysis.analyze(fields: d.fields, patients: d.patients, values: d.values)
        let q = WorkQueue.build(fields: d.fields, patients: d.patients, values: d.values, labs: d.labs, events: [], observations: [],
                                qc: [], missing: missing)
        XCTAssertEqual(q.review.count, 108)
        XCTAssertEqual(q.missing.count, 441)
        XCTAssertEqual(q.total, 549)   // + 16 conflicts in the app fixture (QC duplicates) = 565

        // The page before b26: every review row asked for its evidence with a context built for that call, and the
        // batch row checked every review item again — on each render (each segment switch).
        var perRowContext = 0.0
        for _ in 0..<3 {
            perRowContext += Self.ms {
                for item in q.review {
                    let c = ReviewContext(fields: d.fields, values: d.values, labs: d.labs, observations: [], events: [])
                    _ = ReviewEvidence.of(item, in: c)
                }
                let c = ReviewContext(fields: d.fields, values: d.values, labs: d.labs, observations: [], events: [])
                _ = ReviewBatch.eligible(q.review, in: c, threshold: 0.8)
            }
        }
        // One context for the whole render (b26 keeps it until the data changes).
        let shared = ReviewContext(fields: d.fields, values: d.values, labs: d.labs, observations: [], events: [])
        var sharedContext = 0.0
        for _ in 0..<3 {
            sharedContext += Self.ms {
                for item in q.review { _ = ReviewEvidence.of(item, in: shared) }
                _ = ReviewBatch.eligible(q.review, in: shared, threshold: 0.8)
            }
        }
        let build = Self.ms { _ = ReviewContext(fields: d.fields, values: d.values, labs: d.labs, observations: [], events: []) }
        print(String(format: "B26CORE review=%d labs=%d values=%d perRowContext=%.1fms sharedContext=%.1fms contextBuild=%.2fms (avg of 3)",
                     q.review.count, d.labs.count, d.values.count, perRowContext / 3, sharedContext / 3, build))
        let eligible = ReviewBatch.eligible(q.review, in: shared, threshold: 0.8)
        XCTAssertEqual(eligible.count, 54, "rule-read, located, agreeing, 0.95 ≥ 0.8")
    }

    /// The indexed context answers exactly as a plain scan of its arrays.
    func testContextLookupsMatchPlainScan() {
        let d = Self.make()
        let c = ReviewContext(fields: d.fields, values: d.values, labs: d.labs, observations: [], events: [])
        for v in d.values.prefix(50) { XCTAssertEqual(c.value(v.id)?.id, v.id) }
        for l in d.labs.suffix(50) { XCTAssertEqual(c.lab(l.id)?.id, l.id) }
        for f in d.fields { XCTAssertEqual(c.field(f.key)?.id, f.id) }
        XCTAssertNil(c.value("nope")); XCTAssertNil(c.lab("nope")); XCTAssertNil(c.field("nope"))
        // Duplicate keys: the first one wins, as with first(where:).
        let dup = FieldDefinition(projectId: "b26", key: "f0", fieldNumber: 9999, label: "dup")
        let c2 = ReviewContext(fields: d.fields + [dup], values: [], labs: [], observations: [], events: [])
        XCTAssertEqual(c2.field("f0")?.fieldNumber, 2601)
    }

    /// Two values of the same item on the same page are still candidates (never batch-confirmed).
    func testCandidatesSamePageStillFound() {
        let p = Patient(projectId: "b26", studyCode: "S-900")
        let a = LabResult(patientId: p.id, itemId: 900017, rawName: "葡萄糖", value: 5.6, unit: "mmol/L", sourceDocumentId: "d", sourcePage: 1, method: .rule)
        let b = LabResult(patientId: p.id, itemId: 900017, rawName: "葡萄糖(复测)", value: 7.8, unit: "mmol/L", sourceDocumentId: "d", sourcePage: 1, method: .rule)
        let other = LabResult(patientId: p.id, itemId: 900017, rawName: "葡萄糖", value: 9.1, unit: "mmol/L", sourceDocumentId: "d", sourcePage: 2, method: .rule)
        let c = ReviewContext(fields: [], values: [], labs: [a, b, other], observations: [], events: [])
        let item = WorkItem(id: "lab:" + a.id, bucket: .review, subject: .lab(a.id), patientId: p.id)
        let cands = ReviewBatch.candidates(item, in: c)
        XCTAssertEqual(cands.count, 2)
        XCTAssertEqual(cands.filter(\.isOwn).count, 1)
    }
}

final class B26ReviewCountTests: XCTestCase {
    /// The record / patient banner count is review + conflicts of the narrowed queue, as before.
    func testReviewCountMatchesFilteredQueue() {
        let d = B26InboxPerfTests.make()
        let missing = MissingAnalysis.analyze(fields: d.fields, patients: d.patients, values: d.values)
        let q = WorkQueue.build(fields: d.fields, patients: d.patients, values: d.values, labs: d.labs, events: [], observations: [],
                                qc: [], missing: missing)
        for p in d.patients.prefix(12) {
            let f = WorkFilter.patient(p.id)
            XCTAssertEqual(q.reviewCount(f), q.filtered(f).review.count + q.filtered(f).conflicts.count)
            let doc = WorkFilter.document("doc\(d.patients.firstIndex { $0.id == p.id }!)")
            XCTAssertEqual(q.reviewCount(doc), q.filtered(doc).review.count + q.filtered(doc).conflicts.count)
        }
    }
}
