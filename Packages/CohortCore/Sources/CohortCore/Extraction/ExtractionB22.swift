// OiOi Cohort Atlas · b22 (build 16 on an iPhone, 6 records uploaded at once: two records stayed 排队中 behind a stuck
// model part, the stuck part showed "准备中 · 已等 1 秒" for good and 跳过大模型 did nothing — work/proposal-b22-multi-upload-hang.md).
// Pure logic, Linux-tested (B22Tests); the app's ExtractionQueue / ModelCallGuard / MedGemmaEngine run it.
//   P1 ExtractionScheduler — two lines: the quick line (rules + save) takes every new record at once, whenever it was
//      queued; the model line only takes records whose quick result is out, one at a time.
//   P2 withDeadline — an await that gives up after its deadline without waiting for the operation.
//   P3 ModelReaper — native objects (conversations, a 4.7 GB engine) are released on their own queue, never under a
//      lock, on an actor or on the main thread; a new engine is loaded only once the old one is gone.
//      ModelThreadExecutor — the native calls run on their own threads (iOS 18 task executor preference), not on the
//      Swift cooperative pool.
//   P4 EngineHealth — when the engine counts as unresponsive (cancelled call not back, release not finished).
//   P5 ModelStall + ModelStep — when a part offers 强制跳过, and which step a call is in now (诊断).
//   P6 PendingExtraction / ExtractionJournal — the queue survives a force quit: records without a quick result get
//      their rules again on the next launch, records that only miss the model are listed as 待补全.

import Foundation
import Dispatch

// MARK: - P1 scheduler

public struct ExtractionScheduler: Sendable, Hashable {
    public enum State: String, Codable, Sendable, Hashable {
        /// Waiting for its quick step.
        case queued
        case quickRunning
        /// Quick result saved; waits for the model line.
        case quickDone
        case modelRunning
        case done
        /// The model was off for this run (engine unresponsive): quick result kept, model step to be re-run (待补全).
        case deferred
        case failed
        /// b27: 一键抽取 取消 — still waiting for its quick step when the person cancelled (never started).
        case cancelled
    }

    public struct Entry: Sendable, Hashable, Codable {
        public var id: String
        public var wantsModel: Bool
        public var state: State
    }

    public enum ModelAction: Sendable, Hashable {
        case run(String)
        /// 跳过大模型 (this record or all) before its model step began.
        case skip(String)
        /// The model is off for this run: keep the quick result, mark 待补全.
        case deferred(String)
    }

    public private(set) var entries: [Entry] = []
    public private(set) var skipAll = false
    public private(set) var skipped: Set<String> = []
    public private(set) var modelOff = false

    public init() {}

    /// Add a record (again). A record still in work is left as it is; a finished one starts over at the end.
    /// Returns false when it was still in work.
    @discardableResult
    public mutating func enqueue(_ id: String, wantsModel: Bool) -> Bool {
        if let i = entries.firstIndex(where: { $0.id == id }) {
            if !Self.finished(entries[i].state) { return false }
            entries.remove(at: i)
            skipped.remove(id)
        }
        entries.append(Entry(id: id, wantsModel: wantsModel, state: .queued))
        return true
    }

    static func finished(_ s: State) -> Bool { s == .done || s == .deferred || s == .failed || s == .cancelled }

    public func state(_ id: String) -> State? { entries.first { $0.id == id }?.state }

    /// The quick line: the oldest record still waiting for its quick step (never blocked by the model line).
    public mutating func nextQuick() -> String? {
        guard let i = entries.firstIndex(where: { $0.state == .queued }) else { return nil }
        entries[i].state = .quickRunning
        return entries[i].id
    }

