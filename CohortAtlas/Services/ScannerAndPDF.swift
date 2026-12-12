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

/// Original page on the left of the review screen; highlights the box a value was read from.
struct PDFPageView: UIViewRepresentable {
    let url: URL
    var page: Int
    var highlight: SourceBox?

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.backgroundColor = .secondarySystemBackground
        v.document = PDFDocument(url: url)
        return v
    }

    func updateUIView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
        guard let doc = v.document, let p = doc.page(at: max(0, page - 1)) else { return }
        // Remove earlier highlight.
        for d in doc.pageCount > 0 ? (0..<doc.pageCount).compactMap({ doc.page(at: $0) }) : [] {
            for a in d.annotations where a.userName == "cohort-highlight" { d.removeAnnotation(a) }
        }
        if let b = highlight {
            let bounds = p.bounds(for: .mediaBox)
            let r = CGRect(x: bounds.minX + b.x * bounds.width - 4, y: bounds.minY + (1 - b.y - b.height) * bounds.height - 3,
                           width: b.width * bounds.width + 8, height: b.height * bounds.height + 6)
            let a = PDFAnnotation(bounds: r, forType: .highlight, withProperties: nil)
            a.color = UIColor(Theme.accent).withAlphaComponent(0.28)
            a.userName = "cohort-highlight"
            p.addAnnotation(a)
            v.go(to: r, on: p)
        } else {
            v.go(to: p)
        }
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
