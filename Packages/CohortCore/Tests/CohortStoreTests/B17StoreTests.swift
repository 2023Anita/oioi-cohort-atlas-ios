// b17 store test (synthetic): per-stage timings are stored with the extraction run (migration v11_b17) and read back;
// older runs without them read as nil. Quick result first (no run record), full result second (run record): the
// pending rule rows are replaced, not duplicated.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B17StoreTests: XCTestCase {
    func testStagesRoundTripAndQuickThenFullDoesNotDuplicate() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue)
        XCTAssertTrue(try queue.read { try $0.columns(in: "extractionRun").map(\.name) }.contains("stages"))
        let repo = CohortRepository(try AppDatabase(queue))
        let project = try repo.createProject(Project(name: "b17"), actor: "t")
        let patient = Patient(projectId: project.id, studyCode: "B17-0001", dateShiftDays: 0)
        try repo.addPatient(patient, actor: "t")
        let doc = Document(projectId: project.id, patientId: patient.id, fileName: "seg1.pdf", storedPath: "", kind: .labReport, pageCount: 1,
                           sha256: "b17", ocrText: "", textSource: .pdfText)
        try repo.addDocument(doc, actor: "t")
        let page = PageText.plain("检验报告单\n癌胚抗原 CEA   26.4   ng/mL   0-5\n肌酐 Cr   77   μmol/L   57-111", page: 1)
        let input = ExtractionInput(documentId: doc.id, patientId: patient.id, kind: .labReport, pages: [page], fields: [])
        let quick = RuleEngine().extractSync(input, projectId: project.id)
        XCTAssertFalse(quick.labs.isEmpty)
        try repo.saveExtraction(quick, document: doc, actor: "t", run: nil)
        let afterQuick = try repo.snapshot(projectId: project.id).labs.filter { $0.sourceDocumentId == doc.id }.count
        var full = quick
        full.engine = "rule-1.1+sim"
        var stages = ExtractionStages()
        stages.readSeconds = 0.4; stages.ruleSeconds = 0.02; stages.quickReadySeconds = 0.5; stages.modelCallSeconds = [11.2, 9.8]
        stages.modelSeconds = 21; stages.pages = 1; stages.pagesToModel = 1; stages.modelCalls = 2; stages.prefixReuse = "clone"
        let run = ExtractionRun(projectId: project.id, documentId: doc.id, engine: full.engine, pageCount: 1, textSource: "pdfText",
                                characterCount: page.text.count, readSeconds: 0.4, ruleSeconds: 0.02, modelSeconds: 21, totalSeconds: 21.5,
                                modelStatus: "ok", stages: stages)
        try repo.saveExtraction(full, document: doc, actor: "t", run: run)
        XCTAssertEqual(try repo.snapshot(projectId: project.id).labs.filter { $0.sourceDocumentId == doc.id }.count, afterQuick)
        let plain = ExtractionRun(projectId: project.id, documentId: doc.id, engine: "rule-1.1", pageCount: 1, textSource: "pdfText",
                                  characterCount: 1, readSeconds: 0.1, ruleSeconds: 0.01, totalSeconds: 0.2)
        try repo.saveExtractionRun(plain)
        let runs = try repo.extractionRuns(projectId: project.id)
        XCTAssertEqual(runs.count, 2, "the quick result stores no run record")
        XCTAssertEqual(runs.first { $0.id == run.id }?.stages, stages)
        XCTAssertNil(runs.first { $0.id == plain.id }?.stages)
    }
}
