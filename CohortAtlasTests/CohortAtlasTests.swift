// Hosted tests (simulator): things that need Apple frameworks — compiled string catalogs, PDFKit text layer
// on the demo reports, storage hardening. Pure logic is tested in Packages/CohortCore (also on Linux).

import XCTest
import PDFKit
@testable import CohortAtlas
import CohortCore
import CohortStore

final class CohortAtlasTests: XCTestCase {
    @MainActor func testEveryLanguageBundleHasTheKeys() throws {
        for code in AppLanguages.all {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"), "missing \(code).lproj")
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in ["app.name", "notice.research", "notice.ethics", "section.review", "export.run"] {
                let s = bundle.localizedString(forKey: key, value: "\u{1}", table: "Localizable")
                XCTAssertNotEqual(s, "\u{1}", "\(code): \(key)")
            }
        }
    }

    @MainActor func testDemoPDFTextLayerFeedsTheRuleEngine() throws {
        let report = DemoData.reports()[0]
        let data = DemoPDF.render(report)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-test.pdf")
        try data.write(to: url)
        let (pages, _) = try DocumentPipeline.readPages(pdfURL: url)
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].source, .pdfText)
        let out = RuleEngine().extractSync(ExtractionInput(documentId: "d", patientId: "p", kind: .other, pages: pages, fields: []), projectId: "x")
        let cea = try XCTUnwrap(out.labs.first { $0.itemId == 900001 })
        XCTAssertEqual(cea.value, 12.35)
        XCTAssertNotNil(cea.sourceBox, "text-layer lines carry their position for the review highlight")
    }

    @MainActor func testStorageIsExcludedFromBackup() throws {
        let root = try StorageLocation.root()
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    /// Every readable QC sentence formats in every language with its arguments filled in (b3).
    @MainActor func testQCMessagesFormatInEveryLanguage() throws {
        let before = AppLanguage.shared.selection
        defer { AppLanguage.shared.select(before) }
        for code in AppLanguages.all {
            AppLanguage.shared.select(code)
            for key in QCExplain.keys {
                let raw = L(key)
                XCTAssertNotEqual(raw, key, "\(code): \(key) missing")
                let text = LFA(key, ["A1", "B2", "C3", "D4"])
                XCTAssertFalse(text.contains("%@") || text.contains("$@"), "\(code): \(key) → \(text)")
            }
            let m = QCExplain.message(QCIssue(kind: .logic, severity: .error, patientId: "p", fieldKey: "b",
                                              detail: "if=final_label;equals=malignant;expect=present"))
            XCTAssertTrue(LFA(m.key, m.args).contains("malignant"))
            XCTAssertNotEqual(L("section.evaluation"), "section.evaluation")
            XCTAssertNotEqual(L("event.allergy"), "event.allergy")
        }
    }

    /// The original-PDF view zooms narrow highlights more than full-width lines (b3).
    @MainActor func testHighlightZoom() {
        XCTAssertEqual(FittingPDFView.zoom(for: nil), 1)
        XCTAssertGreaterThan(FittingPDFView.zoom(for: SourceBox(x: 0.5, y: 0.5, width: 0.1, height: 0.02)),
                             FittingPDFView.zoom(for: SourceBox(x: 0.1, y: 0.5, width: 0.8, height: 0.02)))
        XCTAssertLessThanOrEqual(FittingPDFView.zoom(for: SourceBox(x: 0.5, y: 0.5, width: 0.01, height: 0.02)), 2.2)
    }

    /// The bundled synthetic evaluation sample: 18 PDFs and a gold standard that names each of them (b3).
    func testSyntheticEvalSampleIsBundled() throws {
        let pdfs = (Bundle.main.urls(forResourcesWithExtension: "pdf", subdirectory: nil) ?? []).filter { $0.lastPathComponent.hasPrefix("SYN-") }
        XCTAssertEqual(pdfs.count, 18)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "synthetic_eval_gold", withExtension: "json"))
        let gold = try GoldStandard.parse(Data(contentsOf: url))
        XCTAssertEqual(gold.documents.count, 18)
        XCTAssertEqual(Set(gold.documents.map(\.file)), Set(pdfs.map(\.lastPathComponent)))
        XCTAssertGreaterThan(gold.documents.reduce(0) { $0 + $1.labs.count }, 50)
    }
}
