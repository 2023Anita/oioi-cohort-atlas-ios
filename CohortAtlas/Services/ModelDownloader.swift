// OiOi Cohort Atlas · model download from our mirrors: multi-part file (each part < 2 GB), SHA-256 per part,
// HTTP Range resume (a partial part survives pause, network loss and relaunch), mirror fallback, joined on device.
// The plan, validation and mirror order live in CohortCore (ModelDistribution, MirrorRotation) and are unit-tested;
// this file moves the bytes. No patient data is involved; this is the app's only network access besides the
// optional Hugging Face fallback (same code path, one part, user's own token, no hash known).

import Foundation
import CryptoKit
import CohortCore

/// Streams one URL into a file with a Range request, hashing as it writes.
final class PartFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome: Sendable { case done(sha256: String, bytes: Int64), failed(String, retryable: Bool), cancelled }

    private let file: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var written: Int64 = 0
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var failure: (String, Bool)?
    private var alreadyComplete = false
    private var lastReported: Int64 = -1
    private let onBytes: @Sendable (Int64) -> Void

    init(file: URL, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.onBytes = onBytes
    }

    /// Download `url` into `file`, continuing after the bytes already there. Existing bytes are re-hashed first.
    func run(_ url: URL, authorization: String? = nil) async -> Outcome {
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
        do {
            let h = try FileHandle(forUpdating: file)
            // Re-hash what is on disk (resume after a relaunch).
            try h.seek(toOffset: 0)
            while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty {
                hasher.update(data: chunk); written += Int64(chunk.count)
            }
            handle = h
        } catch {
            return .failed(error.localizedDescription, retryable: false)
        }
        onBytes(written)
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        if written > 0 { req.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        let config = URLSessionConfiguration.default
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = false
        config.timeoutIntervalForResource = 60 * 60 * 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        return await withCheckedContinuation { c in
            lock.withLock { continuation = c }
            let t = s.dataTask(with: req)
            lock.withLock { task = t }
            t.resume()
        }
    }

    func cancel() { lock.withLock { failure = ("cancelled", false); task?.cancel() } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.allow); return }
        switch http.statusCode {
        case 206: completionHandler(.allow)
        case 200:
            // Server ignored the Range: start the part over.
            lock.withLock {
                try? handle?.truncate(atOffset: 0)
                hasher = SHA256(); written = 0
            }
            onBytes(0)
            completionHandler(.allow)
        case 416:
            // Range not satisfiable: the part is already complete on disk; the hash check decides.
            lock.withLock { alreadyComplete = true }
            completionHandler(.cancel)
        case 401, 403:
            lock.withLock { failure = ("auth", false) }; completionHandler(.cancel)
        default:
            lock.withLock { failure = ("http \(http.statusCode)", http.statusCode >= 500 || http.statusCode == 404 || http.statusCode == 429) }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Progress at most every 4 MB (a 4.7 GB download would otherwise post hundreds of thousands of updates).
        let report: Int64? = lock.withLock {
            do { try handle?.write(contentsOf: data) } catch { failure = (error.localizedDescription, false); task?.cancel() }
            hasher.update(data: data); written += Int64(data.count)
            if written - lastReported >= 4 << 20 { lastReported = written; return written }
            return nil
        }
        if let report { onBytes(report) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let outcome: Outcome = lock.withLock {
            try? handle?.synchronize(); try? handle?.close(); handle = nil
            if alreadyComplete {
                return .done(sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(), bytes: written)
            }
            if let f = failure {
                if f.0 == "cancelled" { return .cancelled }
                return .failed(f.0, retryable: f.1)
            }
            if let error {
                let ns = error as NSError
                if ns.code == NSURLErrorCancelled { return .cancelled }
                return .failed(error.localizedDescription, retryable: true)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return .done(sha256: digest, bytes: written)
        }
        session.finishTasksAndInvalidate()
        let c: CheckedContinuation<Outcome, Never>? = lock.withLock { let c = continuation; continuation = nil; return c }
        c?.resume(returning: outcome)
    }
}

/// Downloads every part of `ModelDistribution`, verifies and joins them into `destination`.
actor ModelDownloader {
    enum Event: Sendable { case progress(done: Int64, total: Int64, part: Int, parts: Int, mirror: String), verifying, finished, failed(String) }

    private let config: ModelDistribution
    private let directory: URL
    private let destination: URL
    private let onEvent: @Sendable (Event) -> Void
    private var fetcher: PartFetcher?
    private var cancelled = false

    init(config: ModelDistribution, directory: URL, destination: URL, onEvent: @escaping @Sendable (Event) -> Void) {
        self.config = config; self.directory = directory; self.destination = destination; self.onEvent = onEvent
    }

    var stateURL: URL { directory.appendingPathComponent("download-state.json") }
    var joinedURL: URL { directory.appendingPathComponent(config.fileName + ".joining") }
    func partURL(_ p: ModelDistribution.Part) -> URL { directory.appendingPathComponent(p.name + ".part") }

    func loadState() -> ModelDownloadProgress {
        if let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(ModelDownloadProgress.self, from: d), s.modelId == config.modelId {
            // The joined file must be exactly as long as the parts recorded (a crash during an append is rolled back).
            let size = (try? FileManager.default.attributesOfItem(atPath: joinedURL.path)[.size] as? Int64) ?? 0
            if size >= s.joinedBytes {
                if size > s.joinedBytes, let h = try? FileHandle(forWritingTo: joinedURL) { try? h.truncate(atOffset: UInt64(s.joinedBytes)); try? h.close() }
                return s
            }
        }
        try? FileManager.default.removeItem(at: joinedURL)
        return ModelDownloadProgress(modelId: config.modelId)
    }

    func save(_ s: ModelDownloadProgress) { if let d = try? JSONEncoder().encode(s) { try? d.write(to: stateURL, options: .atomic) } }

    func cancel() { cancelled = true; fetcher?.cancel() }

    /// Remove everything partial (user pressed Cancel).
    func discard() {
        for p in config.parts { try? FileManager.default.removeItem(at: partURL(p)) }
        try? FileManager.default.removeItem(at: joinedURL)
        try? FileManager.default.removeItem(at: stateURL)
    }

    func run() async {
        guard config.isReady else { onEvent(.failed("config")); return }
        var state = loadState()
        var rotation = MirrorRotation(mirrorCount: config.mirrors.count, start: state.mirrorIndex)
        let total = config.partsTotalBytes
        // Disk space for the rest plus one part during joining.
        let current = config.parts.indices.contains(state.joinedParts)
            ? ((try? FileManager.default.attributesOfItem(atPath: partURL(config.parts[state.joinedParts]).path)[.size] as? Int64) ?? 0) : 0
        if let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < config.diskBytesNeeded(joinedBytes: state.joinedBytes, currentPartBytes: current) {
            onEvent(.failed("disk")); return
        }
        while state.joinedParts < config.parts.count {
            if cancelled { return }
            let index = state.joinedParts
            let part = config.parts[index]
            let mirror = config.mirrors[rotation.index]
            guard let url = config.url(of: part, on: mirror) else { onEvent(.failed("url")); return }
            let base = state.joinedBytes
            let parts = config.parts.count
            let onEvent = self.onEvent
            let f = PartFetcher(file: partURL(part)) { bytes in
                onEvent(.progress(done: base + bytes, total: total, part: index + 1, parts: parts, mirror: mirror.name))
            }
            fetcher = f
            let outcome = await f.run(url)
            fetcher = nil
            switch outcome {
            case .cancelled:
                return
            case .failed(let message, let retryable):
                // A broken mirror: try the next one (the partial bytes stay; Range continues on any mirror).
                if !retryable, message != "auth", !message.hasPrefix("http") { onEvent(.failed(message)); return }
                if rotation.fail() == nil { onEvent(.failed(message)); return }
                state.mirrorIndex = rotation.index; save(state)
                try? await Task.sleep(for: .seconds(2))
            case .done(let digest, let bytes):
                guard bytes == part.bytes, digest == part.sha256 else {
                    // Corrupt or wrong file on this mirror: drop the part and try the next mirror.
                    try? FileManager.default.removeItem(at: partURL(part))
                    if rotation.fail() == nil { onEvent(.failed("sha256")); return }
                    state.mirrorIndex = rotation.index; save(state)
                    continue
                }
                do {
                    if config.parts.count == 1 {
                        try? FileManager.default.removeItem(at: joinedURL)
                        try FileManager.default.moveItem(at: partURL(part), to: joinedURL)
                    } else {
                        try Self.append(partURL(part), to: joinedURL)
                        try? FileManager.default.removeItem(at: partURL(part))
                    }
                } catch {
                    onEvent(.failed(error.localizedDescription)); return
                }
                rotation.succeeded()
                state.joinedParts += 1; state.joinedBytes += part.bytes; state.mirrorIndex = rotation.index
                save(state)
            }
        }
        onEvent(.verifying)
        let size = (try? FileManager.default.attributesOfItem(atPath: joinedURL.path)[.size] as? Int64) ?? 0
        guard size == total else { discard(); onEvent(.failed("size")); return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: joinedURL, to: destination)
            ModelManager.protectModel(destination)
            try? FileManager.default.removeItem(at: stateURL)
            onEvent(.finished)
        } catch {
            onEvent(.failed(error.localizedDescription))
        }
    }

    /// Hugging Face fallback: one file, the user's token, no hash known (size checked against the response).
    func runHuggingFace(token: String) async {
        guard let url = URL(string: config.huggingFaceURL) else { onEvent(.failed("url")); return }
        let tmp = directory.appendingPathComponent(config.fileName + ".hf.part")
        let onEvent = self.onEvent
        let expected = ModelManager.expectedBytes
        let f = PartFetcher(file: tmp) { bytes in onEvent(.progress(done: bytes, total: expected, part: 1, parts: 1, mirror: "Hugging Face")) }
        fetcher = f
        let outcome = await f.run(url, authorization: "Bearer \(token)")
        fetcher = nil
        switch outcome {
        case .cancelled: return
        case .failed(let m, _): onEvent(.failed(m))
        case .done(_, let bytes):
            guard bytes > 1_000_000_000 else { try? FileManager.default.removeItem(at: tmp); onEvent(.failed("size")); return }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tmp, to: destination)
                ModelManager.protectModel(destination)
                onEvent(.finished)
            } catch { onEvent(.failed(error.localizedDescription)) }
        }
    }

    func discardHuggingFace() { try? FileManager.default.removeItem(at: directory.appendingPathComponent(config.fileName + ".hf.part")) }

    static func append(_ part: URL, to joined: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: joined.path) { fm.createFile(atPath: joined.path, contents: nil) }
        let out = try FileHandle(forWritingTo: joined)
        defer { try? out.close() }
        try out.seekToEnd()
        let input = try FileHandle(forReadingFrom: part)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 16 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
        try out.synchronize()
    }
}

