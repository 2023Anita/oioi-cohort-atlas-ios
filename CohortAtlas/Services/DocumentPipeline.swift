// OiOi Cohort Atlas · document pipeline (device only, no network):
//   file / scan → protected copy (PDF) + SHA-256 → PDFKit text layer per page (with line boxes)
//   → pages without a usable text layer go to Vision OCR (zh-Hans, zh-Hant, en) → RowAssembler
//   → Deidentifier.scrub on every line → stored text + extraction engines (rule; MedGemma when available).

import Foundation
import PDFKit
import UIKit
import Vision
import CohortCore
import CohortStore

struct ImportedDocument: Sendable {
    var document: Document
    var pages: [PageText]
    var redactions: Int
    /// b12: the lines before de-identification, in memory only, for the identity fingerprints of an identity-admin
    /// device (IdentityLinker.probe). The importer drops them right after; they are never stored.
    var rawLines: [String] = []
}

enum DocumentPipelineError: LocalizedError {
    case unreadable, empty
    var errorDescription: String? {
        switch self {
        case .unreadable: "The file could not be read as a PDF or image."
        case .empty: "No pages found."
        }
    }
}

enum DocumentPipeline {
    /// Characters per page below which the PDF text layer is considered missing (scanned PDF).
    static let minTextLayerChars = 25

    /// Copy a picked file (PDF or image) into protected storage and read its text.
    static func importFile(at url: URL, projectId: String, patientId: String?) async throws -> ImportedDocument {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let pdfData: Data
        if PDFDocument(data: data) != nil {
            pdfData = data
        } else if let image = UIImage(data: data) {
            pdfData = pdf(from: [image])
        } else {
            throw DocumentPipelineError.unreadable
        }
        return try await store(pdfData: pdfData, fileName: url.lastPathComponent, projectId: projectId, patientId: patientId)
    }

    /// b10: a file already read into memory (photo library item, dropped file, Files pick): PDF as is, any image
    /// (HEIC, JPEG, PNG …) converted to a one-page PDF.
    static func importData(_ data: Data, fileName: String, projectId: String, patientId: String?) async throws -> ImportedDocument {
        let pdfData: Data
        if PDFDocument(data: data) != nil {
            pdfData = data
        } else if let image = UIImage(data: data) {
            pdfData = pdf(from: [image])
        } else {
            throw DocumentPipelineError.unreadable
        }
        return try await store(pdfData: pdfData, fileName: fileName, projectId: projectId, patientId: patientId)
    }

