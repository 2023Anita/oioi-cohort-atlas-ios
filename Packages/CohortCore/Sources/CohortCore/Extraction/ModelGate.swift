// OiOi Cohort Atlas · b20 one gate for every on-device model call (pure logic, Linux-tested; MedGemmaEngine runs it).
//
// Build 15 on an iPhone (work/hang-b15/findings.md): records stuck on "大模型 第 8/8 块 · 准备中", whole records
// "超时已跳过". Proven on the LiteRT-LM runtime: creating a conversation waits for the engine's executor lock, which a
// running prefill / decode holds for its whole task; a cancel that arrives before the native task exists is forgotten;
// the template designer's call was not counted, so it could not be cancelled and held the lock for minutes; a timeout
// reloaded the whole 4.7 GB engine. b20:
//   • every native call — extraction parts, the template designer, the device test — takes one ticket and passes
//     this gate one at a time (FIFO). Waiting here is its own phase (等待上一块结束) and never counts against a part's
//     time limit; a waiter that waits longer than `maxQueueWait` behind a cancelled call that never comes back gives
//     up (the engine is then reset once that call is back);
//   • a ticket's cancel is sticky: it is remembered before the conversation exists (the call is then never started)
//     and is sent again every `resendInterval` while the native call is still running;
//   • a cancelled call that comes back within `stuckAfterCancel` only loses its conversation; the engine stays loaded.
//     Reset only when it took longer than that, or when the runtime threw (not a cancellation);
//   • every call leaves a trace (queue wait, conversation creation, run time, cancel → stop, resends, reset, whether
//     the designer was running) for the diagnostics.

import Foundation

/// Who is asking for the model.
public enum ModelCallKind: String, Codable, Sendable, Hashable, CaseIterable {
    case extraction, design, deviceTest
}

/// One native call as the diagnostics list it.
public struct ModelCallTrace: Codable, Sendable, Hashable {
    public var kind: ModelCallKind
    /// Seconds spent waiting for the previous native call to end (等待上一块结束).
    public var queueSeconds: Double = 0
    /// Engine load inside this call (nil when it was loaded already).
    public var loadSeconds: Double?
    /// Conversation creation (准备中), nil when it never got there.
    public var createSeconds: Double?
    /// Prefill + decode (sendMessage), nil when it never started.
    public var runSeconds: Double?
    /// The call was cancelled (timeout, 跳过, 取消设计, background).
    public var cancelled = false
    /// Seconds from the first cancel until the native call came back (nil: not cancelled, or never came back).
    public var stopSeconds: Double?
    /// Cancels sent again while the native call kept running.
    public var cancelResends = 0
    /// The engine was dropped after this call (cancelled call came back late, or the runtime threw).
    public var reset = false
    /// A template-designer call was in the gate (running or waiting) when this call asked for it.
    public var designerBusy = false
    /// ok · cancelled · error · busy (gave up waiting behind a stuck call).
    public var outcome: String = "ok"
    /// b22: the native part ran on the model threads (ModelThreadExecutor), not on the Swift cooperative pool.
    public var onModelThread: Bool?
    /// b22: seconds waited for the old engine's release before loading a new one.
    public var reaperSeconds: Double?

    public init(kind: ModelCallKind) { self.kind = kind }
}

/// One caller's place in the gate. Thread-safe; shared between the caller, the watchdog and the native cancel.
public final class ModelCallTicket: @unchecked Sendable {
    public let kind: ModelCallKind
    private let lock = NSLock()
    private var cancelledAt: Date?
    private var finished = false
    private var nativeCancel: (@Sendable () -> Void)?
    private var resends = 0

