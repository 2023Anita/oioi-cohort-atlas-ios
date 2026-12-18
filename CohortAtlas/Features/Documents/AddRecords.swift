// OiOi Cohort Atlas · b10 添加病历: one entry (overview, patients, documents) with three sources — photo library
// (PhotosPicker, multi-select, HEIC converted, no full-library permission), Files (PDF + images, multi-select) and
// the document camera. Material first, patient after: each file gets a suggested patient from a research ID in
// its name or text (PatientSuggester); a person confirms each suggestion, everything else waits in 待归档.
// Duplicates (same SHA-256) are skipped after a prompt; progress per file; optional extraction after import
// (extraction results still go through human review). iPad: PDFs / images can be dropped onto the patient or
// document list (onto a patient row = for that patient).

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

/// A picked or dropped file, read into memory (the original is never kept; DocumentPipeline stores a PDF).
/// b16: or a file unpacked from a .zip into a temp folder (read when its turn comes, deleted after the import).
struct RecordSource: Sendable {
    var payload: Data?
    var fileURL: URL?
    var fileName: String
    /// b16: the folder it sat in inside the archive — a one-patient hint only.
    var folder: String?

    init(data: Data, fileName: String) { payload = data; fileURL = nil; self.fileName = fileName; folder = nil }
    init(fileURL: URL, fileName: String, folder: String?) { payload = nil; self.fileURL = fileURL; self.fileName = fileName; self.folder = folder }

    func load() throws -> Data {
        if let payload { return payload }
        guard let fileURL else { throw DocumentPipelineError.unreadable }
        return try Data(contentsOf: fileURL)
    }
}

/// Dropped files and photo-library items as Transferable: PDF or any image (HEIC included).
struct DroppedRecord: Transferable, Sendable {
    let data: Data
    let name: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .pdf) { f in
            DroppedRecord(data: try Data(contentsOf: f.file), name: f.file.lastPathComponent)
        }
        FileRepresentation(importedContentType: .image) { f in
            DroppedRecord(data: try Data(contentsOf: f.file), name: f.file.lastPathComponent)
        }
    }
}

struct ImportRunItem: Identifiable, Sendable {
    var id: String            // document id
    var fileName: String
    var assignedPatientId: String?
    var suggestion: PatientSuggester.Suggestion?
    var acceptSuggestion: Bool
    /// b12: what the identity table decided on an identity-admin device (automatic / suggestion / inbox).
    var identity: LinkDecision? = nil
    /// b13 (P0-4): the picked file's own name — shown during this import only, never stored (identity table aside).
    var originalName: String? = nil
    /// b16: one admission cut out of a bound PDF.
    var segment: SegmentInfo? = nil
    /// b16: archive folder hint.
    var folder: String? = nil
}

/// State of one 添加病历 batch, shown in the sheet.
struct ImportRun: Sendable {
    enum Phase: Sendable { case confirmDuplicates, unpacking, running, confirmSplit, review }
    var phase: Phase
    var sources: [RecordSource]
    var skipped: Int
    var patientId: String?
    var autoExtract: Bool
    var done = 0
    var failed = 0
    var items: [ImportRunItem] = []
    var total: Int { sources.count }
    /// b16: archives in this batch, what they left out (with reasons), the temp folders to delete afterwards.
    var archiveNames: [String] = []
    var archiveSkipped: [ArchiveSkip] = []
    var tempFolders: [URL] = []
    /// b16: files already in the project (same content) found while importing an archive.
    var duplicatesInProject: [String] = []
    /// b16: files that could not be read.
    var unreadable: [String] = []
    /// b16: bound PDFs whose cut waits for a person.
    var splitQuestions: [SplitQuestion] = []
    /// b16: the sheet was closed with 在后台继续 (the import goes on; a toast says when it is done).
    var inBackground = false

    /// b16 fix: duplicates found while reading (already counted in `sources`; `skipped` holds them too).
    var skippedWhileReading = 0
    /// One definition of the counts for the progress page and the result page (CohortCore.ImportTally).
    var tally: ImportTally {
        ImportTally(queued: sources.count, duplicatesBeforeReading: max(0, skipped - skippedWhileReading),
                    archiveSkipped: archiveSkipped.count, duplicatesWhileReading: skippedWhileReading, unreadable: failed,
                    done: done, records: items.count)
    }
    /// 共 N 份: every file handed over, archives counted by every file inside them, skipped ones included.
    var foundCount: Int { tally.found }
    /// 已抽取: records read and stored (a bound PDF counts once per admission).
    var storedCount: Int { items.count }
    var filedCount: Int { items.filter { $0.assignedPatientId != nil }.count }
    var waitingCount: Int { items.filter { $0.assignedPatientId == nil }.count }
    var skippedCount: Int { tally.skipped }
    /// Skips per reason, for the result page.
    @MainActor var skipReasons: [(reason: String, files: [String])] {
        var out: [(String, [String])] = []
        for r in ArchiveSkipReason.allCases {
            let files = archiveSkipped.filter { $0.reason == r }.map(\.path)
            if !files.isEmpty { out.append((ArchiveExpander.reason(r), files)) }
        }
        if !duplicatesInProject.isEmpty || skipped > duplicatesInProject.count {
            out.append((L("archive.skip.inProject"), duplicatesInProject))
        }
        if !unreadable.isEmpty { out.append((L("archive.skip.unreadable"), unreadable)) }
        return out
    }
}

