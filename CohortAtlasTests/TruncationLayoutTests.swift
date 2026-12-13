// b7: a device screenshot (b6, iPhone, zh-Hans) showed the lab review row cut to "未匹…" and "不…". This checks, in
// every app language and up to the largest accessibility text size, at the narrowest iPhone row width, that
//  (1) each chip / button label fits on one line at its natural width (so the stacked fallback never truncates), and
//  (2) the whole LabReviewActions row (the view the review page uses) fits the row width.
// Rendered rows at accessibility-5 are attached to the test result as screenshots. Synthetic values only.

import XCTest
import SwiftUI
@testable import CohortAtlas
import CohortCore

@MainActor
final class TruncationLayoutTests: XCTestCase {
    /// Content width of a list row on a 375-pt iPhone (SE 2/3, 13 mini): 375 − 2 × 16 inset − 2 × 20 row padding.
    let narrow: CGFloat = 303
    /// iPhone 17 Pro row.
    let regular: CGFloat = 342
    let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5]

    func idealWidth<V: View>(_ v: V, _ size: DynamicTypeSize) -> CGFloat {
        let host = UIHostingController(rootView: v.fixedSize().environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width
    }

    func fitted<V: View>(_ v: V, width: CGFloat, _ size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: v.environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    func testLabReviewRowNeverTruncates() throws {
        let model = AppModel(preview: false)
        let before = AppLanguage.shared.selection
        defer { AppLanguage.shared.select(before) }
        var report: [String] = []
        for code in AppLanguages.all {
            AppLanguage.shared.select(code)
            let labels: [(String, Font, CGFloat)] = [
                (L("review.accept"), .system(.subheadline, weight: .semibold), 32),
                (L("review.edit"), .system(.subheadline, weight: .medium), 28),
                (L("review.reject"), .system(.subheadline, weight: .medium), 28),
                (L("review.unmapped"), .system(.caption2, weight: .semibold), 14),
            ]
            for size in sizes {
                for (text, font, padding) in labels {
                    let w = idealWidth(Text(text).font(font), size) + padding
                    report.append("\(code) \(size) \(text) \(Int(w.rounded()))")
                    // One line at full size, or at the 0.85 scale-down the button style allows.
                    XCTAssertLessThanOrEqual(w * 0.85, narrow, "\(code) \(size): \"\(text)\" cannot fit one line in a \(Int(narrow))-pt row")
                }
                for width in [narrow, regular] {
                    let row = LabReviewActions(confidence: 0.29, unmapped: true).environment(model)
                    let s = fitted(row, width: width, size)
                    XCTAssertLessThanOrEqual(s.width, width + 0.5, "\(code) \(size): lab review row \(s.width) wider than \(width)")
                    XCTAssertGreaterThan(s.height, 0)
                }
            }
            // Snapshot-style evidence at the largest size.
            let view = LabReviewActions(confidence: 0.29, unmapped: true).environment(model)
                .environment(\.dynamicTypeSize, .accessibility5)
                .frame(width: narrow).padding(8).background(Color.black)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.uiImage {
                let a = XCTAttachment(image: img)
                a.name = "lab-review-row-\(code)-ax5"; a.lifetime = .keepAlways
                add(a)
            }
        }
        print("TRUNCATION-REPORT\n" + report.joined(separator: "\n"))
    }

    func testDateShiftNoteIsItsOwnLine() {
        let before = AppLanguage.shared.selection
        defer { AppLanguage.shared.select(before) }
        AppLanguage.shared.select("zh-Hans")
        let days = LF("review.dateShift.days", -126)
        XCTAssertTrue(days.contains("126") && days.hasSuffix("天") && !days.contains("（"), days)
        XCTAssertFalse(L("review.dateShift.note").contains("（"), "the note is a caption line, not a parenthesis")
        XCTAssertEqual(L("review.reject"), "不采用")
        XCTAssertEqual(L("review.unmapped"), "未匹配")
        let row = KeyValueRow(key: L("review.dateShift"), value: LF("review.dateShift.days", -126), mono: true, note: L("review.dateShift.note"))
        for size in sizes {
            XCTAssertLessThanOrEqual(fitted(row, width: narrow, size).width, narrow + 0.5, "\(size)")
        }
    }
}
