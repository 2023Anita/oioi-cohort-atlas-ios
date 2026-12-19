// b22 tests (work/proposal-b22-multi-upload-hang.md): two lines in the extraction queue (P1), deadlines on awaits that
// a stuck native call can hold (P2), native objects released off locks / actors on the reaper queue and native calls
// on the model threads (P3), when the engine counts as unresponsive (P4), 强制跳过 + breadcrumb (P5), the journal
// that survives a force quit (P6). Synthetic only.

import XCTest
@testable import CohortCore

/// Stands in for MedGemmaEngine whose actor is held by a synchronous native teardown.
private actor BlockedEngine {
    func holdSynchronously(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    func quick() -> Int { 42 }
}

/// A synchronous native call (Thread.sleep is not allowed directly in async code).
private func blockThread(_ s: Double) { Thread.sleep(forTimeInterval: s) }

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [String] = []
    func add(_ s: String) { lock.lock(); v.append(s); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return v }
}

/// A native object whose teardown is slow and records where it ran.
private final class SlowNative: @unchecked Sendable {
    let seconds: Double
    let flag: Flag
    let ticket: ModelCallTicket?
    init(seconds: Double, flag: Flag, ticket: ModelCallTicket? = nil) { self.seconds = seconds; self.flag = flag; self.ticket = ticket }
    deinit {
        // Under the b16 code this ran inside the ticket's lock: reading the ticket here deadlocked.
        if let t = ticket { flag.add("finished=\(t.isFinished)") }
        flag.add(Thread.isMainThread ? "main" : "background")
        Thread.sleep(forTimeInterval: seconds)
        flag.add("gone")
    }
}

final class B22Tests: XCTestCase {

    // MARK: P1

    func testLateRecordsGetTheirQuickResultWhileTheModelLineIsBusy() {
        var s = ExtractionScheduler()
        for id in ["005", "004", "003", "001"] { s.enqueue(id, wantsModel: true) }
        // Quick line: all four first.
        var quick: [String] = []
        while let id = s.nextQuick() { quick.append(id); s.quickFinished(id, ok: true, needsModel: true) }
        XCTAssertEqual(quick, ["005", "004", "003", "001"])
        // Model line takes 005 … and is stuck on 004.
        XCTAssertEqual(s.nextModel(), .run("005")); s.modelFinished("005")
        XCTAssertEqual(s.nextModel(), .run("004"))
        // 002 and 006 come in later (second enqueue, build 16: stayed 排队中 behind 004 for good).
        s.enqueue("002", wantsModel: true); s.enqueue("006", wantsModel: true)
        XCTAssertEqual(s.nextQuick(), "002", "the quick line never waits for the model line")
        s.quickFinished("002", ok: true, needsModel: true)
        XCTAssertEqual(s.nextQuick(), "006")
        s.quickFinished("006", ok: true, needsModel: false)
        XCTAssertEqual(s.state("006"), .done, "no model calls planned: done after the rules")
        XCTAssertNil(s.nextQuick())
        // The model line goes on in order after 004.
        s.modelFinished("004")
        XCTAssertEqual(s.nextModel(), .run("003")); s.modelFinished("003")
        XCTAssertEqual(s.nextModel(), .run("001")); s.modelFinished("001")
        XCTAssertEqual(s.nextModel(), .run("002")); s.modelFinished("002")
        XCTAssertNil(s.nextModel())
        XCTAssertTrue(s.isIdle)
    }

    func testModelLineOnlyTakesRecordsWithTheirQuickResult() {
        var s = ExtractionScheduler()
        s.enqueue("a", wantsModel: true)
        XCTAssertNil(s.nextModel(), "no quick result yet")
        XCTAssertEqual(s.nextQuick(), "a")
        XCTAssertNil(s.nextModel(), "quick step still running")
        XCTAssertFalse(s.enqueue("a", wantsModel: true), "still in work: not queued twice")
        s.quickFinished("a", ok: true, needsModel: true)
        XCTAssertTrue(s.hasModelWork)
        XCTAssertEqual(s.nextModel(), .run("a"))
    }

