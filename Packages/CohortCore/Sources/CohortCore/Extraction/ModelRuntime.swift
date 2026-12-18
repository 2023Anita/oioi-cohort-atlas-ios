// OiOi Cohort Atlas · on-device model: download plan (mirrors, multi-part files, SHA-256) and run metrics.
//
// Distribution (HAI-DEF Terms of Use §3.1 allows redistribution with the §3.2 use restrictions as enforceable in-app
// terms, a copy of the agreement and the NOTICE text): the app reads `model-distribution.json` (bundled; optionally
// replaced by a newer copy from `configUpdateURL` that names the same model and hashes). The model file is served
// unmodified, split into parts below 2 GB; each part is checked with SHA-256 before it is joined. Mirrors are tried
// in order; a failed or corrupt part moves on to the next mirror, a partial part resumes with an HTTP Range request.
//
// Metrics: load time, memory and tokens / s of every model run, stored on the extraction run and exported in the
// evaluation CSV; `ModelErrorKind` turns a load failure into a sentence a doctor can act on.

import Foundation

// MARK: - Distribution config

public struct ModelDistribution: Codable, Sendable, Equatable {
    public struct Part: Codable, Sendable, Equatable {
        /// File name on the mirror ("medgemma-2-e4b-it.litertlm.part01").
        public var name: String
        public var bytes: Int64
        /// Lower-case hex SHA-256 of this part.
        public var sha256: String
        public init(name: String, bytes: Int64, sha256: String) { self.name = name; self.bytes = bytes; self.sha256 = sha256 }
    }
    public struct Mirror: Codable, Sendable, Equatable {
        public var name: String
        /// Directory URL; a part's URL is baseURL + part name.
        public var baseURL: String
        /// Direct URL of the whole file, for a mirror that serves it unsplit (e.g. a ModelScope "resolve" link);
        /// used when the config lists a single part.
        public var fileURL: String?
        public init(name: String, baseURL: String, fileURL: String? = nil) { self.name = name; self.baseURL = baseURL; self.fileURL = fileURL }
    }

    public static let schemaId = "cohort-atlas-model-distribution/1"
    /// Parts must stay below 2 GB (2 × 10⁹ bytes): some hosts and HTTP clients cap single files there.
    public static let maxPartBytes: Int64 = 2_000_000_000

    public var schema: String
    public var modelId: String
    public var fileName: String
    public var totalBytes: Int64?
    /// SHA-256 of the whole joined file (informational: every part is verified, so the joined file is not re-read).
    public var sha256: String?
    public var parts: [Part]
    public var mirrors: [Mirror]
    /// Optional newer copy of this file (adds mirrors without an app update). Accepted only when it names the same
    /// model, file and part hashes (`accepts`).
    public var configUpdateURL: String?
    /// Fallback for the "Advanced" section: the gated Hugging Face file, downloaded with the user's own token.
    public var huggingFaceURL: String
    public var termsURL: String
    public var prohibitedUsePolicyURL: String
    public var notice: String
    /// Version of the HAI-DEF terms the in-app agreement reproduces ("2024-11-15").
    public var termsVersion: String
    /// false when the mirrors ignore HTTP Range (ModelScope "resolve" answers 200 with the whole file): the file is
    /// then fetched with a background download (survives app suspension), restarted from 0 / on the next mirror on
    /// failure, and verified (size + SHA-256) afterwards. nil = Range works.
    public var rangeResume: Bool?

    /// One unsplit file from mirrors without Range support → background URLSession download.
    public var usesBackgroundDownload: Bool { parts.count == 1 && rangeResume == false }

    public static func parse(_ data: Data) throws -> ModelDistribution {
        try JSONDecoder().decode(ModelDistribution.self, from: data)
    }

