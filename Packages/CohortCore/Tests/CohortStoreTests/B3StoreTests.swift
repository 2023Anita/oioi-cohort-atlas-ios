// b3 store: v4 migration, date shift on import, extraction runs, gold standard, evaluation through the repository.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B3StoreTests: XCTestCase {
    func testV4MigrationKeepsOldProjectsUnshifted() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v3_mimic_alignment")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO project (id, name, createdAt, isDemo) VALUES ('p1', 'old', ?, 0)", arguments: [Date()])
        }
        let repo = CohortRepository(try AppDatabase(queue))
        XCTAssertEqual(try repo.projects().first?.dateShiftPolicy, .alreadyShifted)
        let cols = try queue.read { try $0.columns(in: "projectSettings").map(\.name) }
        XCTAssertTrue(cols.contains("goldStandard"))
        XCTAssertTrue(try queue.read { try $0.tableExists("extractionRun") })
    }

    func testSaveExtractionShiftsDatesAndStoresRun() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = try repo.createProject(Project(name: "shift"), actor: "t")
        XCTAssertEqual(project.dateShiftPolicy, .applyOnImport)
        let patient = Patient(projectId: project.id, studyCode: "P1", dateShiftDays: -100)
        try repo.addPatient(patient, actor: "t")
        let doc = Document(projectId: project.id, patientId: patient.id, fileName: "a.pdf", storedPath: "", kind: .labReport, pageCount: 1,
                           sha256: "h", ocrText: "", textSource: .pdfText)
        try repo.addDocument(doc, actor: "t")
        let t = try XCTUnwrap(DayMath.parse("2024-05-10 08:00"))
        let lab = LabResult(patientId: patient.id, itemId: 900001, rawName: "CEA", value: 3, unit: "ng/mL", sampledAt: t,
                            sourceDocumentId: doc.id, method: .rule, reviewStatus: .pending)
        let out = ExtractionOutput(labs: [lab], engine: "rule-1.1")
        let run = ExtractionRun(projectId: project.id, documentId: doc.id, engine: "rule-1.1", pageCount: 1, textSource: "pdfText",
                                characterCount: 10, readSeconds: 0.1, ruleSeconds: 0.01, totalSeconds: 0.12,
                                items: EvalItems.from(out, documentId: doc.id))
        try repo.saveExtraction(out, document: doc, actor: "t", run: run)
        let s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(DayMath.iso(try XCTUnwrap(s.labs.first?.sampledAt)), "2024-01-31 08:00")
        XCTAssertEqual(DayMath.iso(try XCTUnwrap(s.documents.first?.documentDate)), "2024-01-31 08:00")
        XCTAssertEqual(try repo.extractionRuns(projectId: project.id).count, 1)

        // Review: accept → exact in the confirmed evaluation.
        try repo.review(labId: lab.id, decision: .accept, actor: "Dr A", projectId: project.id)
        var missed = LabResult(patientId: patient.id, itemId: 900002, rawName: "ADA", value: 40, unit: "U/L", sourceDocumentId: doc.id)
        missed.sourcePage = 1
        try repo.addMissedLab(missed, projectId: project.id, actor: "Dr A")
        let r = try repo.evaluation(projectId: project.id, useGold: false)
        XCTAssertEqual(r.summary.first.map { [$0.exact, $0.corrected, $0.missed, $0.added] }, [1, 0, 1, 0])

        // Gold standard stored on the project and used instead.
        let gold = #"{"documents":[{"file":"A.pdf","labs":[{"item":"900001","value":"3.0","unit":"ng/mL"}]}]}"#
        try repo.setGoldStandard(projectId: project.id, data: Data(gold.utf8), name: "g.json")
        XCTAssertEqual(try repo.snapshot(projectId: project.id).settings.goldStandardName, "g.json")
        let g = try repo.evaluation(projectId: project.id, useGold: true)
        XCTAssertEqual(g.summary.first.map { [$0.exact, $0.corrected, $0.missed, $0.added] }, [1, 0, 0, 0])
        XCTAssertThrowsError(try repo.setGoldStandard(projectId: project.id, data: Data("x".utf8), name: "bad"))
    }

    func testAlreadyShiftedProjectStoresDatesAsRead() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = try repo.createProject(Project(name: "ext", dateShiftPolicy: .alreadyShifted), actor: "t")
        let patient = Patient(projectId: project.id, studyCode: "P1", dateShiftDays: 50)
        try repo.addPatient(patient, actor: "t")
        let doc = Document(projectId: project.id, patientId: patient.id, fileName: "a.pdf", storedPath: "", kind: .labReport, pageCount: 1,
                           sha256: "h", ocrText: "", textSource: .pdfText)
        try repo.addDocument(doc, actor: "t")
        let t = try XCTUnwrap(DayMath.parse("2024-05-10 08:00"))
        try repo.saveExtraction(ExtractionOutput(labs: [LabResult(patientId: patient.id, rawName: "CEA", value: 3, sampledAt: t, sourceDocumentId: doc.id)],
                                                 engine: "rule"), document: doc, actor: "t")
        XCTAssertEqual(try repo.snapshot(projectId: project.id).labs.first?.sampledAt, t)
    }
}
