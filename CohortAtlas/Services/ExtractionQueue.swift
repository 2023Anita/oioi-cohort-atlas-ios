// OiOi Cohort Atlas · b17 background extraction queue (device only, no network).
//
// Replaces the modal "正在抽取…" overlay: extraction runs in the background while the person keeps working.
//   1. 快速 (quick) for every queued record — admission segments from b16's splitter are separate records — in order:
//      read pages (n/N, text layer, OCR only where missing) → rules (lab tables, diagnoses lists …) → rule fields
//      (入院/出院日期, ASA, ECOG, TNM, "label：value") → saved as pending facts at once (seconds).
//   2. 完整 (full), automatically afterwards when the on-device model is on: only the routed pages and only the fields
//      the rules did not settle go to the model (CohortCore.ModelPlanner), call k of N, then the merged result
//      replaces the record's pending facts. Everything stays pending review.
// Progress per record (step, pages, model call k/N) and the remaining time (from measured page / model rates;
// "估算中" until enough is measured) are published for ExtractionStatusBar / ExtractionProgressView; per-stage
// timings are stored with each run (ExtractionRun.stages) and listed in the diagnostics section.
// iOS 26: a BGContinuedProcessingTask keeps the work going when the person leaves the app (system progress UI).
// The model never computes statistics: it copies values a record states; ModelPlanner.apply validates them.

import Foundation
import Observation
import CohortCore
import CohortStore
#if canImport(BackgroundTasks)
@preconcurrency import BackgroundTasks
#endif

@MainActor
@Observable
final class ExtractionQueue {
    private(set) var jobs: [ExtractionJobProgress] = []
    private(set) var rates = ExtractionRates()
    private(set) var running = false
    var showDetail = false
    /// The finished summary bar was closed.
    var barDismissed = false
    /// Last finished runs' stage timings (diagnostics), newest first.
    private(set) var recentStages: [(title: String, stages: ExtractionStages)] = []

    @ObservationIgnored private var pending: [(Document, ProjectSnapshot, LabDictionary, Bool)] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var states: [String: JobState] = [:]

    /// What the full step needs from the quick step (kept in memory between the two).
    private struct JobState {
        var document: Document
        var project: ProjectSnapshot
        var dictionary: LabDictionary
        var pages: [PageText] = []
        var input: ExtractionInput?
        var output: ExtractionOutput?
        var plan: ModelPlan?
        var llmFields: [FieldDefinition] = []
        var started = ContinuousClock.now
        var textSource = "pdfText"
    }