    /// Everything wrong with the file list (empty = the parts are usable).
    public var problems: [String] {
        var p: [String] = []
        if schema != Self.schemaId { p.append("schema \(schema)") }
        if parts.isEmpty { p.append("no parts") }
        var names = Set<String>()
        for part in parts {
            if part.bytes <= 0 { p.append("\(part.name): size") }
            // Split files keep every part below 2 GB; a single unsplit file (one part) may be larger.
            if parts.count > 1, part.bytes >= Self.maxPartBytes { p.append("\(part.name): part not below 2 GB") }
            if part.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) == nil { p.append("\(part.name): sha256") }
            if part.name.isEmpty || part.name.contains("/") || part.name.contains("..") { p.append("\(part.name): name") }
            if !names.insert(part.name).inserted { p.append("\(part.name): duplicate") }
        }
        if let t = totalBytes, t != parts.reduce(0, { $0 + $1.bytes }) { p.append("total size ≠ sum of parts") }
        for m in mirrors {
            let usesFile = parts.count == 1 && m.fileURL != nil
            if !(usesFile ? m.fileURL!.hasPrefix("https://") : m.baseURL.hasPrefix("https://")) { p.append("\(m.name): mirror must be https") }
        }
        return p
    }

    /// Ready for "Agree and download": valid parts and at least one mirror.
    public var isReady: Bool { problems.isEmpty && !mirrors.isEmpty }

    public var partsTotalBytes: Int64 { parts.reduce(0) { $0 + $1.bytes } }

    public func url(of part: Part, on mirror: Mirror) -> URL? {
        if parts.count == 1, let f = mirror.fileURL { return URL(string: f) }
        let base = mirror.baseURL.hasSuffix("/") ? mirror.baseURL : mirror.baseURL + "/"
        guard let enc = part.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: base + enc)
    }

    /// A downloaded config replaces the bundled one only for the same model, file and parts (it may add, remove or
    /// reorder mirrors). A bundled config without parts yet (placeholder) accepts any valid update for the same file.
    public func accepts(_ update: ModelDistribution) -> Bool {
        guard update.problems.isEmpty, update.modelId == modelId, update.fileName == fileName else { return false }
        if parts.isEmpty { return true }
        return update.parts == parts && (sha256 == nil || update.sha256 == sha256)
    }

    /// Bytes still needed on disk to finish: the rest of the file, plus one part while it is being joined.
    public func diskBytesNeeded(joinedBytes: Int64, currentPartBytes: Int64) -> Int64 {
        let rest = max(0, partsTotalBytes - joinedBytes - currentPartBytes)
        // A single unsplit file is moved into place, not copied.
        if parts.count == 1 { return rest + 200_000_000 }
        return rest + (parts.map(\.bytes).max() ?? 0) + 200_000_000
    }
}

/// Which mirror to try next for a part: every mirror in order, `rounds` times, then give up.
public struct MirrorRotation: Sendable, Equatable {
    public let mirrorCount: Int
    public let rounds: Int
    public private(set) var index: Int
    public private(set) var failures = 0
    public init(mirrorCount: Int, rounds: Int = 2, start: Int = 0) {
        self.mirrorCount = mirrorCount; self.rounds = rounds; self.index = mirrorCount > 0 ? start % mirrorCount : 0
    }
    public var exhausted: Bool { mirrorCount == 0 || failures >= mirrorCount * rounds }
    /// Record a failure on the current mirror; returns the next mirror index, or nil when all attempts are used.
    public mutating func fail() -> Int? {
        failures += 1
        guard !exhausted else { return nil }
        index = (index + 1) % mirrorCount
        return index
    }
    /// A part finished: the next part starts on the mirror that worked, with a fresh attempt budget.
    public mutating func succeeded() { failures = 0 }
}

/// Download progress that survives a relaunch: parts already verified and appended to the joined file.
public struct ModelDownloadProgress: Codable, Sendable, Equatable {
    public var modelId: String
    public var joinedParts: Int
    public var joinedBytes: Int64
    public var mirrorIndex: Int
    public init(modelId: String, joinedParts: Int = 0, joinedBytes: Int64 = 0, mirrorIndex: Int = 0) {
        self.modelId = modelId; self.joinedParts = joinedParts; self.joinedBytes = joinedBytes; self.mirrorIndex = mirrorIndex
    }
}

