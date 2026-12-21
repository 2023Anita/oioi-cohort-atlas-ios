// OiOi Cohort Atlas · b26 UI-test probe (-CA_UITEST_FIXTURE b26 only): how long a 待处理 segment switch keeps the main
// thread busy. A display link runs while the probe is on; each switch opens a 1.5 s window and records
//   first  = time from the tap to the first frame drawn after it (the switch's own work: body, layout, diff),
//   maxgap = the longest interval between two frames in the window (the worst stall the user sees),
//   long   = frames that came more than 50 ms after the previous one (dropped frames).
// The summary is a hidden text (b26.perf) the UI test reads. Never on outside UI tests with the b26 fixture.

import UIKit
import Darwin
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

    /// b26: how long the launch spent before the first frame (fixture install, first reload), "launch …" at the
    /// start of the summary.
    @ObservationIgnored private var launchNote = ""
    @ObservationIgnored private var firstFrameNoted = false
    func noteLaunch(_ text: String) {
        guard Self.enabled else { return }
        launchNote = launchNote.isEmpty ? "launch " + text : launchNote + " " + text
        summary = ([launchNote] + entries).joined(separator: "; ")
    }

    /// Seconds from the process start to the root view's first appearance (once).
    func noteFirstFrame() {
        guard Self.enabled, !firstFrameNoted else { return }
        firstFrameNoted = true
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let tv = info.kp_proc.p_un.__p_starttime
        let start = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
        noteLaunch(String(format: "firstFrame=%.0fms", (Date().timeIntervalSince1970 - start) * 1000))
    }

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
        summary = ((launchNote.isEmpty ? [] : [launchNote]) + entries).joined(separator: "; ")
    }
}

@MainActor
final class B26PerfTarget: NSObject {
    private let onTick: @MainActor () -> Void
    init(_ onTick: @escaping @MainActor () -> Void) { self.onTick = onTick }
    @objc func fire(_ link: CADisplayLink) { onTick() }
}