@MainActor
enum RecordImport {
    /// Check duplicates, then either ask (duplicates found) or import right away. Opens the sheet to show progress.
    static func begin(_ sources: [RecordSource], model: AppModel, patientId: String?) {
        guard let pid = model.project?.id, !sources.isEmpty, !model.readOnly else { return }
        // b13 (P0-3): no device passcode → no real records (demo projects excepted).
        guard model.mayImportRealRecords else { model.errorMessage = L("passcode.required.import"); return }
        let existing = ((try? model.repository?.documentHashes(projectId: pid)) ?? [])
            .union((try? model.repository?.sourceHashes(projectId: pid)) ?? [])
        let plan = ImportBatch.plan(hashes: sources.map { (try? $0.load()).map(SHA256.hex) ?? NewID.make() }, existing: existing)
        let keep = plan.keep.map { sources[$0] }
        let auto = UserDefaults.standard.bool(forKey: "ca.autoExtract")
        model.importRun = ImportRun(phase: plan.skipped > 0 ? .confirmDuplicates : .running, sources: keep, skipped: plan.skipped,
                                    patientId: patientId, autoExtract: auto)
        model.showAddRecords = true
        if plan.skipped == 0 { start(model: model) }
    }

    /// b16: files picked in Files / opened from another app: .zip archives are unpacked first (on the device, temp
    /// folder deleted after the import), PDFs and images go in as before.
    static func begin(urls: [URL], model: AppModel, patientId: String?) {
        guard model.project != nil, !model.readOnly else { return }
        guard model.mayImportRealRecords else { model.errorMessage = L("passcode.required.import"); return }
        let archives = urls.filter(ArchiveExpander.isArchive)
        let plain: [RecordSource] = urls.filter { !ArchiveExpander.isArchive($0) }.compactMap { url in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: url) else { return nil }
            ArchiveExpander.discardInboxCopy(url)
            return RecordSource(data: d, fileName: url.lastPathComponent)
        }
        guard !archives.isEmpty else { begin(plain, model: model, patientId: patientId); return }
        model.importRun = ImportRun(phase: .unpacking, sources: [], skipped: 0, patientId: patientId,
                                    autoExtract: UserDefaults.standard.bool(forKey: "ca.autoExtract"), archiveNames: archives.map(\.lastPathComponent))
        model.showAddRecords = true
        Task { @MainActor in
            var sources = plain, skipped: [ArchiveSkip] = [], folders: [URL] = []
            for a in archives {
                let x = await ArchiveExpander.expand(a)
                ArchiveExpander.discardInboxCopy(a)
                if let e = x.error {
                    model.errorMessage = "\(x.archiveName): " + ArchiveExpander.message(e)
                    continue
                }
                sources += x.sources; skipped += x.skipped; folders.append(x.folder)
            }
            guard model.importRun?.phase == .unpacking else { folders.forEach(ArchiveExpander.cleanup); return }
            if sources.isEmpty {
                folders.forEach(ArchiveExpander.cleanup)
                if skipped.isEmpty { model.importRun = nil; model.showAddRecords = false; return }
                model.importRun?.archiveSkipped = skipped
                model.importRun?.phase = .review
                return
            }
            model.importRun?.sources = sources
            model.importRun?.archiveSkipped = skipped
            model.importRun?.tempFolders = folders
            start(model: model)
        }
    }

    static func start(model: AppModel) {
        guard var run = model.importRun, let s = model.snapshot else { return }
        run.phase = .running
        model.importRun = run
        let candidates = s.patients.map { PatientSuggester.Candidate(id: $0.id, studyCode: $0.studyCode) }
        let projectId = s.project.id
        let sources = run.sources, patientId = run.patientId
        // b16: archive files were not hashed up front — duplicates of what the project holds are skipped here.
        let knownAtStart = ((try? model.repository?.documentHashes(projectId: projectId)) ?? [])
            .union((try? model.repository?.sourceHashes(projectId: projectId)) ?? [])
        Task { @MainActor in
            var known = knownAtStart
            let background = UIApplication.shared.beginBackgroundTask(withName: "ca.import")
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            for src in sources {
                do {
                    let data = try src.load()
                    let sha = SHA256.hex(data)
                    if src.fileURL != nil, known.contains(sha) {
                        model.importRun?.skipped += 1
                        model.importRun?.skippedWhileReading += 1
                        model.importRun?.duplicatesInProject.append(src.fileName)
                        model.importRun?.done += 1
                        continue
                    }
                    known.insert(sha)
                    // b16: read once in memory; a bound PDF with several admissions is cut (certain) or asked about.
                    let prepared = try await Task.detached(priority: .userInitiated) { try DocumentPipeline.prepare(data) }.value
                    if prepared.pageCount >= 2 {
                        let split = AdmissionSplitter.split(pages: prepared.rawPages)
                        if split.isSplit && split.isCertain {
                            let items = try SplitImport.importSegments(prepared, segments: split.segments, fileName: src.fileName, sourceSha: sha,
                                                                       confirmedBy: "auto", model: model, projectId: projectId,
                                                                       patientId: patientId, candidates: candidates)
                            model.importRun?.items += items.map { var i = $0; i.folder = src.folder; return i }
                            model.importRun?.done += 1
                            continue
                        }
                        if split.isSplit {
                            model.importRun?.splitQuestions.append(SplitQuestion(id: NewID.make(), fileName: src.fileName, folder: src.folder,
                                                                                 prepared: prepared, split: split,
                                                                                 starts: split.segments.dropFirst().map(\.firstPage), sourceSha: sha))
                            model.importRun?.done += 1
                            continue
                        }
                    }
                    let imported = try DocumentPipeline.storePrepared(prepared, range: nil, fileName: src.fileName, projectId: projectId, patientId: patientId)
                    do {
                        // b13 (P0-4): stored as 文档类型_日期_序号; the picked file's own name goes to the identity table only.
                        guard let repo = model.repository else { DocumentPipeline.discard(imported.document); throw DocumentPipelineError.unreadable }
                        let added = try repo.addImportedDocument(imported.document, actor: model.reviewer, language: AppLanguage.shared.code)
                        model.rememberOriginalName(added.originalName, documentId: added.document.id, projectId: projectId)
                        var suggestion: PatientSuggester.Suggestion? = nil
                        var assigned = patientId
                        var identity: LinkDecision? = nil
                        if patientId == nil {
                            // b12: identity table first (identity-admin device only); the raw lines go no further.
                            if let out = LinkageService.link(documentId: imported.document.id, rawLines: imported.rawLines, model: model) {
                                identity = out.decision
                                if out.linked { assigned = out.decision.patientId }
                            }
                            if identity == nil || identity?.kind == .inbox {
                                suggestion = PatientSuggester.suggest(fileName: src.fileName, text: imported.document.ocrText, patients: candidates)
                            }
                        }
                        let accept = suggestion != nil || identity?.kind == .suggestion
                        model.importRun?.items.append(ImportRunItem(id: imported.document.id, fileName: added.document.fileName,
                                                                    assignedPatientId: assigned, suggestion: suggestion,
                                                                    acceptSuggestion: accept, identity: identity, originalName: src.fileName,
                                                                    folder: src.folder))
                    } catch RepositoryError.duplicateDocument {
                        // Same content stored meanwhile (e.g. the same photo twice): drop the copy we just wrote.
                        DocumentPipeline.discard(imported.document)
                        model.importRun?.skipped += 1
                        model.importRun?.skippedWhileReading += 1
                    } catch {
                        // b13 (P0-6): not in the database → the stored original goes too.
                        DocumentPipeline.discard(imported.document)
                        throw error
                    }
                } catch {
                    model.importRun?.failed += 1
                    model.importRun?.unreadable.append(src.fileName)
                }
                model.importRun?.done += 1
            }
            model.importRun?.tempFolders.forEach(ArchiveExpander.cleanup)
            model.importRun?.tempFolders = []
            model.reload(); model.reloadProjects()
            if model.importRun?.splitQuestions.isEmpty == false {
                model.importRun?.phase = .confirmSplit
                if model.importRun?.inBackground == true { model.toast = L("addRecords.background.splitWaiting") }
            } else {
                model.importRun?.phase = .review
                if model.importRun?.inBackground == true, let r = model.importRun {
                    model.toast = LF("addRecords.background.done", r.storedCount, r.waitingCount)
                }
            }
        }
    }

    /// b16: the person decided on a doubtful cut: segments as chosen, or the whole file as one record.
    static func resolveSplit(_ id: String, cut: Bool, model: AppModel) {
        guard let q = model.importRun?.splitQuestions.first(where: { $0.id == id }), let s = model.snapshot else { return }
        let candidates = s.patients.map { PatientSuggester.Candidate(id: $0.id, studyCode: $0.studyCode) }
        let patientId = model.importRun?.patientId
        do {
            if cut {
                let segs = AdmissionSplitter.segments(pages: q.prepared.rawPages, starts: q.starts)
                let items = try SplitImport.importSegments(q.prepared, segments: segs, fileName: q.fileName, sourceSha: q.sourceSha,
                                                           confirmedBy: model.reviewer, model: model, projectId: s.project.id,
                                                           patientId: patientId, candidates: candidates)
                model.importRun?.items += items.map { var i = $0; i.folder = q.folder; return i }
            } else {
                let imported = try DocumentPipeline.storePrepared(q.prepared, range: nil, fileName: q.fileName, projectId: s.project.id, patientId: patientId)
                guard let repo = model.repository else { return }
                let added = try repo.addImportedDocument(imported.document, actor: model.reviewer, language: AppLanguage.shared.code)
                model.rememberOriginalName(added.originalName, documentId: added.document.id, projectId: s.project.id)
                var item = ImportRunItem(id: imported.document.id, fileName: added.document.fileName, assignedPatientId: patientId,
                                         suggestion: nil, acceptSuggestion: false, identity: nil, originalName: q.fileName, folder: q.folder)
                if patientId == nil, let out = LinkageService.link(documentId: imported.document.id, rawLines: imported.rawLines, model: model) {
                    item.identity = out.decision
                    if out.linked { item.assignedPatientId = out.decision.patientId }
                }
                model.importRun?.items.append(item)
            }
        } catch {
            model.importRun?.failed += 1
            model.importRun?.unreadable.append(q.fileName)
        }
        model.importRun?.splitQuestions.removeAll { $0.id == id }
        if model.importRun?.splitQuestions.isEmpty == true {
            model.reload(); model.reloadProjects()
            model.importRun?.phase = .review
        }
    }

    /// b16: after 用这份病历新建患者 on the result page — refresh which items now have a patient.
    static func refreshAssignments(model: AppModel) {
        guard let run = model.importRun, let repo = model.repository else { return }
        let docs = (try? repo.documents(ids: run.items.map(\.id))) ?? []
        for d in docs {
            if let i = model.importRun?.items.firstIndex(where: { $0.id == d.id }), d.patientId != nil {
                model.importRun?.items[i].assignedPatientId = d.patientId
                model.importRun?.items[i].acceptSuggestion = false
            }
        }
    }

    /// Apply the suggestions the person kept, extract if asked, close. Unassigned files stay in 待归档.
    static func finish(model: AppModel) {
        guard let run = model.importRun else { return }
        var byPatient: [String: [String]] = [:]
        var assigned = Set(run.items.filter { $0.assignedPatientId != nil }.map(\.id))
        for item in run.items where item.assignedPatientId == nil && item.acceptSuggestion {
            // b12: a confirmed identity suggestion also registers the record's fingerprints for that patient.
            if let d = item.identity, d.kind == .suggestion, let pid = d.patientId, let linker = model.linker, linker.isActive {
                model.perform({ _ in _ = try linker.confirm(documentId: item.id, patientId: pid, actor: model.reviewer) })
                assigned.insert(item.id)
                continue
            }
            if let s = item.suggestion { byPatient[s.patientId, default: []].append(item.id) }
        }
        if run.items.contains(where: { $0.identity != nil }) { model.identityRevision += 1 }
        for (patient, ids) in byPatient {
            model.perform({ try $0.assignDocuments(ids: ids, patientId: patient, actor: model.reviewer) })
            assigned.formUnion(ids)
        }
        let inbox = run.items.count - assigned.count
        run.tempFolders.forEach(ArchiveExpander.cleanup)
        model.importRun = nil
        model.showAddRecords = false
        model.reload()
        model.toast = LF("addRecords.summary", run.items.count, inbox, run.skipped)
        if run.autoExtract {
            let docs = (model.snapshot?.documents ?? []).filter { assigned.contains($0.id) && $0.extractedAt == nil }
            DocumentActions.extract(docs, model: model)
        }
    }
}

