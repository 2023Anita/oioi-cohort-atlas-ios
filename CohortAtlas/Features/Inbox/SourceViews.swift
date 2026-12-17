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

/// The original around the value: a band of the page with the value framed; pinch to zoom; 看整页.
struct SourceCropView: View {
    let target: SourceTarget
    var compact: Bool = false
    var onShown: () -> Void = {}
    var onFullPage: () -> Void = {}
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1

    /// The band of the page shown (normalised): a few lines above and below the value, the whole width; the whole page
    /// when the value was not located.
    private var band: CGRect {
        guard target.located, let b = target.box else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let h = max(0.10, b.height * 6)
        let y0 = max(0, min(1 - h, b.y + b.height / 2 - h / 2))
        return CGRect(x: 0, y: y0, width: 1, height: h)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let image, let cg = image.cgImage {
                    let px = CGRect(x: band.minX * CGFloat(cg.width), y: band.minY * CGFloat(cg.height),
                                    width: band.width * CGFloat(cg.width), height: band.height * CGFloat(cg.height)).integral
                    if let crop = cg.cropping(to: px) {
                        let ui = UIImage(cgImage: crop, scale: image.scale, orientation: .up)
                        let aspect = CGFloat(crop.width) / max(1, CGFloat(crop.height))
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            Image(uiImage: ui).resizable().aspectRatio(aspect, contentMode: .fit)
                                .overlay { GeometryReader { g in highlight(in: g.size) } }
                                .frame(width: max(1, (compact ? 300 : 340) * zoom))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: target.located ? (compact ? 120 : 160) : (compact ? 220 : 320))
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
            image = SourcePageRenderer.cached(url: target.url, page: target.page)
            if image == nil {
                let img = await SourcePageRenderer.image(url: target.url, page: target.page)
                if !Task.isCancelled { image = img }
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