// MARK: - Background download (mirrors without HTTP Range, e.g. ModelScope)

/// One unsplit file through a background URLSession: iOS keeps transferring while the app is suspended and relaunches
/// it to deliver the file. ModelScope answers a ranged GET with the whole file, so there is no byte-range resume: a
/// failure starts over, on the next mirror (MirrorRotation, 2 rounds). Afterwards size + SHA-256 are verified before
/// the file is moved into place. Wi-Fi only (allowsCellularAccess = false; ~4.7 GB).
final class BackgroundModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let identifier = "com.oioiacademy.cohortatlas.model-download"
    static let shared = BackgroundModelDownload()

    private let lock = NSLock()
    private var session: URLSession!
    private var config: ModelDistribution?
    private var directory: URL?
    private var destination: URL?
    private var rotation = MirrorRotation(mirrorCount: 0)
    private var userCancelled = false
    /// Events to the model manager (main actor hop happens there).
    var onEvent: (@Sendable (ModelDownloader.Event) -> Void)?
    /// Completion handler for the scene's background task; called when the session has delivered its events (or at
    /// once, if they were delivered before the handler was set).
    var backgroundCompletion: (@Sendable () -> Void)? {
        get { lock.withLock { _completion } }
        set {
            let fireNow: Bool = lock.withLock { if eventsDelivered { eventsDelivered = false; return true }; _completion = newValue; return false }
            if fireNow { newValue?() }
        }
    }
    private var _completion: (@Sendable () -> Void)?
    private var eventsDelivered = false

    private let defaults = UserDefaults.standard
    private static let mirrorKey = "ca.model.bg.mirror", failuresKey = "ca.model.bg.failures", activeKey = "ca.model.bg.active"

    override init() {
        super.init()
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.allowsCellularAccess = false
        c.allowsExpensiveNetworkAccess = false
        c.allowsConstrainedNetworkAccess = false
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    /// Set what to download into (also after a relaunch, so late delegate events can finish the job).
    func configure(config: ModelDistribution, directory: URL, destination: URL) {
        lock.withLock {
            self.config = config; self.directory = directory; self.destination = destination
            rotation = MirrorRotation(mirrorCount: config.mirrors.count, start: defaults.integer(forKey: Self.mirrorKey))
        }
    }

    var isActive: Bool { defaults.bool(forKey: Self.activeKey) }

    /// Is a transfer running in the background session (e.g. after a relaunch)?
    func running() async -> Bool {
        let tasks = await session.allTasks
        return tasks.contains { $0.state == .running || $0.state == .suspended }
    }

    func start() {
        lock.withLock {
            userCancelled = false
            rotation = MirrorRotation(mirrorCount: config?.mirrors.count ?? 0)
        }
        defaults.set(0, forKey: Self.mirrorKey)
        defaults.set(true, forKey: Self.activeKey)
        launchCurrent()
    }

    private func launchCurrent() {
        let url: URL? = lock.withLock {
            guard let c = config, c.mirrors.indices.contains(rotation.index) else { return nil }
            return c.url(of: c.parts[0], on: c.mirrors[rotation.index])
        }
        guard let url else { finish(.failed("config")); return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let t = session.downloadTask(with: req)
        t.countOfBytesClientExpectsToReceive = config?.partsTotalBytes ?? ModelManager.expectedBytes
        t.resume()
    }

    func cancel() {
        lock.withLock { userCancelled = true }
        defaults.set(false, forKey: Self.activeKey)
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    private func finish(_ e: ModelDownloader.Event) {
        if case .progress = e {} else if case .verifying = e {} else { defaults.set(false, forKey: Self.activeKey) }
        onEvent?(e)
    }

    /// Next mirror from scratch, or give up.
    private func retryOrFail(_ message: String) {
        let next: Int? = lock.withLock { userCancelled ? nil : rotation.fail() }
        if lock.withLock({ userCancelled }) { return }
        guard let n = next else { finish(.failed(message)); return }
        defaults.set(n, forKey: Self.mirrorKey)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { self.launchCurrent() }
    }

    private func mirrorName() -> String {
        lock.withLock { config.flatMap { $0.mirrors.indices.contains(rotation.index) ? $0.mirrors[rotation.index].name : nil } ?? "" }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = config?.partsTotalBytes ?? (totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : ModelManager.expectedBytes)
        onEvent?(.progress(done: totalBytesWritten, total: total, part: 1, parts: 1, mirror: mirrorName()))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            retryOrFail("http \(http.statusCode)"); return
        }
        // The temporary file is deleted when this method returns: move it first, verify afterwards.
        guard let dir = lock.withLock({ directory }), let c = lock.withLock({ config }) else { return }
        let staged = dir.appendingPathComponent(c.fileName + ".downloaded")
        do {
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            retryOrFail(error.localizedDescription); return
        }
        onEvent?(.verifying)
        DispatchQueue.global(qos: .utility).async { self.verifyAndInstall(staged) }
    }

    private func verifyAndInstall(_ staged: URL) {
        guard let c = lock.withLock({ config }), let dest = lock.withLock({ destination }) else { return }
        let part = c.parts[0]
        let size = (try? FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int64) ?? -1
        guard size == part.bytes, Self.sha256(of: staged) == part.sha256 else {
            try? FileManager.default.removeItem(at: staged)
            retryOrFail("sha256"); return
        }
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: staged, to: dest)
            ModelManager.protectModel(dest)
            finish(.finished)
        } catch {
            finish(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error else { return }      // success is handled in didFinishDownloadingTo
        if (error as NSError).code == NSURLErrorCancelled, lock.withLock({ userCancelled }) { return }
        retryOrFail(error.localizedDescription)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let c: (@Sendable () -> Void)? = lock.withLock {
            let c = _completion; _completion = nil
            if c == nil { eventsDelivered = true }
            return c
        }
        DispatchQueue.main.async { c?() }
    }

    static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 16 << 20), !chunk.isEmpty {
            autoreleasepool { hasher.update(data: chunk) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