    func testSkipOneSkipAllAndModelOff() {
        var s = ExtractionScheduler()
        for id in ["a", "b", "c", "d"] { s.enqueue(id, wantsModel: true) }
        while let id = s.nextQuick() { s.quickFinished(id, ok: id != "d", needsModel: true) }
        XCTAssertEqual(s.state("d"), .failed)
        s.skip("b")
        XCTAssertEqual(s.nextModel(), .run("a")); s.modelFinished("a")
        XCTAssertEqual(s.nextModel(), .skip("b"))
        s.turnModelOff()
        XCTAssertEqual(s.nextModel(), .deferred("c"), "engine unresponsive: 待补全, quick result kept")
        XCTAssertTrue(s.isIdle)
        // A new run after everything finished.
        s.startOverIfIdle()
        XCTAssertTrue(s.entries.isEmpty)
        XCTAssertTrue(s.modelOff, "the model stays off for the process")
        var t = ExtractionScheduler()
        for id in ["x", "y"] { t.enqueue(id, wantsModel: true) }
        while let id = t.nextQuick() { t.quickFinished(id, ok: true, needsModel: true) }
        XCTAssertEqual(t.nextModel(), .run("x"))
        t.skipEverything()
        t.modelFinished("x")
        XCTAssertEqual(t.nextModel(), .skip("y"))
        XCTAssertTrue(t.isSkipped("anything"))
    }

    func testFinishedRecordCanBeQueuedAgain() {
        var s = ExtractionScheduler()
        s.enqueue("a", wantsModel: false)
        let id = s.nextQuick()!
        s.quickFinished(id, ok: true, needsModel: true)
        XCTAssertEqual(s.state("a"), .done, "rules only: done")
        XCTAssertTrue(s.enqueue("a", wantsModel: true), "补跑: queued again with the model")
        XCTAssertEqual(s.state("a"), .queued)
    }

    // MARK: P2

    func testDeadlineReturnsAlthoughTheActorIsHeld() async {
        let engine = BlockedEngine()
        let hold = Task.detached { await engine.holdSynchronously(4) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let t0 = Date()
        let r = await withDeadline(seconds: 1) { await engine.quick() }
        let waited = Date().timeIntervalSince(t0)
        XCTAssertNil(r, "the actor is held: gave up")
        XCTAssertLessThan(waited, 2.5, "returned at the deadline, not when the actor was free (\(waited) s)")
        let fast = await withDeadline(seconds: 10) { 7 }
        XCTAssertEqual(fast, 7)
        _ = await hold.value
    }

    // MARK: P3

    func testReaperReleasesOffTheCallerAndReportsIdle() async {
        let reaper = ModelReaper()
        let flag = Flag()
        var native: SlowNative? = SlowNative(seconds: 0.4, flag: flag)
        let t0 = Date()
        reaper.release(&native)
        XCTAssertNil(native)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.2, "the caller does not wait for the teardown")
        XCTAssertFalse(reaper.isIdle)
        let idle = await reaper.waitIdle(timeout: 5)
        XCTAssertTrue(idle)
        XCTAssertEqual(flag.values, ["background", "gone"])
        XCTAssertGreaterThanOrEqual(reaper.lastReleaseSeconds ?? 0, 0.35)

        var slow: SlowNative? = SlowNative(seconds: 2, flag: flag)
        reaper.release(&slow)
        let gaveUp = await reaper.waitIdle(timeout: 0.5)
        XCTAssertFalse(gaveUp, "a teardown that does not end: no new engine beside it")
        XCTAssertGreaterThan(reaper.busySeconds() ?? 0, 0.3)
        _ = await reaper.waitIdle(timeout: 5)
    }

    func testTicketReleasesTheConversationOutsideItsLock() async {
        let flag = Flag()
        let ticket = ModelCallTicket(kind: .extraction)
        do {
            // Only the cancel closure holds the conversation (as in MedGemmaEngine.send).
            let c = SlowNative(seconds: 0.1, flag: flag, ticket: ticket)
            XCTAssertTrue(ticket.attach { _ = c })
        }
        // finish() under the b16 code released the closure (and so the conversation) inside the ticket's lock; the
        // conversation's teardown reading the ticket then deadlocked.
        let done = await withDeadline(seconds: 3) { ticket.finish(); return true }
        XCTAssertEqual(done, true, "finish returns")
        let idle = await ModelReaper.shared.waitIdle(timeout: 3)
        XCTAssertTrue(idle)
        XCTAssertEqual(flag.values.first, "finished=true", "torn down after finish, outside the lock")
        XCTAssertTrue(flag.values.contains("gone"))
    }

