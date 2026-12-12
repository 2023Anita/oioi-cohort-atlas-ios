// OiOi Cohort Atlas · optional on-device model (Google MedGemma 2 E4B, .litertlm, ≈ 4.69 GB).
// • Never bundled. Offered only on devices with ≥ 12 GB RAM (Google's guidance for E4B: ~4–5 GB active RAM
//   on 12 GB+ shared-memory devices). Smaller devices use OCR + rules only.
// • The Hugging Face repository is gated (Health AI Developer Foundations terms): the user accepts the terms
//   on huggingface.co with their own account and pastes a read token, stored in the Keychain on this device
//   only — or imports the .litertlm file from Files (e.g. AirDrop from a Mac). This download is the app's only
//   network access; no patient data is ever sent.

import Foundation
import Observation
import Security
import CohortCore
import CohortStore

@MainActor
@Observable
final class ModelManager {
    static let shared = ModelManager()

    static let fileName = "medgemma-2-e4b-it.litertlm"
    static let downloadURL = URL(string: "https://huggingface.co/litert-community/medgemma-2-e4b-it-litert-lm/resolve/main/medgemma-2-e4b-it.litertlm")!
    static let termsURL = URL(string: "https://huggingface.co/litert-community/medgemma-2-e4b-it-litert-lm")!
    nonisolated static let expectedBytes: Int64 = 4_690_000_000

    enum State: Equatable {
        case unsupported
        case notInstalled
        case downloading(Double)
        case installed(Int64)
        case failed(String)
    }

    private(set) var state: State = .notInstalled
    /// User preference: use the model during extraction when installed.
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "ca.model.enabled") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.model.enabled") }
    }

    @ObservationIgnored private var task: URLSessionDownloadTask?
    @ObservationIgnored private var session: URLSession?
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

    /// The user confirmed they accepted the Health AI Developer Foundations terms on Hugging Face and understand the
    /// model output is for research curation only (asked before the first download).
    var termsAccepted: Bool = UserDefaults.standard.bool(forKey: "ca.model.terms") {
        didSet { UserDefaults.standard.set(termsAccepted, forKey: "ca.model.terms") }
    }

    init() { refresh() }

    var modelsDirectory: URL? {
        guard let root = try? StorageLocation.root() else { return nil }
        let dir = root.appendingPathComponent("Models", isDirectory: true)
        try? StorageLocation.prepare(dir)
        return dir
    }
    var modelURL: URL? { modelsDirectory?.appendingPathComponent(Self.fileName) }
    /// URLSession resume data of an interrupted download (kept across launches).
    var resumeURL: URL? { modelsDirectory?.appendingPathComponent("download.resume") }
    var canResume: Bool { resumeURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    func refresh() {
        guard Self.deviceSupported else { state = .unsupported; return }
        if case .downloading = state { return }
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

    // MARK: token (Keychain, this device only)

    var hasToken: Bool { Keychain.read("hf.token") != nil }
    func saveToken(_ token: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { Keychain.write("hf.token", t) }
    }
    func deleteToken() { Keychain.delete("hf.token") }

    // MARK: install / remove

    /// Start or resume the download (resume data survives an interruption, a cancel and a relaunch).
    func download() {
        guard Self.deviceSupported, termsAccepted, let dest = modelURL, let token = Keychain.read("hf.token") else { return }
        let resumeFile = resumeURL
        let delegate = DownloadDelegate(destination: dest, resumeFile: resumeFile) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        let config = URLSessionConfiguration.default
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = false
        config.timeoutIntervalForResource = 60 * 60 * 12
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.session = session
        let t: URLSessionDownloadTask
        if let r = resumeFile, let data = try? Data(contentsOf: r) {
            t = session.downloadTask(withResumeData: data)
            try? FileManager.default.removeItem(at: r)
        } else {
            var req = URLRequest(url: Self.downloadURL)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            t = session.downloadTask(with: req)
        }
        task = t
        state = .downloading(0)
        t.resume()
    }

    /// Pause: keep what was downloaded so the next download resumes.
    func pause() {
        let file = resumeURL
        task?.cancel(byProducingResumeData: { data in
            if let data, let file { try? data.write(to: file, options: .atomic) }
        })
        task = nil
        session?.finishTasksAndInvalidate()
        state = .notInstalled
    }

    func cancel() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        if let r = resumeURL { try? FileManager.default.removeItem(at: r) }
        state = .notInstalled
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
        if let r = resumeURL { try? FileManager.default.removeItem(at: r) }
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

    private func handle(_ event: DownloadDelegate.Event) {
        switch event {
        case .progress(let p): state = .downloading(p)
        case .finished: task = nil; session?.finishTasksAndInvalidate(); state = .notInstalled; refresh()
        case .failed(let message): task = nil; session?.finishTasksAndInvalidate(); state = .failed(message)
        }
    }

    // MARK: engine

    /// The model, when compiled in, installed, supported and enabled; otherwise nil (rules only).
    func engine() -> (any OnDeviceModel)? {
        guard enabled, Self.deviceSupported, case .installed = state, let url = modelURL else { return nil }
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
}

/// URLSession download delegate → events on the main actor. Keeps resume data when the transfer fails.
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Event: Sendable { case progress(Double), finished, failed(String) }
    let destination: URL
    let resumeFile: URL?
    let onEvent: @Sendable (Event) -> Void

    init(destination: URL, resumeFile: URL?, onEvent: @escaping @Sendable (Event) -> Void) {
        self.destination = destination
        self.resumeFile = resumeFile
        self.onEvent = onEvent
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : ModelManager.expectedBytes
        onEvent(.progress(min(1, Double(totalBytesWritten) / Double(total))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        let total = expectedTotalBytes > 0 ? expectedTotalBytes : ModelManager.expectedBytes
        onEvent(.progress(min(1, Double(fileOffset) / Double(total))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            onEvent(.failed(http.statusCode == 401 || http.statusCode == 403 ? "auth" : "http \(http.statusCode)"))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            ModelManager.protectModel(destination)
            if let r = resumeFile { try? FileManager.default.removeItem(at: r) }
            onEvent(.finished)
        } catch {
            onEvent(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error else { return }
        let ns = error as NSError
        if let data = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, let r = resumeFile {
            try? data.write(to: r, options: .atomic)
        }
        if ns.code != NSURLErrorCancelled { onEvent(.failed(error.localizedDescription)) }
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
