// OiOi Cohort Atlas · MedGemma 2 E4B on device (Google LiteRT-LM Swift API).
//
// Integration path (verified 2026-12-13 against google-ai-edge/LiteRT-LM v0.20.1, swift/ sources + Package.swift):
//   SwiftPM package https://github.com/google-ai-edge/LiteRT-LM, product "LiteRTLM" (Swift wrapper over the prebuilt
//   CLiteRTLM.xcframework: ios-arm64 + ios-arm64-simulator, min iOS 15; Swift API marked "Early Preview").
//   Engine(EngineConfig(modelPath:backend:.gpu,maxNumTokens:cacheDir:)) → initialize() → createConversation(with:
//   ConversationConfig(systemMessage:samplerConfig:enableResponseFormat:)) → sendMessage(_:maxOutputTokens:
//   responseFormat: .json(schema:)) → Message.toString.
// Model: litert-community/medgemma-2-e4b-it-litert-lm (HAI-DEF terms, ≈ 4.69 GB, context 8192) — downloaded from our
// mirrors after the in-app terms, or with the user's own Hugging Face token (ModelManager), never bundled.
// Metrics (b4): ExperimentalFlags.enableBenchmark makes every conversation report prefill / decode token counts and
// tokens / s (Conversation.getBenchmarkInfo, LiteRT-LM v0.20.1 swift/Benchmark.swift); load time and memory are
// measured here (MemoryProbe). A marker in UserDefaults spans the engine load, so a load that ends with iOS
// terminating the app (memory limit — no error is thrown) is reported on the next launch.
//
// Compiled only with COHORT_MEDGEMMA (set by project-medgemma.yml when xcodegen runs with COHORT_MEDGEMMA=YES).
// The prompt, the JSON schema and every check on the answer live in CohortCore (ModelFacts, LLMExtraction) and
// are unit-tested on Linux; this file only runs the model.

import Foundation
import CohortCore

/// What the app needs from an on-device model.
/// b20: every native call takes a ModelCallTicket and passes the engine's ModelCallGate one at a time (extraction parts,
/// the template designer, the device test). The caller cancels its own ticket (sticky: remembered before the
/// conversation exists, re-sent while the native call keeps running); a waiting ticket never cancels someone else's call.
protocol OnDeviceModel: Sendable {
    var versionTag: String { get }
    /// b17: one document's planned model calls (CohortCore.ModelPlanner): begin → generate per call → finish.
    /// The engine stays loaded between documents (resident); answers are validated and merged by ModelPlanner.apply.
    /// b22 (P2): begin / finish never enter the engine actor (metrics sit in a locked store) — a native call that holds
    /// the actor can no longer stop the queue between records.
    func beginExtraction()
    func generate(_ call: ModelCall, ticket: ModelCallTicket) async throws -> String
    /// Metrics of the calls since `beginExtraction` (load time, memory, token rates, b20 call traces), plus how the
    /// system-prompt prefix was handled ("clone" = KV state of the shared system prompt reused, "fresh" = new conversation per call).
    func finishExtraction(error: (any Error)?) -> (ModelRunMetrics, String)
    /// Load time, memory and token rates of the last run (also after it threw).
    func runMetrics() async -> ModelRunMetrics
    /// Load (if needed) and answer one fixed synthetic prompt; never throws (errors are in the metrics).
    func deviceTest() async -> ModelDeviceTest
    /// b16: one constrained-JSON answer (template designer: field dictionary drafts and change lists). No patient data
    /// is ever passed here. b20: through the same gate, cancellable by its ticket; `onText` gets the answer so far
    /// while it streams in (已列出 n 条).
    func complete(system: String, user: String, schemaJSON: String?, maxTokens: Int, ticket: ModelCallTicket,
                  onText: (@Sendable (String) -> Void)?) async throws -> String
    /// b18: what the running extraction call is doing (waiting / loading / preparing / prefill / generating).
    var monitor: ModelCallMonitor { get }
    /// b20: cancel one call (watchdog timeout, 跳过大模型, suspension, 取消设计). Returns at once; the native call may
    /// come back later — the gate stays closed until it does, and the next call shows 等待上一块结束.
    /// b22 (P2): synchronous and outside the engine actor — the native cancel is sent on its own queue, never awaited.
    func cancelCall(_ ticket: ModelCallTicket)
    /// b20: a designer call holds or waits for the engine (the extraction progress says so).
    var designerBusy: Bool { get }
}