    /// Pages from the VisionKit document camera.
    static func importScan(_ images: [UIImage], projectId: String, patientId: String?) async throws -> ImportedDocument {
        guard !images.isEmpty else { throw DocumentPipelineError.empty }
        let stamp = DayMath.iso(Date()).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ":", with: "")
        return try await store(pdfData: pdf(from: images), fileName: "scan_\(stamp).pdf", projectId: projectId, patientId: patientId)
    }

    static func store(pdfData: Data, fileName: String, projectId: String, patientId: String?) async throws -> ImportedDocument {
        let id = NewID.make()
        let dir = try StorageLocation.filesDirectory()
        let dest = dir.appendingPathComponent("\(id).pdf")
        try pdfData.write(to: dest, options: [.atomic, .completeFileProtection])
        StorageLocation.protect(dest)
        // b13 (P0-6): a file that cannot be read is removed again (no orphan original left in Files/).
        let pages: [PageText], redactions: Int, raw: [String]
        do { (pages, redactions, raw) = try readPagesKeepingRaw(pdfURL: dest) } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        let text = pages.map(\.text).joined(separator: "\n\n")
        let source: TextSource = pages.allSatisfy { $0.source == .pdfText } ? .pdfText : pages.allSatisfy { $0.source == .ocr } ? .ocr : .mixed
        let doc = Document(id: id, projectId: projectId, patientId: patientId, fileName: fileName, storedPath: "Files/\(id).pdf",
                           kind: RuleEngine.detectKind(text), pageCount: pages.count, sha256: SHA256.hex(pdfData),
                           ocrText: text, textSource: source)
        return ImportedDocument(document: doc, pages: pages, redactions: redactions, rawLines: raw)
    }

    /// b13 (P0-6): remove the stored file of a document that never made it into the database.
    static func discard(_ doc: Document) {
        if let url = fileURL(doc) { try? FileManager.default.removeItem(at: url) }
    }

    static func fileURL(_ doc: Document) -> URL? {
        guard let root = try? StorageLocation.root() else { return nil }
        return root.appendingPathComponent(doc.storedPath)
    }

    /// Text of every page: text layer with line boxes, OCR where the layer is missing. Lines are scrubbed.
    static func readPages(pdfURL: URL) throws -> ([PageText], Int) {
        let (pages, n, _) = try readPagesKeepingRaw(pdfURL: pdfURL)
        return (pages, n)
    }

    /// b17: the same reading with page progress (done, total) for the background queue. `perPageDelay` only in UI tests.
    static func readPages(pdfURL: URL, perPageDelay: Double = 0, progress: @escaping @Sendable (Int, Int) -> Void) throws -> ([PageText], Int) {
        let (pages, n, _) = try readPagesKeepingRaw(pdfURL: pdfURL, perPageDelay: perPageDelay, progress: progress)
        return (pages, n)
    }

    /// b12: the same reading, plus the raw lines (memory only) for identity fingerprints on an identity-admin device.
    /// `words: false` skips the b19 word boxes (character by character) when only the lines are needed (identity linking).
    static func readPagesKeepingRaw(pdfURL: URL, perPageDelay: Double = 0, words: Bool = true,
                                    progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> ([PageText], Int, [String]) {
        var raw: [String] = []
        guard let pdf = PDFDocument(url: pdfURL), pdf.pageCount > 0 else { throw DocumentPipelineError.unreadable }
        var pages: [PageText] = []
        var redactions = 0
        for i in 0..<pdf.pageCount {
            defer {
                if perPageDelay > 0 { Thread.sleep(forTimeInterval: perPageDelay) }
                progress?(i + 1, pdf.pageCount)
            }
            guard let page = pdf.page(at: i) else { continue }
            var lines = textLayerLines(page, index: i + 1, words: words)
            var source = TextSource.pdfText
            if lines.map(\.text).joined().count < minTextLayerChars, let image = render(page) {
                lines = try OCRService.recognize(image, page: i + 1)
                source = .ocr
            }
            raw.append(contentsOf: lines.map(\.text))
            pages.append(PageText(page: i + 1, lines: lines, source: source))
        }
        // b16: labelled identifiers, then every other occurrence of this record's own name / ID / 住院号.
        let known = IdentityExtractor.knownValues(lines: raw)
        pages = pages.map { p in
            PageText(page: p.page, lines: p.lines.map { l in
                let (t, n) = Deidentifier.scrub(l.text, known: known)
                redactions += n
                // b19: the cells / words keep their boxes (原图定位), scrubbed like the line.
                let frs = l.fragments?.map { f in TextFragment(text: Deidentifier.scrub(f.text, known: known).0, box: f.box, confidence: f.confidence) }
                return TextLine(text: t, page: l.page, box: l.box, confidence: l.confidence, fragments: frs)
            }, source: p.source)
        }
        return (pages, redactions, raw)
    }

    /// PDF text layer, line by line, with boxes normalised to the page (origin top-left).
    static func textLayerLines(_ page: PDFPage, index: Int, words: Bool = true) -> [TextLine] {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0,
              let selection = page.selection(for: bounds) else { return [] }
        let pageString = (words ? (page.string ?? "") : "") as NSString
        return selection.selectionsByLine().compactMap { sel in
            guard let text = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let r = sel.bounds(for: page)
            let box = SourceBox(x: (r.minX - bounds.minX) / bounds.width, y: 1 - (r.maxY - bounds.minY) / bounds.height,
                                width: r.width / bounds.width, height: r.height / bounds.height)
            return TextLine(text: text, page: index, box: box, confidence: 1,
                            fragments: words ? wordRuns(sel, page: page, pageString: pageString, bounds: bounds) : nil)
        }
    }

    /// b19: the line's words (runs of non-space characters) with their own boxes, from the characters' bounds — so a
    /// value's highlight sits on its own word and a grid column header can be read (SourceLocator).
    static func wordRuns(_ sel: PDFSelection, page: PDFPage, pageString: NSString, bounds: CGRect) -> [TextFragment]? {
        guard sel.numberOfTextRanges(on: page) > 0 else { return nil }
        let range = sel.range(at: 0, on: page)
        guard range.location != NSNotFound, range.length > 0, range.location + range.length <= pageString.length else { return nil }
        var out: [TextFragment] = []
        var text = ""
        var rect = CGRect.null
        func flush() {
            let t = text.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !rect.isNull, rect.width > 0 {
                out.append(TextFragment(text: t, box: SourceBox(x: (rect.minX - bounds.minX) / bounds.width,
                                                                y: 1 - (rect.maxY - bounds.minY) / bounds.height,
                                                                width: rect.width / bounds.width, height: rect.height / bounds.height)))
            }
            text = ""; rect = .null
        }
        for i in range.location..<(range.location + range.length) {
            let ch = pageString.substring(with: NSRange(location: i, length: 1))
            if ch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { flush(); continue }
            text += ch
            let b = page.characterBounds(at: i)
            if b.width > 0 || b.height > 0 { rect = rect.union(b) }
        }
        flush()
        return out.isEmpty ? nil : out
    }

    /// Render a page for OCR (long side ≈ 2400 px — enough for 8-pt report text).
    static func render(_ page: PDFPage) -> CGImage? {
        let b = page.bounds(for: .mediaBox)
        let scale = 2400 / max(b.width, b.height)
        let size = CGSize(width: b.width * scale, height: b.height * scale)
        return page.thumbnail(of: size, for: .mediaBox).cgImage
    }

    /// Images → one PDF (one page per image, page = image aspect, A4 width).
    static func pdf(from images: [UIImage]) -> Data {
        let width: CGFloat = 595
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: 842))
        return renderer.pdfData { ctx in
            for img in images {
                let h = width * img.size.height / max(img.size.width, 1)
                ctx.beginPage(withBounds: CGRect(x: 0, y: 0, width: width, height: h), pageInfo: [:])
                img.draw(in: CGRect(x: 0, y: 0, width: width, height: h))
            }
        }
    }
}

