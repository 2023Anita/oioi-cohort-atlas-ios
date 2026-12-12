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
}