// MARK: - Run metrics

/// Why the model could not load or run, as something the user can act on.
public enum ModelErrorKind: String, Codable, Sendable, CaseIterable {
    /// Not enough memory for this app (device RAM or the app's memory limit).
    case memory
    /// The app lacks a capability the runtime needs (memory-limit / virtual-address entitlement, file access).
    case entitlement
    /// The model file is missing, truncated or not a LiteRT-LM model.
    case modelFile
    /// GPU / runtime failure (Metal delegate, unsupported op).
    case runtime
    /// The previous load ended with the app being terminated (iOS ends an app that exceeds its memory limit
    /// without an error, so this is recorded from a marker on the next launch).
    case terminatedDuringLoad
    case other

    /// Rough memory the 4.7 GB E4B model needs at load (weights mapped + KV cache 8192 + GPU buffers).
    public static let requiredBytes: Int64 = 5_500_000_000

    public static func classify(_ message: String, availableMemoryBytes: Int64? = nil) -> ModelErrorKind {
        let m = message.lowercased()
        if ["entitlement", "not permitted", "operation not permitted", "code signature", "sandbox", "permission denied", "eperm"].contains(where: m.contains) {
            return .entitlement
        }
        if ["out of memory", "memory", "oom", "alloc", "jetsam", "resource exhausted", "cannot allocate", "enomem", "mmap"].contains(where: m.contains) {
            return .memory
        }
        if ["no such file", "not found", "failed to open", "invalid model", "corrupt", "flatbuffer", "magic", "truncated", "unexpected end", "litertlm file"].contains(where: m.contains) {
            return .modelFile
        }
        if ["metal", "gpu", "delegate", "opencl", "unsupported op", "kernel"].contains(where: m.contains) { return .runtime }
        if let a = availableMemoryBytes, a > 0, a < requiredBytes { return .memory }
        return .other
    }

    /// Localisation key of the user-facing explanation (model.error.<kind>).
    public var messageKey: String { "model.error.\(rawValue)" }
}

/// What one extraction (or the device test) measured while running the model.
public struct ModelRunMetrics: Codable, Sendable, Hashable {
    /// Engine initialisation inside this run (nil when the model was already loaded).
    public var loadSeconds: Double?
    public var calls = 0
    public var prefillTokens = 0
    public var decodeTokens = 0
    /// Summed from the runtime's per-call tokens / s (tokens ÷ rate), so the mean rate is tokens / seconds.
    public var prefillSeconds = 0.0
    public var decodeSeconds = 0.0
    /// Time to first token of the first call.
    public var timeToFirstTokenSeconds: Double?
    /// Memory the app could still allocate before the model ran (os_proc_available_memory), bytes.
    public var availableMemoryBeforeBytes: Int64?
    /// Physical footprint after the run, and the highest footprint of the process so far, bytes.
    public var footprintAfterBytes: Int64?
    public var peakFootprintBytes: Int64?
    /// Calls whose token counts came from the conversation instead of the runtime benchmark (rates unknown).
    public var callsWithoutRates = 0
    public var errorKind: ModelErrorKind?
    public var errorMessage: String?
    /// b20: one trace per native call of this run (optional so metrics stored before b20 still decode).
    public var callTraces: [ModelCallTrace]?

    public init() {}

    public mutating func addTrace(_ t: ModelCallTrace) { callTraces = (callTraces ?? []) + [t] }

    public var prefillTokensPerSecond: Double? { prefillSeconds > 0 ? Double(prefillTokens) / prefillSeconds : nil }
    public var decodeTokensPerSecond: Double? { decodeSeconds > 0 ? Double(decodeTokens) / decodeSeconds : nil }