@MainActor
enum DocumentActions {
    /// Rule (and on-device model) extraction of documents that belong to a patient. Results wait for review.
    /// b17: queued in the background (ExtractionQueue) — quick rule results first, then the model fills in; the person
    /// keeps working, progress shows in the extraction bar.
    static func extract(_ docs: [Document], model: AppModel) {
        guard model.snapshot != nil, !docs.isEmpty else { return }
        model.extraction.enqueue(docs, model: model)
    }
}

// MARK: - Sheet

struct AddRecordsSheet: View {
    @Environment(AppModel.self) private var model
    @AppStorage("ca.autoExtract") private var autoExtract = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var scanning = false
    @State private var loading = false
    /// b16: 用这份病历新建患者 from a result row.
    @State private var newPatientFor: InboxSheet.NewPatientTarget?
    /// b20 (A16): 新建患者并全部归档 for a group of records from one bound PDF / folder.
    @State private var groupTarget: RecordGroupTarget?

    var body: some View {
        NavigationStack {
            Group {
                if let run = model.importRun {
                    switch run.phase {
                    case .confirmDuplicates: duplicates(run)
                    case .unpacking, .running: progress(run)
                    case .confirmSplit: SplitConfirmView()
                    case .review: review(run)
                    }
                } else {
                    choices
                }
            }
            .canvas()
            .navigationTitle(L("addRecords.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.importRun == nil || model.importRun?.phase == .confirmDuplicates {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("common.cancel")) { model.importRun = nil; model.showAddRecords = false }
                            .accessibilityIdentifier("addRecords.cancel")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.importRun != nil && model.importRun?.phase != .running)
        .sheet(item: $newPatientFor) { t in
            NewPatientFromRecordSheet(documentId: t.id) { RecordImport.refreshAssignments(model: model) }
                .appLanguage()
                .presentationDetents([.large])
        }
        .sheet(item: $groupTarget) { g in
            NewPatientFromRecordSheet(documentId: g.id, alsoFile: g.others) { RecordImport.refreshAssignments(model: model) }
                .appLanguage()
                .presentationDetents([.large])
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, matching: .images, preferredItemEncoding: .current)
        .storyFileImporter(isPresented: $pickingFiles, allowedContentTypes: [.pdf, .image, .zip], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            // b16: a .zip is unpacked on the device first (temp files deleted after the import).
            RecordImport.begin(urls: urls, model: model, patientId: model.addRecordsPatientId)
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner(onFinish: { images in
                scanning = false
                guard !images.isEmpty else { return }
                let stamp = DayMath.iso(Date()).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ":", with: "")
                RecordImport.begin([RecordSource(data: DocumentPipeline.pdf(from: images), fileName: "scan_\(stamp).pdf")],
                                   model: model, patientId: model.addRecordsPatientId)
            }, onCancel: { scanning = false })
            .ignoresSafeArea()
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            loading = true
            Task { @MainActor in
                var sources: [RecordSource] = []
                let stamp = DayMath.iso(Date(), time: false)
                for (i, item) in items.enumerated() {
                    if let r = try? await item.loadTransferable(type: DroppedRecord.self) {
                        sources.append(RecordSource(data: r.data, fileName: r.name))
                    } else if let d = try? await item.loadTransferable(type: Data.self) {
                        sources.append(RecordSource(data: d, fileName: "photo_\(stamp)_\(i + 1).jpg"))
                    }
                }
                photoItems = []
                loading = false
                RecordImport.begin(sources, model: model, patientId: model.addRecordsPatientId)
            }
        }
    }

    // MARK: choose a source

    private var choices: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let p = model.addRecordsPatientId.flatMap({ model.patient($0) }) {
                    Label(LF("addRecords.forPatient", p.studyCode), systemImage: "person.crop.circle").font(Theme.body)
                        .foregroundStyle(Theme.textPrimary)
                } else {
                    Text(L("addRecords.intro")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // b13 (P0-3): without a device passcode, real records are not stored (demo projects still work).
                if !model.mayImportRealRecords {
                    PasscodeRequiredCard()
                } else {
                choiceTiles
                }
                if loading { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(Theme.gutter)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var choiceTiles: some View {
                // The picker runs out of process: no photo-library permission is asked for.
                Button { pickingPhotos = true } label: {
                    tile("photo.on.rectangle.angled", L("addRecords.photos"), L("addRecords.photos.detail"))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addRecords.photos")
                Button { pickingFiles = true } label: {
                    tile("folder", L("addRecords.files"), L("addRecords.files.detail"))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addRecords.files")
                if DocumentScanner.isSupported {
                    Button { scanning = true } label: {
                        tile("doc.viewfinder", L("addRecords.scan"), L("addRecords.scan.detail"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("addRecords.scan")
                } else {
                    tile("doc.viewfinder", L("addRecords.scan"), L("addRecords.scan.unavailable")).opacity(0.5)
                        .accessibilityIdentifier("addRecords.scan")
                }
                Toggle(isOn: $autoExtract) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("addRecords.autoExtract")).font(Theme.body)
                        Text(L("addRecords.autoExtract.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Theme.accent)
                .accessibilityIdentifier("addRecords.autoExtract")
    }

    private func tile(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol).font(.system(size: 28, weight: .regular)).foregroundStyle(Theme.accent).frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.title).foregroundStyle(Theme.textPrimary)
                Text(detail).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(Theme.textTertiary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .card(padding: 0)
        .contentShape(Rectangle())
    }

    // MARK: phases

    private func duplicates(_ run: ImportRun) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(LF("addRecords.duplicates", run.skipped), systemImage: "doc.on.doc").font(Theme.body).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if run.sources.isEmpty {
                Text(L("addRecords.duplicates.none")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                Button(L("common.done")) { model.importRun = nil; model.showAddRecords = false }.buttonStyle(.primary)
                    .accessibilityIdentifier("addRecords.done")
            } else {
                Button(LF("addRecords.duplicates.continue", run.sources.count)) { RecordImport.start(model: model) }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("addRecords.skipDuplicates")
            }
            Spacer()
        }
        .padding(Theme.gutter)
    }

    private func progress(_ run: ImportRun) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !run.archiveNames.isEmpty {
                    Label(shownArchives(run), systemImage: "doc.zipper").font(Theme.body)
                        .foregroundStyle(Theme.textPrimary).lineLimit(2).truncationMode(.middle)
                        .accessibilityIdentifier("addRecords.archive.name")
                }
                if run.phase == .unpacking {
                    Text(L("addRecords.unpacking")).font(Theme.headline)
                    ProgressView().tint(Theme.accent)
                    Text(L("addRecords.unpacking.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(LF("addRecords.progress", min(run.done + 1, max(run.total, 1)), run.total)).font(Theme.headline)
                    ProgressView(value: Double(run.done), total: Double(max(run.total, 1))).tint(Theme.accent)
                    Text(L("documents.reading")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    ImportCountsGrid(run: run)
                    Text(LF("addRecords.summary.running", run.tally.found, run.tally.queued, run.tally.skipped))
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("addRecords.summary")
                    ImportSkipList(run: run)
                    Button(L("addRecords.background")) {
                        model.importRun?.inBackground = true
                        model.showAddRecords = false
                    }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("addRecords.background")
                    Text(L("addRecords.background.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Theme.gutter)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("addRecords.progress")
    }

    /// b12: "可能是 CS-0012（…）" with the switch that accepts it (a person decides; nothing is linked before 完成).
    private func identitySuggestion(itemId: String, text: String, contradiction: Bool, reason: String? = nil) -> some View {
        let accepted = Binding<Bool>(
            get: { model.importRun?.items.first { $0.id == itemId }?.acceptSuggestion ?? false },
            set: { v in if let i = model.importRun?.items.firstIndex(where: { $0.id == itemId }) { model.importRun?.items[i].acceptSuggestion = v } })
        return Toggle(isOn: accepted) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(Theme.caption).fixedSize(horizontal: false, vertical: true)
                if let reason {
                    Text(reason).font(Theme.caption).foregroundStyle(Theme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("addRecords.identity.nameCheck")
                } else if contradiction {
                    Text(L("identity.contradiction")).font(Theme.caption).foregroundStyle(Theme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Theme.accent)
        .accessibilityIdentifier("addRecords.identity.suggestion")
    }

    /// b16: may this device make a patient from a record (identity table here, or the owner can turn it on)?
    private var canMakePatientFromRecord: Bool { !model.readOnly && (model.isIdentityAdmin || model.canEnableIdentity) }

    /// b20 (A16): unfiled records of this batch from one bound PDF (or one archive folder), two or more.
    private func recordGroups(_ run: ImportRun) -> [RecordGroupTarget] {
        var order: [String] = []
        var byKey: [String: [ImportRunItem]] = [:]
        for i in run.items where i.assignedPatientId == nil {
            let key: String? = i.folder.map { "f:" + $0 } ?? (i.segment != nil ? i.originalName.map { "b:" + $0 } : nil)
            guard let key else { continue }
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(i)
        }
        return order.compactMap { k in
            guard let list = byKey[k], list.count >= 2 else { return nil }
            return RecordGroupTarget(id: list[0].id, others: list.dropFirst().map(\.id), isBound: list.contains { $0.segment != nil })
        }
    }

    /// b20 (A18): an archive folder is often named after the patient (病历_沈建明) — shown only on the identity-admin
    /// device outside privacy mode; elsewhere it reads 文件夹 1, 2 … (the folder name is never stored or exported).
    /// b20 (A18, tour 036): the archive itself is often named after the patient too (病历_沈建明.zip) — same rule.
    private func shownArchives(_ run: ImportRun) -> String {
        if model.isIdentityAdmin && !model.privacyMode { return run.archiveNames.joined(separator: "、") }
        return run.archiveNames.indices.map { LF("addRecords.archiveN", $0 + 1) }.joined(separator: "、")
    }

    private func shownFolder(_ folder: String, _ run: ImportRun) -> String {
        if model.isIdentityAdmin && !model.privacyMode { return folder }
        var seen: [String] = []
        for i in run.items { if let f = i.folder, !seen.contains(f) { seen.append(f) } }
        return LF("addRecords.folderN", (seen.firstIndex(of: folder) ?? 0) + 1)
    }

    private func review(_ run: ImportRun) -> some View {
        List {
            Section {
                ImportCountsGrid(run: run)
                Text(LF("addRecords.summary.done", run.tally.found, run.tally.read, run.tally.records, run.tally.skipped)).font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("addRecords.summary")
            }
            if !run.skipReasons.isEmpty {
                Section {
                    ForEach(Array(run.skipReasons.enumerated()), id: \.offset) { _, r in
                        DisclosureGroup {
                            ForEach(Array(r.files.prefix(50).enumerated()), id: \.offset) { _, f in
                                Text(f).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2).truncationMode(.middle)
                            }
                        } label: {
                            HStack {
                                Text(r.reason).font(Theme.body).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text("\(max(r.files.count, 1))").font(Theme.mono(.body)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .accessibilityIdentifier("addRecords.skip.row")
                    }
                } header: {
                    Text(L("addRecords.skipped.header"))
                }
            }
            // b20 (A16): records cut from one bound PDF (or in one archive folder) that wait together — one tap makes the
            // patient from the first and files them all (the identity table would file most of them anyway, but the
            // person could not tell that from six rows each saying 进入待归档).
            let groups = recordGroups(run)
            if !groups.isEmpty && canMakePatientFromRecord {
                Section {
                    ForEach(groups) { g in
                        VStack(alignment: .leading, spacing: 8) {
                            Label(LF("addRecords.group.title", g.others.count + 1), systemImage: "person.2.crop.square.stack")
                                .font(Theme.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            Text(g.isBound ? L("addRecords.group.bound") : L("addRecords.group.folder"))
                                .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                            Button { groupTarget = g } label: {
                                Label(L("addRecords.group.action"), systemImage: "person.crop.circle.badge.plus").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.primary)
                            .accessibilityIdentifier("addRecords.group.newPatient")
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            if !run.items.isEmpty {
                Section {
                    ForEach(run.items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.fileName).font(Theme.body).lineLimit(2).truncationMode(.middle)
                            if let seg = item.segment {
                                Label(LF("split.segment.caption", seg.index + 1, seg.count, seg.firstPage, seg.lastPage, seg.sourcePageCount),
                                      systemImage: "scissors")
                                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("addRecords.segment")
                            }
                            if let folder = item.folder {
                                Label(shownFolder(folder, run), systemImage: "folder").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            if let o = item.originalName, o != item.fileName {
                                Text(LF("addRecords.originalName", o)).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                                    .lineLimit(2).truncationMode(.middle)
                                    .accessibilityIdentifier("addRecords.originalName")
                            }
                            if let pid = item.assignedPatientId, let p = model.patient(pid) {
                                if let d = item.identity, d.kind == .automatic {
                                    Label(IdentityText.linked(p.studyCode, d.basis), systemImage: "person.badge.shield.checkmark")
                                        .font(Theme.caption).foregroundStyle(Theme.success).fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("addRecords.identity.linked")
                                } else {
                                    Label(p.studyCode, systemImage: "person.fill").font(Theme.caption).foregroundStyle(Theme.success)
                                }
                            } else if let d = item.identity, d.kind == .suggestion, let text = IdentityText.suggestion(d, model: model) {
                                identitySuggestion(itemId: item.id, text: text, contradiction: d.contradiction, reason: IdentityText.nameCheck(d))
                            } else if let s = item.suggestion {
                                Toggle(isOn: Binding(get: { model.importRun?.items.first { $0.id == item.id }?.acceptSuggestion ?? false },
                                                     set: { v in if let i = model.importRun?.items.firstIndex(where: { $0.id == item.id }) { model.importRun?.items[i].acceptSuggestion = v } })) {
                                    Text(s.source == .fileName ? LF("addRecords.suggest.fileName", s.studyCode) : LF("addRecords.suggest.text", s.studyCode))
                                        .font(Theme.caption).fixedSize(horizontal: false, vertical: true)
                                }
                                .tint(Theme.accent)
                            } else {
                                Label(L("addRecords.toInbox"), systemImage: "tray").font(Theme.caption).foregroundStyle(Theme.caution)
                            }
                            if item.assignedPatientId == nil, canMakePatientFromRecord {
                                Button { newPatientFor = InboxSheet.NewPatientTarget(id: item.id) } label: {
                                    Label(L("record.newPatient"), systemImage: "person.crop.circle.badge.plus")
                                        .font(Theme.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("addRecords.newPatientFromRecord")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(L("addRecords.assign.header"))
                } footer: {
                    Text(L("addRecords.assign.footer")).font(Theme.caption)
                }
            }
            Section {
                Button(L("common.done")) { RecordImport.finish(model: model) }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("addRecords.done")
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// b20 (A16): the first record of a group (the patient is made from it) and the rest, filed with it.
struct RecordGroupTarget: Identifiable, Hashable {
    let id: String
    let others: [String]
    let isBound: Bool
}

// MARK: - 待归档 inbox

struct InboxSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var docs: [Document] = []
    @State private var selected: Set<String> = []
    @State private var choosing = false
    @State private var target: String?
    /// b12: record whose identity suggestion a person wants to give to someone else (换人).
    @State private var reassigning: String?
    @State private var pending: [String: PendingLink] = [:]
    /// b12: the last records the table filed by itself (shown above 待归档, nothing to do).
    @State private var autoFiled: [IdentityLinker.AutoFiled] = []
    /// b12: 新建患者 from this record (sheet with 性别 / 出生年 from the record's ID, editable).
    @State private var newPatientFor: NewPatientTarget?
    /// b16: segment origin of records cut from a bound PDF.
    @State private var origins: [String: DocumentOrigin] = [:]

    private var allSelected: Bool { !docs.isEmpty && selected.count == docs.count }

    private var candidates: [PatientSuggester.Candidate] {
        (model.snapshot?.patients ?? []).map { PatientSuggester.Candidate(id: $0.id, studyCode: $0.studyCode) }
    }
    private func suggestion(_ d: Document) -> PatientSuggester.Suggestion? {
        PatientSuggester.suggest(fileName: d.fileName, text: d.ocrText, patients: candidates)
    }

    var body: some View {
        NavigationStack {
            List(selection: $selected) {
                Section {
                    ForEach(docs) { d in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(d.fileName).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2).truncationMode(.middle)
                            HStack(spacing: 6) {
                                Text(L("docKind.\(d.kind.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                Text(LF("documents.pages", d.pageCount)).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                            }
                            if let o = origins[d.id] {
                                Label(LF("split.segment.caption", o.segmentIndex + 1, o.segmentCount, o.firstPage, o.lastPage, o.sourcePageCount),
                                      systemImage: "scissors")
                                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if let link = pending[d.id] {
                                identityRow(d, link)
                            } else {
                                if let s = suggestion(d) {
                                    Label(LF("inbox.suggested", s.studyCode), systemImage: "lightbulb").font(Theme.caption).foregroundStyle(Theme.accent)
                                }
                                if !model.readOnly && model.canEnableIdentity {
                                    Button { newPatientFor = NewPatientTarget(id: d.id) } label: {
                                        Label(L("record.newPatient"), systemImage: "person.crop.circle.badge.plus").font(Theme.caption.weight(.semibold))
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("inbox.newPatientFromRecord")
                                }
                            }
                        }
                        .tag(d.id)
                        // iPad paints a selected edit-mode row in the dark accent, which hid the kind / pages line and
                        // the 建议 line (run 49197561314 screenshots). Own row background: soft accent when selected.
                        .listRowBackground(selected.contains(d.id) ? Theme.accentSoft : Theme.surface)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("inbox.footer")).font(Theme.caption)
                        if model.isIdentityAdmin {
                            Text(L("identity.inbox.footer.admin")).font(Theme.caption)
                        } else if model.access.shared {
                            Text(L("identity.inbox.footer.member")).font(Theme.caption)
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .listStyle(.insetGrouped)
            .overlay {
                if docs.isEmpty {
                    EmptyStateView(symbol: "tray", title: L("inbox.empty.title"), message: L("inbox.empty.message"))
                }
            }
            .safeAreaInset(edge: .top) {
                if !autoFiled.isEmpty { autoFiledNote }
            }
            .safeAreaInset(edge: .bottom) {
                if !docs.isEmpty {
                    VStack(spacing: 8) {
                        let suggestable = docs.filter { selected.contains($0.id) && suggestion($0) != nil }
                        if !suggestable.isEmpty {
                            Button(LF("inbox.applySuggestions", suggestable.count)) { applySuggestions(suggestable) }
                                .buttonStyle(.secondary)
                                .accessibilityIdentifier("inbox.applySuggestions")
                        }
                        Button(LF("inbox.assign", selected.count)) { choosing = true }
                            .buttonStyle(.primary)
                            .disabled(selected.isEmpty || model.readOnly)
                            .accessibilityIdentifier("inbox.assign")
                    }
                    .padding(Theme.gutter)
                    .barSurface()
                }
            }
            .canvas()
            .navigationTitle(L("inbox.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(allSelected ? L("inbox.selectNone") : L("inbox.selectAll")) {
                        if selected.count == docs.count { selected = [] } else { selected = Set(docs.map(\.id)) }
                    }
                    .accessibilityIdentifier("inbox.selectAll")
                }
                ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() }.accessibilityIdentifier("inbox.done") }
            }
            .sheet(isPresented: $choosing) {
                PatientPicker(selection: $target) {
                    choosing = false
                    if let t = target {
                        if let one = reassigning { assign([one], to: t) } else { assign(Array(selected), to: t) }
                    }
                    reassigning = nil
                }
                .appLanguage()
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $newPatientFor) { t in
                // b16: 用这份病历新建患者 — ID / 住院号 read from the record (fingerprints only), name / sex / birth date
                // confirmed by the person; the other admissions of the same PDF follow.
                NewPatientFromRecordSheet(documentId: t.id) { load() }
                    .appLanguage()
                    .presentationDetents([.large])
            }
            .onAppear {
                // b12: records synced from members are linked here first (identity-admin device only).
                if model.isIdentityAdmin { LinkageService.resolveInbox(model: model) }
                load()
            }
        }
        // (No container identifier here: it replaced inbox.selectAll / inbox.applySuggestions / inbox.done.)
    }

    private func load() {
        guard let pid = model.project?.id else { return }
        docs = (try? model.repository?.inboxDocuments(projectId: pid)) ?? []
        var o: [String: DocumentOrigin] = [:]
        for d in docs { if let x = try? model.repository?.origin(documentId: d.id) { o[d.id] = x } }
        origins = o
        selected = selected.intersection(Set(docs.map(\.id)))
        pending = model.isIdentityAdmin ? (model.linker?.pendingAll() ?? [:]) : [:]
        autoFiled = model.isIdentityAdmin ? ((try? model.linker?.recentlyAutoFiled(limit: 3)) ?? []) : []
    }

    struct NewPatientTarget: Identifiable { let id: String }

    /// b12: "最近自动归档" — file → research ID · 通过住院号指纹自动归档 / 通过身份指纹自动归档 (no value).
    private var autoFiledNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L("identity.inbox.autoFiled.header"), systemImage: "checkmark.seal")
                .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.success)
            ForEach(autoFiled, id: \.documentId) { a in
                VStack(alignment: .leading, spacing: 2) {
                    Text(LF("identity.inbox.autoFiled.row", model.document(a.documentId)?.fileName ?? "—", a.studyCode))
                        .font(Theme.caption).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                    Text(IdentityText.autoFiledBy(a.basis)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .barSurface()
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 4)
    }

    private func assign(_ ids: [String], to patient: String) {
        // b12: on an identity-admin device a person's choice also registers each record's fingerprints.
        if let linker = model.linker, linker.isActive {
            model.perform({ _ in for id in ids { _ = try linker.confirm(documentId: id, patientId: patient, actor: model.reviewer) } },
                          toast: LF("inbox.assigned", ids.count))
            model.identityRevision += 1
        } else {
            model.perform({ try $0.assignDocuments(ids: ids, patientId: patient, actor: model.reviewer) },
                          toast: LF("inbox.assigned", ids.count))
        }
        target = nil
        load()
    }

    /// b12: "可能是 CS-0012（姓名+性别+出生日期一致）" + 确认 / 换人 / 新建患者 (identity-admin device).
    @ViewBuilder
    private func identityRow(_ d: Document, _ link: PendingLink) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let text = IdentityText.suggestion(link.decision, model: model) {
                Label(text, systemImage: link.decision.kind == .suggestion ? "person.crop.circle.badge.questionmark" : "person.2")
                    .font(Theme.caption).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox.identity.hint")
            } else {
                Label(L("identity.noMatch"), systemImage: "person.crop.circle.badge.plus")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox.identity.hint")
            }
            if let reason = IdentityText.nameCheck(link.decision) {
                Text(reason).font(Theme.caption).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox.identity.nameCheck")
            } else if link.decision.contradiction {
                Text(L("identity.contradiction")).font(Theme.caption).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
            }
            if link.probe.nationalIdUnreadable {
                Text(L("identity.unreadableId")).font(Theme.caption).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                if link.decision.kind == .suggestion, let pid = link.decision.patientId {
                    Button(L("identity.confirm")) { assign([d.id], to: pid) }
                        .accessibilityIdentifier("inbox.identity.confirm")
                }
                Button(L("identity.choose")) { reassigning = d.id; choosing = true }
                    .accessibilityIdentifier("inbox.identity.choose")
                Button(L("record.newPatient")) { newPatientFor = NewPatientTarget(id: d.id) }
                    .accessibilityIdentifier("inbox.identity.new")
            }
            .font(Theme.caption.weight(.semibold))
            .buttonStyle(.borderless)
            .disabled(model.readOnly)
        }
    }

    private func applySuggestions(_ list: [Document]) {
        var byPatient: [String: [String]] = [:]
        for d in list { if let s = suggestion(d) { byPatient[s.patientId, default: []].append(d.id) } }
        for (p, ids) in byPatient {
            model.perform({ try $0.assignDocuments(ids: ids, patientId: p, actor: model.reviewer) })
        }
        model.toast = LF("inbox.assigned", list.count)
        load()
    }
}

// MARK: - iPad drag & drop

extension View {
    /// Accept PDFs and images dropped from Files / Photos / other apps; `patientId` nil = decide after import.
    func recordDrop(model: AppModel, patientId: String? = nil) -> some View {
        dropDestination(for: DroppedRecord.self) { items, _ in
            guard !items.isEmpty, !model.readOnly else { return false }
            RecordImport.begin(items.map { RecordSource(data: $0.data, fileName: $0.name) }, model: model, patientId: patientId)
            return true
        }
    }
}
