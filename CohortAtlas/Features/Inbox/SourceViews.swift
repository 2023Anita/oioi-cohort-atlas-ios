// OiOi Cohort Atlas · b19 核对卡看原图 (proposal-b14-fixes.md B):
//  • SourceCropView: the part of the original page around the value (PDF page / photo, rendered on the device) with the
//    value's place framed; pinch to zoom; 看整页 opens the whole page with the same highlight (PDFPageView);
//  • a value without a stored place is looked up on demand (text layer words, or OCR of the one page whose text holds
//    it) — when it cannot be found the whole page is shown with "未在原文定位到，请看整页", never a guessed box;
//  • SourceTagPill: 规则 / 大模型 · 78% / 导入 / 手动 / 派生.

import SwiftUI
import PDFKit
import UIKit
import CohortCore
import CohortStore

/// Where to look on the original for one card.
struct SourceTarget: Hashable, Identifiable {
    var id: String { "\(documentId)#\(page)#\(box?.text ?? "-")" }
    var documentId: String
    var url: URL
    var page: Int
    var box: SourceBox?
    /// The box came from a lookup (or a stored one); false = not located (whole page shown).
    var located: Bool
}

@MainActor
enum SourcePageRenderer {
    static let cache = NSCache<NSString, UIImage>()

    /// A rendered page handed back from the background render (UIImage is created there and only read here).
    private struct Rendered: @unchecked Sendable { let image: UIImage? }

    private static func key(_ url: URL, _ page: Int, _ width: CGFloat) -> NSString { "\(url.lastPathComponent)#\(page)#\(Int(width))" as NSString }

    /// The page already rendered (no work on the main thread).
    static func cached(url: URL, page: Int, width: CGFloat = 900) -> UIImage? { cache.object(forKey: key(url, page, width)) }

    /// The page as an image about `width` points wide (2× scale), cached per document / page. b15 fix (CI 50051428274):
    /// the page is rendered off the main thread — a 1800 px render of a report page on the main actor held the card
    /// (and the 抽检 flow) for seconds on a slow device, so the next card showed half-updated.
    static func image(url: URL, page: Int, width: CGFloat = 900) async -> UIImage? {
        let k = key(url, page, width)
        if let hit = cache.object(forKey: k) { return hit }
        let r = await Task.detached(priority: .userInitiated) { Rendered(image: render(url: url, page: page, width: width)) }.value
        if let img = r.image { cache.setObject(img, forKey: k) }
        return r.image
    }

    nonisolated private static func render(url: URL, page: Int, width: CGFloat) -> UIImage? {
        guard let doc = PDFDocument(url: url), let p = doc.page(at: max(0, min(doc.pageCount - 1, page - 1))) else { return nil }
        let b = p.bounds(for: .mediaBox)
        let scale = (width * 2) / max(b.width, 1)
        return p.thumbnail(of: CGSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
    }
}

/// On-demand lookup for a value with no stored place (records extracted before b19, or not found then).
enum SourceLookup {
    /// Text-layer pages with word boxes (fast); for an OCR'd record only the page whose stored text holds the value is
    /// read again (OCR of one page), so a long scanned record is not OCR'd as a whole.
    static func locate(_ query: LocateQuery, document: Document) async -> SourceLocation? {
        guard let url = DocumentPipeline.fileURL(document) else { return nil }
        let storedPages = document.ocrText.components(separatedBy: "\n\n")
        return await Task.detached(priority: .userInitiated) { () -> SourceLocation? in
            guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 else { return nil }
            // Candidate pages: those whose stored text has the value next to a label (no boxes needed for that).
            var candidates: [Int] = []
            for (i, t) in storedPages.enumerated() where i < pdf.pageCount {
                if SourceLocator.locate(query, pages: [PageText.plain(t, page: i + 1)]) != nil { candidates.append(i + 1) }
            }
            if candidates.isEmpty { candidates = Array(1...min(pdf.pageCount, 3)) }
            var pages: [PageText] = []
            for n in candidates.prefix(4) {
                guard let page = pdf.page(at: n - 1) else { continue }
                var lines = DocumentPipeline.textLayerLines(page, index: n)
                if lines.map(\.text).joined().count < DocumentPipeline.minTextLayerChars, let image = DocumentPipeline.render(page) {
                    lines = (try? OCRService.recognize(image, page: n)) ?? []
                }
                pages.append(PageText(page: n, lines: lines, source: .mixed))
            }
            return SourceLocator.locate(query, pages: pages)
        }.value
    }

