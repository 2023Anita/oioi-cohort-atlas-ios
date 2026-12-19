// b18 hosted tests: the model watchdog in the extraction queue, with the stand-in model (SimulatedExtractionModel)
// on the b17 fixture (one synthetic patient, 5 admission segments). Device bug on build 13: one model call never
// returned and the page stayed on "大模型 第 N/M 块" forever.
//  • a part that never answers (and ignores cancellation) is cut at its time limit, skipped, and the other parts and
//    records go on;
//  • 跳过大模型 (all / this record) ends the model step at once and keeps the quick results;
//  • no model call starts while the app is in the background; a call suspended there is retried once when it is back.
// Synthetic data only; in-memory database.

import XCTest
@testable import CohortAtlas
import CohortCore

@MainActor
final class B18HostedTests: XCTestCase {
    private func fixture(_ sim: SimulatedExtractionModel, limit: Double) throws -> (AppModel, [Document]) {
        let m = AppModel(preview: false)
        m.installB17Fixture()
        let docs = try XCTUnwrap(m.snapshot?.documents.sorted { $0.fileName < $1.fileName })
        XCTAssertEqual(docs.count, 5)
        let q = m.extraction
        q.systemBackgroundAllowed = false
        q.tickInterval = .milliseconds(100)
        q.testModel = sim
        q.timeoutBounds = (limit, limit)
        return (m, docs)
    }

    private func wait(_ timeout: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        return condition()
    }

    private func finished(_ q: ExtractionQueue) -> Bool { !q.running && !q.jobs.isEmpty && q.jobs.allSatisfy(\.isFinished) }

    func testHungPartTimesOutAndTheRestGoesOn() async throws {
        let sim = SimulatedExtractionModel(hangCall: 1, answerSeconds: 0.1, hangLimit: 60)
        let (m, docs) = try fixture(sim, limit: 1.5)
        let q = m.extraction
        q.enqueue(docs, model: m)
        let done = await wait(120) { finished(q) }
        XCTAssertTrue(done, "the queue ends although one call never returns: \(q.jobs.map { "\($0.step)" })")
        XCTAssertEqual(q.jobs.count, 5)
        XCTAssertTrue(q.jobs.allSatisfy { $0.step == .done }, "no record failed")
        let first = q.jobs[0]
        XCTAssertEqual(first.timeouts, 1, "the hung part timed out")
        XCTAssertEqual(first.stages.modelCallEnds?.first, .timeout)
        XCTAssertEqual(first.stages.modelTimeouts, 1)
        XCTAssertEqual(first.stages.modelCallLimits?.first ?? 0, 1.5, accuracy: 0.001)
        XCTAssertTrue(first.quickReady, "quick result kept")
        for j in q.jobs.dropFirst() {
            XCTAssertEqual(j.timeouts, 0, j.title)
            XCTAssertEqual(j.stages.modelCallEnds?.allSatisfy { $0 == .ok }, true, "later records answered: \(j.title)")
        }
        let cancels = sim.cancels
        XCTAssertEqual(cancels, 1, "the stuck conversation was cancelled once")
        let calls = await sim.calls
        XCTAssertGreaterThanOrEqual(calls, 5, "every record's model step ran")
        XCTAssertTrue(ExtractionText.step(first).contains("超时") || ExtractionText.step(first).contains("timed out")
                      || ExtractionText.step(first).contains("完成"), ExtractionText.step(first))
    }

    func testSkipAllEndsTheModelStepAndKeepsQuickResults() async throws {
        let sim = SimulatedExtractionModel(hangAll: true, answerSeconds: 0.1, hangLimit: 60)
        let (m, docs) = try fixture(sim, limit: 300)
        let q = m.extraction
        q.enqueue(docs, model: m)
        let running = await wait(60) { q.modelJob?.callPhase == .prefill || q.modelJob?.callPhase == .generating }
        XCTAssertTrue(running, "first model call running")
        // b22: the quick line runs beside the model line — every record's rules finish whatever the model does.
        let quick = await wait(60) { q.jobs.allSatisfy(\.quickReady) }
        XCTAssertTrue(quick, "all quick results out while the first call hangs")
        XCTAssertTrue(q.canSkipModel)
        let t0 = Date()
        q.skipModelForAll()
        let done = await wait(15) { finished(q) }
        XCTAssertTrue(done, "skip ends at once although the call never returns")
        XCTAssertLessThan(Date().timeIntervalSince(t0), 10)
        XCTAssertTrue(q.jobs.allSatisfy { $0.step == .done && $0.modelSkippedByUser && $0.quickReady }, "\(q.jobs.map { ($0.step, $0.modelSkippedByUser) })")
        XCTAssertEqual(q.jobs[0].stages.modelCallEnds, [.skipped])
        let calls = await sim.calls
        XCTAssertEqual(calls, 1, "no further model call after 跳过大模型（全部）")
        XCTAssertFalse(q.canSkipModel)
    }

