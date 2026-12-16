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
protocol OnDeviceModel: Sendable {
    var versionTag: String { get }
    /// b17: one document's planned model calls (CohortCore.ModelPlanner): begin → generate per call → finish.
    /// The engine stays loaded between documents (resident); answers are validated and merged by ModelPlanner.apply.
    func beginExtraction() async
    func generate(_ call: ModelCall) async throws -> String
    /// Metrics of the calls since `beginExtraction` (load time, memory, token rates), plus how the system-prompt
    /// prefix was handled ("clone" = KV state of the shared system prompt reused, "fresh" = new conversation per call).
    func finishExtraction(error: (any Error)?) async -> (ModelRunMetrics, String)
    /// Load time, memory and token rates of the last run (also after it threw).
    func runMetrics() async -> ModelRunMetrics
    /// Load (if needed) and answer one fixed synthetic prompt; never throws (errors are in the metrics).
    func deviceTest() async -> ModelDeviceTest
    /// b16: one constrained-JSON answer (template designer: field dictionary drafts and change lists). No patient data
    /// is ever passed here.
    func complete(system: String, user: String, schemaJSON: String?, maxTokens: Int) async throws -> String
}

#if COHORT_MEDGEMMA
@preconcurrency import LiteRTLM

/// What one model call reported (Sendable copy of LiteRT-LM's BenchmarkInfo).
struct CallStats: Sendable {
    var prefillTokens = 0, decodeTokens = 0
    var prefillTPS: Double?, decodeTPS: Double?, ttft: Double?
}

