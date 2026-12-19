// OiOi Cohort Atlas · b18 model call guard: a watchdog around every on-device model call.
//
// Build 13 on an iPhone stayed on "大模型 第 N/M 块" forever: ExtractionQueue awaited engine.generate(call) with no
// time limit, and LiteRT-LM's sendMessage is a blocking native call that may never come back (suspected: the b17
// Conversation.clone + constrained-JSON path, or GPU work suspended while the app is in the background).
// The guard never awaits the model call itself: the call runs in its own task and the guard waits on whichever comes
// first — the answer, the time limit (CohortCore.ModelWatchdog), the person's 跳过大模型, or the app coming back
// after a suspension. On anything but an answer it cancels the conversation (Conversation.cancel(), LiteRT-LM 0.20.1)
// and returns at once, even if the native call stays stuck; the engine then refuses new calls until that call is back
// (MedGemmaEngine: busy) so a second 4.7 GB engine is never loaded beside a stuck one.
// b22 (build 16: "准备中 · 已等 1 秒" for good, 跳过 did nothing): the control path never enters the engine actor —
// the running part is a ModelCallControl the queue holds, so 跳过 / 全部跳过 / going to the background end it at once
// (race.finish + a cancel sent on its own queue, never awaited); the watchdog also ends the part when the engine is
// unresponsive (EngineHealth) and records which step the call stood at (ModelBreadcrumb).

import Foundation
import CohortCore

/// What a running call is doing, readable from any thread (the watchdog ticks it every half second).
final class ModelCallMonitor: @unchecked Sendable {
    /// b22: the step the engine's native work is in now (诊断: where a stuck call stopped).
    let crumb = ModelBreadcrumb()
    private let lock = NSLock()
    private var phase: ModelCallPhase?
    private var since = Date()
    private var promptCharacters = 0
    private var prefillTPS: Double?

    func set(_ p: ModelCallPhase?, promptCharacters chars: Int? = nil, prefillTokensPerSecond tps: Double? = nil) {
        lock.lock(); defer { lock.unlock() }
        phase = p; since = Date()
        if let chars { promptCharacters = chars }
        if let tps { prefillTPS = tps }
    }

    /// The phase now; prefill turns into generating once the estimated prefill time has passed.
    func current(_ now: Date = Date()) -> ModelCallPhase? {
        lock.lock(); defer { lock.unlock() }
        guard let p = phase else { return nil }
        if p == .prefill {
            return ModelWatchdog.runningPhase(elapsed: now.timeIntervalSince(since), promptCharacters: promptCharacters, prefillTokensPerSecond: prefillTPS)
        }
        return p
    }
}

/// The engine was still busy with an earlier cancelled call that never returned.
struct ModelBusyError: Error, LocalizedError {
    var errorDescription: String? { "model unresponsive: an earlier cancelled call has not returned" }
}

enum ModelCallOutcome: Sendable {
    case answer(String)
    case failed(any Error)
    case timedOut(ModelCallPhase)
    case suspended
    case skipped

    var end: ModelCallEnd {
        switch self {
        case .answer: return .ok
        case .failed(let e): return e is ModelBusyError || e is ModelUnresponsiveError ? .busy : .error
        case .timedOut: return .timeout
        case .suspended: return .suspended
        case .skipped: return .skipped
        }
    }
}

/// One-shot result box: the first finish wins.
final class CallRace: @unchecked Sendable {
    private let lock = NSLock()
    private var result: ModelCallOutcome?
    private var waiter: CheckedContinuation<ModelCallOutcome, Never>?

    var isDone: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }

    func finish(_ o: ModelCallOutcome) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = o
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume(returning: o)
    }

    func wait() async -> ModelCallOutcome {
        await withCheckedContinuation { c in
            lock.lock()
            if let r = result { lock.unlock(); c.resume(returning: r); return }
            waiter = c
            lock.unlock()
        }
    }
}

/// b22 (P2): the running part, reachable without the engine. The queue keeps it; 跳过 ends the race and cancels the
/// ticket (the native cancel goes to its own queue) — it works whatever the engine actor or the watchdog is doing.
final class ModelCallControl: @unchecked Sendable {
    let ticket: ModelCallTicket
    let race = CallRace()
    let startedAt = Date()

    init(ticket: ModelCallTicket = ModelCallTicket(kind: .extraction)) { self.ticket = ticket }

    var isDone: Bool { race.isDone }

    /// End the part now (skipped / suspended / unresponsive) and cancel its native call without waiting.
    func end(_ outcome: ModelCallOutcome) {
        race.finish(outcome)
        ticket.cancel()
    }
}