enum OCRService {
    /// Vision text recognition on one page image → assembled table rows. Synchronous; called off the main actor.
    static func recognize(_ image: CGImage, page: Int) throws -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let fragments = (request.results ?? []).compactMap { o -> TextFragment? in
            guard let c = o.topCandidates(1).first else { return nil }
            let b = o.boundingBox   // normalised, origin bottom-left
            return TextFragment(text: c.string, box: SourceBox(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height),
                                confidence: Double(c.confidence))
        }
        return RowAssembler.rows(fragments, page: page)
    }
}

/// Runs the engines on a stored document and returns what to save (pending review) plus the run record
/// (per-stage timings and the output frozen before review, for the evaluation page).
enum ExtractionRunner {
    struct Result: Sendable {
        var output: ExtractionOutput
        var run: ExtractionRun
    }

    /// One record start to end (hosted tests and callers that wait): read → rules → rule fields → (model plan calls) →
    /// result with per-stage timings. The app's queue (ExtractionQueue) runs the same steps in the background.
    static func run(document: Document, project: ProjectSnapshot, dictionary: LabDictionary, useModel: Bool) async throws -> Result {
        guard let url = DocumentPipeline.fileURL(document) else { throw DocumentPipelineError.unreadable }
        let clock = ContinuousClock()
        let t0 = clock.now
        var stages = ExtractionStages()
        let (pages, _) = try DocumentPipeline.readPages(pdfURL: url)
        let tRead = clock.now
        stages.readSeconds = (tRead - t0).seconds
        stages.pages = pages.count
        let patientId = document.patientId ?? ""
        let fields = project.fields.filter { $0.collection != .derived }
        let input = ExtractionInput(documentId: document.id, patientId: patientId, kind: document.kind, pages: pages, fields: fields)
        var out = RuleEngine(dictionary: dictionary).extractSync(input, projectId: project.project.id)
        let tRules = clock.now
        stages.ruleSeconds = (tRules - tRead).seconds
        let have = Set(project.values.filter { $0.patientId == patientId && ($0.isPresent || $0.missing != nil) }.map(\.fieldKey))
        let rf = RuleFieldFiller.fill(fields: fields.filter { !have.contains($0.key) }, pages: pages, ruleLabs: out.labs,
                                      derivationTargets: Set(project.rules.map(\.targetFieldKey)), patientId: patientId,
                                      projectId: project.project.id, documentId: document.id)
        out.fieldValues += rf.values
        SourceAttach.locate(&out, pages: pages, fields: fields, dictionary: dictionary)   // b19
        stages.ruleFieldSeconds = (clock.now - tRules).seconds
        stages.fieldsByRules = rf.covered.count
        stages.quickReadySeconds = (clock.now - t0).seconds
        var modelSeconds: Double?
        var modelStatus = ""
        var modelMetrics: ModelRunMetrics?
        if useModel {
            if let model = await ModelManager.shared.engine() {
                let llm = fields.filter { !have.contains($0.key) && !rf.covered.contains($0.key) && $0.type != .text }
                let plan = ModelPlanner.plan(input: input, ruleOutput: out, llmFields: llm, fieldsByRules: Array(rf.covered))
                stages.modelCalls = plan.calls.count; stages.pagesToModel = plan.pagesToModel.count; stages.pagesSkipped = plan.skippedPages.count
                stages.promptCharacters = plan.promptCharacters; stages.maxTokensTotal = plan.maxTokensTotal; stages.fieldsToModel = llm.count
                let tm = clock.now
                await model.beginExtraction()
                var failure: (any Error)?
                var merged = out
                // b18: each call under the watchdog (no measured rate here → the ceiling); a part over its limit is skipped.
                let bounds = ModelWatchdog.bounds()
                var ends: [ModelCallEnd] = []
                for call in plan.calls {
                    let tc = clock.now
                    let limit = ModelWatchdog.limit(units: call.workUnits, secondsPerUnit: nil, floor: bounds.floor, ceiling: bounds.ceiling)
                    let outcome = await ModelCallGuard.run(call, engine: model, limit: limit)
                    ends.append(outcome.end)
                    if case .answer(let answer) = outcome {
                        ModelPlanner.apply(answer, call: call, input: input, fields: llm, out: &merged, projectId: project.project.id,
                                           modelVersion: model.versionTag, dictionary: dictionary)
                    } else if case .failed(let error) = outcome, !(error is ModelBusyError) {
                        failure = error; break
                    }
                    stages.modelCallSeconds.append((clock.now - tc).seconds)
                }
                stages.modelCallEnds = ends
                stages.modelTimeouts = ends.filter { $0 == .timeout || $0 == .busy }.count
                let (metrics, prefix) = await model.finishExtraction(error: failure)
                modelMetrics = metrics
                stages.modelTraces = metrics.callTraces
                stages.prefixReuse = prefix
                stages.modelLoadSeconds = metrics.loadSeconds
                if failure == nil {
                    merged.engine = "\(out.engine)+\(model.versionTag)"
                    SourceAttach.locate(&merged, pages: pages, fields: fields, dictionary: dictionary)   // b19
                    out = merged; modelStatus = ModelWatchdog.status(ends, skippedByUser: false)
                }
                else { modelStatus = "error: \(failure!.localizedDescription)" }
                if let kind = metrics.errorKind { modelStatus = "error[\(kind.rawValue)]: " + (metrics.errorMessage ?? "") }
                modelSeconds = (clock.now - tm).seconds
                stages.modelSeconds = modelSeconds
            } else {
                let reason = await ModelManager.shared.unavailableReason
                modelStatus = "skipped: \(reason)"
            }
        }
        let total = (clock.now - t0).seconds
        stages.totalSeconds = total
        let source: String = pages.allSatisfy { $0.source == .pdfText } ? "pdfText" : pages.allSatisfy { $0.source == .ocr } ? "ocr" : "mixed"
        let run = ExtractionRun(projectId: project.project.id, documentId: document.id, engine: out.engine, pageCount: pages.count,
                                textSource: source, characterCount: pages.reduce(0) { $0 + $1.text.count },
                                readSeconds: stages.readSeconds, ruleSeconds: stages.ruleSeconds + stages.ruleFieldSeconds, modelSeconds: modelSeconds,
                                totalSeconds: total, modelStatus: modelStatus, items: EvalItems.from(out, documentId: document.id),
                                modelMetrics: modelMetrics, stages: stages)
        return Result(output: out, run: run)
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
