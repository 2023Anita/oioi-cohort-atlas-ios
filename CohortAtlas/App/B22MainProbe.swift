// OiOi Cohort Atlas · b22 UI-test probe (b22 fixture only): is the main thread doing heavy work while records are
// extracted? demo-video 50485093787 iPhone: XCUITest "main thread busy for 30.0s" right after 抽取完成 · 6/6;
// demo-video 50490365875 iPhone: 快速结果 stayed at 4/6 for > 2 min while the first model part hung. The probe pings the
// main queue from its own thread (gaps = main busy, with the step the main actor was in) and the reload / save steps
// time themselves; ExtractionProgressView shows the summary in a hidden text (extract.debug) for the test's message.
// Not compiled into behaviour outside UI tests with -CA_UITEST_FIXTURE b22. Synthetic data only.

import Foundation

final class B22MainProbe: @unchecked Sendable {
    static let shared = B22MainProbe()
    static let enabled = AppModel.isUITest && AppModel.launchValue("-CA_UITEST_FIXTURE") == "b22"

    private let lock = NSLock()
    private var crumb = "idle"
    private var lastPong = Date()
    private var maxGap = 0.0
    private var maxGapCrumb = ""
    private var gapsOver2 = 0
    private var inGap = false
    /// step → (count, total s, max s)
    private var steps: [String: (Int, Double, Double)] = [:]
    private var started = false

    func start() {
        guard Self.enabled else { return }
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        let t = Thread { [weak self] in self?.loop() }
        t.name = "b22.mainProbe"
        t.start()
    }

    private func loop() {
        while true {
            DispatchQueue.main.async { [weak self] in self?.pong() }
            let t0 = Date()
            Thread.sleep(forTimeInterval: 0.25)
            let late = Date().timeIntervalSince(t0) - 0.25
            lock.lock()
            // The probe's own thread woke late: the whole process (or the simulator) was not running — not main's doing.
            if late > maxLate { maxLate = late }
            if late > 1 { processStalls += 1 }
            let gap = Date().timeIntervalSince(lastPong)
            if gap > maxGap { maxGap = gap; maxGapCrumb = crumb }
            if late < 0.5 && gap > mainOnlyMax { mainOnlyMax = gap; mainOnlyCrumb = crumb }
            if gap > 2 && !inGap { inGap = true; gapsOver2 += 1 }
            lock.unlock()
        }
    }
    private var maxLate = 0.0
    private var processStalls = 0
    /// Longest main gap seen while the probe's thread itself ran on time (main busy while the process was running).
    private var mainOnlyMax = 0.0
    private var mainOnlyCrumb = ""


    private func pong() { lock.lock(); lastPong = Date(); inGap = false; lock.unlock() }

    /// The step the main actor is in now (kept to the outermost one).
    func set(_ s: String) { guard Self.enabled else { return }; lock.lock(); crumb = s; lock.unlock() }

    /// Times `body` as `step` (main actor work).
    func time<T>(_ step: String, _ body: () throws -> T) rethrows -> T {
        guard Self.enabled else { return try body() }
        lock.lock(); let previous = crumb; crumb = step; lock.unlock()
        let t0 = Date()
        defer {
            let dt = Date().timeIntervalSince(t0)
            lock.lock()
            var e = steps[step] ?? (0, 0, 0)
            e.0 += 1; e.1 += dt; e.2 = max(e.2, dt)
            steps[step] = e
            crumb = previous
            lock.unlock()
        }
        return try body()
    }

    /// How often a view's body ran (re-render storms show up here).
    private var counts: [String: Int] = [:]
    func count(_ what: String) {
        guard Self.enabled else { return }
        lock.lock(); counts[what, default: 0] += 1; lock.unlock()
    }

    var summary: String {
        lock.lock(); defer { lock.unlock() }
        let s = steps.sorted { $0.value.1 > $1.value.1 }.prefix(8).map {
            "\($0.key) n\($0.value.0) Σ\(String(format: "%.1f", $0.value.1))s max\(String(format: "%.1f", $0.value.2))s"
        }.joined(separator: "; ")
        return "mainGapMax \(String(format: "%.1f", maxGap))s@\(maxGapCrumb) gaps>2s \(gapsOver2) "
            + "mainOnlyMax \(String(format: "%.1f", mainOnlyMax))s@\(mainOnlyCrumb) probeLateMax \(String(format: "%.1f", maxLate))s "
            + "procStalls>1s \(processStalls) | \(s) | bodies " + counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }
}
