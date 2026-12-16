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
    /// Rule output in, rule output + model facts / corrections / field values out (all pending review).
    func extractFacts(_ input: ExtractionInput, ruleOutput: ExtractionOutput, projectId: String,
                      dictionary: LabDictionary) async throws -> ExtractionOutput
    /// Load time, memory and token rates of the last `extractFacts` call (also after it threw).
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
    /// Document characters per prompt. CJK text is about one token per character, so a page chunk stays
    /// well inside the context together with the instructions and a 1 500-token answer.
    static let chunkChars = 4_500
    static let maxAnswerTokens = 1_500

    private let modelPath: String
    private var engine: Engine?
    private var metrics = ModelRunMetrics()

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
    func unload() { engine = nil }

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

    func extractFacts(_ input: ExtractionInput, ruleOutput: ExtractionOutput, projectId: String,
                      dictionary: LabDictionary) async throws -> ExtractionOutput {
        beginRun()
        do {
            let out = try await extractFactsBody(input, ruleOutput: ruleOutput, projectId: projectId, dictionary: dictionary)
            endRun(error: nil)
            return out
        } catch {
            endRun(error: error)
            throw error
        }
    }

    private func extractFactsBody(_ input: ExtractionInput, ruleOutput: ExtractionOutput, projectId: String,
                                  dictionary: LabDictionary) async throws -> ExtractionOutput {
        var out = ruleOutput
        let version = versionTag
        // 1. Facts + lab corrections, page chunk by page chunk.
        for chunk in Self.chunks(input.pages, maxChars: Self.chunkChars) {
            let pagesInChunk = Set(chunk.map(\.page))
            let labs = out.labs.filter { pagesInChunk.contains($0.sourcePage ?? 1) && $0.reviewStatus == .pending }
            let p = ModelFacts.prompt(pages: chunk, labs: labs, maxChars: Self.chunkChars + 200)
            let answer = try await ask(system: p.system, user: p.user, schema: ModelFacts.jsonSchema)
            let r = ModelFacts.parse(answer, pages: chunk, labs: labs, ruleEvents: out.events, patientId: input.patientId,
                                     documentId: input.documentId, modelVersion: version, dictionary: dictionary)
            ModelFacts.merge(r, into: &out)
        }
        // 2. Research fields from the project dictionary (whole document, truncated to one chunk).
        if !input.fields.isEmpty {
            let p = LLMExtraction.prompt(fields: input.fields, pages: input.pages, maxChars: Self.chunkChars)
            let answer = try await ask(system: p.system, user: p.user, schema: nil)
            let source = input.pages.map(\.text).joined(separator: "\n")
            for c in LLMExtraction.parse(answer, fields: input.fields, sourceText: source) {
                out.fieldValues.append(FieldValue(projectId: projectId, patientId: input.patientId, fieldKey: c.fieldKey, value: c.value,
                                                  missing: c.missing, origin: .extracted, sourceDocumentId: input.documentId,
                                                  confidence: c.confidence, reviewStatus: .pending, updatedBy: version))
            }
        }
        out.engine = "\(ruleOutput.engine)+\(version)"
        return out
    }

    /// Consecutive pages up to `maxChars` (a longer single page is its own chunk; the prompt truncates it).
    static func chunks(_ pages: [PageText], maxChars: Int) -> [[PageText]] {
        var out: [[PageText]] = [], cur: [PageText] = [], n = 0
        for p in pages {
            let c = p.text.count
            if !cur.isEmpty, n + c > maxChars { out.append(cur); cur = []; n = 0 }
            cur.append(p); n += c
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
#endif
