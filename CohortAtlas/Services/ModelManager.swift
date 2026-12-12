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
    @ObservationIgnored private var cachedEngine: (any ExtractionEngine)?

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

    init() { refresh() }

    var modelURL: URL? {
        guard let root = try? StorageLocation.root() else { return nil }
        let dir = root.appendingPathComponent("Models", isDirectory: true)
        try? StorageLocation.prepare(dir)
        return dir.appendingPathComponent(Self.fileName)
    }

    func refresh() {
        guard Self.deviceSupported else { state = .unsupported; return }
        if case .downloading = state { return }
        if let url = modelURL, let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64, size > 1_000_000_000 {
            state = .installed(size)
        } else {
            state = .notInstalled
        }
    }

    // MARK: token (Keychain, this device only)

    var hasToken: Bool { Keychain.read("hf.token") != nil }
    func saveToken(_ token: String) { Keychain.write("hf.token", token.trimmingCharacters(in: .whitespacesAndNewlines)) }
    func deleteToken() { Keychain.delete("hf.token") }

    // MARK: install / remove

    func download() {
        guard Self.deviceSupported, let dest = modelURL, let token = Keychain.read("hf.token") else { return }
        var req = URLRequest(url: Self.downloadURL)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let delegate = DownloadDelegate(destination: dest) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        let config = URLSessionConfiguration.default
        config.allowsExpensiveNetworkAccess = true
        config.timeoutIntervalForResource = 60 * 60 * 6
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.session = session
        let t = session.downloadTask(with: req)
        task = t
        state = .downloading(0)
        t.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        state = .notInstalled
    }

    func importModel(from url: URL) {
        guard let dest = modelURL else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            StorageLocation.protect(dest)
            refresh()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func delete() {
        if let url = modelURL { try? FileManager.default.removeItem(at: url) }
        cachedEngine = nil
        refresh()
    }

    private func handle(_ event: DownloadDelegate.Event) {
        switch event {
        case .progress(let p): state = .downloading(p)
        case .finished: task = nil; session?.finishTasksAndInvalidate(); refresh()
        case .failed(let message): task = nil; state = .failed(message)
        }
    }

    // MARK: engine

    /// The model engine, when compiled in, installed, supported and enabled; otherwise nil (rules only).
    func engine() -> (any ExtractionEngine)? {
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

/// URLSession download delegate → events on the main actor.
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Event: Sendable { case progress(Double), finished, failed(String) }
    let destination: URL
    let onEvent: @Sendable (Event) -> Void

    init(destination: URL, onEvent: @escaping @Sendable (Event) -> Void) {
        self.destination = destination
        self.onEvent = onEvent
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : ModelManager.expectedBytes
        onEvent(.progress(min(1, Double(totalBytesWritten) / Double(total))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            onEvent(.failed(http.statusCode == 401 || http.statusCode == 403 ? "auth" : "http \(http.statusCode)"))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            StorageLocation.protect(destination)
            onEvent(.finished)
        } catch {
            onEvent(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error, (error as NSError).code != NSURLErrorCancelled { onEvent(.failed(error.localizedDescription)) }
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