    /// The query for a card's value: its labels (variable + dictionary item) and the value in both units.
    @MainActor static func query(for item: WorkItem, evidence: ReviewEvidence, model: AppModel) -> LocateQuery? {
        var labels: [String] = []
        var itemId: Int?
        switch item.subject {
        case .value(let id):
            guard let v = model.value(id), let f = model.field(v.fieldKey) else { return nil }
            labels = SourceLocator.labels(field: f, dictionary: model.labDictionary); itemId = f.labItemId
        case .lab(let id):
            guard let l = model.lab(id) else { return nil }
            labels = SourceLocator.clean([l.rawName] + SourceLocator.labels(itemId: l.itemId, dictionary: model.labDictionary)); itemId = l.itemId
        case .observation(let id):
            guard let o = model.observation(id) else { return nil }
            labels = SourceLocator.labels(itemId: o.itemId, dictionary: model.labDictionary); itemId = o.itemId
        default:
            return nil
        }
        guard !evidence.value.isEmpty, !labels.isEmpty else { return nil }
        return LocateQuery(values: [evidence.value], labels: labels, preferPage: evidence.page, pairSecond: SourceLocator.isPairSecond(itemId: itemId))
    }
}

/// 规则 / 大模型 · 78% / 导入 / 手动 / 派生.
struct SourceTagPill: View {
    let tag: SourceTag
    let confidence: Double?
    var body: some View {
        let tint = SourceTagText.tint(tag)
        Label(SourceTagText.text(tag, confidence: confidence), systemImage: tag == .model ? "sparkles" : (tag == .rule || tag == .derived ? "ruler" : "hand.point.up"))
            .font(.system(.caption, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
            .accessibilityIdentifier("fix.source.tag.\(tag.rawValue)")
    }
}

/// b20 (A9): where the text lines of a rendered page are — rows of ink, found by scanning the page image (works for a
/// text PDF and a scanned photo alike) — so the band shown on the card starts and ends between lines, never through one.
enum PageLines {
    /// Line runs as normalised (top, bottom), top-down.
    static func runs(_ cg: CGImage) -> [(top: Double, bottom: Double)] {
        let w = 360
        let h = max(1, Int((Double(cg.height) / Double(max(1, cg.width))) * Double(w)))
        var buf = [UInt8](repeating: 255, count: w * h)
        let ok: Bool = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return [] }
        // The bitmap's first row is the top of the page.
        var inked = [Bool](repeating: false, count: h)
        for y in 0..<h {
            var n = 0
            let row = y * w
            for x in 0..<w where buf[row + x] < 170 { n += 1; if n >= 2 { break } }
            inked[y] = n >= 2
        }
        var out: [(Double, Double)] = []
        var y = 0
        while y < h {
            if inked[y] {
                var e = y
                while e + 1 < h && (inked[e + 1] || (e + 2 < h && inked[e + 2])) { e += 1 }
                out.append((Double(y) / Double(h), Double(e + 1) / Double(h)))
                y = e + 1
            } else { y += 1 }
        }
        return out.map { (top: $0.0, bottom: $0.1) }
    }

    /// The band: the value's own line with `around` whole lines above and below, cut in the gaps between lines.
    static func band(box b: SourceBox, runs: [(top: Double, bottom: Double)], around: Int = 1) -> CGRect? {
        let cy = b.y + b.height / 2
        guard !runs.isEmpty, let i = runs.indices.min(by: { abs((runs[$0].top + runs[$0].bottom) / 2 - cy) < abs((runs[$1].top + runs[$1].bottom) / 2 - cy) }) else { return nil }
        // A run much taller than the value's own line (a table border, a picture) is not a line: fall back.
        guard runs[i].bottom - runs[i].top < max(0.06, b.height * 4) else { return nil }
        let i0 = max(0, i - around), i1 = min(runs.count - 1, i + around)
        let top = i0 > 0 ? (runs[i0 - 1].bottom + runs[i0].top) / 2 : max(0, runs[i0].top - 0.01)
        let bottom = i1 < runs.count - 1 ? (runs[i1].bottom + runs[i1 + 1].top) / 2 : min(1, runs[i1].bottom + 0.01)
        // Never a band taller than a fifth of the page (a big gap between lines): keep it around the value.
        let h = min(bottom - top, 0.2)
        let y0 = max(0, min(top, cy - h / 2 > top ? cy - h / 2 : top))
        return CGRect(x: 0, y: y0, width: 1, height: max(0.03, min(h, 1 - y0)))
    }
}

/// b20 (A9): lines of a text PDF page that name the patient (姓名 / 住院号 / 身份证 …), normalised top-down — masked on
/// the card in privacy mode and on a device that is not the identity admin (the card header is masked there too).
enum IdentityLineFinder {
    static let labels = ["姓名", "住院号", "身份证", "病案号", "门诊号", "床号", "电话", "住址", "氏名", "Name:"]
    static func rects(url: URL, page: Int) -> [CGRect] {
        guard let doc = PDFDocument(url: url), let p = doc.page(at: max(0, page - 1)) else { return [] }
        let b = p.bounds(for: .mediaBox)
        guard b.width > 0, b.height > 0 else { return [] }
        var out: [CGRect] = []
        for label in labels {
            for sel in doc.findString(label, withOptions: [.caseInsensitive]) where sel.pages.contains(p) {
                guard let line = sel.copy() as? PDFSelection else { continue }
                line.extendForLineBoundaries()
                let r = line.bounds(for: p)
                out.append(CGRect(x: (r.minX - b.minX) / b.width, y: 1 - (r.maxY - b.minY) / b.height,
                                  width: r.width / b.width, height: r.height / b.height).insetBy(dx: -0.01, dy: -0.004))
            }
        }
        return out
    }
}

/// The original around the value: a band of the page with the value framed; pinch to zoom; 看整页.
/// b20 (A9): the band is cut between whole lines (the value's line with one line above and below), opens zoomed so the
/// value's line reads at ≥ 13 pt, and lines naming the patient are masked in privacy mode / off the identity-admin
/// device. (A30) In dark mode the white page is dimmed (never inverted, so it reads as printed).
struct SourceCropView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let target: SourceTarget
    var compact: Bool = false
    var onShown: () -> Void = {}
    var onFullPage: () -> Void = {}
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var lineBand: CGRect?
    @State private var masks: [CGRect] = []