    func testSkipOnlyTheCurrentRecord() async throws {
        let sim = SimulatedExtractionModel(hangCall: 1, answerSeconds: 0.1, hangLimit: 60)
        let (m, docs) = try fixture(sim, limit: 300)
        let q = m.extraction
        q.enqueue(docs, model: m)
        let running = await wait(60) { q.modelJob?.callPhase == .prefill || q.modelJob?.callPhase == .generating }
        XCTAssertTrue(running)
        let current = try XCTUnwrap(q.modelJob)
        XCTAssertEqual(current.id, q.jobs[0].id)
        q.skipModel(current.id)
        let done = await wait(60) { finished(q) }
        XCTAssertTrue(done)
        XCTAssertTrue(q.jobs[0].modelSkippedByUser)
        for j in q.jobs.dropFirst() {
            XCTAssertFalse(j.modelSkippedByUser, j.title)
            XCTAssertEqual(j.stages.modelCallEnds?.allSatisfy { $0 == .ok }, true, "the other records still get the model: \(j.title)")
        }
    }

    func testSuspendedCallIsRetriedOnceWhenTheAppIsBack() async throws {
        let sim = SimulatedExtractionModel(hangCall: 1, answerSeconds: 0.1, hangLimit: 60)
        let (m, docs) = try fixture(sim, limit: 300)
        let q = m.extraction
        q.suspendThreshold = 0
        q.enqueue(docs, model: m)
        let running = await wait(60) { q.modelJob?.callPhase == .prefill || q.modelJob?.callPhase == .generating }
        XCTAssertTrue(running)
        q.appDidEnterBackground()
        try await Task.sleep(for: .milliseconds(400))
        q.appDidBecomeActive()
        let done = await wait(60) { finished(q) }
        XCTAssertTrue(done)
        let first = q.jobs[0]
        XCTAssertEqual(first.retries, 1)
        XCTAssertEqual(first.timeouts, 0)
        XCTAssertEqual(first.stages.modelCallEnds?.prefix(2).map { $0 }, [.suspended, .ok])
        XCTAssertEqual(first.stages.modelAttemptParts?.prefix(2).map { $0 }, [0, 0], "the same part, once more")
        XCTAssertEqual(first.stages.modelRetries, 1)
        let cancels = sim.cancels
        XCTAssertEqual(cancels, 1)
    }

    func testNoModelCallStartsInTheBackground() async throws {
        let sim = SimulatedExtractionModel(answerSeconds: 0.1)
        let (m, docs) = try fixture(sim, limit: 300)
        let q = m.extraction
        q.appDidEnterBackground()
        q.enqueue(docs, model: m)
        let waiting = await wait(60) { q.modelJob?.callPhase == .waitingForeground }
        XCTAssertTrue(waiting, "model step waits for the foreground")
        // b22: the model line starts after the first quick result; the quick line goes on in the background.
        let quick = await wait(60) { q.jobs.allSatisfy(\.quickReady) }
        XCTAssertTrue(quick, "quick results still come in the background")
        try await Task.sleep(for: .seconds(1))
        let before = await sim.calls
        XCTAssertEqual(before, 0, "no GPU work in the background")
        q.appDidBecomeActive()
        let done = await wait(60) { finished(q) }
        XCTAssertTrue(done)
        XCTAssertTrue(q.jobs.allSatisfy { $0.timeouts == 0 && $0.retries == 0 && $0.stages.modelCallEnds?.allSatisfy { $0 == .ok } == true })
    }
}
