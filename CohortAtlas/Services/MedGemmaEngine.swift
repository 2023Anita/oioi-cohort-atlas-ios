// OiOi Cohort Atlas · MedGemma 2 E4B on device (Google LiteRT-LM Swift API).
//
// Integration path (verified 2026-12-13 against google-ai-edge/LiteRT-LM v0.20.1, swift/ sources + Package.swift):
//   SwiftPM package https://github.com/google-ai-edge/LiteRT-LM, product "LiteRTLM" (Swift wrapper over the prebuilt
//   CLiteRTLM.xcframework: ios-arm64 + ios-arm64-simulator, min iOS 15; Swift API marked "Early Preview").
//   Engine(EngineConfig(modelPath:backend:.gpu,maxNumTokens:cacheDir:)) → initialize() → createConversation(with:
//   ConversationConfig(systemMessage:samplerConfig:enableResponseFormat:)) → sendMessage(_:maxOutputTokens:
//   responseFormat: .json(schema:)) → Message.toString.
// Model: litert-community/medgemma-2-e4b-it-litert-lm (gated, HAI-DEF terms, ≈ 4.69 GB, context 8192) — downloaded
// by the user with their own Hugging Face token (ModelManager), never bundled.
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
}

#if COHORT_MEDGEMMA
import LiteRTLM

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

    init(modelPath: String) { self.modelPath = modelPath }

    private func loaded() async throws -> Engine {
        if let e = engine { return e }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("litertlm-cache").path
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let config = try EngineConfig(modelPath: modelPath, backend: .gpu, maxNumTokens: Self.maxTokens, cacheDir: cache)
        let e = Engine(engineConfig: config)
        try await e.initialize()
        engine = e
        return e
    }

    /// Drop the engine (memory warning / model deleted).
    func unload() { engine = nil }

    private func ask(system: String, user: String, schema: [String: Any]?) async throws -> String {
        let e = try await loaded()
        let schemaJSON = schema.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        return try await Self.run(e, system: system, user: user, schemaJSON: schemaJSON, maxTokens: Self.maxAnswerTokens)
    }

    /// Builds every LiteRT-LM value (config, sampler, response format, messages) inside one nonisolated call, so
    /// nothing non-Sendable crosses from this actor to the engine (Swift 6 strict concurrency).
    /// Constrained JSON decoding first; if the runtime / model refuses the schema, ask without it (the answer is
    /// validated by ModelFacts / LLMExtraction either way).
    private nonisolated static func run(_ e: Engine, system: String, user: String, schemaJSON: String?, maxTokens: Int) async throws -> String {
        if let schemaJSON {
            do {
                let config = ConversationConfig(systemMessage: Message(system),
                                                samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                                thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0),
                                                enableResponseFormat: true)
                let conv = try await e.createConversation(with: config)
                let format = try ResponseFormat.json(schema: schemaJSON)
                let r = try await conv.sendMessage(Message(user), maxOutputTokens: maxTokens, responseFormat: format)
                return r.toString
            } catch {
                // fall through to the unconstrained request
            }
        }
        let config = ConversationConfig(systemMessage: Message(system),
                                        samplerConfig: try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0),
                                        thinkingConfig: ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0))
        let conv = try await e.createConversation(with: config)
        let r = try await conv.sendMessage(Message(user), maxOutputTokens: maxTokens)
        return r.toString
    }

    func extractFacts(_ input: ExtractionInput, ruleOutput: ExtractionOutput, projectId: String,
                      dictionary: LabDictionary) async throws -> ExtractionOutput
}

#if COHORT_MEDGEMMA
import LiteRTLM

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

    init(modelPath: String) { self.modelPath = modelPath }

    private func loaded() async throws -> Engine {
        if let e = engine { return e }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("litertlm-cache").path
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let config = try EngineConfig(modelPath: modelPath, backend: .gpu, maxNumTokens: Self.maxTokens, cacheDir: cache)
        let e = Engine(engineConfig: config)
        try await e.initialize()
        engine = e
        return e
    }

    /// Drop the engine (memory warning / model deleted).
    func unload() { engine = nil }

    private func ask(system: String, user: String, schema: [String: Any]?) async throws -> String {
        let e = try await loaded()
        let sampler = try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0)
        // Constrained JSON decoding first; if this runtime / model refuses the schema, ask without it (the answer is
        // validated either way).
        if let schema {
            do {
                let conv = try await e.createConversation(with: ConversationConfig(systemMessage: Message(system), samplerConfig: sampler,
                                                                                   thinkingConfig: Self.noThinking, enableResponseFormat: true))
                let r = try await conv.sendMessage(Message(user), maxOutputTokens: Self.maxAnswerTokens,
                                                   responseFormat: try ResponseFormat.json(schema: schema))
                return r.toString
            } catch {
                // fall through
            }
        }
        let conv = try await e.createConversation(with: ConversationConfig(systemMessage: Message(system), samplerConfig: sampler,
                                                                           thinkingConfig: Self.noThinking))
        return try await conv.sendMessage(Message(user), maxOutputTokens: Self.maxAnswerTokens).toString
    }

    func extractFacts(_ input: ExtractionInput, ruleOutput: ExtractionOutput, projectId: String,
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