    static let ratesKey = "ca.extract.rates"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.ratesKey), let r = try? JSONDecoder().decode(ExtractionRates.self, from: d) {
            rates = r.decayed()
        }
    }

    var isActive: Bool { jobs.contains { !$0.isFinished } }
    var fraction: Double { ExtractionETA.fraction(jobs) }
    var remainingSeconds: Double? { ExtractionETA.remaining(jobs, rates: rates) }
    var finishedCount: Int { jobs.filter(\.isFinished).count }
    var quickCount: Int { jobs.filter { $0.quickReady || $0.isFinished }.count }
    var current: ExtractionJobProgress? {
        jobs.first(where: { !$0.isFinished && $0.step != .queued && $0.step != .quickReady }) ?? jobs.first(where: { !$0.isFinished })
    }

    // MARK: enqueue

    /// Queue records of one project (each must belong to a patient). Returns at once; work runs in the background.
    func enqueue(_ docs: [Document], model: AppModel) {
        guard let s = model.snapshot else { return }
        let useModel = Self.simulated || ModelManager.shared.enabled
        if !isActive { jobs.removeAll { $0.isFinished } ; barDismissed = false }
        for d in docs where !jobs.contains(where: { $0.id == d.id && !$0.isFinished }) {
            guard d.patientId != nil else { model.errorMessage = L("documents.needsPatient"); continue }
            jobs.removeAll { $0.id == d.id }
            jobs.append(ExtractionJobProgress(id: d.id, title: d.fileName, pageCount: d.pageCount, usesModel: useModel))
            pending.append((d, s, model.labDictionary, useModel))
        }
        guard worker == nil, !pending.isEmpty else { return }
        running = true
        ExtractionBackground.begin(queue: self)
        worker = Task { @MainActor [weak self] in
            await self?.drain(model: model)
        }
    }

    private func update(_ id: String, _ change: (inout ExtractionJobProgress) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
        ExtractionBackground.progress(fraction, finished: finishedCount, total: jobs.count)
    }

    private func drain(model: AppModel) async {
        while !pending.isEmpty {
            let batch = pending
            pending.removeAll()
            // 1. Quick results for the whole batch first: every record shows its rule results within seconds.
            for (doc, snap, dict, useModel) in batch {
                await quick(doc, snapshot: snap, dictionary: dict, useModel: useModel, model: model)
            }
            if batch.contains(where: { $0.3 }) && batch.count > 0 { model.toast = L("extract.toast.quick") }
            // 2. Full (model) step, record by record.
            for (doc, _, _, useModel) in batch where useModel {
                await full(doc.id, model: model)
            }
        }
        saveRates()
        running = false
        worker = nil
        ExtractionBackground.end(success: !jobs.contains { $0.step == .failed })
        model.toast = jobs.contains { $0.step == .failed } ? L("extract.toast.someFailed") : L("documents.extracted")
    }

    private func saveRates() {
        if let d = try? JSONEncoder().encode(rates.decayed()) { UserDefaults.standard.set(d, forKey: Self.ratesKey) }
    }

    // MARK: quick

    private func quick(_ doc: Document, snapshot s: ProjectSnapshot, dictionary: LabDictionary, useModel: Bool, model: AppModel) async {
        let id = doc.id
        var st = JobState(document: doc, project: s, dictionary: dictionary)
        let clock = ContinuousClock()
        st.started = clock.now
        var stages = ExtractionStages()
        update(id) { $0.step = .reading }
        guard let url = DocumentPipeline.fileURL(doc) else { fail(id, DocumentPipelineError.unreadable); return }
        do {
            let t0 = clock.now
            let delay = Self.simulated ? Self.simulatedSecondsPerPage : 0
            let pages = try await Task.detached(priority: .userInitiated) { () throws -> [PageText] in
                try DocumentPipeline.readPages(pdfURL: url, perPageDelay: delay) { done, total in
                    Task { @MainActor [weak self] in
                        self?.update(id) { $0.pagesRead = done; $0.pageCount = max(1, total) }
                    }
                }.0
            }.value
            stages.readSeconds = (clock.now - t0).seconds
            rates.notePages(pages.count, seconds: stages.readSeconds)
            st.pages = pages
            st.textSource = pages.allSatisfy { $0.source == .pdfText } ? "pdfText" : pages.allSatisfy { $0.source == .ocr } ? "ocr" : "mixed"
            update(id) { $0.pagesRead = pages.count; $0.pageCount = max(1, pages.count); $0.step = .rules; $0.characters = pages.reduce(0) { $0 + $1.text.count } }

            // Rules → rule fields → routing + model plan (off the main actor; all pure CohortCore).
            let patientId = doc.patientId ?? ""
            let fields = s.fields.filter { $0.collection != .derived }
            let have = Set(s.values.filter { $0.patientId == patientId && ($0.isPresent || $0.missing != nil) }.map(\.fieldKey))
            let targets = Set(s.rules.map(\.targetFieldKey))
            let projectId = s.project.id
            let input = ExtractionInput(documentId: doc.id, patientId: patientId, kind: doc.kind, pages: pages, fields: fields)
            let r = await Task.detached(priority: .userInitiated) { () -> (ExtractionOutput, RuleFieldFiller.Result, ModelPlan?, [FieldDefinition], [Double]) in
                let c = ContinuousClock()
                let a = c.now
                var out = RuleEngine(dictionary: dictionary).extractSync(input, projectId: projectId)
                let b = c.now
                let rf = RuleFieldFiller.fill(fields: fields.filter { !have.contains($0.key) }, pages: pages, ruleLabs: out.labs,
                                              derivationTargets: targets, patientId: patientId, projectId: projectId, documentId: input.documentId)
                out.fieldValues += rf.values
                let d = c.now
                let llm = fields.filter { !have.contains($0.key) && !rf.covered.contains($0.key) && $0.type != .text }
                let plan = useModel ? ModelPlanner.plan(input: input, ruleOutput: out, llmFields: llm, fieldsByRules: Array(rf.covered)) : nil
                let e = c.now
                return (out, rf, plan, llm, [(b - a).seconds, (d - b).seconds, (e - d).seconds])
            }.value
            stages.ruleSeconds = r.4[0]; stages.ruleFieldSeconds = r.4[1]; stages.routeSeconds = r.4[2]
            stages.pages = pages.count
            stages.fieldsByRules = r.1.covered.count
            if let plan = r.2 {
                stages.pagesToModel = plan.pagesToModel.count; stages.pagesSkipped = plan.skippedPages.count
                stages.modelCalls = plan.calls.count; stages.promptCharacters = plan.promptCharacters; stages.maxTokensTotal = plan.maxTokensTotal
                stages.fieldsToModel = plan.fieldsToModel.count
            }
            st.input = input; st.output = r.0; st.plan = r.2; st.llmFields = r.3

            // Save the quick result now (pending). With the model on, the run record waits for the full result.
            let ts = clock.now
            stages.quickReadySeconds = (ts - t0).seconds
            if Self.simulated { try? await Task.sleep(for: .seconds(Self.simulatedRuleSeconds)) }
            let finalNow = !useModel
            var run: ExtractionRun?
            if finalNow {
                stages.totalSeconds = (clock.now - st.started).seconds
                run = makeRun(st, output: r.0, stages: stages, modelStatus: "", metrics: nil)
            }
            var saveOK = false
            model.perform({ repo in
                try repo.saveExtraction(r.0, document: doc, actor: model.reviewer, run: run)
                _ = try repo.runDerivations(projectId: projectId, actor: "rule")
                saveOK = true
            })
            stages.saveSeconds = (clock.now - ts).seconds
            states[id] = st
            update(id) {
                $0.stages = stages
                $0.quickReady = true
                $0.step = saveOK ? (finalNow ? .done : .quickReady) : .failed
                if let plan = r.2 { $0.modelTotal = plan.calls.count; $0.unitsTotal = plan.workUnits }
            }
            if finalNow { remember(doc.fileName, stages) }
        } catch {
            fail(id, error)
        }
    }

    // MARK: full

    private func full(_ id: String, model: AppModel) async {
        guard var st = states[id], let input = st.input, var out = st.output, let plan = st.plan,
              jobs.first(where: { $0.id == id })?.step == .quickReady else { return }
        let clock = ContinuousClock()
        var stages = jobs.first { $0.id == id }?.stages ?? ExtractionStages()
        let engine: (any OnDeviceModel)?
        if Self.simulated { engine = SimulatedExtractionModel.shared } else { engine = ModelManager.shared.engine() }
        guard let engine else {
            let reason = ModelManager.shared.unavailableReason
            update(id) { $0.modelSkippedReason = reason; $0.step = .saving }
            stages.totalSeconds = (clock.now - st.started).seconds
            let run = makeRun(st, output: out, stages: stages, modelStatus: "skipped: \(reason)", metrics: nil)
            model.perform({ try $0.saveExtractionRun(run) })
            update(id) { $0.stages = stages; $0.step = .done }
            remember(st.document.fileName, stages)
            states[id] = nil
            return
        }
        update(id) { $0.step = .model; $0.modelDone = 0; $0.modelTotal = plan.calls.count; $0.unitsTotal = plan.workUnits; $0.unitsDone = 0 }
        let tm = clock.now
        await engine.beginExtraction()
        var failure: (any Error)?
        for (k, call) in plan.calls.enumerated() {
            let tc = clock.now
            do {
                let answer = try await engine.generate(call)
                ModelPlanner.apply(answer, call: call, input: input, fields: st.llmFields, out: &out, projectId: st.project.project.id,
                                   modelVersion: engine.versionTag, dictionary: st.dictionary)
            } catch {
                failure = error
                break
            }
            let secs = (clock.now - tc).seconds
            stages.modelCallSeconds.append(secs)
            rates.noteCall(units: call.workUnits, seconds: secs)
            update(id) { $0.modelDone = k + 1; $0.unitsDone += call.workUnits }
        }
        let (metrics, prefix) = await engine.finishExtraction(error: failure)
        stages.modelSeconds = (clock.now - tm).seconds
        stages.modelLoadSeconds = metrics.loadSeconds
        stages.prefixReuse = prefix
        var status = failure == nil ? "ok" : "error: \(failure!.localizedDescription)"
        if let kind = metrics.errorKind { status = "error[\(kind.rawValue)]: " + (metrics.errorMessage ?? "") }
        if failure == nil { out.engine = "\(out.engine)+\(engine.versionTag)" }
        update(id) { $0.step = .saving }
        let ts = clock.now
        stages.totalSeconds = (ts - st.started).seconds
        // A failed model step keeps the quick result (already saved); only the run record is added.
        let run = makeRun(st, output: out, stages: stages, modelStatus: status, metrics: metrics)
        model.perform({ repo in
            if failure == nil {
                try repo.saveExtraction(out, document: st.document, actor: model.reviewer, run: run)
                _ = try repo.runDerivations(projectId: st.project.project.id, actor: "rule")
            } else {
                try repo.saveExtractionRun(run)
            }
        })
        stages.saveSeconds += (clock.now - ts).seconds
        st.output = out
        update(id) { $0.stages = stages; $0.step = .done; if failure != nil { $0.error = status } }
        remember(st.document.fileName, stages)
        states[id] = nil
    }

    private func makeRun(_ st: JobState, output: ExtractionOutput, stages: ExtractionStages, modelStatus: String, metrics: ModelRunMetrics?) -> ExtractionRun {
        ExtractionRun(projectId: st.project.project.id, documentId: st.document.id, engine: output.engine, pageCount: st.pages.count,
                      textSource: st.textSource, characterCount: st.pages.reduce(0) { $0 + $1.text.count },
                      readSeconds: stages.readSeconds, ruleSeconds: stages.ruleSeconds + stages.ruleFieldSeconds, modelSeconds: stages.modelSeconds,
                      totalSeconds: stages.totalSeconds, modelStatus: modelStatus, items: EvalItems.from(output, documentId: st.document.id),
                      modelMetrics: metrics, stages: stages)
    }

    private func fail(_ id: String, _ error: any Error) {
        update(id) { $0.step = .failed; $0.error = AppErrorText.message(error) }
        states[id] = nil
    }

    private func remember(_ title: String, _ stages: ExtractionStages) {
        recentStages.insert((title, stages), at: 0)
        if recentStages.count > 12 { recentStages.removeLast() }
    }

    // MARK: UI tests (-CA_B17_SIM): slow page reading + a stand-in model, so progress and quick → full can be seen.

    nonisolated static let simulated = AppModel.isUITest && ProcessInfo.processInfo.arguments.contains("-CA_B17_SIM")
    nonisolated static let simulatedSecondsPerPage = 0.35
    nonisolated static let simulatedRuleSeconds = 0.6
}