    /// One model call as the runtime reported it.
    public mutating func addCall(prefillTokens p: Int, prefillTokensPerSecond pr: Double?, decodeTokens d: Int,
                                 decodeTokensPerSecond dr: Double?, timeToFirstToken ttft: Double?) {
        calls += 1
        prefillTokens += max(0, p); decodeTokens += max(0, d)
        if let pr, pr > 0 { prefillSeconds += Double(max(0, p)) / pr }
        if let dr, dr > 0 { decodeSeconds += Double(max(0, d)) / dr }
        if (pr ?? 0) <= 0 || (dr ?? 0) <= 0 { callsWithoutRates += 1 }
        if timeToFirstTokenSeconds == nil, let t = ttft, t > 0 { timeToFirstTokenSeconds = t }
    }

    public mutating func noteMemory(footprint: Int64?, peak: Int64?) {
        if let f = footprint, f > 0 { footprintAfterBytes = f }
        if let p = peak ?? footprint, p > 0 { peakFootprintBytes = max(peakFootprintBytes ?? 0, p) }
    }
}

/// Result of Settings → "Test the model on this device": load once, answer one fixed synthetic prompt.
public struct ModelDeviceTest: Codable, Sendable, Hashable {
    public var testedAt: Date
    public var deviceModel: String
    public var physicalMemoryBytes: Int64
    public var modelFileBytes: Int64
    public var runtime: String
    public var metrics: ModelRunMetrics
    /// Seconds for the whole test prompt (prefill + decode).
    public var answerSeconds: Double?
    /// The first characters of the answer, to see that the model produced text (synthetic prompt only).
    public var answerPreview: String
    public init(testedAt: Date = Date(), deviceModel: String, physicalMemoryBytes: Int64, modelFileBytes: Int64, runtime: String,
                metrics: ModelRunMetrics, answerSeconds: Double? = nil, answerPreview: String = "") {
        self.testedAt = testedAt; self.deviceModel = deviceModel; self.physicalMemoryBytes = physicalMemoryBytes
        self.modelFileBytes = modelFileBytes; self.runtime = runtime; self.metrics = metrics
        self.answerSeconds = answerSeconds; self.answerPreview = answerPreview
    }

    /// Synthetic lab-report excerpt used by the device test (no patient data).
    public static let syntheticPrompt = """
    合成测试数据（SYNTHETIC）。检验报告单 标本类型：胸水
    1 腺苷脱氨酶(ADA) 42.6 ↑ U/L 0-24
    2 癌胚抗原(CEA) 1.8 ng/mL 0-5
    3 乳酸脱氢酶(LDH) 512 ↑ U/L 0-250
    请用 JSON 列出每个检验项目的名称、数值和单位。
    """

    /// CSV (one row) for the evaluation export.
    public static func csv(_ tests: [ModelDeviceTest]) -> String {
        var t = [["tested_at", "device", "ram_gb", "model_file_gb", "runtime", "load_s", "ttft_s", "prefill_tokens", "prefill_tok_s",
                  "decode_tokens", "decode_tok_s", "answer_s", "mem_available_before_mb", "mem_footprint_after_mb", "mem_peak_mb",
                  "error_kind", "error"]]
        for x in tests {
            let m = x.metrics
            t.append([DayMath.iso(x.testedAt), x.deviceModel, gb(x.physicalMemoryBytes), gb(x.modelFileBytes), x.runtime, f(m.loadSeconds),
                      f(m.timeToFirstTokenSeconds), "\(m.prefillTokens)", f(m.prefillTokensPerSecond, 1), "\(m.decodeTokens)",
                      f(m.decodeTokensPerSecond, 1), f(x.answerSeconds), mb(m.availableMemoryBeforeBytes), mb(m.footprintAfterBytes),
                      mb(m.peakFootprintBytes), m.errorKind?.rawValue ?? "", m.errorMessage ?? ""])
        }
        return CSV.write(t, bom: true)
    }

    static func f(_ x: Double?, _ digits: Int = 3) -> String { x.map { String(format: "%.\(digits)f", $0) } ?? "" }
    static func mb(_ x: Int64?) -> String { x.map { String(format: "%.0f", Double($0) / 1_048_576) } ?? "" }
    static func gb(_ x: Int64) -> String { String(format: "%.2f", Double(x) / 1e9) }
}
