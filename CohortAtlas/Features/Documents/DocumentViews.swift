// OiOi Cohort Atlas · documents: import from Files (PDF / image), scan with the camera, or add the three
// synthetic demo reports; assign a patient; run extraction. Text is read on the device and scrubbed of
// identifiers before it is stored.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct DocumentListView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @State private var picking = false
    @State private var scanning = false
    @State private var patientForImport: String?
    @State private var choosePatient = false
    @State private var pendingAction: PendingAction?
    @State private var datingDocument: Document?
    @State private var pendingDelete: PendingDelete?
    @State private var showInbox = false
    @State private var busyDelete = false
    /// Shared projects: who added each document (department space).
    private var authors: [String: String] {
        _ = model.syncRevision
        return model.project.flatMap { try? model.repository?.documentAuthors(projectId: $0.id) } ?? [:]
    }

    enum PendingAction { case files, scan }

    var body: some View {
        let _ = B22MainProbe.shared.count("docList")
        let docs = (model.snapshot?.documents ?? []).filter { !model.isPendingDelete($0.id) }
        List(selection: Binding<String?>(get: { if case .document(let id) = detail { id } else { nil } }, set: { detail = $0.map(DetailSelection.document) })) {
            if model.readOnly { ReadOnlyBanner() }
            // b27: 一键抽取 at the top (the + menu's 抽取全部未处理文档 stays).
            if !docs.isEmpty { Section { OneTapExtractCard(style: .documents) } }
            // b19 (v2 #6): reading progress as the first row of 收集 (no floating bar over the content).
            if !model.extraction.jobs.isEmpty { Section { ExtractionStatusBar() } }
            // b10: files waiting for a patient (待归档), assigned in one go.
            let inbox = docs.filter { $0.patientId == nil }.count
            if inbox > 0 {
                Section {
                    Button { showInbox = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tray.full").foregroundStyle(Theme.caution).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("inbox.title")).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                Text(LF("inbox.row", inbox)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("documents.inbox")
                }
            }
            ForEach(docs) { d in
                HStack(spacing: 12) {
                    Image(systemName: d.kind == .labReport ? "testtube.2" : "doc.text").foregroundStyle(Theme.accent).frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(d.fileName).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text(L("docKind.\(d.kind.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            Text(LF("documents.pages", d.pageCount)).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                            if let p = d.patientId.flatMap({ model.patient($0) }) { Text(p.studyCode).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary) }
                        }
                        if let o = try? model.repository?.origin(documentId: d.id) {
                            Label(LF("split.segment.caption", o.segmentIndex + 1, o.segmentCount, o.firstPage, o.lastPage, o.sourcePageCount),
                                  systemImage: "scissors").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                        if let who = authors[d.id] {
                            Label(LF("documents.from", who), systemImage: "person.2").font(Theme.caption).foregroundStyle(Theme.accent)
                        }
                        if authors[d.id] != nil, DocumentPipeline.fileURL(d).map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
                            Text(L("documents.fileMissing")).font(Theme.caption).foregroundStyle(Theme.caution)
                        }
                        if let date = d.documentDate {
                            Text(LF("documents.clinicalDate.value", DayMath.iso(date, precision: d.documentDatePrecision)))
                                .font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    Spacer()
                    if d.extractedAt == nil { Pill(text: L("documents.notExtracted"), tint: Theme.caution) }
                    else { Image(systemName: "checkmark.circle").foregroundStyle(Theme.success) }
                }
                .tag(d.id)
                .selectableRowBackground(detail == DetailSelection.document(d.id))
                .contextMenu {
                    Button(L("documents.extract"), systemImage: "wand.and.stars") { extract(d) }.editAction()
                    Button(L("documents.setClinicalDate"), systemImage: "calendar") { datingDocument = d }.editAction()
                    // b28: the same delete as the swipe (with its data; not while it is being extracted).
                    Button(L("documents.delete"), systemImage: "trash", role: .destructive) {
                        if model.recordIsBeingExtracted(d.id) { busyDelete = true; return }
                        pendingDelete = model.recordDeleteRequest(d, afterConfirm: { clearSelection(d.id) })
                    }
                    .editAction()
                }
                // b28: 左滑删除 (asks first with the numbers, 10 s undo).
                .recordDeleteSwipe(d, pending: $pendingDelete, busy: $busyDelete, afterConfirm: { clearSelection(d.id) })
            }
            if docs.contains(where: { $0.patientId != nil }) && !model.readOnly {
                Section { } footer: { Text(L("recordDelete.swipeHint")).font(Theme.caption) }
            }
        }
        .listStyle(.insetGrouped)
        .confirmDelete($pendingDelete)
        .recordBusyAlert($busyDelete)
        .navigationTitle(L("section.documents"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L("addRecords.title"), systemImage: "plus.circle") { model.addRecordsPatientId = nil; model.showAddRecords = true }
                    Divider()
                    Button(L("documents.fromFiles"), systemImage: "folder") { pendingAction = .files; choosePatient = true }
                    if DocumentScanner.isSupported {
                        Button(L("documents.scan"), systemImage: "doc.viewfinder") { pendingAction = .scan; choosePatient = true }
                    }
                    if model.project?.isDemo == true {
                        Button(L("documents.addDemo"), systemImage: "sparkles") { addDemoReports() }
                        Button(L("documents.addSynthetic"), systemImage: "testtube.2") { addSyntheticEvalSet() }
                    }
                    Divider()
                    Button(L("documents.extractAll"), systemImage: "wand.and.stars") { extractAll() }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel(L("documents.addMenu"))
                .accessibilityIdentifier("documents.add")
                .editAction()
            }
        }
        .overlay {
            if docs.isEmpty {
                EmptyStateView(symbol: "doc.text.magnifyingglass", title: L("documents.empty.title"), message: L("documents.empty.message"),
                               actionTitle: model.readOnly ? nil : L("addRecords.title"), actionId: "empty.addRecords") {
                    model.addRecordsPatientId = nil; model.showAddRecords = true
                }
            }
        }
        .sheet(isPresented: $choosePatient) {
            PatientPicker(selection: $patientForImport) {
                choosePatient = false
                let action = pendingAction
                // Story mode presents its file list as a sheet, which must wait for the patient sheet to close.
                Task { @MainActor in
                    if StoryMode.isOn { try? await Task.sleep(for: .milliseconds(800)) }
                    switch action {
                    case .files: picking = true
                    case .scan: scanning = true
                    case nil: break
                    }
                }
            }
            .appLanguage()
            .presentationDetents([.medium, .large])
        }
        .recordDrop(model: model)
        .sheet(isPresented: $showInbox) { InboxSheet().appLanguage() }
        .sheet(item: $datingDocument) { d in
            DocumentDateEditor(document: d).appLanguage().presentationDetents([.medium])
        }
        .storyFileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            importFiles(urls)
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner(onFinish: { images in scanning = false; importScan(images) }, onCancel: { scanning = false })
                .ignoresSafeArea()
        }
    }

    /// b28: a record being deleted is no longer the open detail.
    private func clearSelection(_ id: String) {
        if case .document(let open) = detail, open == id { detail = nil }
    }

    private func importFiles(_ urls: [URL]) {
        guard let pid = model.project?.id else { return }
        guard model.mayImportRealRecords else { model.errorMessage = L("passcode.required.import"); return }
        let patient = patientForImport
        model.busy = L("documents.reading")
        Task {
            var added = 0, redactions = 0
            for url in urls {
                do {
                    let imported = try await DocumentPipeline.importFile(at: url, projectId: pid, patientId: patient)
                    if store(imported, projectId: pid) { added += 1; redactions += imported.redactions }
                } catch {
                    model.errorMessage = AppErrorText.message(error)
                }
            }
            model.busy = nil
            model.toast = LF("documents.imported", added, redactions)
        }
    }

    private func importScan(_ images: [UIImage]) {
        guard let pid = model.project?.id else { return }
        guard model.mayImportRealRecords else { model.errorMessage = L("passcode.required.import"); return }
        let patient = patientForImport
        model.busy = L("documents.reading")
        Task {
            do {
                let imported = try await DocumentPipeline.importScan(images, projectId: pid, patientId: patient)
                if store(imported, projectId: pid) { model.toast = LF("documents.imported", 1, imported.redactions) }
            } catch {
                model.errorMessage = AppErrorText.message(error)
            }
            model.busy = nil
        }
    }

    /// b13: stored as 文档类型_日期_序号 (P0-4; the original name only in the identity table); a file whose row could not be
    /// added is removed again (P0-6).
    private func store(_ imported: ImportedDocument, projectId: String) -> Bool {
        guard let repo = model.repository else { DocumentPipeline.discard(imported.document); return false }
        do {
            let added = try repo.addImportedDocument(imported.document, actor: model.reviewer, language: AppLanguage.shared.code)
            model.rememberOriginalName(added.originalName, documentId: added.document.id, projectId: projectId)
            model.reload(); model.reloadProjects()
            return true
        } catch {
            DocumentPipeline.discard(imported.document)
            model.errorMessage = AppErrorText.message(error)
            return false
        }
    }

    private func addDemoReports() {
        guard let s = model.snapshot else { return }
        model.busy = L("documents.reading")
        Task {
            for r in DemoData.reports() {
                let data = DemoPDF.render(r)
                let patient = s.patients.first { $0.studyCode == Deidentifier.studyCode(prefix: "DEMO", index: r.patientIndex, width: 3) }
                if let imported = try? await DocumentPipeline.store(pdfData: data, fileName: r.fileName, projectId: s.project.id, patientId: patient?.id) {
                    model.perform({ try $0.addDocument(imported.document, actor: model.reviewer) })
                }
            }
            model.busy = nil
        }
    }

    /// Synthetic evaluation sample bundled with the app (3 patients, 18 PDFs incl. scans, from the synthetic test set)
    /// plus its gold standard, so the Evaluation page can be tried on the device. All content is synthetic.
    private func addSyntheticEvalSet() {
        guard let s = model.snapshot else { return }
        model.busy = L("documents.reading")
        Task {
            let urls = (Bundle.main.urls(forResourcesWithExtension: "pdf", subdirectory: nil) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("SYN-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            var patients = Dictionary(s.patients.map { ($0.studyCode, $0.id) }, uniquingKeysWith: { a, _ in a })
            let existing = Set(s.documents.map(\.fileName))
            var added = 0
            for url in urls where !existing.contains(url.lastPathComponent) {
                let code = String(url.lastPathComponent.prefix(7))   // "SYN-001"
                let pid: String
                if let id = patients[code] { pid = id } else {
                    let p = Patient(projectId: s.project.id, studyCode: code, dateShiftDays: 0, sourceRecordId: code)
                    model.perform({ try $0.addPatient(p, actor: model.reviewer) })
                    patients[code] = p.id
                    pid = p.id
                }
                guard let data = try? Data(contentsOf: url),
                      let imported = try? await DocumentPipeline.store(pdfData: data, fileName: url.lastPathComponent, projectId: s.project.id, patientId: pid)
                else { continue }
                model.perform({ try $0.addDocument(imported.document, actor: model.reviewer) })
                added += 1
            }
            if let g = Bundle.main.url(forResource: "synthetic_eval_gold", withExtension: "json"), let d = try? Data(contentsOf: g) {
                model.perform({ try $0.setGoldStandard(projectId: s.project.id, data: d, name: "synthetic_eval_gold.json") })
            }
            model.busy = nil
            model.toast = LF("documents.syntheticAdded", added)
        }
    }

    private func extract(_ d: Document) { extract([d]) }
    private func extractAll() {
        let all: [Document] = model.snapshot?.documents ?? []
        let pending: [Document] = all.filter { (d: Document) -> Bool in d.extractedAt == nil }
        extract(pending)
    }

    private func extract(_ docs: [Document]) { DocumentActions.extract(docs, model: model) }
}

/// Choose which patient a document belongs to (or create a new study code).
struct PatientPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String?
    var onDone: () -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        guard let s = model.snapshot else { return }
                        let prefix = s.project.centerCode.isEmpty ? "P" : s.project.centerCode
                        let p = Patient(projectId: s.project.id, studyCode: Deidentifier.studyCode(prefix: prefix, index: s.patients.count + 1),
                                        dateShiftDays: Deidentifier.dateShift(seed: Deidentifier.randomSeed()))
                        model.perform({ try $0.addPatient(p, actor: model.reviewer) })
                        selection = p.id
                        onDone()
                    } label: { Label(L("patients.add"), systemImage: "plus") }
                }
                Section(L("documents.forPatient")) {
                    ForEach((model.snapshot?.patients ?? []).filter { query.isEmpty || $0.studyCode.localizedCaseInsensitiveContains(query) }) { p in
                        Button { selection = p.id; onDone() } label: {
                            HStack { MonoText(text: p.studyCode); Spacer(); if selection == p.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) } }
                        }
                    }
                }
            }
            .searchable(text: $query)
            .canvas()
            .navigationTitle(L("documents.choosePatient"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Clinical date of a document (the date the note or report refers to, not the import date) and how exact it is.
/// Facts without their own time fall back to it when they are placed into admissions and ward stays.
struct DocumentDateEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let document: Document
    @State private var hasDate = false
    @State private var date = Date()
    @State private var precision: TimePrecision = .day

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(document.fileName).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Toggle(L("documents.hasClinicalDate"), isOn: $hasDate)
                    if hasDate {
                        UTCDatePicker(title: L("documents.clinicalDate"), date: $date, dateOnly: precision >= .day)
                        PrecisionPicker(title: L("documents.datePrecision"), precision: $precision)
                    }
                } footer: {
                    Text(L("documents.clinicalDate.footer")).font(Theme.caption)
                }
            }
            .canvas()
            .navigationTitle(L("documents.setClinicalDate"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                hasDate = document.documentDate != nil
                date = document.documentDate ?? DayMath.utc.startOfDay(for: Date())
                precision = document.documentDatePrecision ?? .day
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        let stored = hasDate ? (precision >= .day ? DayMath.utc.startOfDay(for: date) : date) : nil
                        model.perform({ try $0.setDocumentDate(documentId: document.id, date: stored, precision: hasDate ? precision : nil,
                                                               actor: model.reviewer) }, toast: L("documents.clinicalDate.saved"))
                        dismiss()
                    }
                }
            }
        }
    }
}
