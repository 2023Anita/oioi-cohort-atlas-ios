// OiOi Cohort Atlas · b16 app services: 压缩包导入 (ArchiveImporter on the device, temp files deleted after the
// import), reading a PDF once in memory for the admission splitter (raw lines per page, never stored), cutting a
// bound multi-admission PDF into one PDF per admission (PDFKit page copies) and storing each with its origin.

import Foundation
import PDFKit
import UIKit
import CohortCore
import CohortStore

/// What a .zip gave: record files (in a temp folder, deleted after the import), what was skipped and why.
struct ArchiveExpansion: Sendable {
    var archiveName: String
    var sources: [RecordSource]
    var skipped: [ArchiveSkip]
    var folder: URL
    var error: ArchiveError?
}

enum ArchiveExpander {
    /// Temp root for unpacked archives (Data Protection Complete, emptied on launch and after each import).
    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ca-archive", isDirectory: true)
    }

    /// Remove leftovers of an import that was interrupted (app killed while unpacking).
    static func sweep() { try? FileManager.default.removeItem(at: root) }

    static func cleanup(_ folder: URL?) { if let folder { try? FileManager.default.removeItem(at: folder) } }

    /// Unpack one archive (runs off the main actor). Never throws: a refused archive comes back with `error`.
    static func expand(_ url: URL) async -> ArchiveExpansion {
        await Task.detached(priority: .userInitiated) { () -> ArchiveExpansion in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let folder = ArchiveExpander.root.appendingPathComponent(NewID.make(), isDirectory: true)
            var out = ArchiveExpansion(archiveName: url.lastPathComponent, sources: [], skipped: [], folder: folder, error: nil)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.complete])
                let reader = try ZipArchiveReader(source: try FileByteSource(url: url))
                let result = try ArchiveImporter.scan(reader) { file, data in
                    // Stored under a random name: the archive's own name is never used as a path.
                    let dest = folder.appendingPathComponent(NewID.make())
                    try data.write(to: dest, options: [.atomic, .completeFileProtection])
                    out.sources.append(RecordSource(fileURL: dest, fileName: file.fileName, folder: file.folder))
                }
                out.skipped = result.skipped
            } catch let e as ArchiveError {
                out.error = e; out.sources = []; ArchiveExpander.cleanup(folder)
            } catch {
                out.error = .corrupt(String(describing: error)); out.sources = []; ArchiveExpander.cleanup(folder)
            }
            return out
        }.value
    }

    @MainActor static func message(_ e: ArchiveError) -> String {
        switch e {
        case .encrypted: return L("archive.error.encrypted")
        case .tooLarge: return L("archive.error.tooLarge")
        case .compressionBomb: return L("archive.error.bomb")
        case .unsupported: return L("archive.error.unsupported")
        case .notZip, .corrupt: return L("archive.error.unreadable")
        }
    }

    @MainActor static func reason(_ r: ArchiveSkipReason) -> String { L("archive.skip.\(r.rawValue)") }

    static func isArchive(_ url: URL) -> Bool { url.pathExtension.lowercased() == "zip" }

    /// A file another app handed over is copied into Documents/Inbox by iOS: delete that copy once it was read.
    static func discardInboxCopy(_ url: URL) {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inbox = docs.appendingPathComponent("Inbox").standardizedFileURL.path
        if url.standardizedFileURL.path.hasPrefix(inbox) { try? FileManager.default.removeItem(at: url) }
    }
}

/// A PDF (or image turned into one) read once, in memory: page text (scrubbed) for storage and extraction, raw
/// lines per page for the identity fingerprints and the admission splitter. The raw lines are dropped by the caller.
struct PreparedPDF: Sendable {
    var pdfData: Data
    var pages: [PageText]
    var rawPages: [[String]]
    var redactions: Int
    var pageCount: Int { pages.count }
}