    @available(macOS 15.0, iOS 18.0, *)
    private static func nonisolatedProbe() async -> Bool { ModelThreadExecutor.isCurrent }

    func testNativeCallsRunOnTheModelThreads() async throws {
        guard #available(macOS 15.0, iOS 18.0, *) else { throw XCTSkip("task executors need macOS 15 / iOS 18") }
        let engine = BlockedEngine()
        XCTAssertFalse(ModelThreadExecutor.isCurrent)
        let (inside, actorSide) = await withTaskExecutorPreference(ModelThreadExecutor.shared) { () async -> (Bool, Bool) in
            let a = await Self.nonisolatedProbe()
            _ = await engine.quick()
            let b = await Self.nonisolatedProbe()
            return (a, b)
        }
        XCTAssertTrue(inside, "nonisolated async code follows the preference")
        XCTAssertTrue(actorSide)
        // A blocking call on the model threads leaves the cooperative pool free.
        let blocker = Task.detached {
            await withTaskExecutorPreference(ModelThreadExecutor.shared) { () async -> Void in blockThread(1.5) }
        }
        let t0 = Date()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1.0, "other tasks go on while a native call blocks")
        await blocker.value
    }

    // MARK: P4

    func testEngineUnresponsiveRule() {
        XCTAssertFalse(EngineHealth.isUnresponsive(phase: .waitingForEngine, oldestCancelledSeconds: 31, reaperBusySeconds: nil),
                       "a cancelled prefill may run to its end: wait longer than 30 s")
        XCTAssertTrue(EngineHealth.isUnresponsive(phase: .waitingForEngine, oldestCancelledSeconds: 91, reaperBusySeconds: nil))
        XCTAssertTrue(EngineHealth.isUnresponsive(phase: .preparing, oldestCancelledSeconds: 31, reaperBusySeconds: nil, threshold: 30))
        XCTAssertFalse(EngineHealth.isUnresponsive(phase: .generating, oldestCancelledSeconds: 120, reaperBusySeconds: nil),
                       "the next part runs normally beside the old stuck call: not unresponsive")
        XCTAssertTrue(EngineHealth.isUnresponsive(phase: nil, oldestCancelledSeconds: nil, reaperBusySeconds: 30))
        XCTAssertTrue(EngineHealth.isUnresponsive(phase: .loading, oldestCancelledSeconds: 9, reaperBusySeconds: nil, threshold: 8))
        let d = UserDefaults(suiteName: "b22.health")!
        d.removeObject(forKey: EngineHealth.unresponsiveKey)
        XCTAssertEqual(EngineHealth.threshold(d), 90)
        d.set(8.0, forKey: EngineHealth.unresponsiveKey)
        XCTAssertEqual(EngineHealth.threshold(d), 8)
    }

    // MARK: P5

    func testForceSkipOfferedWhenTheHeartbeatStopsOrPreparingHangs() {
        let now = Date()
        XCTAssertFalse(ModelStall.offersForceSkip(phase: .preparing, phaseSeconds: 2, lastHeartbeat: now, now: now))
        XCTAssertTrue(ModelStall.offersForceSkip(phase: .preparing, phaseSeconds: 2, lastHeartbeat: now.addingTimeInterval(-3.2), now: now),
                      "no heartbeat for 3 s")
        XCTAssertTrue(ModelStall.offersForceSkip(phase: .preparing, phaseSeconds: 10, lastHeartbeat: now, now: now))
        XCTAssertTrue(ModelStall.offersForceSkip(phase: .waitingForEngine, phaseSeconds: 3, lastHeartbeat: now, now: now, stallSeconds: 3))
        XCTAssertFalse(ModelStall.offersForceSkip(phase: .generating, phaseSeconds: 200, lastHeartbeat: now, now: now), "has its own limit")
        XCTAssertFalse(ModelStall.offersForceSkip(phase: .loading, phaseSeconds: 40, lastHeartbeat: now, now: now), "a 4.7 GB load takes a while")
        XCTAssertFalse(ModelStall.offersForceSkip(phase: nil, phaseSeconds: 99, lastHeartbeat: nil, now: now))
        // The row counts from the start time: it keeps moving even when nothing ticks (build 16: stuck at 已等 1 秒).
        XCTAssertEqual(ModelStall.shownSeconds(startedAt: now.addingTimeInterval(-17), fallback: 1, now: now), 17, accuracy: 0.01)
        XCTAssertEqual(ModelStall.shownSeconds(startedAt: nil, fallback: 1, now: now), 1)
    }

    func testBreadcrumbNamesTheStepAndItsAge() {
        let b = ModelBreadcrumb()
        XCTAssertNil(b.describe())
        let t0 = Date()
        b.set(.create, now: t0)
        XCTAssertEqual(b.current(now: t0.addingTimeInterval(12))?.step, .create)
        XCTAssertEqual(b.describe(now: t0.addingTimeInterval(31.4)), "create 31 s")
        b.set(nil)
        XCTAssertNil(b.current())
    }

    // MARK: P6

    func testJournalRecoveryAfterAForceQuit() {
        var items: [PendingExtraction] = []
        for (id, quick) in [("005", true), ("004", true), ("003", true), ("001", true), ("002", false), ("006", false)] {
            ExtractionJournal.upsert(PendingExtraction(documentId: id, projectId: "P", quickDone: quick, modelPending: true), in: &items)
        }
        ExtractionJournal.upsert(PendingExtraction(documentId: "x", projectId: "Q", quickDone: false, modelPending: true), in: &items)
        ExtractionJournal.upsert(PendingExtraction(documentId: "005", projectId: "P", quickDone: true, modelPending: false), in: &items)
        XCTAssertEqual(items.count, 7)
        let d = UserDefaults(suiteName: "b22.journal")!
        ExtractionJournal.save(items, d)
        let back = ExtractionJournal.load(d)
        XCTAssertEqual(back, items)
        let r = ExtractionJournal.recovery(back, projectId: "P", existing: ["005", "004", "003", "001", "002"])
        XCTAssertEqual(r.rulesAgain, ["002"], "no quick result: rules again on their own")
        XCTAssertEqual(r.modelPending, ["004", "003", "001"], "待补全; the model is not re-run by itself")
        XCTAssertEqual(Set(r.dropped), ["005", "006"], "finished / deleted records leave the journal")
        ExtractionJournal.remove("004", from: &items)
        XCTAssertFalse(items.contains { $0.documentId == "004" })
        ExtractionJournal.save([], d)
        XCTAssertTrue(ExtractionJournal.load(d).isEmpty)
        d.set(1, forKey: ExtractionJournal.unresponsiveRunsKey)
        XCTAssertFalse(ExtractionJournal.suggestsDeviceTest(d))
        d.set(2, forKey: ExtractionJournal.unresponsiveRunsKey)
        XCTAssertTrue(ExtractionJournal.suggestsDeviceTest(d), "twice unresponsive: suggest the device test first")
    }

    func testStagesAndTracesDecodeWithoutTheNewKeys() throws {
        var t = ModelCallTrace(kind: .extraction)
        t.onModelThread = true; t.reaperSeconds = 1.5
        let back = try JSONDecoder().decode(ModelCallTrace.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.onModelThread, true)
        let old = #"{"kind":"extraction","queueSeconds":0,"cancelled":false,"cancelResends":0,"reset":false,"designerBusy":false,"outcome":"ok"}"#
        let o = try JSONDecoder().decode(ModelCallTrace.self, from: Data(old.utf8))
        XCTAssertNil(o.onModelThread)
        var s = ExtractionStages()
        s.modelStuckAt = ["create 31 s"]; s.modelDeferred = true
        let s2 = try JSONDecoder().decode(ExtractionStages.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(s2.modelStuckAt, ["create 31 s"])
        XCTAssertEqual(s2.modelDeferred, true)
    }
}
