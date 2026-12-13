// OiOi Cohort Atlas · optional on-device model (Google MedGemma 2 E4B, .litertlm, ≈ 4.69 GB).
// • Never bundled. Offered only on devices with ≥ 12 GB RAM (Google's guidance for E4B: ~4–5 GB active RAM
//   on 12 GB+ shared-memory devices). Smaller devices use OCR + rules only.
// • Getting it (b4): one screen with the HAI-DEF terms summary, the §3.2 use restrictions as in-app terms, the full
//   agreement and the NOTICE → "Agree and download" from our mirrors (model-distribution.json: parts < 2 GB,
//   SHA-256 each, resume, mirror fallback; ModelDownloader). Under "Advanced": the gated Hugging Face file with the
//   user's own read token (Keychain, this device only), and import from Files. This download is the app's only
//   network access; no patient data is ever sent.
// • Device test + metrics: load time, memory, tokens / s (ModelRunMetrics); a load that ends with iOS terminating
//   the app (memory limit) is detected on the next launch from a marker.

import Foundation
import Observation
import Security
import os
import CohortCore
import CohortStore

@MainActor
@Observable
final class ModelManager {
    static let shared = ModelManager()

    nonisolated static let fileName = "medgemma-2-e4b-it.litertlm"
    nonisolated static let expectedBytes: Int64 = 4_690_000_000
    static let runtimeTag = "litertlm-0.20.1"

    enum State: Equatable {
        case unsupported
        case notInstalled
        case downloading(Double)
        case verifying
        case installed(Int64)
        case failed(String)
    }

    private(set) var state: State = .notInstalled
    /// Bytes done / total and which part / mirror, while downloading.
    private(set) var downloadDetail: (done: Int64, total: Int64, part: Int, parts: Int, mirror: String)?
    /// Mirror list + parts (bundled model-distribution.json, or an accepted newer copy).
    private(set) var distribution: ModelDistribution?
    /// Last device test (Settings → test the model), kept on this device.
    private(set) var lastTest: ModelDeviceTest?
    /// Set on launch when the previous model load ended with the app being terminated (memory limit).
    private(set) var previousLoadTerminated = false
    private(set) var testing = false