extension DocumentPipeline {
    static func prepare(_ data: Data) throws -> PreparedPDF {
        let pdfData: Data
        if PDFDocument(data: data) != nil { pdfData = data }
        else if let image = UIImage(data: data) { pdfData = pdf(from: [image]) }
        else { throw DocumentPipelineError.unreadable }
        guard let doc = PDFDocument(data: pdfData), doc.pageCount > 0 else { throw DocumentPipelineError.unreadable }
        var pages: [PageText] = [], raw: [[String]] = [], redactions = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var lines = textLayerLines(page, index: i + 1)
            var source = TextSource.pdfText
            if lines.map(\.text).joined().count < minTextLayerChars, let image = render(page) {
                lines = try OCRService.recognize(image, page: i + 1)
                source = .ocr
            }
            raw.append(lines.map(\.text))
            pages.append(PageText(page: i + 1, lines: lines, source: source))
        }
        // Labelled identifiers, then every other occurrence of this record's own name / ID / 住院号 (all admissions of a
        // bound PDF: the values of every page header).
        var known = Set(IdentityExtractor.knownValues(lines: raw.flatMap { $0 }))
        for p in raw { known.formUnion(IdentityExtractor.knownValues(lines: Array(p.prefix(AdmissionSplitter.headerLines)))) }
        let ordered = known.sorted { $0.count > $1.count }
        pages = pages.map { p in
            PageText(page: p.page, lines: p.lines.map { l in
                let (t, n) = Deidentifier.scrub(l.text, known: ordered)
                redactions += n
                let frs = l.fragments?.map { f in TextFragment(text: Deidentifier.scrub(f.text, known: ordered).0, box: f.box, confidence: f.confidence) }
                return TextLine(text: t, page: l.page, box: l.box, confidence: l.confidence, fragments: frs)
            }, source: p.source)
        }
        return PreparedPDF(pdfData: pdfData, pages: pages, rawPages: raw, redactions: redactions)
    }

    /// Store a prepared PDF, or only the pages `range` of it (1-based, original numbering) as a new PDF whose pages
    /// are renumbered from 1. The document kind comes from the page titles of what is stored.
    static func storePrepared(_ p: PreparedPDF, range: ClosedRange<Int>?, fileName: String, projectId: String,
                              patientId: String?) throws -> ImportedDocument {
        let r = range ?? 1...p.pageCount
        let data: Data
        if range == nil || r == 1...p.pageCount {
            data = p.pdfData
        } else {
            guard let src = PDFDocument(data: p.pdfData) else { throw DocumentPipelineError.unreadable }
            let out = PDFDocument()
            for (i, n) in r.enumerated() {
                guard let page = src.page(at: n - 1)?.copy() as? PDFPage else { continue }
                out.insert(page, at: i)
            }
            guard let d = out.dataRepresentation(), out.pageCount == r.count else { throw DocumentPipelineError.unreadable }
            data = d
        }
        let pages = r.enumerated().map { i, n -> PageText in
            let pt = p.pages[n - 1]
            return PageText(page: i + 1, lines: pt.lines.map { TextLine(text: $0.text, page: i + 1, box: $0.box, confidence: $0.confidence, fragments: $0.fragments) },
                            source: pt.source)
        }
        let raw = Array(p.rawPages[(r.lowerBound - 1)...(r.upperBound - 1)])
        let id = NewID.make()
        let dir = try StorageLocation.filesDirectory()
        let dest = dir.appendingPathComponent("\(id).pdf")
        try data.write(to: dest, options: [.atomic, .completeFileProtection])
        StorageLocation.protect(dest)
        let text = pages.map(\.text).joined(separator: "\n\n")
        let source: TextSource = pages.allSatisfy { $0.source == .pdfText } ? .pdfText : pages.allSatisfy { $0.source == .ocr } ? .ocr : .mixed
        let doc = Document(id: id, projectId: projectId, patientId: patientId, fileName: fileName, storedPath: "Files/\(id).pdf",
                           kind: DocumentKindDetector.kind(pages: raw), pageCount: pages.count, sha256: SHA256.hex(data),
                           ocrText: text, textSource: source)
        return ImportedDocument(document: doc, pages: pages, redactions: p.redactions, rawLines: raw.flatMap { $0 })
    }
}

