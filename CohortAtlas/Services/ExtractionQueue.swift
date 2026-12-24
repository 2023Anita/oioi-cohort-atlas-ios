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
// b18 (device hang, build 13): every model call runs under ModelCallGuard — a time limit per call (measured speed × 4,
// 90 s … 4 min), a part over its limit is cancelled and skipped while the other parts and records go on; no model call
// starts while the app is in the background (UIApplication background time keeps the rest going), and a call that was
// suspended there is retried once when the app is back; 跳过大模型 (this record / all) ends the model step at once and
// keeps the quick result for review. Phase, seconds waited and time limit of the running part are published.

// b22 (build 16, 6 records at once: two stayed 排队中 behind a stuck part; "准备中 · 已等 1 秒" never moved; 跳过 did
// nothing): two lines (CohortCore.ExtractionScheduler) — the quick line runs every new record's rules at once, whenever
// it was queued; the model line takes records with their quick result, one at a time. The queue never awaits the
// engine: 跳过 ends the running part through its ModelCallControl; a cancelled call that stays out while the next part
// cannot start, or an old engine that is not released, makes the engine unresponsive — the rest keep their quick
// results as 待补全 and the model stays off until the app is opened again. Leaving the app cancels a running part (no
// GPU work in the background) and it runs again on return. The queue is kept across launches (ExtractionJournal):
// records without a quick result get their rules again on the next launch, the others are listed as 待补全 with
// 补跑大模型.