    /// Old band (b19): a few line heights around the value; used when the page's lines cannot be told apart.
    private var fallbackBand: CGRect {
        guard let b = target.box else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let h = max(0.10, b.height * 6)
        let y0 = max(0, min(1 - h, b.y + b.height / 2 - h / 2))
        return CGRect(x: 0, y: y0, width: 1, height: h)
    }

    /// The band of the page shown (normalised); the whole page when the value was not located.
    private var band: CGRect {
        guard target.located, target.box != nil else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return lineBand ?? fallbackBand
    }

    private var baseWidth: CGFloat { compact ? 300 : 340 }

    /// The zoom that shows the value's line at ≥ 13 pt (at most 3×).
    private func readableZoom(_ cg: CGImage) -> CGFloat {
        guard target.located, let b = target.box, b.height > 0 else { return 1 }
        let pageAspect = CGFloat(cg.height) / max(1, CGFloat(cg.width))
        let shown = CGFloat(b.height) * pageAspect * baseWidth * 0.75   // glyphs fill ~¾ of their box
        return min(3, max(1, 13 / max(shown, 0.1)))
    }

    private var maskOn: Bool { model.privacyMode || !model.isIdentityAdmin }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let image, let cg = image.cgImage {
                    let px = CGRect(x: band.minX * CGFloat(cg.width), y: band.minY * CGFloat(cg.height),
                                    width: band.width * CGFloat(cg.width), height: band.height * CGFloat(cg.height)).integral
                    if let crop = cg.cropping(to: px) {
                        let ui = UIImage(cgImage: crop, scale: image.scale, orientation: .up)
                        let aspect = CGFloat(crop.width) / max(1, CGFloat(crop.height))
                        let shownH = baseWidth * zoom / aspect
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            Image(uiImage: ui).resizable().aspectRatio(aspect, contentMode: .fit)
                                .colorMultiply(scheme == .dark ? Color(white: 0.78) : .white)
                                .overlay { GeometryReader { g in masksView(in: g.size); highlight(in: g.size) } }
                                .frame(width: max(1, baseWidth * zoom))
                        }
                        .defaultScrollAnchor(UnitPoint(x: target.box.map { CGFloat($0.x + $0.width / 2) } ?? 0.5, y: 0.5))
                        .frame(maxWidth: .infinity)
                        .frame(height: target.located ? min(compact ? 140 : 190, max(compact ? 70 : 90, shownH)) : (compact ? 220 : 320))
                        .gesture(MagnifyGesture().onChanged { v in zoom = min(4, max(1, baseZoom * v.magnification)) }
                                                 .onEnded { _ in baseZoom = zoom })
                        .onAppear(perform: onShown)
                        .accessibilityIdentifier(target.located ? "fix.original.highlight" : "fix.original.page")
                    }
                } else {
                    ProgressView(L("review.original.loading")).frame(maxWidth: .infinity, minHeight: compact ? 100 : 140)
                }
            }
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            if !compact {
                HStack(spacing: 8) {
                    if !target.located {
                        Label(L("review.original.notLocated"), systemImage: "exclamationmark.magnifyingglass")
                            .font(Theme.caption).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("fix.original.notLocated")
                    } else {
                        Text(L("review.original.pinch")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer(minLength: 4)
                    Button(action: onFullPage) { Label(L("review.original.full"), systemImage: "doc.viewfinder") }
                        .font(Theme.caption.weight(.semibold))
                        .accessibilityIdentifier("fix.original.full")
                }
            }
        }
        .task(id: target) {
            // The page for this target only: a cached render at once, else the loading row until the render is back.
            lineBand = nil; masks = []
            var img = SourcePageRenderer.cached(url: target.url, page: target.page)
            if img == nil {
                img = await SourcePageRenderer.image(url: target.url, page: target.page)
                if Task.isCancelled { return }
            }
            if let cg = img?.cgImage, target.located, let b = target.box {
                let runs = PageLines.runs(cg)
                lineBand = PageLines.band(box: b, runs: runs)
                zoom = readableZoom(cg); baseZoom = zoom
            }
            image = img
            let url = target.url, page = target.page
            let found = await Task.detached(priority: .utility) { IdentityLineFinder.rects(url: url, page: page) }.value
            if !Task.isCancelled {
                // Never cover the value itself.
                let v = target.box.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
                masks = found.filter { r in v.map { !r.intersects($0) } ?? true }
            }
        }
    }

    /// Lines naming the patient, covered (privacy mode / not the identity admin).
    @ViewBuilder private func masksView(in size: CGSize) -> some View {
        if maskOn {
            ForEach(Array(masks.enumerated()), id: \.offset) { _, m in
                let r = CGRect(x: (m.minX - band.minX) / band.width * size.width, y: (m.minY - band.minY) / band.height * size.height,
                               width: m.width / band.width * size.width, height: m.height / band.height * size.height)
                if r.maxY > 0 && r.minY < size.height {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.textSecondary.opacity(0.92))
                        .frame(width: max(4, r.width), height: max(4, r.height))
                        .position(x: r.midX, y: r.midY)
                        .accessibilityIdentifier("fix.original.masked")
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// The value's frame inside the shown band.
    @ViewBuilder private func highlight(in size: CGSize) -> some View {
        if target.located, let b = target.box {
            let r = CGRect(x: (b.x - band.minX) / band.width * size.width, y: (b.y - band.minY) / band.height * size.height,
                           width: b.width / band.width * size.width, height: b.height / band.height * size.height).insetBy(dx: -4, dy: -3)
            RoundedRectangle(cornerRadius: 3)
                .fill(Theme.mark)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.accent, lineWidth: 2))
                .frame(width: max(8, r.width), height: max(8, r.height))
                .position(x: r.midX, y: r.midY)
                .allowsHitTesting(false)
        }
    }
}

/// The whole page with the highlight kept (看整页).
struct FullPageSheet: View {
    let target: SourceTarget
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PDFPageView(url: target.url, page: target.page, highlight: target.located ? target.box : nil)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(LF("fix.page", target.page))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() }.accessibilityIdentifier("fix.fullPage.done") } }
        }
        .accessibilityIdentifier("fix.fullPage")
    }
}
