// OiOi Cohort Atlas · b26 UI-test probe (-CA_UITEST_FIXTURE b26 only): how long a 待处理 segment switch keeps the main
// thread busy. A display link runs while the probe is on; each switch opens a 1.5 s window and records
//   first  = time from the tap to the first frame drawn after it (the switch's own work: body, layout, diff),
//   maxgap = the longest interval between two frames in the window (the worst stall the user sees),
//   long   = frames that came more than 50 ms after the previous one (dropped frames).
// The summary is a hidden text (b26.perf) the UI test reads. Never on outside UI tests with the b26 fixture.

import UIKit
import QuartzCore
import Observation

@MainActor @Observable
final class B26Perf {
    static let shared = B26Perf()
    nonisolated static let enabled: Bool = AppModel.isUITest && AppModel.launchValue("-CA_UITEST_FIXTURE") == "b26"

    /// "label first=…ms maxgap=…ms long=…; …" — one entry per finished window, oldest first.
    var summary = ""

    private struct Window {
        var label: String
        var t0: CFTimeInterval
        var first: CFTimeInterval?
        var maxGap: CFTimeInterval = 0
        var long = 0
    }
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var target: B26PerfTarget?
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var current: Window?
    @ObservationIgnored private var entries: [String] = []

    /// Called right before the state change it measures (a segment tap).
    func mark(_ label: String) {
        guard Self.enabled else { return }
        startLink()
        finish()
        let now = CACurrentMediaTime()
        current = Window(label: label, t0: now)
        lastTick = now
    }

    private func startLink() {
        guard link == nil else { return }
        let t = B26PerfTarget { [weak self] in self?.tick() }
        let l = CADisplayLink(target: t, selector: #selector(B26PerfTarget.fire(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        target = t
    }

    fileprivate func tick() {
        let now = CACurrentMediaTime()
        defer { lastTick = now }
        guard var w = current else { return }
        if w.first == nil { w.first = now - w.t0 }
        let gap = now - lastTick
        if gap > w.maxGap { w.maxGap = gap }
        if gap > 0.050 { w.long += 1 }
        current = w
        if now - w.t0 > 1.5 { finish() }
    }

    private func finish() {
        guard let w = current else { return }
        current = nil
        entries.append(String(format: "%@ first=%.0fms maxgap=%.0fms long=%d", w.label, (w.first ?? 0) * 1000, w.maxGap * 1000, w.long))
        summary = entries.joined(separator: "; ")
    }
}

@MainActor
final class B26PerfTarget: NSObject {
    private let onTick: @MainActor () -> Void
    init(_ onTick: @escaping @MainActor () -> Void) { self.onTick = onTick }
    @objc func fire(_ link: CADisplayLink) { onTick() }
}