@MainActor
enum ModelCallGuard {
    /// What the caller knows about the app and the person while a call runs.
    struct Hooks: Sendable {
        /// The person asked to skip the model (this record or all).
        var skipRequested: @MainActor @Sendable () -> Bool = { false }
        /// The app is in the background now.
        var inBackground: @MainActor @Sendable () -> Bool = { false }
        /// Increases each time the app goes to the background.
        var backgroundEpoch: @MainActor @Sendable () -> Int = { 0 }
        /// Seconds the app spent in the background the last time (valid once it is back).
        var lastBackgroundSeconds: @MainActor @Sendable () -> Double = { 0 }
        var suspendThreshold: Double = ModelWatchdog.suspendThreshold
        var loadLimit: Double = ModelWatchdog.defaultLoadLimit
        /// Every half second: phase, seconds waited (wall clock since the call started).
        var tick: @MainActor @Sendable (ModelCallPhase?, Double) -> Void = { _, _ in }
        var tickInterval: Duration = .milliseconds(500)
        /// b22: the part's control, as soon as it exists (the queue ends it on 跳过 / background).
        var started: @MainActor @Sendable (ModelCallControl) -> Void = { _ in }
        /// b22 (P4): the engine counts as unresponsive in this phase (a cancelled call not back for long, the old
        /// engine's release not finished) — the part ends with ModelUnresponsiveError.
        var unresponsive: @MainActor @Sendable (ModelCallPhase?) -> Bool = { _ in false }
    }

    /// Run one call under the watchdog. `limit` counts foreground seconds of reading + writing only (b20: waiting for
    /// the previous call, loading and 准备中 have their own clocks — ModelWatchdogClock).
    static func run(_ call: ModelCall, engine: any OnDeviceModel, limit: Double, hooks: Hooks = Hooks()) async -> ModelCallOutcome {
        let control = ModelCallControl()
        hooks.started(control)
        // No GPU work is started while the app is in the background: wait until it is open again (or skipped).
        if hooks.inBackground() {
            engine.monitor.set(.waitingForeground)
            let t0 = Date()
            while hooks.inBackground() && !hooks.skipRequested() && !control.isDone {
                hooks.tick(.waitingForeground, Date().timeIntervalSince(t0))
                try? await Task.sleep(for: hooks.tickInterval)
            }
        }
        if hooks.skipRequested() || control.isDone { engine.monitor.set(nil); return .skipped }

        let race = control.race
        let monitor = engine.monitor
        // b20: this call's own ticket — a timeout or 跳过 cancels exactly this call (also while it still waits in the gate).
        let ticket = control.ticket
        monitor.set(.waitingForEngine, promptCharacters: call.system.count + call.user.count)
        let started = Date()
        let work = Task.detached(priority: .userInitiated) {
            do { race.finish(.answer(try await engine.generate(call, ticket: ticket))) } catch { race.finish(.failed(error)) }
        }
        let dog = Task { @MainActor in
            var clock = ModelWatchdogClock(limit: limit, loadLimit: hooks.loadLimit, prepareLimit: ModelWatchdog.prepareLimit)
            var epoch = hooks.backgroundEpoch()
            var last = Date()
            while !race.isDone {
                try? await Task.sleep(for: hooks.tickInterval)
                if race.isDone || Task.isCancelled { break }
                let now = Date()
                let dt = now.timeIntervalSince(last)
                last = now
                if hooks.skipRequested() { race.finish(.skipped); break }
                if hooks.inBackground() { hooks.tick(.waitingForeground, now.timeIntervalSince(started)); continue }   // suspended GPU time does not count
                if hooks.backgroundEpoch() != epoch {
                    // Back from the background while this call ran: a long stay = the call was suspended → retry.
                    epoch = hooks.backgroundEpoch()
                    if ModelWatchdog.wasSuspended(backgroundSeconds: hooks.lastBackgroundSeconds(), threshold: hooks.suspendThreshold) {
                        race.finish(.suspended); break
                    }
                    continue
                }
                let phase = monitor.current(now)
                if hooks.unresponsive(phase) {
                    race.finish(.failed(ModelUnresponsiveError(step: monitor.crumb.current()?.step.rawValue ?? phase?.rawValue ?? "?"))); break
                }
                if let over = clock.tick(phase, dt: dt) { race.finish(.timedOut(over)); break }
                hooks.tick(phase, now.timeIntervalSince(started))
            }
        }
        let outcome = await race.wait()
        dog.cancel()
        switch outcome {
        case .answer: break
        case .failed(let e) where !(e is ModelUnresponsiveError): break
        default:
            // b22: never awaits the engine — the cancel is sent on its own queue and the part ends now.
            work.cancel()
            engine.cancelCall(ticket)
        }
        monitor.set(nil)
        return outcome
    }
}
