// b18 model watchdog (device hang on build 13): time limits, phase estimate, suspension rule, run status, and stages
// stored by b17 (without the new keys) still decode.

import XCTest
@testable import CohortCore

final class B18WatchdogTests: XCTestCase {
    func testLimitFromMeasuredSpeedWithinFloorAndCeiling() {
        // Device b13: ≈ 25 s for a call of 8 400 units → 0.003 s / unit; × 4 ≈ 100 s.
        XCTAssertEqual(ModelWatchdog.limit(units: 8_400, secondsPerUnit: 0.003), 100.8, accuracy: 0.01)
        XCTAssertEqual(ModelWatchdog.limit(units: 1_000, secondsPerUnit: 0.003), 90, "never under the 90 s floor")
        XCTAssertEqual(ModelWatchdog.limit(units: 100_000, secondsPerUnit: 0.003), 240, "never over 4 min")
        XCTAssertEqual(ModelWatchdog.limit(units: 8_400, secondsPerUnit: nil), 240, "no measured rate yet → the ceiling")
        XCTAssertEqual(ModelWatchdog.limit(units: 8_400, secondsPerUnit: 0), 240)
        // Configurable (UI tests use a few seconds); swapped bounds are put in order.
        XCTAssertEqual(ModelWatchdog.limit(units: 8_400, secondsPerUnit: 0.003, floor: 5, ceiling: 5), 5)
        XCTAssertEqual(ModelWatchdog.limit(units: 8_400, secondsPerUnit: 0.003, floor: 200, ceiling: 120), 120)
        XCTAssertEqual(ModelWatchdog.limit(units: 10, secondsPerUnit: 0.003, floor: 200, ceiling: 120), 120)
    }

    func testBoundsFromSettings() {
        let d = UserDefaults(suiteName: "b18-\(UUID().uuidString)")!
        XCTAssertEqual(ModelWatchdog.bounds(d).floor, 90)
        XCTAssertEqual(ModelWatchdog.bounds(d).ceiling, 240)
        d.set(4.0, forKey: ModelWatchdog.floorKey)
        d.set(6.0, forKey: ModelWatchdog.ceilingKey)
        XCTAssertEqual(ModelWatchdog.bounds(d).floor, 4)
        XCTAssertEqual(ModelWatchdog.bounds(d).ceiling, 6)
        d.set(-1.0, forKey: ModelWatchdog.ceilingKey)
        XCTAssertEqual(ModelWatchdog.bounds(d).ceiling, 240, "≤ 0 → default")
    }

    func testRunningPhaseEstimate() {
        // 4 000 characters ≈ 3 000 tokens; at 600 tok/s ≈ 5 s of prefill.
        XCTAssertEqual(ModelWatchdog.runningPhase(elapsed: 2, promptCharacters: 4_000, prefillTokensPerSecond: 600), .prefill)
        XCTAssertEqual(ModelWatchdog.runningPhase(elapsed: 6, promptCharacters: 4_000, prefillTokensPerSecond: 600), .generating)
        // Unknown rate → 400 tok/s (7.5 s).
        XCTAssertEqual(ModelWatchdog.runningPhase(elapsed: 7, promptCharacters: 4_000, prefillTokensPerSecond: nil), .prefill)
        XCTAssertEqual(ModelWatchdog.runningPhase(elapsed: 8, promptCharacters: 4_000, prefillTokensPerSecond: nil), .generating)
        // At least one second of reading.
        XCTAssertEqual(ModelWatchdog.runningPhase(elapsed: 0.5, promptCharacters: 10, prefillTokensPerSecond: 600), .prefill)
    }

    func testSuspensionRuleAndStatus() {
        XCTAssertFalse(ModelWatchdog.wasSuspended(backgroundSeconds: 2))
        XCTAssertTrue(ModelWatchdog.wasSuspended(backgroundSeconds: 5))
        XCTAssertTrue(ModelWatchdog.wasSuspended(backgroundSeconds: 0, threshold: 0))
        XCTAssertEqual(ModelWatchdog.status([.ok, .ok], skippedByUser: false), "ok")
        XCTAssertEqual(ModelWatchdog.status([.suspended, .ok], skippedByUser: false), "ok (1 retried after background)")
        XCTAssertEqual(ModelWatchdog.status([.ok, .timeout, .ok], skippedByUser: false), "partial: 1 timeout")
        XCTAssertEqual(ModelWatchdog.status([.timeout, .busy, .busy], skippedByUser: false), "partial: 1 timeout, 2 unresponsive")
        XCTAssertEqual(ModelWatchdog.status([.skipped], skippedByUser: true), "skipped: user")
        XCTAssertEqual(ModelWatchdog.status([.ok, .skipped], skippedByUser: true), "partial: skipped by user")
    }

    func testStagesWithoutB18KeysStillDecodeAndRoundTrip() throws {
        var old = ExtractionStages()
        old.pages = 6; old.modelCalls = 2; old.prefixReuse = "clone"
        // Encode, then strip every b18 key: what a b17 build stored.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        for k in ["modelCallEnds", "modelTimeouts", "modelRetries", "modelSkippedByUser", "modelCallLimits", "modelAttemptSeconds", "modelAttemptParts"] {
            json[k] = nil
        }
        let decoded = try JSONDecoder().decode(ExtractionStages.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.pages, 6)
        XCTAssertNil(decoded.modelCallEnds)
        XCTAssertNil(decoded.modelTimeouts)

        var s = ExtractionStages()
        s.modelCallEnds = [.suspended, .ok, .timeout]
        s.modelAttemptParts = [0, 0, 1]
        s.modelAttemptSeconds = [12, 20, 96]
        s.modelCallLimits = [96, 96]
        s.modelTimeouts = 1; s.modelRetries = 1
        let back = try JSONDecoder().decode(ExtractionStages.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testSkippedRecordLeavesTheEstimate() {
        var a = ExtractionJobProgress(id: "a", title: "a", pageCount: 6, usesModel: true)
        a.pagesRead = 6; a.quickReady = true; a.step = .model; a.unitsTotal = 10_000; a.unitsDone = 0
        var rates = ExtractionRates()
        rates.notePages(6, seconds: 3); rates.noteCall(units: 10_000, seconds: 30)
        XCTAssertEqual(ExtractionETA.remaining([a], rates: rates) ?? -1, 30, accuracy: 0.01)
        a.modelSkippedByUser = true
        XCTAssertEqual(ExtractionETA.remaining([a], rates: rates) ?? -1, 0, accuracy: 0.01, "skipped → no model time left")
    }
}