/// UI tests only: answers every planned call after a pause with an empty (valid) answer. No patient data leaves.
actor SimulatedExtractionModel: OnDeviceModel {
    static let shared = SimulatedExtractionModel()
    nonisolated let versionTag = "sim-model"
    func beginExtraction() {}
    func generate(_ call: ModelCall) async throws -> String {
        try await Task.sleep(for: .seconds(1.6))
        return call.kind == .fields ? #"{"f":[]}"# : #"{"diagnoses":[],"procedures":[],"medications":[],"allergies":[],"lab_corrections":[],"f":[]}"#
    }
    func finishExtraction(error: (any Error)?) -> (ModelRunMetrics, String) { (ModelRunMetrics(), "clone") }
    func runMetrics() -> ModelRunMetrics { ModelRunMetrics() }
    func deviceTest() async -> ModelDeviceTest {
        ModelDeviceTest(deviceModel: "sim", physicalMemoryBytes: 0, modelFileBytes: 0, runtime: "sim", metrics: ModelRunMetrics(), answerSeconds: nil, answerPreview: "")
    }
    func complete(system: String, user: String, schemaJSON: String?, maxTokens: Int) async throws -> String { "{}" }
}

// MARK: - iOS 26 continued processing

/// Keeps extraction going when the person leaves the app (iOS 26 BGContinuedProcessingTask, system progress UI).
/// Earlier systems: work continues while the app stays in the foreground. Never in UI tests.
@MainActor
enum ExtractionBackground {
    static let prefix = "com.oioiacademy.cohortatlas.extract"
    #if canImport(BackgroundTasks)
    private static var task: AnyObject?
    #endif
    private static var lastFraction = 0.0