#if COHORT_MEDGEMMA
@preconcurrency import LiteRTLM

/// What one model call reported (Sendable copy of LiteRT-LM's BenchmarkInfo), plus the b20 timings.
struct CallStats: Sendable {
    var prefillTokens = 0, decodeTokens = 0
    var prefillTPS: Double?, decodeTPS: Double?, ttft: Double?
    var createSeconds: Double?
    var runSeconds: Double?
    /// b22: the native part ran on ModelThreadExecutor's threads.
    var onModelThread: Bool?
}

/// Seconds since `t0`.
private func since(_ t0: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - t0
    return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

/// b22 (P2): the run's metrics and flags, shared between the actor and the nonisolated begin / finish / cancel — those
/// never wait for the actor, which a native call may hold.
final class EngineSideState: @unchecked Sendable {
    private let lock = NSLock()
    private var _metrics = ModelRunMetrics()
    private var _prefixMode = "fresh"
    private var _dropBase = false
    private var _reuseOff = false

    var metrics: ModelRunMetrics { lock.lock(); defer { lock.unlock() }; return _metrics }
    func update(_ f: (inout ModelRunMetrics) -> Void) { lock.lock(); f(&_metrics); lock.unlock() }
    func reset(availableMemory: Int64?) {
        lock.lock(); _metrics = ModelRunMetrics(); _metrics.availableMemoryBeforeBytes = availableMemory; lock.unlock()
    }
    var prefixMode: String {
        get { lock.lock(); defer { lock.unlock() }; return _prefixMode }
        set { lock.lock(); _prefixMode = newValue; lock.unlock() }
    }
    var reuseOff: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _reuseOff }
        set { lock.lock(); _reuseOff = newValue; lock.unlock() }
    }
    func requestDropBase() { lock.lock(); _dropBase = true; lock.unlock() }
    /// True once after a drop was requested.
    func takeDropBase() -> Bool { lock.lock(); defer { lock.unlock() }; let v = _dropBase; _dropBase = false; return v }
}