import Foundation
import Observation
import CohortCore
import CohortStore
#if canImport(BackgroundTasks)
@preconcurrency import BackgroundTasks
#endif
#if canImport(UIKit)
import UIKit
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
    /// b22 (P4): the engine stopped answering in this process — the model stays off until the app is opened again.
    private(set) var engineUnresponsive = false

    @ObservationIgnored private var scheduler = ExtractionScheduler()
    @ObservationIgnored private var inputs: [String: (Document, ProjectSnapshot, LabDictionary)] = [:]
    @ObservationIgnored private var quickWorker: Task<Void, Never>?
    @ObservationIgnored private var modelWorker: Task<Void, Never>?
    @ObservationIgnored private var states: [String: JobState] = [:]
    /// b22 (P2): the part running now and its record (跳过 ends it here, without the engine).
    @ObservationIgnored private var control: ModelCallControl?
    @ObservationIgnored private var controlJobId: String?
    /// b22 (P4): cancelled calls whose native part has not come back yet (ticket, when it was cancelled).
    @ObservationIgnored private var cancelledTickets: [(ticket: ModelCallTicket, at: Date)] = []
    /// b22 (P6): kept across launches.
    @ObservationIgnored private var journal: [PendingExtraction] = []
    @ObservationIgnored private var recoveredProjects: Set<String> = []
    /// Records re-read after a relaunch (rules only): 待补全 once their quick result is out.
    @ObservationIgnored private var pendingAfterQuick: Set<String> = []
    @ObservationIgnored private var toastQuick = false
    /// b27 全部重新抽取: records read again — each re-reads only its own pending values and the gaps; values a person
    /// decided stay out of the run (ReextractTargets.settled).
    @ObservationIgnored private var reextractIds: Set<String> = []
    /// b27 一键抽取 · 取消: records dropped before they began (nil = not cancelled), for the toast at the end.
    @ObservationIgnored private var cancelledWaiting: Int?
    /// b27: records finished by the last run (the 今天 card's 已抽取 N 份 · 去「待处理」 line).
    private(set) var lastRunFinished = 0

    // b18: skip / background / tests.
    /// Records whose model step the person skipped; `skipAllModel` covers every record of this run.
    @ObservationIgnored private var skipModelIds: Set<String> = []
    private(set) var skipAllModel = false
    private(set) var inBackground = false
    @ObservationIgnored private(set) var backgroundEpoch = 0
    @ObservationIgnored private var backgroundSince: Date?
    @ObservationIgnored private(set) var lastBackgroundSeconds: Double = 0
    #if canImport(UIKit)
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    /// Hosted tests: a stand-in model (used instead of ModelManager's), the watchdog's bounds, the suspension
    /// threshold, and whether system background APIs may be used.
    @ObservationIgnored var testModel: (any OnDeviceModel)?
    @ObservationIgnored var timeoutBounds: (floor: Double, ceiling: Double)?
    @ObservationIgnored var suspendThreshold = ModelWatchdog.suspendThreshold
    @ObservationIgnored var tickInterval: Duration = .milliseconds(500)
    @ObservationIgnored var systemBackgroundAllowed = !AppModel.isUITest && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    /// b22: when the engine counts as unresponsive, and when a part offers 强制跳过 (UI tests shorten both).
    @ObservationIgnored var unresponsiveAfter = EngineHealth.threshold()
    let stallSeconds = ModelStall.stallSeconds()
    /// A part interrupted by leaving the app runs again this many times.
    static let maxSuspendRetries = 3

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
        // UI tests start from an empty queue, except the b22 relaunch test (its database is kept on disk).
        if AppModel.isUITest && !B22Fixture.keepsJournal { ExtractionJournal.save([]) }
        journal = ExtractionJournal.load()
    }

    var isActive: Bool { jobs.contains { !$0.isFinished } }
    /// b28: the record is queued or being read (it cannot be deleted now).
    func isInWork(_ id: String) -> Bool { jobs.contains { $0.id == id && !$0.isFinished } }
    var fraction: Double { ExtractionETA.fraction(jobs) }
    var remainingSeconds: Double? { ExtractionETA.remaining(jobs, rates: rates) }
    var finishedCount: Int { jobs.filter(\.isFinished).count }
    var quickCount: Int { jobs.filter { $0.quickReady || $0.isFinished }.count }
    var current: ExtractionJobProgress? {
        jobs.first(where: { $0.step == .model }) ??
        jobs.first(where: { !$0.isFinished && $0.step != .queued && $0.step != .quickReady }) ?? jobs.first(where: { !$0.isFinished })
    }
    /// UI tests (b22 fixture, B22MainProbe): both lines' state for a failing test's message — scheduler state per
    /// record, the record's step / pages read, whether each line's worker is alive, and the main-thread probe.
    var uiTestState: String {
        let sched = scheduler.entries.map { e -> String in
            let j = jobs.first { $0.id == e.id }
            let name = j.map { String($0.title.dropFirst(5).prefix(4)) } ?? "?"
            return "\(name):\(e.state.rawValue)/\(j?.step.rawValue ?? "-")/p\(j?.pagesRead ?? -1)\((j?.quickReady ?? false) ? "/q" : "")"
        }.joined(separator: ",")
        return "QW=\(quickWorker != nil) MW=\(modelWorker != nil) [\(sched)] " + B22MainProbe.shared.summary
    }

    /// b22 (P6): records whose model step is still to be done (待补全).
    var deferredJobs: [ExtractionJobProgress] { jobs.filter { $0.isFinished && $0.modelDeferred } }

    // MARK: enqueue

    /// Queue records of one project (each must belong to a patient). Returns at once; work runs in the background.
    /// `useModel` nil: the model when it is on. b22: the quick line starts on them at once, whatever the model line does.
    func enqueue(_ docs: [Document], model: AppModel, useModel: Bool? = nil, reextract: Bool = false, newWork: Bool = true) {
        guard let s = model.snapshot else { return }
        // b31: new extraction on a locked install (paid model, trial over) opens the unlock screen instead. Work that was
        // already started (recovered after a restart, the model step of records read before) finishes (newWork false).
        if newWork { guard LicenceManager.shared.requireFull(.extract) else { return } }
        let wanted = useModel ?? (testModel != nil || Self.simulated || ModelManager.shared.enabled)
        if !isActive {
            jobs.removeAll { $0.isFinished && !$0.modelDeferred }
            barDismissed = false; skipAllModel = false; skipModelIds.removeAll()
            scheduler.startOverIfIdle()
        }
        var added = false
        for d in docs {
            guard d.patientId != nil else { model.errorMessage = L("documents.needsPatient"); continue }
            guard !model.isPendingDelete(d.id) else { continue }                    // b28: being deleted (undo window)
            guard !model.isPendingDelete(d.patientId) else { continue }             // b29: its patient is being deleted
            guard scheduler.enqueue(d.id, wantsModel: wanted) else { continue }      // still in work
            if reextract { reextractIds.insert(d.id) } else { reextractIds.remove(d.id) }
            jobs.removeAll { $0.id == d.id }
            jobs.append(ExtractionJobProgress(id: d.id, title: d.fileName, pageCount: d.pageCount, usesModel: wanted))
            inputs[d.id] = (d, s, model.labDictionary)
            ExtractionJournal.upsert(PendingExtraction(documentId: d.id, projectId: s.project.id, quickDone: false,
                                                       modelPending: wanted || pendingAfterQuick.contains(d.id)), in: &journal)
            added = true
        }
        saveJournal()
        guard added else { return }
        if !running {
            running = true
            if systemBackgroundAllowed { ExtractionBackground.begin(queue: self) }
        }
        kick(model)
    }

    private func update(_ id: String, _ change: (inout ExtractionJobProgress) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
        ExtractionBackground.progress(fraction, finished: finishedCount, total: jobs.count)
    }

    /// Start whichever line has work and is idle.
    private func kick(_ model: AppModel) {
        if quickWorker == nil, scheduler.hasQuickWork {
            quickWorker = Task { @MainActor [weak self] in await self?.runQuickLine(model: model) }
        }
        if modelWorker == nil, scheduler.hasModelWork {
            modelWorker = Task { @MainActor [weak self] in await self?.runModelLine(model: model) }
        }
    }

    /// P1 quick line: rules + save for every queued record, in order, never waiting for the model.
    private func runQuickLine(model: AppModel) async {
        while let id = scheduler.nextQuick() {
            guard let inp = inputs[id] else { scheduler.quickFinished(id, ok: false, needsModel: false); continue }
            let (doc, snap, dict) = inp
            let wants = scheduler.entries.first { $0.id == id }?.wantsModel ?? false
            let r = await quick(doc, snapshot: snap, dictionary: dict, useModel: wants, model: model)
            scheduler.quickFinished(id, ok: r.ok, needsModel: r.needsModel)
            if r.ok && wants && r.needsModel {
                toastQuick = true
                ExtractionJournal.upsert(PendingExtraction(documentId: id, projectId: snap.project.id, quickDone: true, modelPending: true), in: &journal)
            } else if r.ok && pendingAfterQuick.contains(id) {
                // Re-read after a relaunch: the model step is still to be done (补跑大模型).
                pendingAfterQuick.remove(id)
                update(id) { $0.modelDeferred = true }
                ExtractionJournal.upsert(PendingExtraction(documentId: id, projectId: snap.project.id, quickDone: true, modelPending: true), in: &journal)
            } else {
                ExtractionJournal.remove(id, from: &journal)
            }
            saveJournal()
            kick(model)
        }
        quickWorker = nil
        if toastQuick && modelWorker != nil { model.toast = L("extract.toast.quick") }
        toastQuick = false
        finishIfIdle(model)
    }

    /// P1 model line: one record at a time, only records with their quick result.
    private func runModelLine(model: AppModel) async {
        while let action = scheduler.nextModel() {
            switch action {
            case .run(let id):
                await full(id, model: model)
            case .skip(let id):
                if let st = states[id], let out = st.output {
                    skipFull(id, st: st, output: out, stages: jobs.first { $0.id == id }?.stages ?? ExtractionStages(), model: model)
                } else {
                    update(id) { $0.step = .done; $0.modelSkippedByUser = true }
                }
                ExtractionJournal.remove(id, from: &journal); saveJournal()
            case .deferred(let id):
                deferFull(id, model: model)
            }
        }
        modelWorker = nil
        kick(model)
        finishIfIdle(model)
    }

    private func finishIfIdle(_ model: AppModel) {
        guard quickWorker == nil, modelWorker == nil, scheduler.isIdle, running else { return }
        saveRates()
        running = false
        skipAllModel = false
        skipModelIds.removeAll()
        inputs.removeAll()
        reextractIds.removeAll()
        lastRunFinished = jobs.filter { $0.step == .done }.count
        if let dropped = cancelledWaiting {
            // b27: 一键抽取 · 取消 — what was done stays (pending review); the rest is still 未抽取.
            cancelledWaiting = nil
            if systemBackgroundAllowed { ExtractionBackground.end(success: true) }
            endBackgroundTime()
            model.toast = LF("oneTap.cancelled", lastRunFinished, dropped)
            return
        }
        if systemBackgroundAllowed { ExtractionBackground.end(success: !jobs.contains { $0.step == .failed }) }
        endBackgroundTime()
        if engineUnresponsive && jobs.contains(where: \.modelDeferred) {
            model.toast = L("extract.toast.unresponsive")
        } else {
            if jobs.contains(where: { $0.step == .failed }) {
                model.toast = L("extract.toast.someFailed")
            } else if AppModel.launchNudgeAllowed {
                // b26: the closable 待处理 reminder (tap → 待处理), at most once per session; nothing waiting → no reminder.
                model.offerInboxNudge(.extracted)
            } else {
                // UI tests written before b26: the short toast as before.
                model.toast = L("documents.extracted")
            }
        }
    }

    private func saveRates() {
        if let d = try? JSONEncoder().encode(rates.decayed()) { UserDefaults.standard.set(d, forKey: Self.ratesKey) }
    }

    private func saveJournal() { ExtractionJournal.save(journal) }

    // MARK: quick

    /// Returns whether it was saved and whether a model step follows.
    private func quick(_ doc: Document, snapshot s: ProjectSnapshot, dictionary: LabDictionary, useModel: Bool, model: AppModel) async -> (ok: Bool, needsModel: Bool) {
        let id = doc.id
        var st = JobState(document: doc, project: s, dictionary: dictionary)
        let clock = ContinuousClock()
        st.started = clock.now
        var stages = ExtractionStages()
        update(id) { $0.step = .reading }
        guard let url = DocumentPipeline.fileURL(doc) else { fail(id, DocumentPipelineError.unreadable); return (false, false) }
        do {
            let t0 = clock.now
            let delay = Self.simulated ? (B27Synthetic.slowPages ?? B22Fixture.secondsPerPage(doc.fileName, default: Self.simulatedSecondsPerPage)) : 0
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
            // b27: 全部重新抽取 re-reads this record's own pending values and the gaps, never a value a person decided.
            let have = ReextractTargets.settled(values: s.values, patientId: patientId, documentId: doc.id, reextract: reextractIds.contains(id))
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
                // b19: every value gets its place on the page (from its fact, or found by label + value).
                SourceAttach.locate(&out, pages: pages, fields: fields, dictionary: dictionary)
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
            if finalNow { remember(doc.fileName, stages); states[id] = nil }
            return (saveOK, saveOK && !finalNow)
        } catch {
            fail(id, error)
            return (false, false)
        }
    }

    // MARK: full

    private func full(_ id: String, model: AppModel) async {
        guard var st = states[id], let input = st.input, var out = st.output, let plan = st.plan,
              jobs.first(where: { $0.id == id })?.step == .quickReady else {
            scheduler.modelFinished(id)
            return
        }
        let clock = ContinuousClock()
        var stages = jobs.first { $0.id == id }?.stages ?? ExtractionStages()
        let engine: (any OnDeviceModel)?
        if let t = testModel { engine = t } else if Self.simulated { engine = SimulatedExtractionModel.shared } else { engine = ModelManager.shared.engine() }
        if modelSkipped(id) {
            // 跳过大模型 tapped before this record's model step began.
            skipFull(id, st: st, output: out, stages: stages, model: model)
            scheduler.modelFinished(id)
            ExtractionJournal.remove(id, from: &journal); saveJournal()
            return
        }
        guard let engine else {
            let reason = ModelManager.shared.unavailableReason
            update(id) { $0.modelSkippedReason = reason; $0.step = .saving }
            stages.totalSeconds = (clock.now - st.started).seconds
            let run = makeRun(st, output: out, stages: stages, modelStatus: "skipped: \(reason)", metrics: nil)
            model.perform({ try $0.saveExtractionRun(run) })
            update(id) { $0.stages = stages; $0.step = .done }
            remember(st.document.fileName, stages)
            states[id] = nil
            scheduler.modelFinished(id)
            ExtractionJournal.remove(id, from: &journal); saveJournal()
            return
        }
        update(id) { $0.step = .model; $0.modelDone = 0; $0.modelTotal = plan.calls.count; $0.unitsTotal = plan.workUnits; $0.unitsDone = 0 }
        let tm = clock.now
        engine.beginExtraction()                       // b22: no await — never waits for the engine actor
        var failure: (any Error)?
        var ends: [ModelCallEnd] = [], limits: [Double] = [], attemptSeconds: [Double] = [], attemptParts: [Int] = []
        var stuckAt: [String] = []
        var answered = 0, timeouts = 0, busy = 0, retries = 0
        var unresponsive = false
        let bounds = timeoutBounds ?? ModelWatchdog.bounds()
        calls: for (k, call) in plan.calls.enumerated() {
            let limit = ModelWatchdog.limit(units: call.workUnits, secondsPerUnit: rates.secondsPerUnit, floor: bounds.floor, ceiling: bounds.ceiling)
            limits.append(limit)
            var attempt = 0
            while true {
                let tc = clock.now
                let now = Date()
                update(id) {
                    $0.callLimit = limit; $0.callWaited = 0; $0.callPhase = .waitingForEngine
                    $0.callStartedAt = now; $0.phaseSince = now; $0.lastHeartbeat = now
                }
                let outcome = await ModelCallGuard.run(call, engine: engine, limit: limit, hooks: hooks(for: id, engine: engine))
                let secs = (clock.now - tc).seconds
                let ended = control
                control = nil; controlJobId = nil
                ends.append(outcome.end)
                attemptSeconds.append(secs)
                attemptParts.append(k)
                if case .answer = outcome {} else {
                    // Where the native call stood (诊断), and its ticket while it is still out.
                    stuckAt.append(engine.monitor.crumb.describe() ?? "—")
                    if let t = ended?.ticket, t.isCancelled, !t.isFinished { cancelledTickets.append((t, Date())) }
                }
                switch outcome {
                case .answer(let answer):
                    ModelPlanner.apply(answer, call: call, input: input, fields: st.llmFields, out: &out, projectId: st.project.project.id,
                                       modelVersion: engine.versionTag, dictionary: st.dictionary)
                    answered += 1
                    stages.modelCallSeconds.append(secs)
                    rates.noteCall(units: call.workUnits, seconds: secs)
                    UserDefaults.standard.set(0, forKey: ExtractionJournal.unresponsiveRunsKey)
                case .suspended where attempt < Self.maxSuspendRetries && !modelSkipped(id):
                    attempt += 1; retries += 1
                    update(id) { $0.retries += 1 }
                    continue                                  // the same part once more, now in the foreground
                case .suspended, .timedOut:
                    timeouts += 1                             // part skipped; the next parts and records go on
                    stages.modelCallSeconds.append(secs)
                    update(id) { $0.timeouts += 1 }
                case .failed(let e) where e is ModelUnresponsiveError:
                    // b22 (P4): the engine does not answer — no more model work in this process.
                    busy += 1
                    update(id) { $0.busyParts += 1 }
                    unresponsive = true
                    markEngineUnresponsive()
                    break calls
                case .failed(let e) where e is ModelBusyError:
                    busy += 1                                 // engine still stuck on a cancelled call: skip at once
                    update(id) { $0.busyParts += 1 }
                case .failed(let e):
                    failure = e
                    break calls
                case .skipped:
                    break calls
                }
                break
            }
            update(id) {
                $0.modelDone = k + 1; $0.unitsDone += call.workUnits; $0.callPhase = nil; $0.callWaited = 0; $0.waitingForDesigner = false
                $0.callStartedAt = nil; $0.phaseSince = nil
            }
            if modelSkipped(id) || engineUnresponsive { if engineUnresponsive { unresponsive = true }; break }
        }
        let skippedByUser = modelSkipped(id) && !unresponsive
        let (metrics, prefix) = engine.finishExtraction(error: failure)     // b22: no await
        stages.modelSeconds = (clock.now - tm).seconds
        stages.modelLoadSeconds = metrics.loadSeconds
        stages.prefixReuse = prefix
        stages.modelCallEnds = ends
        stages.modelCallLimits = limits
        stages.modelAttemptSeconds = attemptSeconds
        stages.modelAttemptParts = attemptParts
        stages.modelTraces = metrics.callTraces
        stages.modelTimeouts = timeouts + busy
        stages.modelRetries = retries
        stages.modelSkippedByUser = skippedByUser ? true : nil
        stages.modelStuckAt = stuckAt.isEmpty ? nil : stuckAt
        stages.modelDeferred = unresponsive ? true : nil
        var status = failure == nil ? ModelWatchdog.status(ends, skippedByUser: skippedByUser) : "error: \(failure!.localizedDescription)"
        if failure != nil, let kind = metrics.errorKind { status = "error[\(kind.rawValue)]: " + (metrics.errorMessage ?? "") }
        if unresponsive { status = "deferred: model unresponsive" + (stuckAt.last.map { " (\($0))" } ?? "") }
        // Answers that came back are merged even when other parts timed out or the rest was skipped.
        let merge = failure == nil && answered > 0
        if merge {
            out.engine = "\(out.engine)+\(engine.versionTag)"
            // b19: the model's values carry no coordinates — find them on the pages (or leave them unlocated).
            SourceAttach.locate(&out, pages: input.pages, fields: st.project.fields, dictionary: st.dictionary)
        }
        update(id) { $0.step = .saving }
        let ts = clock.now
        stages.totalSeconds = (ts - st.started).seconds
        // A failed model step keeps the quick result (already saved); only the run record is added.
        let run = makeRun(st, output: out, stages: stages, modelStatus: status, metrics: metrics)
        model.perform({ repo in
            if merge {
                try repo.saveExtraction(out, document: st.document, actor: model.reviewer, run: run)
                _ = try repo.runDerivations(projectId: st.project.project.id, actor: "rule")
            } else {
                try repo.saveExtractionRun(run)
            }
        })
        stages.saveSeconds += (clock.now - ts).seconds
        st.output = out
        update(id) {
            $0.stages = stages; $0.step = .done; $0.callPhase = nil
            if failure != nil { $0.error = status }
            if skippedByUser { $0.modelSkippedByUser = true }
            if unresponsive { $0.modelDeferred = true }
        }
        remember(st.document.fileName, stages)
        states[id] = nil
        scheduler.modelFinished(id, deferred: unresponsive)
        if unresponsive {
            ExtractionJournal.upsert(PendingExtraction(documentId: id, projectId: st.project.project.id, quickDone: true, modelPending: true), in: &journal)
        } else {
            ExtractionJournal.remove(id, from: &journal)
        }
        saveJournal()
    }

    /// b22 (P4): model off for this run — the quick result (saved) stays; the record is 待补全.
    private func deferFull(_ id: String, model: AppModel) {
        guard let st = states[id], let out = st.output else {
            update(id) { $0.step = .done; $0.modelDeferred = true }
            return
        }
        var stages = jobs.first { $0.id == id }?.stages ?? ExtractionStages()
        stages.totalSeconds = (ContinuousClock.now - st.started).seconds
        stages.modelDeferred = true
        let run = makeRun(st, output: out, stages: stages, modelStatus: "deferred: model unresponsive", metrics: nil)
        model.perform({ try $0.saveExtractionRun(run) })
        update(id) { $0.stages = stages; $0.step = .done; $0.modelDeferred = true }
        remember(st.document.fileName, stages)
        states[id] = nil
        ExtractionJournal.upsert(PendingExtraction(documentId: id, projectId: st.project.project.id, quickDone: true, modelPending: true), in: &journal)
        saveJournal()
    }

    private func markEngineUnresponsive() {
        guard !engineUnresponsive else { return }
        engineUnresponsive = true
        scheduler.turnModelOff()
        let d = UserDefaults.standard
        d.set(d.integer(forKey: ExtractionJournal.unresponsiveRunsKey) + 1, forKey: ExtractionJournal.unresponsiveRunsKey)
    }

    /// P4: a cancelled call still out while the next part cannot start, or the old engine not released.
    private func engineLooksUnresponsive(_ phase: ModelCallPhase?) -> Bool {
        cancelledTickets.removeAll { $0.ticket.isFinished }
        let now = Date()
        let oldest = cancelledTickets.map { now.timeIntervalSince($0.at) }.max()
        return EngineHealth.isUnresponsive(phase: phase, oldestCancelledSeconds: oldest, reaperBusySeconds: ModelReaper.shared.busySeconds(now: now),
                                           threshold: unresponsiveAfter)
    }

    // MARK: b18 skip + background

    private func modelSkipped(_ id: String) -> Bool { skipAllModel || skipModelIds.contains(id) }

    /// 跳过大模型 for one record: b22 — its running part ends at once (through its control, never through the engine)
    /// and its quick result is kept for review.
    func skipModel(_ id: String) {
        guard let j = jobs.first(where: { $0.id == id }), !j.isFinished, j.usesModel else { return }
        skipModelIds.insert(id)
        scheduler.skip(id)
        if controlJobId == id { control?.end(.skipped) }
    }

    /// b27 一键抽取 · 取消: records still waiting are dropped (they stay 未抽取 and can be queued again); the record whose
    /// rules run now finishes them (seconds) and keeps its result for review; no further model step starts and a running
    /// model part ends at once through its control (b22 — never by waiting for the engine).
    func cancelAll(model: AppModel) {
        guard isActive else { return }
        let dropped = scheduler.cancelWaiting()
        skipAllModel = true
        control?.end(.skipped)
        for id in dropped {
            inputs[id] = nil
            states[id] = nil
            reextractIds.remove(id)
            pendingAfterQuick.remove(id)
            ExtractionJournal.remove(id, from: &journal)
        }
        let gone = Set(dropped)
        jobs.removeAll { gone.contains($0.id) }
        cancelledWaiting = (cancelledWaiting ?? 0) + dropped.count
        saveJournal()
        kick(model)
        finishIfIdle(model)
    }

    /// 跳过大模型 for every record of this run (also those still waiting).
    func skipModelForAll() {
        guard isActive else { return }
        skipAllModel = true
        scheduler.skipEverything()
        control?.end(.skipped)
    }

    /// b22 (P5): 强制跳过 on a part that does not respond — the same as 跳过 for this record (it never waits for anything).
    func forceSkip(_ id: String) { skipModel(id) }

    /// Whether 跳过大模型 makes sense now (a record still waits for or runs its model step).
    var canSkipModel: Bool {
        !skipAllModel && jobs.contains { !$0.isFinished && $0.usesModel && !skipModelIds.contains($0.id) }
    }

    /// The record that is in its model step now.
    var modelJob: ExtractionJobProgress? { jobs.first { $0.step == .model } }

    /// Model step of a record skipped before it began: the quick result (already saved) stays; the run is recorded.
    private func skipFull(_ id: String, st: JobState, output: ExtractionOutput, stages: ExtractionStages, model: AppModel) {
        var stages = stages
        stages.totalSeconds = (ContinuousClock.now - st.started).seconds
        stages.modelSkippedByUser = true
        let run = makeRun(st, output: output, stages: stages, modelStatus: "skipped: user", metrics: nil)
        model.perform({ try $0.saveExtractionRun(run) })
        update(id) { $0.stages = stages; $0.step = .done; $0.modelSkippedByUser = true }
        remember(st.document.fileName, stages)
        states[id] = nil
    }

    private func hooks(for id: String, engine: any OnDeviceModel) -> ModelCallGuard.Hooks {
        var h = ModelCallGuard.Hooks()
        h.skipRequested = { [weak self] in self?.modelSkipped(id) ?? true }
        h.inBackground = { [weak self] in self?.inBackground ?? false }
        h.backgroundEpoch = { [weak self] in self?.backgroundEpoch ?? 0 }
        h.lastBackgroundSeconds = { [weak self] in self?.lastBackgroundSeconds ?? 0 }
        h.suspendThreshold = suspendThreshold
        h.tickInterval = tickInterval
        h.started = { [weak self] c in self?.control = c; self?.controlJobId = id }
        h.unresponsive = { [weak self] phase in self?.engineLooksUnresponsive(phase) ?? false }
        h.tick = { [weak self] phase, waited in
            let designer = phase == .waitingForEngine && engine.designerBusy
            let now = Date()
            self?.update(id) {
                if $0.callPhase != phase { $0.phaseSince = now }
                $0.callPhase = phase; $0.callWaited = waited; $0.waitingForDesigner = designer; $0.lastHeartbeat = now
            }
        }
        return h
    }

    /// Scene phase → background: ask the system for background time (rules and saving go on); b22 — a running model
    /// part is cancelled at once (no GPU work in the background) and runs again when the app is back.
    func appDidEnterBackground() {
        guard !inBackground else { return }
        inBackground = true
        AppActivity.shared.isBackground = true
        backgroundEpoch += 1
        backgroundSince = Date()
        if let c = control, let p = modelJob?.callPhase, p != .waitingForeground, p != .waitingForEngine { c.end(.suspended) }
        #if canImport(UIKit)
        if systemBackgroundAllowed, isActive, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ca.extract") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTime() }
            }
        }
        #endif
    }

    /// Scene phase → active: a call that ran through a long background stay is cancelled and retried once by the guard.
    func appDidBecomeActive() {
        guard inBackground else { return }
        lastBackgroundSeconds = backgroundSince.map { Date().timeIntervalSince($0) } ?? 0
        backgroundSince = nil
        inBackground = false
        AppActivity.shared.isBackground = false
        endBackgroundTime()
    }

    private func endBackgroundTime() {
        #if canImport(UIKit)
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        #endif
    }

    // MARK: b22 (P6) recovery after a relaunch

    /// Once per project and launch: records of the journal without a quick result get their rules again (never the
    /// model on its own); records that only miss the model are listed as 待补全 (补跑大模型).
    func recover(model: AppModel) {
        guard let s = model.snapshot else { return }
        let pid = s.project.id
        guard !recoveredProjects.contains(pid) else { return }
        recoveredProjects.insert(pid)
        let known = Set(model.projects.map(\.id))
        journal.removeAll { !known.contains($0.projectId) }
        let docs = Dictionary(s.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let r = ExtractionJournal.recovery(journal, projectId: pid, existing: Set(docs.keys))
        for id in r.dropped { ExtractionJournal.remove(id, from: &journal) }
        saveJournal()
        for id in r.modelPending where !jobs.contains(where: { $0.id == id }) {
            guard let d = docs[id] else { continue }
            var j = ExtractionJobProgress(id: id, title: d.fileName, pageCount: d.pageCount, usesModel: true)
            j.step = .done; j.quickReady = true; j.modelDeferred = true
            jobs.append(j)
        }
        let again = r.rulesAgain.compactMap { docs[$0] }.filter { $0.patientId != nil }
        if !again.isEmpty {
            pendingAfterQuick.formUnion(again.map(\.id))
            enqueue(again, model: model, useModel: false, newWork: false)
        }
    }

    /// 补跑大模型 for the 待补全 records of the current project (the model must be available in this process).
    func resumeDeferred(model: AppModel) {
        guard !engineUnresponsive, let s = model.snapshot else { return }
        let ids = Set(deferredJobs.map(\.id))
        let docs = s.documents.filter { ids.contains($0.id) }
        guard !docs.isEmpty else { return }
        for d in docs { update(d.id) { $0.modelDeferred = false } }
        enqueue(docs, model: model, useModel: true, newWork: false)
    }

    /// The 待补全 banner: twice unresponsive in a row → run the device test first.
    var suggestsDeviceTest: Bool { ExtractionJournal.suggestsDeviceTest() }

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

/// UI tests (-CA_B17_SIM) and hosted tests: answers every planned call after a pause with an empty (valid) answer.
/// No patient data leaves. b18 test hooks (UI tests pass them as launch arguments, i.e. UserDefaults):
///   CA_B18_HANG = n     the n-th call (1-based, counted over the whole launch) never answers on its first attempt and
///                       ignores cancellation, like a stuck GPU call; a retry of that part answers normally;
///   CA_B18_HANG_ALL     every call hangs (for 跳过大模型).
/// b22 (真阻塞, like the native runtime — build 16 on an iPhone):
///   CA_B22_HANG_PREPARE = n  the n-th call blocks its thread (and this actor) synchronously in 准备中 for
///                            CA_B22_HANG_SECONDS (default 20) and ignores cancellation;
///   CA_B22_BLOCK_ACTOR = s   after a cancel, a native teardown holds this actor synchronously for s seconds.
actor SimulatedExtractionModel: OnDeviceModel {
    static let shared = SimulatedExtractionModel(hangCall: launchInt("-CA_B18_HANG"),
                                                 hangAll: ProcessInfo.processInfo.arguments.contains("-CA_B18_HANG_ALL"),
                                                 hangPrepareCall: launchInt("-CA_B22_HANG_PREPARE"),
                                                 hangPrepareSeconds: Double(launchInt("-CA_B22_HANG_SECONDS")).nonZero ?? 20,
                                                 blockActorSeconds: Double(launchInt("-CA_B22_BLOCK_ACTOR")))
    private static func launchInt(_ flag: String) -> Int {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return 0 }
        return Int(a[i + 1]) ?? 0
    }
    nonisolated static let b21 = ProcessInfo.processInfo.arguments.contains("-CA_B21_SIM")
    nonisolated let versionTag = "sim-model"
    nonisolated let monitor = ModelCallMonitor()
    private let hangCall: Int
    private let hangAll: Bool
    private let hangPrepareCall: Int
    private let hangPrepareSeconds: Double
    private let blockActorSeconds: Double
    private let answerSeconds: Double
    private(set) var calls = 0
    /// b22: counted outside the actor (cancel never waits for it).
    private nonisolated let cancelCounter = SimCounter()
    nonisolated var cancels: Int { cancelCounter.value }
    /// Hangs stop after this long (so a hosted test never leaves a task behind for good).
    private let hangLimit: Double

    init(hangCall: Int = 0, hangAll: Bool = false, hangPrepareCall: Int = 0, hangPrepareSeconds: Double = 20,
         blockActorSeconds: Double = 0, answerSeconds: Double = 1.6, hangLimit: Double = 900) {
        self.hangCall = hangCall; self.hangAll = hangAll; self.answerSeconds = answerSeconds; self.hangLimit = hangLimit
        self.hangPrepareCall = hangPrepareCall; self.hangPrepareSeconds = hangPrepareSeconds; self.blockActorSeconds = blockActorSeconds
    }

    nonisolated func beginExtraction() {}
    nonisolated var designerBusy: Bool { false }
    func generate(_ call: ModelCall, ticket: ModelCallTicket) async throws -> String {
        defer { ticket.finish() }
        calls += 1
        let n = calls
        monitor.crumb.set(.create)
        if n == hangPrepareCall {
            // b22: a native 准备中 that holds its thread and this actor, deaf to cancellation.
            monitor.set(.preparing)
            Self.blockThread(hangPrepareSeconds)
            monitor.crumb.set(nil)
            // A native prepare that finally returns goes on with the call, unless it was skipped meanwhile
            // (build 18 demo-video: throwing here showed the stand-in's own CancellationError as 大模型出错).
            if ticket.isCancelled { throw CancellationError() }
        }
        monitor.set(.prefill, promptCharacters: call.system.count + call.user.count, prefillTokensPerSecond: 4_000)
        monitor.crumb.set(.send)
        if hangAll || n == hangCall {
            // A stuck native call: never returns, ignores Task cancellation and Conversation.cancel().
            let t0 = Date()
            while Date().timeIntervalSince(t0) < hangLimit {
                try? await Task.sleep(for: .milliseconds(200))
            }
            throw CancellationError()
        }
        try await Task.sleep(for: .seconds(answerSeconds))
        monitor.crumb.set(nil)
        if ticket.isCancelled { throw CancellationError() }
        // b21 (-CA_B21_SIM): MedGemma-style field answers for the b21 fixture (leading colon, value + "ND" …).
        let f = Self.b21 ? B21Synthetic.fieldsAnswer(call.fieldKeys) : "[]"
        return call.kind == .fields ? #"{"f":"# + f + "}" : #"{"diagnoses":[],"procedures":[],"medications":[],"allergies":[],"lab_corrections":[],"f":"# + f + "}"
    }
    nonisolated func cancelCall(_ ticket: ModelCallTicket) {
        cancelCounter.add()
        ticket.cancel()
        if blockActorSeconds > 0 {
            // b22: the cancelled conversation's native teardown holds the engine actor (like ~SessionAdvanced → WaitUntilDone).
            Task.detached { await self.holdActor() }
        }
    }
    private func holdActor() { Self.blockThread(blockActorSeconds) }
    /// A synchronous native call (not allowed as Thread.sleep directly inside async code).
    private nonisolated static func blockThread(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    nonisolated func finishExtraction(error: (any Error)?) -> (ModelRunMetrics, String) { (ModelRunMetrics(), "fresh") }
    func runMetrics() -> ModelRunMetrics { ModelRunMetrics() }
    func deviceTest() async -> ModelDeviceTest {
        ModelDeviceTest(deviceModel: "sim", physicalMemoryBytes: 0, modelFileBytes: 0, runtime: "sim", metrics: ModelRunMetrics(), answerSeconds: nil, answerPreview: "")
    }
    func complete(system: String, user: String, schemaJSON: String?, maxTokens: Int, ticket: ModelCallTicket,
                  onText: (@Sendable (String) -> Void)?) async throws -> String { "{}" }
}

final class SimCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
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
