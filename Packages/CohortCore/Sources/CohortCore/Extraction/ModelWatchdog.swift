// OiOi Cohort Atlas · b18 model watchdog (pure logic, Linux-tested; the app's ModelCallGuard runs it).
//
// Device bug (build 13, iPhone, MedGemma 2 E4B LiteRT-LM GPU): the extraction page stayed on "大模型 第 N/M 块"
// forever — one model call never returned and nothing timed it out. b18:
//   • every model call has a time limit, estimated from the measured speed (seconds per work unit × 4), never under
//     90 s and never over 4 min (both configurable: UserDefaults ca.model.timeoutFloor / ca.model.timeoutCeiling);
//     loading the model has its own limit (5 min). A call over its limit is cancelled and that part is skipped;
//     the quick (rule) result stays and the other parts and records go on;
//   • a call that was running while the app sat in the background (GPU work is suspended there) is cancelled when the
//     app is back and retried once;
//   • the person can skip the model for one record or for all; the quick result is kept for review.
// The runtime's synchronous call does not report prefill vs. decode while it runs: the shown phase (读入 / 生成) is an
// estimate from the measured prefill speed.

import Foundation

/// What a running model call is doing (shown per part on the progress page).
public enum ModelCallPhase: String, Codable, Sendable, Hashable, CaseIterable {
    /// The app is in the background: no GPU work is started until it is open again.
    case waitingForeground
    /// b20: another model call (an earlier part, the template designer) still holds the engine — not counted in the
    /// part's time limit.
    case waitingForEngine
    /// The engine (≈ 4.7 GB) is being loaded.
    case loading
    /// A conversation is being created.
    case preparing
    /// The prompt is being read (prefill) — estimated.
    case prefill
    /// The answer is being written (decode) — estimated.
    case generating
}

/// How one planned model call ended (stored with the run's stages, listed in the diagnostics).
public enum ModelCallEnd: String, Codable, Sendable, Hashable, CaseIterable {
    case ok
    /// Over its time limit: cancelled, part skipped.
    case timeout
    /// Interrupted by the app being suspended in the background; this is the first attempt of a part that was retried.
    case suspended
    /// The person tapped 跳过大模型.
    case skipped
    /// The engine was still busy with an earlier cancelled call that never returned (part skipped at once).
    case busy
    /// The runtime threw.
    case error
}

public enum ModelWatchdog {
    public static let defaultFloor: Double = 90
    public static let defaultCeiling: Double = 240
    /// Limit = expected seconds × this.
    public static let defaultFactor: Double = 4
    /// Loading the engine (first call after launch or after a reset).
    public static let defaultLoadLimit: Double = 300
    /// At least this long in the background while a call ran = the call was suspended (retry it).
    public static let suspendThreshold: Double = 5
    /// Retries of one part after a suspension.
    public static let maxRetries = 1
    /// b18 (no longer used for skipping since b20: a new call waits in ModelCallGate instead of being skipped after
    /// 20 s). Kept for the hosted tests' stand-in model.
    public static let busyGrace: Double = 20

    public static let floorKey = "ca.model.timeoutFloor"
    public static let ceilingKey = "ca.model.timeoutCeiling"

    /// Seconds a call may run (after loading): measured seconds per work unit × factor, within floor…ceiling.
    /// Without a measured rate: the ceiling.
    public static func limit(units: Double, secondsPerUnit: Double?, floor: Double = defaultFloor, ceiling: Double = defaultCeiling,
                             factor: Double = defaultFactor) -> Double {
        let lo = max(1, min(floor, ceiling)), hi = max(1, max(floor, ceiling))
        guard let spu = secondsPerUnit, spu > 0, units > 0 else { return hi }
        return min(hi, max(lo, units * spu * factor))
    }

    /// Floor / ceiling from settings (values ≤ 0 or missing → defaults).
    public static func bounds(_ defaults: UserDefaults = .standard) -> (floor: Double, ceiling: Double) {
        let f = defaults.double(forKey: floorKey), c = defaults.double(forKey: ceilingKey)
        return (f > 0 ? f : defaultFloor, c > 0 ? c : defaultCeiling)
    }

    /// Estimated tokens of a prompt (mixed Chinese / English clinical text ≈ 0.75 tokens a character).
    public static func estimatedTokens(characters: Int) -> Double { Double(max(0, characters)) * 0.75 }

    /// Phase of a running call by elapsed time: reading the prompt until its estimated prefill time has passed, then
    /// writing the answer. `prefillTokensPerSecond` is the last measured rate (device: ≈ 580 tok/s); 400 if unknown.
    public static func runningPhase(elapsed: Double, promptCharacters: Int, prefillTokensPerSecond: Double?) -> ModelCallPhase {
        let tps = (prefillTokensPerSecond ?? 0) > 0 ? prefillTokensPerSecond! : 400
        let est = max(1, estimatedTokens(characters: promptCharacters) / tps)
        return elapsed < est ? .prefill : .generating
    }

    /// Whether a call that ran while the app was in the background must be treated as suspended (cancel + retry).
    public static func wasSuspended(backgroundSeconds: Double, threshold: Double = suspendThreshold) -> Bool {
        backgroundSeconds >= threshold
    }

    /// Short summary for the run record's model status: "ok", "partial: 1 timeout, 1 retried", "skipped: user" …
    public static func status(_ ends: [ModelCallEnd], skippedByUser: Bool) -> String {
        if skippedByUser { return ends.contains(.ok) ? "partial: skipped by user" : "skipped: user" }
        let t = ends.filter { $0 == .timeout }.count, b = ends.filter { $0 == .busy }.count, s = ends.filter { $0 == .suspended }.count
        if t == 0 && b == 0 { return s == 0 ? "ok" : "ok (\(s) retried after background)" }
        var parts: [String] = []
        if t > 0 { parts.append("\(t) timeout") }
        if b > 0 { parts.append("\(b) unresponsive") }
        if s > 0 { parts.append("\(s) retried") }
        return "partial: " + parts.joined(separator: ", ")
    }
}
