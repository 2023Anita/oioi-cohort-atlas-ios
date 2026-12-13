// b4 store: v5 migration (model metrics on extraction runs) and their round trip.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B4StoreTests: XCTestCase {
    func testModelMetricsRoundTripAndUpgradeFromV4() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v4_evaluation")
        let repo = CohortRepository(try AppDatabase(queue))
        XCTAssertTrue(try queue.read { try $0.columns(in: "extractionRun").map(\.name) }.contains("modelMetrics"))
        let project = try repo.createProject(Project(name: "m"), actor: "t")
        let doc = Document(projectId: project.id, patientId: nil, fileName: "a.pdf", storedPath: "", kind: .labReport, pageCount: 1,
                           sha256: "h", ocrText: "", textSource: .pdfText)
        try repo.addDocument(doc, actor: "t")
        var m = ModelRunMetrics()
        m.loadSeconds = 9.5
        m.addCall(prefillTokens: 1200, prefillTokensPerSecond: 300, decodeTokens: 200, decodeTokensPerSecond: 20, timeToFirstToken: 4.1)
        m.noteMemory(footprint: 4_000_000_000, peak: 4_600_000_000)
        let run = ExtractionRun(projectId: project.id, documentId: doc.id, engine: "rule-1.1+medgemma", pageCount: 1, textSource: "pdfText",
                                characterCount: 10, readSeconds: 0.1, ruleSeconds: 0.01, modelSeconds: 24, totalSeconds: 24.2,
                                modelStatus: "ok", modelMetrics: m)
        try repo.saveExtractionRun(run)
        let plain = ExtractionRun(projectId: project.id, documentId: doc.id, engine: "rule-1.1", pageCount: 1, textSource: "pdfText",
                                  characterCount: 10, readSeconds: 0.1, ruleSeconds: 0.01, totalSeconds: 0.2)
        try repo.saveExtractionRun(plain)
        let runs = try repo.extractionRuns(projectId: project.id)
        XCTAssertEqual(runs.first { $0.id == run.id }?.modelMetrics, m)
        XCTAssertNil(runs.first { $0.id == plain.id }?.modelMetrics)
        let csv = ExtractionEvaluator.latencyCSV(runs)
        XCTAssertTrue(csv.contains("model_load_s"))
        XCTAssertTrue(csv.contains("9.500"))
        XCTAssertTrue(csv.contains("300.0"))      // prefill tokens / s
        XCTAssertTrue(csv.contains("20.0"))       // decode tokens / s
    }
}
