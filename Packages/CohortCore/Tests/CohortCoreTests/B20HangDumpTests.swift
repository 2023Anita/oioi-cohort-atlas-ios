// b20 hang diagnosis: dump the real model calls (system / user / schema / budget) the app plans for the synthetic
// complex60 chart, so the LiteRT-LM Python runtime can replay them on Linux. Synthetic data only.
import XCTest
import Foundation
@testable import CohortCore

final class B20HangDumpTests: XCTestCase {
    func testDumpPlannedCalls() throws {
        guard let out = ProcessInfo.processInfo.environment["B20_DUMP"] else { throw XCTSkip("B20_DUMP not set") }
        let pages = try B17SpeedTests.complex60Pages()
        var rows: [[String: Any]] = []
        for seg in B17SpeedTests.segments(pages) {
            let p = B17SpeedTests.pipeline(seg)
            for (k, c) in p.plan.calls.enumerated() {
                rows.append(["segment": seg.index, "call": k, "kind": c.kind.rawValue, "pages": c.pages, "system": c.system,
                             "user": c.user, "schema": c.schemaJSON ?? NSNull(), "maxTokens": c.maxTokens, "workUnits": c.workUnits])
            }
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted])
        try data.write(to: URL(fileURLWithPath: out))
        print("B20DUMP calls=\(rows.count)")
    }
}