actor MedGemmaEngine: OnDeviceModel {
    nonisolated let versionTag = "medgemma2-e4b-it/litertlm-0.20.1"
    /// KV cache (prompt + answer). The model's context is 8192; 8192 fits a 12 GB device (Google's E4B guidance).
    static let maxTokens = 8192
    /// Answer budget of the device test / template designer calls (b17 extraction calls carry their own 300–600).
    static let maxAnswerTokens = 1_500

    private let modelPath: String
    private var engine: Engine?
    /// b22: metrics + flags outside the actor.
    nonisolated let side = EngineSideState()
    /// b17: one conversation per shared system prompt whose KV state is cloned for each call (LiteRT-LM
    /// Conversation.clone, v0.20.1). b18: off by default (build 13 hung with it on); b20 keeps it off (hang-b15: the
    /// clone takes the same executor lock and saves only ~1.4 s of prefill). The diagnostics switch stays.
    private var base: (key: String, conversation: Conversation)?
    static var prefixReuseEnabled: Bool { UserDefaults.standard.object(forKey: "ca.model.prefixReuse") as? Bool ?? false }

    /// b18 watchdog support (extraction calls only; the designer shows its own phase).
    nonisolated let monitor = ModelCallMonitor()
    /// b20: the one gate every native call passes.
    nonisolated let gate = ModelCallGate()
    nonisolated var designerBusy: Bool { gate.designerBusy }
    /// Drop the engine before the next call (a cancelled call came back late, the runtime threw, memory warning).
    private var resetWhenIdle = false
    private var lastPrefillTPS: Double?

    init(modelPath: String) { self.modelPath = modelPath }

    /// b22 (P3/P4): the old engine must be gone (released on the reaper queue) before a new 4.7 GB one is loaded;
    /// a release that does not finish within EngineHealth.reaperLimit makes the engine unresponsive for this process.
    private func loaded(_ trace: inout ModelCallTrace) async throws -> Engine {
        if let e = engine { return e }
        if !ModelReaper.shared.isIdle {
            monitor.crumb.set(.reaper)
            let t0 = ContinuousClock.now
            let ok = await ModelReaper.shared.waitIdle(timeout: EngineHealth.reaperLimit)
            trace.reaperSeconds = since(t0)
            if !ok { throw ModelUnresponsiveError(step: ModelStep.reaper.rawValue) }
        }
        monitor.crumb.set(.load)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("litertlm-cache").path
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        Self.enableBenchmarks()
        let config = try EngineConfig(modelPath: modelPath, backend: .gpu, maxNumTokens: Self.maxTokens, cacheDir: cache)
        let e = Engine(engineConfig: config)
        let t0 = ContinuousClock.now
        UserDefaults.standard.set(true, forKey: "ca.model.loadInProgress")
        defer { UserDefaults.standard.set(false, forKey: "ca.model.loadInProgress") }
        try await e.initialize()
        let secs = since(t0)
        side.update { $0.loadSeconds = secs }
        engine = e
        return e
    }

    /// Token counts and tokens / s for every conversation (experimental flag in LiteRT-LM 0.20.1).
    private nonisolated static func enableBenchmarks() {
        ExperimentalFlags.optIntoExperimentalAPIs()
        ExperimentalFlags.enableBenchmark = true
    }

    /// b22 (P3): the shared-prompt conversation and the engine are released on the reaper queue, never here.
    private func dropBase() {
        var c = base?.conversation
        base = nil
        ModelReaper.shared.release(&c)
    }

    private func dropEngine() {
        dropBase()
        var e = engine
        engine = nil
        ModelReaper.shared.release(&e)
    }

    /// Drop the engine (memory warning / model deleted): now when no native call runs, otherwise before the next call.
    func unload() {
        dropBase()
        if gate.isBusy { resetWhenIdle = true } else { dropEngine() }
    }

    /// b20: cancel one ticket (sticky; the gate re-sends it while the native call keeps running).
    /// b22 (P2): outside the actor; the base conversation is dropped by the actor at the next call.
    nonisolated func cancelCall(_ ticket: ModelCallTicket) {
        side.reuseOff = true
        side.requestDropBase()
        monitor.crumb.set(.cancel)
        ticket.cancel()
    }

    /// Cancel whatever runs now (memory warning).
    nonisolated func cancelCurrent() { gate.current?.cancel() }

    func runMetrics() -> ModelRunMetrics { side.metrics }

    private nonisolated func beginRun() {
        side.reset(availableMemory: MemoryProbe.available())
    }

    private nonisolated func endRun(error: (any Error)?) {
        let fp = MemoryProbe.footprint()
        side.update { m in
            m.noteMemory(footprint: fp?.current, peak: fp?.peak)
            if let error {
                let message = String(describing: error)
                m.errorMessage = String(message.prefix(300))
                m.errorKind = ModelErrorKind.classify(message + " " + error.localizedDescription, availableMemoryBytes: m.availableMemoryBeforeBytes)
            }
        }
    }

    /// b20: one native call through the gate. Waits for the previous call (等待上一块结束, not counted in any limit),
    /// loads the engine if needed, runs `body`, then opens the gate again and keeps the engine unless the call came back
    /// long after its cancel or the runtime threw. Every call leaves a trace in the run's metrics.
    /// b22: no GPU work while the app is in the background (waits holding the gate); loading and the native body run
    /// on ModelThreadExecutor (P3); native objects are released on the reaper queue; each step leaves a breadcrumb.
    private func gated<T: Sendable>(_ ticket: ModelCallTicket, watch: Bool,
                                    _ body: @Sendable (Engine) async throws -> (T, CallStats)) async throws -> (T, CallStats) {
        var trace = ModelCallTrace(kind: ticket.kind)
        trace.designerBusy = ticket.kind != .design && gate.designerBusy
        if watch { monitor.set(.waitingForEngine) }
        monitor.crumb.set(.gate)
        do {
            trace.queueSeconds = try await gate.acquire(ticket)
        } catch let stuck as ModelGateStuckError {
            // The call ahead was cancelled long ago and is still not back: skip this one; reset once that one is back.
            trace.queueSeconds = stuck.waited
            trace.outcome = "busy"
            resetWhenIdle = true
            let t = trace
            side.update { $0.addTrace(t) }
            throw ModelBusyError()
        } catch {
            trace.outcome = "cancelled"
            trace.cancelled = true
            let t = trace
            side.update { $0.addTrace(t) }
            throw error
        }
        if side.takeDropBase() { dropBase() }
        if resetWhenIdle { dropEngine(); resetWhenIdle = false }
        if AppActivity.shared.isBackground && !ticket.isCancelled {
            if watch { monitor.set(.waitingForeground) }
            monitor.crumb.set(.foreground)
            while AppActivity.shared.isBackground && !ticket.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        if watch { monitor.set(engine == nil ? .loading : .preparing) }
        var failure: (any Error)?
        var result: (T, CallStats)?
        do {
            if ticket.isCancelled { throw CancellationError() }
            let hadEngine = engine != nil
            var tr = trace
            let r: (T, CallStats) = try await withTaskExecutorPreference(ModelThreadExecutor.shared) {
                let e = try await self.loaded(&tr)
                if ticket.isCancelled { throw CancellationError() }
                if watch { self.monitor.set(.preparing) }
                return try await body(e)
            }
            trace = tr
            if !hadEngine { trace.loadSeconds = side.metrics.loadSeconds }
            result = r
        } catch {
            failure = error
        }
        let released = gate.release(ticket, error: failure)
        if gate.current == nil { monitor.crumb.set(nil) }
        trace.cancelled = ticket.isCancelled
        trace.stopSeconds = released.stopSeconds
        trace.cancelResends = ticket.resendCount
        trace.createSeconds = result?.1.createSeconds
        trace.runSeconds = result?.1.runSeconds
        trace.onModelThread = result?.1.onModelThread
        if released.reset {
            // Before the next waiter runs on this actor: the next call loads a fresh engine (once the old one is gone).
            trace.reset = true
            dropEngine()
        }
        trace.outcome = ticket.isCancelled ? "cancelled" : (failure == nil ? "ok" : "error")
        let t = trace
        side.update { $0.addTrace(t) }
        if let failure { throw failure }
        if ticket.isCancelled { throw CancellationError() }    // answered after the caller gave up: discarded
        return result!
    }

    func deviceTest() async -> ModelDeviceTest {
        beginRun()
        var preview = "", answerSeconds: Double?
        let ticket = ModelCallTicket(kind: .deviceTest)
        let monitor = self.monitor
        do {
            let t0 = ContinuousClock.now
            let (a, st) = try await gated(ticket, watch: false) { e in
                try await Self.run(e, system: "You extract laboratory results from synthetic test reports. Answer with JSON only.",
                                   user: ModelDeviceTest.syntheticPrompt, schemaJSON: nil, maxTokens: 256, ticket: ticket, monitor: nil,
                                   crumb: monitor.crumb, prefillTPS: nil, onText: nil)
            }
            note(st)
            answerSeconds = since(t0)
            preview = String(a.prefix(160))
            endRun(error: nil)
        } catch {
            endRun(error: error)
        }
        return ModelDeviceTest(deviceModel: MemoryProbe.deviceModel, physicalMemoryBytes: Int64(ProcessInfo.processInfo.physicalMemory),
                               modelFileBytes: 0, runtime: "litertlm-0.20.1", metrics: side.metrics, answerSeconds: answerSeconds, answerPreview: preview)
    }

    private nonisolated func note(_ st: CallStats) {
        let fp = MemoryProbe.footprint()
        side.update { m in
            m.addCall(prefillTokens: st.prefillTokens, prefillTokensPerSecond: st.prefillTPS, decodeTokens: st.decodeTokens,
                      decodeTokensPerSecond: st.decodeTPS, timeToFirstToken: st.ttft)
            m.noteMemory(footprint: fp?.current, peak: fp?.peak)
        }
    }

    /// Token counts of one call: the runtime benchmark when available, else the conversation's KV-cache size.
    private nonisolated static func stats(_ conv: Conversation) -> CallStats {
        if let b = try? conv.getBenchmarkInfo() {
            return CallStats(prefillTokens: b.lastPrefillTokenCount, decodeTokens: b.lastDecodeTokenCount,
                             prefillTPS: b.lastPrefillTokensPerSecond, decodeTPS: b.lastDecodeTokensPerSecond, ttft: b.timeToFirstTokenInSecond)
        }
        return CallStats(prefillTokens: (try? conv.getTokenCount()) ?? 0)
    }

    /// Ask on one conversation: sticky cancel (the ticket is attached before the native task exists and re-sends its
    /// cancel every 0.75 s while the call runs), stream when `onText` wants the answer as it comes.
    /// b22 (P2): the native cancel is sent on its own queue and never awaited.
    private nonisolated static func send(_ conv: Conversation, user: String, maxTokens: Int, format: ResponseFormat?, ticket: ModelCallTicket,
                                         onText: (@Sendable (String) -> Void)?) async throws -> String {
        guard ticket.attach({ ModelReaper.shared.cancelQueue.async { try? conv.cancel() } }) else { throw CancellationError() }
        let pump = ticket.keepCancelling()
        defer { pump.cancel() }
        if let onText {
            var text = ""
            for try await chunk in conv.sendMessageStream(Message(user), maxOutputTokens: maxTokens, responseFormat: format) {
                text += chunk.toString
                onText(text)
            }
            if ticket.isCancelled { throw CancellationError() }
            return text
        }
        let r = try await conv.sendMessage(Message(user), maxOutputTokens: maxTokens, responseFormat: format)
        return r.toString
    }

    /// Builds every LiteRT-LM value (config, sampler, response format, messages) inside one nonisolated call, so
    /// nothing non-Sendable crosses from this actor to the engine (Swift 6 strict concurrency).
    /// Constrained JSON decoding first; if the runtime / model refuses the schema, ask without it (the answer is
    /// validated by ModelFacts / LLMExtraction either way). A cancelled call never falls back to another request.
    private nonisolated static func run(_ e: Engine, system: String, user: String, schemaJSON: String?, maxTokens: Int,
                                        ticket: ModelCallTicket, monitor: ModelCallMonitor?, crumb: ModelBreadcrumb, prefillTPS: Double?,
                                        onText: (@Sendable (String) -> Void)?) async throws -> (String, CallStats) {
        let chars = system.count + user.count
        if let schemaJSON {
            do {
                monitor?.set(.preparing)
                crumb.set(.create)
                let t0 = ContinuousClock.now
                let config = ConversationConfig(systemMessage: Message(system),
                                                samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                                thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0),
                                                enableResponseFormat: true)
                let conv = try await e.createConversation(with: config)
                let onThread = ModelThreadExecutor.isCurrent
                let format = try ResponseFormat.json(schema: schemaJSON)
                let created = since(t0)
                monitor?.set(.prefill, promptCharacters: chars, prefillTokensPerSecond: prefillTPS)
                crumb.set(.send)
                let t1 = ContinuousClock.now
                let answer = try await send(conv, user: user, maxTokens: maxTokens, format: format, ticket: ticket, onText: onText)
                var st = stats(conv)
                st.createSeconds = created
                st.runSeconds = since(t1)
                st.onModelThread = onThread
                return (answer, st)
            } catch {
                if ticket.isCancelled { throw error }
                // fall through to the unconstrained request
            }
        }
        monitor?.set(.preparing)
        crumb.set(.create)
        let t0 = ContinuousClock.now
        let config = ConversationConfig(systemMessage: Message(system),
                                        samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                        thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0))
        let conv = try await e.createConversation(with: config)
        let onThread = ModelThreadExecutor.isCurrent
        let created = since(t0)
        monitor?.set(.prefill, promptCharacters: chars, prefillTokensPerSecond: prefillTPS)
        crumb.set(.send)
        let t1 = ContinuousClock.now
        let answer = try await send(conv, user: user, maxTokens: maxTokens, format: nil, ticket: ticket, onText: onText)
        var st = stats(conv)
        st.createSeconds = created
        st.runSeconds = since(t1)
        st.onModelThread = onThread
        return (answer, st)
    }

    func complete(system: String, user: String, schemaJSON: String?, maxTokens: Int, ticket: ModelCallTicket,
                  onText: (@Sendable (String) -> Void)?) async throws -> String {
        beginRun()
        let crumb = monitor.crumb
        do {
            // Prompt + answer must fit the 8192-token context.
            let cap = min(maxTokens, Self.maxTokens - 1_500)
            let (answer, st) = try await gated(ticket, watch: false) { e in
                try await Self.run(e, system: system, user: user, schemaJSON: schemaJSON, maxTokens: cap, ticket: ticket, monitor: nil,
                                   crumb: crumb, prefillTPS: nil, onText: onText)
            }
            note(st)
            endRun(error: nil)
            return answer
        } catch {
            endRun(error: error)
            throw error
        }
    }

    /// b22: outside the actor (P2).
    nonisolated func beginExtraction() {
        beginRun()
        side.prefixMode = "fresh"
    }

    /// b22: outside the actor (P2); the base conversation is dropped (on the reaper queue) at the next call.
    nonisolated func finishExtraction(error: (any Error)?) -> (ModelRunMetrics, String) {
        endRun(error: error)
        side.requestDropBase()
        return (side.metrics, side.prefixMode)
    }

    func generate(_ call: ModelCall, ticket: ModelCallTicket) async throws -> String {
        let key = (call.schemaJSON == nil ? "u|" : "c|") + call.system
        if side.takeDropBase() { dropBase() }
        let reuse = Self.prefixReuseEnabled && !side.reuseOff
        let tps = lastPrefillTPS
        let monitor = self.monitor
        let r: ReuseResult
        do {
            let out = try await gated(ticket, watch: true) { [base] e in
                let baseConversation = reuse && base?.key == key ? base?.conversation : nil
                let res = try await Self.runReusing(e, base: baseConversation, reuse: reuse, system: call.system, user: call.user,
                                                    schemaJSON: call.schemaJSON, maxTokens: call.maxTokens, ticket: ticket, monitor: monitor,
                                                    prefillTPS: tps)
                return (res, res.stats)
            }
            r = out.0
        } catch {
            if ticket.isCancelled || !(error is CancellationError) { side.reuseOff = true }
            if ticket.isCancelled { dropBase() }
            throw error    // the guard clears the monitor (a late return must not clear the next call's phase)
        }
        if base?.key != key || !reuse { dropBase() }         // only the current step's base stays in memory
        if let t = r.stats.prefillTPS, t > 0 { lastPrefillTPS = t }
        if let b = r.newBase { base = (key, b) }
        if r.cloned { side.prefixMode = "clone" }
        note(r.stats)
        return r.answer
    }

    /// Carries the base conversation back into the actor (only ever used from it; never shared).
    struct ReuseResult: @unchecked Sendable { var answer: String; var stats: CallStats; var newBase: Conversation?; var cloned: Bool }

    /// Clone the base conversation of this system prompt (created on first use) and ask on the clone, so the base
    /// keeps only the system prompt. Any failure of the clone path falls back to the b16 path (fresh conversation,
    /// constrained JSON first, then unconstrained).
    private nonisolated static func runReusing(_ e: Engine, base: Conversation?, reuse: Bool, system: String, user: String,
                                               schemaJSON: String?, maxTokens: Int, ticket: ModelCallTicket, monitor: ModelCallMonitor,
                                               prefillTPS: Double?) async throws -> ReuseResult {
        if reuse, let schemaJSON {
            do {
                monitor.set(.preparing)
                monitor.crumb.set(.create)
                let t0 = ContinuousClock.now
                let b: Conversation
                if let base { b = base } else {
                    let config = ConversationConfig(systemMessage: Message(system),
                                                    samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                                    thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0),
                                                    enableResponseFormat: true)
                    b = try await e.createConversation(with: config)
                }
                let conv = try b.clone()
                let onThread = ModelThreadExecutor.isCurrent
                let format = try ResponseFormat.json(schema: schemaJSON)
                let created = since(t0)
                monitor.set(.prefill, promptCharacters: user.count, prefillTokensPerSecond: prefillTPS)
                monitor.crumb.set(.send)
                let t1 = ContinuousClock.now
                let answer = try await send(conv, user: user, maxTokens: maxTokens, format: format, ticket: ticket, onText: nil)
                var st = stats(conv)
                st.createSeconds = created
                st.runSeconds = since(t1)
                st.onModelThread = onThread
                return ReuseResult(answer: answer, stats: st, newBase: b, cloned: true)
            } catch {
                if ticket.isCancelled { throw error }
                // fall through to a fresh conversation
            }
        }
        let (answer, st) = try await run(e, system: system, user: user, schemaJSON: schemaJSON, maxTokens: maxTokens,
                                         ticket: ticket, monitor: monitor, crumb: monitor.crumb, prefillTPS: prefillTPS, onText: nil)
        return ReuseResult(answer: answer, stats: st, newBase: nil, cloned: false)
    }
}
#endif