    /// Quick step finished. `needsModel`: the plan has model calls (otherwise the record is done).
    public mutating func quickFinished(_ id: String, ok: Bool, needsModel: Bool) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        if !ok { entries[i].state = .failed; return }
        entries[i].state = entries[i].wantsModel && needsModel ? .quickDone : .done
    }

    /// The model line: the oldest record whose quick result is out.
    public mutating func nextModel() -> ModelAction? {
        guard let i = entries.firstIndex(where: { $0.state == .quickDone }) else { return nil }
        let id = entries[i].id
        if skipAll || skipped.contains(id) { entries[i].state = .done; return .skip(id) }
        if modelOff { entries[i].state = .deferred; return .deferred(id) }
        entries[i].state = .modelRunning
        return .run(id)
    }

    public mutating func modelFinished(_ id: String, deferred: Bool = false) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].state = deferred ? .deferred : .done
    }

    public mutating func skip(_ id: String) { skipped.insert(id) }

    /// b27 (一键抽取 · 取消): records still waiting for their quick step are dropped (returned, in queue order); every
    /// model step not begun is skipped (their quick results stay). The record whose rules run now finishes them (a few
    /// seconds, never the model); a running model part is ended by the queue through its control.
    @discardableResult
    public mutating func cancelWaiting() -> [String] {
        var out: [String] = []
        for i in entries.indices where entries[i].state == .queued {
            entries[i].state = .cancelled
            out.append(entries[i].id)
        }
        skipAll = true
        return out
    }
    public mutating func skipEverything() { skipAll = true }
    /// Engine unresponsive: no further model step in this run; the records still waiting become 待补全.
    public mutating func turnModelOff() { modelOff = true }

    public var hasQuickWork: Bool { entries.contains { $0.state == .queued } }
    public var hasModelWork: Bool { entries.contains { $0.state == .quickDone } }
    public var isIdle: Bool { entries.allSatisfy { Self.finished($0.state) } }
    public func isSkipped(_ id: String) -> Bool { skipAll || skipped.contains(id) }

    /// A new run after everything finished: finished records and the skip flags are forgotten (model-off stays —
    /// the app keeps that for the whole process).
    public mutating func startOverIfIdle() {
        guard isIdle else { return }
        entries.removeAll()
        skipAll = false
        skipped.removeAll()
    }
}

// MARK: - P2 deadline

private final class DeadlineBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: T??
    private var waiter: CheckedContinuation<T?, Never>?

    func finish(_ r: T?) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = .some(r)
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume(returning: r)
    }

    func wait() async -> T? {
        await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            lock.lock()
            if let r = result { lock.unlock(); c.resume(returning: r); return }
            waiter = c
            lock.unlock()
        }
    }
}

/// Run `operation`, but return nil after `seconds` without waiting for it (it goes on in its own task; its result is
/// then dropped). For awaits on something that may be held by a stuck native call.
public func withDeadline<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async -> T) async -> T? {
    let box = DeadlineBox<T>()
    let work = Task.detached { box.finish(await operation()) }
    let timer = Task.detached {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        box.finish(nil)
    }
    let r = await box.wait()
    timer.cancel()
    _ = work
    return r
}

// MARK: - P3 reaper + model threads

/// Releases native objects on its own serial queue (their deinit may wait for the GPU — LiteRT-LM waits up to
/// 10 minutes), so it never happens under a lock, on an actor or on the main thread. Tracks how long releases take.
public final class ModelReaper: @unchecked Sendable {
    public static let shared = ModelReaper()

    private final class Hold: @unchecked Sendable {
        var value: Any?
        init(_ v: Any?) { value = v }
    }

    private let queue = DispatchQueue(label: "ca.model.reaper", qos: .utility)
    /// Native cancels are sent here and never awaited.
    public let cancelQueue = DispatchQueue(label: "ca.model.cancel", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var pending = 0
    private var oldestStart: Date?
    private var lastSeconds: Double?
    private var longestSeconds: Double = 0

    public init() {}

    /// Take the object out of `value` (left nil) and release it on the reaper queue. The caller must hold no other
    /// strong reference to it.
    public func release<T>(_ value: inout T?) {
        guard value != nil else { return }
        let hold = Hold(value)
        value = nil
        lock.lock()
        pending += 1
        if oldestStart == nil { oldestStart = Date() }
        lock.unlock()
        queue.async { [self] in
            let t0 = Date()
            hold.value = nil
            let s = Date().timeIntervalSince(t0)
            lock.lock()
            pending -= 1
            lastSeconds = s
            longestSeconds = max(longestSeconds, s)
            oldestStart = pending == 0 ? nil : Date()
            lock.unlock()
        }
    }

    public var isIdle: Bool { lock.lock(); defer { lock.unlock() }; return pending == 0 }
    /// Seconds the release running now has taken so far (nil when idle).
    public func busySeconds(now: Date = Date()) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return oldestStart.map { now.timeIntervalSince($0) }
    }
    public var lastReleaseSeconds: Double? { lock.lock(); defer { lock.unlock() }; return lastSeconds }
    public var longestReleaseSeconds: Double { lock.lock(); defer { lock.unlock() }; return longestSeconds }

