// b13 inside the app process (P0-4): the redacted copy a department package carries has no text layer — nothing
// under the black boxes (or anywhere else) can be selected or copied. Synthetic data only.

import XCTest
import PDFKit
import UIKit
@testable import CohortAtlas

final class B13HostedTests: XCTestCase {
    func testRedactedCopyHasNoTextLayer() throws {
        let lines = ["合成人民医院检验报告单（SYNTHETIC）", "姓名：周合成  性别：男  年龄：58岁", "住院号：ZY2024000001",
                     "腺苷脱氨酶(ADA)   36 U/L"]
        let original = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
            for (i, l) in lines.enumerated() {
                (l as NSString).draw(at: CGPoint(x: 48, y: 60 + i * 30), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        XCTAssertTrue((PDFDocument(data: original)?.string ?? "").contains("周合成"), "the synthetic original has a text layer")
        let redacted = try XCTUnwrap(PDFRedactor.redact(original), "redacted copy made")
        let doc = try XCTUnwrap(PDFDocument(data: redacted))
        XCTAssertEqual(doc.pageCount, 1)
        let text = (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(text.isEmpty, "no text layer after redaction, found: \(text.prefix(60))")
        XCTAssertNotEqual(redacted, original)
    }
}