actor MedGemmaEngine: OnDeviceModel {
    nonisolated let versionTag = "medgemma2-e4b-it/litertlm-0.20.1"
    /// KV cache (prompt + answer). The model's context is 8192; 8192 fits a 12 GB device (Google's E4B guidance).
    static let maxTokens = 8192
    /// Answer budget of the device test / template designer calls (b17 extraction calls carry their own 300–600).
    static let maxAnswerTokens = 1_500

    private let modelPath: String
    private var engine: Engine?
    private var metrics = ModelRunMetrics()
    /// b17: one conversation per shared system prompt whose KV state is cloned for each call (LiteRT-LM
    /// Conversation.clone, v0.20.1), so the system prompt is not prefilled again. Only the current step's base is
    /// kept (KV memory); dropped at the end of a document. Off with UserDefaults "ca.model.prefixReuse" = false.
    private var base: (key: String, conversation: Conversation)?
    private var prefixMode = "fresh"
    static var prefixReuseEnabled: Bool { UserDefaults.standard.object(forKey: "ca.model.prefixReuse") as? Bool ?? true }

    init(modelPath: String) { self.modelPath = modelPath }

    private func loaded() async throws -> Engine {
        if let e = engine { return e }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("litertlm-cache").path
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        Self.enableBenchmarks()
        let config = try EngineConfig(modelPath: modelPath, backend: .gpu, maxNumTokens: Self.maxTokens, cacheDir: cache)
        let e = Engine(engineConfig: config)
        let clock = ContinuousClock()
        let t0 = clock.now
        UserDefaults.standard.set(true, forKey: "ca.model.loadInProgress")
        defer { UserDefaults.standard.set(false, forKey: "ca.model.loadInProgress") }
        try await e.initialize()
        let d = clock.now - t0
        metrics.loadSeconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        engine = e
        return e
    }

    /// Token counts and tokens / s for every conversation (experimental flag in LiteRT-LM 0.20.1).
    private nonisolated static func enableBenchmarks() {
        ExperimentalFlags.optIntoExperimentalAPIs()
        ExperimentalFlags.enableBenchmark = true
    }

    /// Drop the engine (memory warning / model deleted).
    func unload() { base = nil; engine = nil }

    func runMetrics() -> ModelRunMetrics { metrics }

    private func beginRun() {
        metrics = ModelRunMetrics()
        metrics.availableMemoryBeforeBytes = MemoryProbe.available()
    }

    private func endRun(error: (any Error)?) {
        let fp = MemoryProbe.footprint()
        metrics.noteMemory(footprint: fp?.current, peak: fp?.peak)
        if let error {
            let message = String(describing: error)
            metrics.errorMessage = String(message.prefix(300))
            metrics.errorKind = ModelErrorKind.classify(message + " " + error.localizedDescription, availableMemoryBytes: metrics.availableMemoryBeforeBytes)
        }
    }

    private func ask(system: String, user: String, schema: [String: Any]?, maxTokens: Int = MedGemmaEngine.maxAnswerTokens) async throws -> String {
        let schemaJSON = schema.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        return try await ask(system: system, user: user, schemaJSON: schemaJSON, maxTokens: maxTokens)
    }

    private func ask(system: String, user: String, schemaJSON: String?, maxTokens: Int) async throws -> String {
        let e = try await loaded()
        let (answer, stats) = try await Self.run(e, system: system, user: user, schemaJSON: schemaJSON, maxTokens: maxTokens)
        metrics.addCall(prefillTokens: stats.prefillTokens, prefillTokensPerSecond: stats.prefillTPS, decodeTokens: stats.decodeTokens,
                        decodeTokensPerSecond: stats.decodeTPS, timeToFirstToken: stats.ttft)
        let fp = MemoryProbe.footprint()
        metrics.noteMemory(footprint: fp?.current, peak: fp?.peak)
        return answer
    }

    func deviceTest() async -> ModelDeviceTest {
        beginRun()
        let clock = ContinuousClock()
        var preview = "", answerSeconds: Double?
        do {
            _ = try await loaded()
            let t0 = clock.now
            let a = try await ask(system: "You extract laboratory results from synthetic test reports. Answer with JSON only.",
                                  user: ModelDeviceTest.syntheticPrompt, schema: nil, maxTokens: 256)
            let d = clock.now - t0
            answerSeconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
            preview = String(a.prefix(160))
            endRun(error: nil)
        } catch {
            endRun(error: error)
        }
        return ModelDeviceTest(deviceModel: MemoryProbe.deviceModel, physicalMemoryBytes: Int64(ProcessInfo.processInfo.physicalMemory),
                               modelFileBytes: 0, runtime: "litertlm-0.20.1", metrics: metrics, answerSeconds: answerSeconds, answerPreview: preview)
    }

    /// Token counts of one call: the runtime benchmark when available, else the conversation's KV-cache size.
    private nonisolated static func stats(_ conv: Conversation) -> CallStats {
        if let b = try? conv.getBenchmarkInfo() {
            return CallStats(prefillTokens: b.lastPrefillTokenCount, decodeTokens: b.lastDecodeTokenCount,
                             prefillTPS: b.lastPrefillTokensPerSecond, decodeTPS: b.lastDecodeTokensPerSecond, ttft: b.timeToFirstTokenInSecond)
        }
        return CallStats(prefillTokens: (try? conv.getTokenCount()) ?? 0)
    }

    /// Builds every LiteRT-LM value (config, sampler, response format, messages) inside one nonisolated call, so
    /// nothing non-Sendable crosses from this actor to the engine (Swift 6 strict concurrency).
    /// Constrained JSON decoding first; if the runtime / model refuses the schema, ask without it (the answer is
    /// validated by ModelFacts / LLMExtraction either way).
    private nonisolated static func run(_ e: Engine, system: String, user: String, schemaJSON: String?, maxTokens: Int) async throws -> (String, CallStats) {
        if let schemaJSON {
            do {
                let config = ConversationConfig(systemMessage: Message(system),
                                                samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                                thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0),
                                                enableResponseFormat: true)
                let conv = try await e.createConversation(with: config)
                let format = try ResponseFormat.json(schema: schemaJSON)
                let r = try await conv.sendMessage(Message(user), maxOutputTokens: maxTokens, responseFormat: format)
                return (r.toString, stats(conv))
            } catch {
                // fall through to the unconstrained request
            }
        }
        let config = ConversationConfig(systemMessage: Message(system),
                                        samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                        thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0))
        let conv = try await e.createConversation(with: config)
        let r = try await conv.sendMessage(Message(user), maxOutputTokens: maxTokens)
        return (r.toString, stats(conv))
    }

    func complete(system: String, user: String, schemaJSON: String?, maxTokens: Int) async throws -> String {
        beginRun()
        do {
            // Prompt + answer must fit the 8192-token context.
            let answer = try await ask(system: system, user: user, schemaJSON: schemaJSON, maxTokens: min(maxTokens, Self.maxTokens - 1_500))
            endRun(error: nil)
            return answer
        } catch {
            endRun(error: error)
            throw error
        }
    }

    func beginExtraction() {
        beginRun()
        prefixMode = "fresh"
    }

    func finishExtraction(error: (any Error)?) -> (ModelRunMetrics, String) {
        endRun(error: error)
        base = nil
        return (metrics, prefixMode)
    }

    func generate(_ call: ModelCall) async throws -> String {
        let e = try await loaded()
        let key = (call.schemaJSON == nil ? "u|" : "c|") + call.system
        let reuse = Self.prefixReuseEnabled
        let current = reuse && base?.key == key ? base?.conversation : nil
        if base?.key != key { base = nil }         // only the current step's base stays in memory
        let r = try await Self.runReusing(e, base: current, reuse: reuse, system: call.system, user: call.user,
                                          schemaJSON: call.schemaJSON, maxTokens: call.maxTokens)
        if let b = r.newBase { base = (key, b) }
        if r.cloned { prefixMode = "clone" }
        metrics.addCall(prefillTokens: r.stats.prefillTokens, prefillTokensPerSecond: r.stats.prefillTPS, decodeTokens: r.stats.decodeTokens,
                        decodeTokensPerSecond: r.stats.decodeTPS, timeToFirstToken: r.stats.ttft)
        let fp = MemoryProbe.footprint()
        metrics.noteMemory(footprint: fp?.current, peak: fp?.peak)
        return r.answer
    }

    /// Carries the base conversation back into the actor (only ever used from it; never shared).
    struct ReuseResult: @unchecked Sendable { var answer: String; var stats: CallStats; var newBase: Conversation?; var cloned: Bool }

    /// Clone the base conversation of this system prompt (created on first use) and ask on the clone, so the base
    /// keeps only the system prompt. Any failure of the clone path falls back to the b16 path (fresh conversation,
    /// constrained JSON first, then unconstrained).
    private nonisolated static func runReusing(_ e: Engine, base: Conversation?, reuse: Bool, system: String, user: String,
                                               schemaJSON: String?, maxTokens: Int) async throws -> ReuseResult {
        if reuse, let schemaJSON {
            do {
                let b: Conversation
                if let base { b = base } else {
                    let config = ConversationConfig(systemMessage: Message(system),
                                                    samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                                    thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0),
                                                    enableResponseFormat: true)
                    b = try await e.createConversation(with: config)
                }
                let conv = try b.clone()
                let format = try ResponseFormat.json(schema: schemaJSON)
                let r = try await conv.sendMessage(Message(user), maxOutputTokens: maxTokens, responseFormat: format)
                return ReuseResult(answer: r.toString, stats: stats(conv), newBase: b, cloned: true)
            } catch {
                // fall through to a fresh conversation
            }
        }
        let (answer, st) = try await run(e, system: system, user: user, schemaJSON: schemaJSON, maxTokens: maxTokens)
        return ReuseResult(answer: answer, stats: st, newBase: nil, cloned: false)
    }
}
#endif