    /// User preference: use the model during extraction when installed.
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "ca.model.enabled") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.model.enabled") }
    }

    @ObservationIgnored private var downloader: ModelDownloader?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var cachedEngine: (any OnDeviceModel)?

    /// Physical memory in bytes. A "12 GB" iPhone / iPad reports a little under 12 × 10⁹ bytes.
    static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }
    static var deviceSupported: Bool { physicalMemory >= 11_000_000_000 }

    /// Compiled with the LiteRT-LM adapter?
    static var runtimeAvailable: Bool {
        #if COHORT_MEDGEMMA
        true
        #else
        false
        #endif
    }

    /// The user agreed to the in-app model terms (HAI-DEF summary, §3.2 use restrictions, research-only use) for the
    /// terms version shown. A new terms version asks again.
    var termsAccepted: Bool {
        get { _ = termsTick; return UserDefaults.standard.string(forKey: "ca.model.termsVersion") == (distribution?.termsVersion ?? "2024-11-15") }
        set {
            if newValue {
                UserDefaults.standard.set(distribution?.termsVersion ?? "2024-11-15", forKey: "ca.model.termsVersion")
                UserDefaults.standard.set(Date(), forKey: "ca.model.termsAcceptedAt")
            } else {
                UserDefaults.standard.removeObject(forKey: "ca.model.termsVersion")
            }
            termsTick += 1
        }
    }
    private var termsTick = 0

    static let loadingMarker = "ca.model.loadInProgress"

    init() {
        distribution = Self.bundledDistribution()
        if UserDefaults.standard.bool(forKey: Self.loadingMarker) {
            previousLoadTerminated = true
            UserDefaults.standard.set(false, forKey: Self.loadingMarker)
        }
        if let d = UserDefaults.standard.data(forKey: "ca.model.lastTest"), let t = try? JSONDecoder().decode(ModelDeviceTest.self, from: d) { lastTest = t }
        refresh()
        // A background download (ModelScope) may still be running or may have finished while the app was closed.
        if BackgroundModelDownload.shared.isActive, let d = distribution, let dir = downloadDirectory, let dest = modelURL {
            attachBackground(d, dir, dest)
            backgroundActive = true
            state = .downloading(0)
        }
        Task { await self.checkForDistributionUpdate() }
    }

    /// True while the background (no-Range) download owns the transfer.
    private(set) var backgroundActive = false
    /// The mirror download cannot resume a partial file (ModelScope ignores Range): Pause = stop.
    var downloadRestartsFromZero: Bool { distribution?.usesBackgroundDownload ?? false }

    private func attachBackground(_ d: ModelDistribution, _ dir: URL, _ dest: URL) {
        let bg = BackgroundModelDownload.shared
        bg.configure(config: d, directory: dir, destination: dest)
        bg.onEvent = { [weak self] e in Task { @MainActor in self?.handleBackground(e) } }
    }

    private func handleBackground(_ event: ModelDownloader.Event) {
        guard backgroundActive else { return }
        switch event {
        case .progress(let done, let total, let part, let parts, let mirror):
            downloadDetail = (done, total, part, parts, mirror)
            state = .downloading(total > 0 ? min(1, Double(done) / Double(total)) : 0)
        case .verifying: state = .verifying
        case .finished: backgroundActive = false; downloadDetail = nil; state = .notInstalled; refresh()
        case .failed(let m): backgroundActive = false; downloadDetail = nil; state = .failed(m)
        }
    }

    static func bundledDistribution() -> ModelDistribution? {
        guard let url = Bundle.main.url(forResource: "model-distribution", withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? ModelDistribution.parse(data)
    }

    /// Mirrors can be added later without an app update: a newer config is accepted only for the same model and parts.
    func checkForDistributionUpdate() async {
        guard let d = distribution, let s = d.configUpdateURL, let url = URL(string: s), url.scheme == "https" else { return }
        var req = URLRequest(url: url); req.timeoutInterval = 15; req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let update = try? ModelDistribution.parse(data), d.accepts(update) else { return }
        distribution = update
    }

    var mirrorsReady: Bool { distribution?.isReady ?? false }
    var termsURL: URL { URL(string: distribution?.termsURL ?? "https://developers.google.com/health-ai-developer-foundations/terms")! }
    var policyURL: URL { URL(string: distribution?.prohibitedUsePolicyURL ?? "https://developers.google.com/health-ai-developer-foundations/prohibited-use-policy")! }
    var noticeText: String { distribution?.notice ?? "HAI-DEF is provided under and subject to the Health AI Developer Foundations Terms of Use found at https://developers.google.com/health-ai-developer-foundations/terms" }

    var modelsDirectory: URL? {
        guard let root = try? StorageLocation.root() else { return nil }
        let dir = root.appendingPathComponent("Models", isDirectory: true)
        try? StorageLocation.prepare(dir)
        return dir
    }
    var modelURL: URL? { modelsDirectory?.appendingPathComponent(Self.fileName) }
    var downloadDirectory: URL? {
        guard let m = modelsDirectory else { return nil }
        let d = m.appendingPathComponent("download", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var u = d; var rv = URLResourceValues(); rv.isExcludedFromBackup = true; try? u.setResourceValues(rv)
        return d
    }
    /// Something partial on disk (a part, a joined prefix or a Hugging Face partial) → "Resume".
    var canResume: Bool {
        guard let d = downloadDirectory, let files = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return false }
        return files.contains { $0.hasSuffix(".part") || $0.hasSuffix(".joining") }
    }

    func refresh() {
        guard Self.deviceSupported else { state = .unsupported; return }
        if case .downloading = state { return }
        if case .verifying = state { return }
        if let url = modelURL, let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64, size > 1_000_000_000 {
            state = .installed(size)
        } else if case .failed = state {
            return
        } else {
            state = .notInstalled
        }
    }

    /// Why extraction runs without the model (shown in the evaluation log).
    var unavailableReason: String {
        if !Self.runtimeAvailable { return "runtime not compiled" }
        if !Self.deviceSupported { return "device memory < 12 GB" }
        if case .installed = state {} else { return "model not installed" }
        if !enabled { return "turned off" }
        return ""
    }

    // MARK: token (Keychain, this device only) — Advanced fallback

    var hasToken: Bool { Keychain.read("hf.token") != nil }
    func saveToken(_ token: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { Keychain.write("hf.token", t) }
    }
    func deleteToken() { Keychain.delete("hf.token") }

    // MARK: install / remove

    /// "Agree and download": record the agreement, then download the parts from our mirrors.
    func agreeAndDownload() {
        termsAccepted = true
        download()
    }

    /// Start or resume the mirror download.
    func download() {
        guard Self.deviceSupported, termsAccepted, let d = distribution, d.isReady, let dir = downloadDirectory, let dest = modelURL else { return }
        if d.usesBackgroundDownload {
            attachBackground(d, dir, dest)
            backgroundActive = true
            state = .downloading(0)
            downloadDetail = nil
            BackgroundModelDownload.shared.start()
            return
        }
        startDownloader(ModelDownloader(config: d, directory: dir, destination: dest) { [weak self] e in Task { @MainActor in self?.handle(e) } }) { await $0.run() }
    }

    /// Advanced fallback: the gated Hugging Face file with the user's own token.
    func downloadFromHuggingFace() {
        guard Self.deviceSupported, termsAccepted, let token = Keychain.read("hf.token"), let d = distribution ?? Self.bundledDistribution(),
              let dir = downloadDirectory, let dest = modelURL else { return }
        startDownloader(ModelDownloader(config: d, directory: dir, destination: dest) { [weak self] e in Task { @MainActor in self?.handle(e) } }) {
            await $0.runHuggingFace(token: token)
        }
    }

    private func startDownloader(_ dl: ModelDownloader, _ body: @escaping @Sendable (ModelDownloader) async -> Void) {
        downloadTask?.cancel()
        downloader = dl
        state = .downloading(0)
        downloadDetail = nil
        downloadTask = Task.detached(priority: .utility) { await body(dl) }
    }

    /// Pause: keep what was downloaded (parts resume with an HTTP Range request).
    func pause() {
        if backgroundActive { cancel(); return }
        let dl = downloader
        Task { await dl?.cancel() }
        downloader = nil
        state = .notInstalled
        downloadDetail = nil
        refresh()
    }

    func cancel() {
        if backgroundActive {
            backgroundActive = false
            BackgroundModelDownload.shared.cancel()
            if let d = downloadDirectory, let name = distribution?.fileName {
                try? FileManager.default.removeItem(at: d.appendingPathComponent(name + ".downloaded"))
            }
        }
        let dl = downloader
        Task { await dl?.cancel(); await dl?.discard(); await dl?.discardHuggingFace() }
        downloader = nil
        state = .notInstalled
        downloadDetail = nil
        refresh()
    }

    func importModel(from url: URL) {
        guard let dest = modelURL else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            Self.protectModel(dest)
            state = .notInstalled
            refresh()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func delete() {
        if let url = modelURL { try? FileManager.default.removeItem(at: url) }
        if let d = downloadDirectory { try? FileManager.default.removeItem(at: d) }
        cachedEngine = nil
        state = .notInstalled
        refresh()
    }

    /// The model is not patient data: readable after first unlock (a long extraction is not cut off by auto-lock),
    /// never in backups.
    nonisolated static func protectModel(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        var u = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
    }

    private func handle(_ event: ModelDownloader.Event) {
        guard downloader != nil else { return }      // paused / cancelled: late events are ignored
        switch event {
        case .progress(let done, let total, let part, let parts, let mirror):
            downloadDetail = (done, total, part, parts, mirror)
            state = .downloading(total > 0 ? min(1, Double(done) / Double(total)) : 0)
        case .verifying: state = .verifying
        case .finished: downloader = nil; downloadDetail = nil; state = .notInstalled; refresh()
        case .failed(let message): downloader = nil; downloadDetail = nil; state = .failed(message)
        }
    }

    // MARK: engine

    /// The model, when compiled in, installed, supported and enabled; otherwise nil (rules only).
    func engine() -> (any OnDeviceModel)? {
        guard enabled else { return nil }
        return loadableEngine()
    }

    /// The engine regardless of the "use when extracting" switch (device test).
    func loadableEngine() -> (any OnDeviceModel)? {
        guard Self.deviceSupported, case .installed = state, let url = modelURL else { return nil }
        if let e = cachedEngine { return e }
        #if COHORT_MEDGEMMA
        let e = MedGemmaEngine(modelPath: url.path)
        cachedEngine = e
        return e
        #else
        _ = url
        return nil
        #endif
    }

    /// Settings → "Test the model on this device": load, answer one synthetic prompt, keep the numbers.
    func runDeviceTest() async {
        guard !testing else { return }
        testing = true
        defer { testing = false }
        let fileBytes = modelURL.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size]) as? Int64 } ?? 0
        var result: ModelDeviceTest
        if let e = loadableEngine() {
            result = await e.deviceTest()
        } else {
            var m = ModelRunMetrics()
            m.errorKind = Self.runtimeAvailable ? (Self.deviceSupported ? .modelFile : .memory) : .runtime
            m.errorMessage = unavailableReason
            result = ModelDeviceTest(deviceModel: MemoryProbe.deviceModel, physicalMemoryBytes: Int64(Self.physicalMemory),
                                     modelFileBytes: fileBytes, runtime: Self.runtimeTag, metrics: m)
        }
        result.modelFileBytes = fileBytes
        lastTest = result
        previousLoadTerminated = false
        if let d = try? JSONEncoder().encode(result) { UserDefaults.standard.set(d, forKey: "ca.model.lastTest") }
    }
}

/// Memory of this process (Darwin): what is still allocatable before iOS ends the app, and the physical footprint.
enum MemoryProbe {
    static func available() -> Int64 { Int64(os_proc_available_memory()) }

    /// (current physical footprint, peak footprint) in bytes.
    static func footprint() -> (current: Int64, peak: Int64)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return (Int64(info.phys_footprint), Int64(info.ledger_phys_footprint_peak))
    }

    static var deviceModel: String {
        var sys = utsname()
        uname(&sys)
        return withUnsafeBytes(of: &sys.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

enum Keychain {
    static let service = "com.oioiacademy.cohortatlas"

    static func write(_ key: String, _ value: String) {
        delete(key)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
    }
}