    public init(kind: ModelCallKind) { self.kind = kind }

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelledAt != nil }
    public var firstCancelAt: Date? { lock.lock(); defer { lock.unlock() }; return cancelledAt }
    public var resendCount: Int { lock.lock(); defer { lock.unlock() }; return resends }
    public var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }

    /// The native call is about to start: remember how to cancel it. False when the ticket was cancelled already —
    /// the caller must not start it (an early cancel is otherwise forgotten by the runtime).
    @discardableResult
    public func attach(_ cancel: @escaping @Sendable () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        nativeCancel = cancel
        return cancelledAt == nil
    }

    /// Cancel (idempotent): remembered for good; the native call, if attached, is cancelled now.
    public func cancel(now: Date = Date()) {
        lock.lock()
        if cancelledAt == nil { cancelledAt = now }
        let c = finished ? nil : nativeCancel
        lock.unlock()
        c?()
    }

    /// Send the cancel again (the runtime only cancels tasks that exist at that moment). True when one was sent.
    @discardableResult
    public func resendIfCancelled() -> Bool {
        lock.lock()
        guard cancelledAt != nil, !finished, let c = nativeCancel else { lock.unlock(); return false }
        resends += 1
        lock.unlock()
        c()
        return true
    }

    /// The native call is back: no more cancels for it. b22 (P3): the cancel closure holds the last reference to the
    /// conversation, so it is taken out under the lock and released on the reaper queue — the conversation's native
    /// teardown (which may wait for the GPU) never runs under this lock, on an actor or on the main thread.
    public func finish() {
        lock.lock()
        finished = true
        var c = nativeCancel
        nativeCancel = nil
        lock.unlock()
        ModelReaper.shared.release(&c)
    }

    /// While the native call runs: re-send a pending cancel every `interval` seconds until `finish()`.
    public func keepCancelling(every interval: Double = ModelCallGate.resendInterval) -> Task<Void, Never> {
        Task.detached { [self] in
            while !self.isFinished && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, interval) * 1_000_000_000))
                if self.isFinished { break }
                self.resendIfCancelled()
            }
        }
    }
}

/// Waited longer than allowed behind a call that was cancelled and never came back.
public struct ModelGateStuckError: Error, Equatable, Sendable {
    public var waited: Double
    public init(waited: Double) { self.waited = waited }
}

/// The one gate (one per engine). FIFO; a cancelled waiter leaves the line at once.
public final class ModelCallGate: @unchecked Sendable {
    /// Cancel resend interval while a cancelled native call keeps running.
    public static let resendInterval: Double = 0.75
    /// A cancelled call that takes longer than this to come back → reset the engine once it is back.
    public static let stuckAfterCancel: Double = 30
    /// A waiter gives up after this long, but only while the running call was cancelled ≥ `stuckAfterCancel` ago
    /// (a long design or extraction part that is still working normally is waited for).
    public static let maxQueueWait: Double = 90

    private let lock = NSLock()
    private var running: ModelCallTicket?
    private var line: [ModelCallTicket] = []

    public init() {}

