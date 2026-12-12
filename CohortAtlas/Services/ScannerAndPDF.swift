// OiOi Cohort Atlas · VisionKit document camera, PDFKit page view with source highlight, demo report PDFs.

import SwiftUI
import UIKit
import PDFKit
import VisionKit
import CohortCore

/// VisionKit document camera (edge detection, perspective correction). Returns page images.
struct DocumentScanner: UIViewControllerRepresentable {
    var onFinish: ([UIImage]) -> Void
    var onCancel: () -> Void

    static var isSupported: Bool { VNDocumentCameraViewController.isSupported }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(_ p: DocumentScanner) { parent = p }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.onFinish((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.onCancel() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.onCancel() }
    }
}

/// Original page of the review screen; highlights the box a value was read from.
/// The page always fits the view's width (also in a sheet, whose size is only known after layout), and with a
/// highlight it zooms in (narrow cells more) and scrolls so the highlighted line sits in the middle of the view.
struct PDFPageView: UIViewRepresentable {
    let url: URL
    var page: Int
    var highlight: SourceBox?

    func makeUIView(context: Context) -> FittingPDFView {
        let v = FittingPDFView()
        v.autoScales = false
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.displaysPageBreaks = true
        v.backgroundColor = .secondarySystemBackground
        v.document = PDFDocument(url: url)
        return v
    }

    func updateUIView(_ v: FittingPDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
        v.target = (page, highlight)
        v.applyTarget()
    }
}

final class FittingPDFView: PDFView {
    var target: (page: Int, box: SourceBox?) = (1, nil)
    private var lastWidth: CGFloat = 0
    private var lastTargetKey = ""

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastWidth) > 1 { lastWidth = bounds.width; lastTargetKey = ""; applyTarget() }
    }

    /// Zoom for a highlight: a full-width line stays at fit width, a narrow cell is enlarged up to 2.2×.
    static func zoom(for box: SourceBox?) -> CGFloat {
        guard let b = box else { return 1 }
        return min(2.2, max(1.15, 0.55 / max(CGFloat(b.width), 0.08)))
    }

    func applyTarget() {
        guard bounds.width > 10, let doc = document, let p = doc.page(at: max(0, min(doc.pageCount - 1, target.page - 1))) else { return }
        let key = "\(target.page)|\(target.box?.text ?? "-")|\(Int(bounds.width))"
        guard key != lastTargetKey else { return }
        lastTargetKey = key
        for i in 0..<doc.pageCount {
            guard let d = doc.page(at: i) else { continue }
            for a in d.annotations where a.userName == "cohort-highlight" { d.removeAnnotation(a) }
        }
        let pageBounds = p.bounds(for: .mediaBox)
        let fit = (bounds.width - 16) / max(pageBounds.width, 1)
        minScaleFactor = fit * 0.5
        maxScaleFactor = fit * 6
        scaleFactor = fit * Self.zoom(for: target.box)
        guard let b = target.box else { go(to: p); return }
        let r = CGRect(x: pageBounds.minX + b.x * pageBounds.width - 4, y: pageBounds.minY + (1 - b.y - b.height) * pageBounds.height - 3,
                       width: b.width * pageBounds.width + 8, height: b.height * pageBounds.height + 6)
        let fill = PDFAnnotation(bounds: r, forType: .highlight, withProperties: nil)
        fill.color = UIColor(Theme.accent).withAlphaComponent(0.38)
        fill.userName = "cohort-highlight"
        p.addAnnotation(fill)
        let frame = PDFAnnotation(bounds: r.insetBy(dx: -2, dy: -2), forType: .square, withProperties: nil)
        frame.color = UIColor(Theme.accent)
        let border = PDFBorder(); border.lineWidth = 2
        frame.border = border
        frame.userName = "cohort-highlight"
        p.addAnnotation(frame)
        // Centre the line: ask for a rectangle as tall as the visible area around it, as wide as the zoomed view.
        let visibleHeight = bounds.height / max(scaleFactor, 0.01)
        let visibleWidth = bounds.width / max(scaleFactor, 0.01)
        let centred = CGRect(x: max(pageBounds.minX, min(r.midX - visibleWidth / 2, pageBounds.maxX - visibleWidth)),
                             y: r.midY + visibleHeight / 2, width: 1, height: 1)
        go(to: centred, on: p)
    }
}

/// The three synthetic demo lab reports as real PDFs (text layer included, so PDFKit reads them like HIS exports).
enum DemoPDF {
    static func render(_ report: DemoReport) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            ctx.beginPage()
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 18, weight: .semibold)]
            let banner: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: UIColor.systemRed]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)]
            (report.title as NSString).draw(at: CGPoint(x: 48, y: 48), withAttributes: title)
            var y: CGFloat = 86
            for (i, line) in report.lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 48, y: y), withAttributes: i == 0 ? banner : body)
                y += i == 0 ? 26 : 20
            }
            ("OiOi Cohort Atlas · synthetic demo document · not a medical record" as NSString)
                .draw(at: CGPoint(x: 48, y: 800), withAttributes: [.font: UIFont.systemFont(ofSize: 8), .foregroundColor: UIColor.gray])
        }
    }
}