    static func begin(queue: ExtractionQueue) {
        guard !AppModel.isUITest else { return }
        #if canImport(BackgroundTasks)
        if #available(iOS 26.0, *) {
            let id = "\(prefix).\(NewID.make())"
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil, launchHandler: launchHandler())
            guard ok else { return }
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: L("extract.bg.title"), subtitle: L("extract.bg.subtitle"))
            request.strategy = .fail
            do { try BGTaskScheduler.shared.submit(request) } catch { /* not allowed now: foreground only */ }
        }
        #endif
    }

    #if canImport(BackgroundTasks)
    /// Built outside the main actor: the system calls it on a background queue (a main-actor closure would trap).
    @available(iOS 26.0, *)
    nonisolated static func launchHandler() -> (BGTask) -> Void {
        { t in
            guard let t = t as? BGContinuedProcessingTask else { t.setTaskCompleted(success: false); return }
            t.progress.totalUnitCount = 1000
            t.expirationHandler = { t.setTaskCompleted(success: false) }
            Task { @MainActor in ExtractionBackground.attach(t) }
        }
    }

    @available(iOS 26.0, *)
    static func attach(_ t: BGContinuedProcessingTask) {
        task = t
        t.progress.completedUnitCount = Int64(lastFraction * 1000)
    }
    #endif

    static func progress(_ fraction: Double, finished: Int, total: Int) {
        lastFraction = fraction
        #if canImport(BackgroundTasks)
        if #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask {
            t.progress.completedUnitCount = Int64(min(1, fraction) * 1000)
        }
        #endif
    }

    static func end(success: Bool) {
        #if canImport(BackgroundTasks)
        if #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask {
            t.progress.completedUnitCount = t.progress.totalUnitCount
            t.setTaskCompleted(success: success)
        }
        task = nil
        #endif
        lastFraction = 0
    }
}