    /// The ticket holding the gate now.
    public var current: ModelCallTicket? { lock.lock(); defer { lock.unlock() }; return running }
    public var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return running != nil || !line.isEmpty }
    /// A designer call is running or waiting.
    public var designerBusy: Bool {
        lock.lock(); defer { lock.unlock() }
        return running?.kind == .design || line.contains { $0.kind == .design }
    }

    /// Wait for the gate. Returns the seconds waited. Throws CancellationError when the ticket is cancelled while it
    /// waits, ModelGateStuckError when the running call was cancelled long ago and has still not come back after
    /// `maxWait` seconds of waiting.
    public func acquire(_ t: ModelCallTicket, maxWait: Double = maxQueueWait, stuckAfter: Double = stuckAfterCancel,
                        poll: Double = 0.05, now: () -> Date = Date.init) async throws -> Double {
        let start = now()
        enqueue(t)
        while true {
            switch step(t, waited: now().timeIntervalSince(start), maxWait: maxWait, stuckAfter: stuckAfter, now: now()) {
            case .acquired: return now().timeIntervalSince(start)
            case .cancelled: throw CancellationError()
            case .stuck(let w): throw ModelGateStuckError(waited: w)
            case .wait: try? await Task.sleep(nanoseconds: UInt64(max(0.005, poll) * 1_000_000_000))
            }
        }
    }

    private enum Step { case acquired, cancelled, stuck(Double), wait }

    private func enqueue(_ t: ModelCallTicket) { lock.lock(); line.append(t); lock.unlock() }

    /// One look at the gate (synchronous: NSLock is not used across an await).
    private func step(_ t: ModelCallTicket, waited: Double, maxWait: Double, stuckAfter: Double, now: Date) -> Step {
        lock.lock(); defer { lock.unlock() }
        if t.isCancelled { line.removeAll { $0 === t }; return .cancelled }
        if running == nil, line.first === t { line.removeFirst(); running = t; return .acquired }
        if waited >= maxWait, let r = running, let at = r.firstCancelAt, now.timeIntervalSince(at) >= stuckAfter {
            line.removeAll { $0 === t }
            return .stuck(waited)
        }
        return .wait
    }

    /// The native call of `t` is back (or never started): open the gate for the next ticket. Returns whether the
    /// engine must be reset (cancelled call that came back after `stuckAfter`, or a runtime error) and the seconds
    /// from the first cancel to now.
    @discardableResult
    public func release(_ t: ModelCallTicket, error: (any Error)? = nil, stuckAfter: Double = stuckAfterCancel,
                        now: Date = Date()) -> (reset: Bool, stopSeconds: Double?) {
        t.finish()
        lock.lock()
        if running === t { running = nil }
        line.removeAll { $0 === t }
        lock.unlock()
        let stop = t.firstCancelAt.map { max(0, now.timeIntervalSince($0)) }
        return (Self.shouldReset(cancelled: t.isCancelled, stopSeconds: stop, error: error, stuckAfter: stuckAfter), stop)
    }

    /// Reset rule: a cancelled call back within `stuckAfter` keeps the engine; one that took longer, or a runtime
    /// error on a call nobody cancelled, drops it.
    public static func shouldReset(cancelled: Bool, stopSeconds: Double?, error: (any Error)?, stuckAfter: Double = stuckAfterCancel) -> Bool {
        if cancelled { return (stopSeconds ?? 0) > stuckAfter }
        guard let error else { return false }
        return !(error is CancellationError)
    }
}

extension ModelWatchdog {
    /// 准备中 (conversation creation, normally 1–2 s; it used to wait here for another call's lock): its own limit.
    public static let prepareLimit: Double = 30
}

/// The watchdog's clock for one call (ModelCallGuard ticks it every half second). Waiting for the gate and for the
/// app to come back never count; loading has its own limit; 准备中 its own; only reading + writing count against the
/// part's limit.
public struct ModelWatchdogClock: Sendable, Hashable {
    public var limit: Double
    public var loadLimit: Double
    public var prepareLimit: Double
    public private(set) var waiting = 0.0
    public private(set) var loading = 0.0
    public private(set) var preparing = 0.0
    public private(set) var active = 0.0

    public init(limit: Double, loadLimit: Double = ModelWatchdog.defaultLoadLimit, prepareLimit: Double = ModelWatchdog.prepareLimit) {
        self.limit = limit; self.loadLimit = loadLimit; self.prepareLimit = prepareLimit
    }

    /// Add `dt` seconds spent in `phase`; returns the phase that ran over its limit (the call is then timed out).
    public mutating func tick(_ phase: ModelCallPhase?, dt: Double) -> ModelCallPhase? {
        let dt = max(0, dt)
        switch phase {
        case .waitingForEngine?, .waitingForeground?:
            waiting += dt
            return nil
        case .loading?:
            loading += dt
            return loading > loadLimit ? .loading : nil
        case .preparing?:
            preparing += dt
            return preparing > prepareLimit ? .preparing : nil
        case .prefill?, .generating?, nil:
            active += dt
            return active > limit ? (phase ?? .generating) : nil
        }
    }
}
