// OiOi Cohort Atlas · MedGemma 2 E4B adapter (LiteRT-LM Swift API).
// Verified 2026-12-12: Google publishes an official Swift package at github.com/google-ai-edge/LiteRT-LM
// (product "LiteRTLM", prebuilt CLiteRTLM xcframework, v0.20.1; README marks Swift "Early Preview"), and a
// pre-converted MedGemma 2 E4B .litertlm on Hugging Face (litert-community/medgemma-2-e4b-it-litert-lm, gated).
//
// Compiled only with the COHORT_MEDGEMMA flag (Config/App.xcconfig) and the LiteRTLM package (project.yml),
// so the default build and CI never depend on the binary framework.
//
// TODO(medgemma): before enabling —
//   1. build with the package on a real ≥12 GB device; check the API below against the pinned version
//      (EngineConfig / Engine / ConversationConfig / SamplerConfig / Message signatures from the Swift guide);
//   2. measure load time, peak memory and tokens/s; keep maxNumTokens within memory;
//   3. evaluate field-level accuracy on the 20–30 de-identified reports (proposal W1) before turning it on by default;
//   4. consider ThinkingConfig(enableThinking: false) to keep answers short.

#if COHORT_MEDGEMMA
import Foundation
import LiteRTLM
import CohortCore

actor MedGemmaEngine: ExtractionEngine {
    nonisolated let engineId = "medgemma2-e4b"
    nonisolated let version = "litertlm-0.20.1"
    private let modelPath: String
    private var engine: Engine?

    init(modelPath: String) { self.modelPath = modelPath }

    private func loaded() async throws -> Engine {
        if let e = engine { return e }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("litertlm-cache").path
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let config = try EngineConfig(modelPath: modelPath, backend: .gpu, maxNumTokens: 8192, cacheDir: cache)
        let e = Engine(engineConfig: config)
        try await e.initialize()
        engine = e
        return e
    }

    func extract(_ input: ExtractionInput, projectId: String) async throws -> ExtractionOutput {
        guard !input.fields.isEmpty else { return ExtractionOutput(engine: "\(engineId)-\(version)") }
        let e = try await loaded()
        let prompt = LLMExtraction.prompt(fields: input.fields, pages: input.pages)
        let sampler = try SamplerConfig(topK: 1, topP: 1.0, temperature: 0.0)
        let conversation = try await e.createConversation(with: ConversationConfig(systemMessage: Message(prompt.system), samplerConfig: sampler))
        let response = try await conversation.sendMessage(Message(prompt.user))
        let source = input.pages.map(\.text).joined(separator: "\n")
        let candidates = LLMExtraction.parse(response.toString, fields: input.fields, sourceText: source)
        let values = candidates.map { c in
            FieldValue(projectId: projectId, patientId: input.patientId, fieldKey: c.fieldKey, value: c.value, missing: c.missing,
                       origin: .extracted, sourceDocumentId: input.documentId, confidence: c.confidence,
                       reviewStatus: .pending, updatedBy: "\(engineId)-\(version)")
        }
        return ExtractionOutput(fieldValues: values, engine: "\(engineId)-\(version)")
    }
}
#endif