/// A bound PDF whose cut is doubtful: shown on 切分确认 with the suggested segments.
struct SplitQuestion: Identifiable, Sendable {
    var id: String
    var fileName: String
    var folder: String?
    var prepared: PreparedPDF
    var split: AdmissionSplit
    /// First page of every segment after the first (what the person can move).
    var starts: [Int]
    var sourceSha: String
}

/// Segment of a bound PDF shown on the result page ("第 2/5 段 · 原第 12–27 页").
struct SegmentInfo: Sendable, Hashable {
    var index: Int
    var count: Int
    var firstPage: Int
    var lastPage: Int
    var sourcePageCount: Int
}

@MainActor
enum SplitImport {
    /// Store each segment as its own document, remember the origin, link each (identity-admin device), then let
    /// segments follow a sibling that was filed. Returns one result item per segment.
    static func importSegments(_ p: PreparedPDF, segments: [AdmissionSegment], fileName: String, sourceSha: String,
                               confirmedBy: String, model: AppModel, projectId: String, patientId: String?,
                               candidates: [PatientSuggester.Candidate]) throws -> [ImportRunItem] {
        guard let repo = model.repository else { return [] }
        let group = NewID.make()
        var items: [ImportRunItem] = []
        var origins: [DocumentOrigin] = []
        var stored: [(ImportedDocument, AdmissionSegment)] = []
        for s in segments {
            let imported = try DocumentPipeline.storePrepared(p, range: s.pages, fileName: fileName, projectId: projectId, patientId: patientId)
            do {
                let added = try repo.addImportedDocument(imported.document, actor: model.reviewer, language: AppLanguage.shared.code)
                model.rememberOriginalName(added.originalName, documentId: added.document.id, projectId: projectId)
                stored.append((imported, s))
                origins.append(DocumentOrigin(documentId: imported.document.id, projectId: projectId, groupId: group, sourceSha256: sourceSha,
                                              sourcePageCount: p.pageCount, firstPage: s.firstPage, lastPage: s.lastPage,
                                              segmentIndex: s.index, segmentCount: segments.count, confirmedBy: confirmedBy))
                items.append(ImportRunItem(id: imported.document.id, fileName: added.document.fileName, assignedPatientId: patientId,
                                           suggestion: nil, acceptSuggestion: false, identity: nil, originalName: fileName,
                                           segment: SegmentInfo(index: s.index, count: segments.count, firstPage: s.firstPage,
                                                                lastPage: s.lastPage, sourcePageCount: p.pageCount)))
            } catch {
                DocumentPipeline.discard(imported.document)
                throw error
            }
        }
        try repo.saveOrigins(origins, actor: model.reviewer)
        guard patientId == nil else { return items }
        if let linker = model.linker, linker.isActive {
            try? linker.rememberSplitGroup(group, documentIds: stored.map(\.0.document.id))
        }
        for (i, (imported, _)) in stored.enumerated() {
            if let out = LinkageService.link(documentId: imported.document.id, rawLines: imported.rawLines, model: model) {
                items[i].identity = out.decision
                if out.linked { items[i].assignedPatientId = out.decision.patientId }
            }
            if items[i].identity == nil || items[i].identity?.kind == .inbox {
                items[i].suggestion = PatientSuggester.suggest(fileName: fileName, text: imported.document.ocrText, patients: candidates)
            }
            items[i].acceptSuggestion = items[i].suggestion != nil || items[i].identity?.kind == .suggestion
        }
        // One segment filed → the others follow when nothing contradicts it.
        if let linker = model.linker, linker.isActive, items.contains(where: { $0.assignedPatientId != nil }) {
            let also = (try? linker.relinkPending(actor: model.reviewer)) ?? []
            if !also.isEmpty {
                let docs = (try? repo.documents(ids: also)) ?? []
                for d in docs { if let i = items.firstIndex(where: { $0.id == d.id }) { items[i].assignedPatientId = d.patientId } }
            }
        }
        return items
    }
}