    /// Wait (without blocking a thread) until every release is done. False after `timeout`.
    public func waitIdle(timeout: Double, poll: Double = 0.1) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isIdle {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: UInt64(max(0.01, poll) * 1_000_000_000))
        }
        return true
    }
}

/// The native model calls' own threads (a concurrent GCD queue — never the Swift cooperative pool, never the main
/// thread). Used as task executor preference (SE-0417, iOS 18): nonisolated async code and default actors — LiteRT-LM's
/// `Engine` and our MedGemmaEngine — run their jobs here while inside `withTaskExecutorPreference`.
@available(macOS 15.0, iOS 18.0, *)
public final class ModelThreadExecutor: TaskExecutor, @unchecked Sendable {
    public static let shared = ModelThreadExecutor()
    private static let key = DispatchSpecificKey<Bool>()
    private let queue: DispatchQueue

    public init(label: String = "ca.model.native") {
        queue = DispatchQueue(label: label, qos: .userInitiated, attributes: .concurrent)
        queue.setSpecific(key: Self.key, value: true)
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }

    /// True on one of these threads (diagnostics: did the native call really run here).
    public static var isCurrent: Bool { DispatchQueue.getSpecific(key: key) == true }
}

// MARK: - P4 engine health

public enum EngineHealth {
    /// A cancelled native call not back after this long while the next part cannot start → unresponsive. 90 s, not
    /// the 30 s of ModelCallGate.stuckAfterCancel: a cancelled prefill runs to its end (b20 measurements), and the next
    /// part offers 强制跳过 long before this (ModelStall); same bound as the gate's own maxQueueWait.
    public static let unresponsiveAfter: Double = 90
    /// Releasing the old engine took longer than this → no new engine in this process.
    public static let reaperLimit: Double = 30
    public static let unresponsiveKey = "ca.model.unresponsiveSeconds"

    public static func threshold(_ defaults: UserDefaults = .standard) -> Double {
        let v = defaults.double(forKey: unresponsiveKey)
        return v > 0 ? v : unresponsiveAfter
    }

    /// The next part waits for the engine (gate / loading / 准备中) while a cancelled call has not come back for
    /// `threshold` seconds, or the old engine's release has taken that long.
    public static func isUnresponsive(phase: ModelCallPhase?, oldestCancelledSeconds: Double?, reaperBusySeconds: Double?,
                                      threshold: Double = unresponsiveAfter) -> Bool {
        if let r = reaperBusySeconds, r >= min(threshold, reaperLimit) { return true }
        guard let c = oldestCancelledSeconds, c >= threshold else { return false }
        switch phase {
        case .waitingForEngine?, .loading?, .preparing?: return true
        default: return false
        }
    }
}

/// Thrown / reported when the engine stopped answering (P4): the run keeps its quick results; the model is off until
/// the app is opened again.
public struct ModelUnresponsiveError: Error, LocalizedError, Sendable, Equatable {
    public var step: String
    public init(step: String) { self.step = step }
    public var errorDescription: String? { "model unresponsive (\(step))" }
}

// MARK: - P5 stall + breadcrumb

/// Where a native call is now (diagnostics breadcrumb: the step a stuck call stopped at).
public enum ModelStep: String, Codable, Sendable, Hashable, CaseIterable {
    /// Waiting for the gate (an earlier call still holds the engine).
    case gate
    /// Waiting for the app to come back before any GPU work.
    case foreground
    /// Waiting for the old engine to be released.
    case reaper
    /// Loading the engine.
    case load
    /// Creating the conversation (准备中).
    case create
    /// Prefill + decode.
    case send
    /// Cancel sent, waiting for the native call to come back.
    case cancel
}

/// Thread-safe "current step since" for one engine.
public final class ModelBreadcrumb: @unchecked Sendable {
    private let lock = NSLock()
    private var step: ModelStep?
    private var since = Date()

    public init() {}

    public func set(_ s: ModelStep?, now: Date = Date()) {
        lock.lock(); step = s; since = now; lock.unlock()
    }

    public func current(now: Date = Date()) -> (step: ModelStep, seconds: Double)? {
        lock.lock(); defer { lock.unlock() }
        return step.map { ($0, now.timeIntervalSince(since)) }
    }

    /// "create 12 s" — stored with the run when a part ended without an answer.
    public func describe(now: Date = Date()) -> String? {
        current(now: now).map { "\($0.step.rawValue) \(Int($0.seconds.rounded())) s" }
    }
}

public enum ModelStall {
    /// The watchdog ticks every half second; no tick for this long = it (or the main thread) is stuck.
    public static let heartbeatTimeout: Double = 3
    /// 准备中 / 等待上一块 longer than this offers 强制跳过 (normally 1–2 s).
    public static let defaultStallSeconds: Double = 10
    public static let stallKey = "ca.model.stallSeconds"

    public static func stallSeconds(_ defaults: UserDefaults = .standard) -> Double {
        let v = defaults.double(forKey: stallKey)
        return v > 0 ? v : defaultStallSeconds
    }

    /// Whether the running part shows "大模型无响应 · 强制跳过".
    public static func offersForceSkip(phase: ModelCallPhase?, phaseSeconds: Double, lastHeartbeat: Date?, now: Date,
                                       stallSeconds: Double = defaultStallSeconds) -> Bool {
        guard let phase else { return false }
        if let hb = lastHeartbeat, now.timeIntervalSince(hb) >= heartbeatTimeout { return true }
        switch phase {
        case .preparing, .waitingForEngine: return phaseSeconds >= stallSeconds
        case .loading: return phaseSeconds >= stallSeconds + 80
        case .waitingForeground, .prefill, .generating: return false
        }
    }

    /// Seconds to show on the row: wall clock since the part started (keeps counting even when nothing ticks).
    public static func shownSeconds(startedAt: Date?, fallback: Double, now: Date) -> Double {
        guard let s = startedAt else { return fallback }
        return max(0, now.timeIntervalSince(s))
    }
}

// MARK: - P6 journal

/// One record of the extraction queue as kept across launches.
public struct PendingExtraction: Codable, Sendable, Hashable {
    public var documentId: String
    public var projectId: String
    public var quickDone: Bool
    public var modelPending: Bool
    public init(documentId: String, projectId: String, quickDone: Bool, modelPending: Bool) {
        self.documentId = documentId; self.projectId = projectId; self.quickDone = quickDone; self.modelPending = modelPending
    }
}

public enum ExtractionJournal {
    public static let key = "ca.extract.journal.v1"
    /// Engine judged unresponsive in a row (reset by any answered call); from 2 on, suggest the device test first.
    public static let unresponsiveRunsKey = "ca.model.unresponsiveRuns"

    public static func load(_ defaults: UserDefaults = .standard) -> [PendingExtraction] {
        guard let d = defaults.data(forKey: key), let v = try? JSONDecoder().decode([PendingExtraction].self, from: d) else { return [] }
        return v
    }

    public static func save(_ items: [PendingExtraction], _ defaults: UserDefaults = .standard) {
        if items.isEmpty { defaults.removeObject(forKey: key); return }
        if let d = try? JSONEncoder().encode(items) { defaults.set(d, forKey: key) }
    }

    /// Insert or replace one record.
    public static func upsert(_ p: PendingExtraction, in items: inout [PendingExtraction]) {
        if let i = items.firstIndex(where: { $0.documentId == p.documentId }) { items[i] = p } else { items.append(p) }
    }

    public static func remove(_ documentId: String, from items: inout [PendingExtraction]) {
        items.removeAll { $0.documentId == documentId }
    }

    /// What a new launch does for one project: records without a quick result get their rules again (never the model
    /// on its own — it might hang again), records that only miss the model are 待补全. Records no longer in the
    /// project are dropped.
    public static func recovery(_ items: [PendingExtraction], projectId: String, existing: Set<String>)
        -> (rulesAgain: [String], modelPending: [String], dropped: [String]) {
        var rules: [String] = [], model: [String] = [], dropped: [String] = []
        for p in items where p.projectId == projectId {
            guard existing.contains(p.documentId) else { dropped.append(p.documentId); continue }
            if !p.quickDone { rules.append(p.documentId) } else if p.modelPending { model.append(p.documentId) } else { dropped.append(p.documentId) }
        }
        return (rules, model, dropped)
    }

    public static func suggestsDeviceTest(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: unresponsiveRunsKey) >= 2
    }
}

// MARK: - app state readable from the engine

/// b22 (P4): whether the app is in the background, readable from any thread (the engine checks it after it got the
/// gate and before any GPU work). Set by the app on every scene-phase change.
public final class AppActivity: @unchecked Sendable {
    public static let shared = AppActivity()
    private let lock = NSLock()
    private var background = false
    public init() {}
    public var isBackground: Bool {
        get { lock.lock(); defer { lock.unlock() }; return background }
        set { lock.lock(); background = newValue; lock.unlock() }
    }
}
