// Apple Vision OCR of the held-out page images, configured like the app (DocumentPipeline / OCRService):
// VNRecognizeTextRequest, .accurate, usesLanguageCorrection = true, languages zh-Hans, zh-Hant, en-US; the page image is
// first scaled so its long side is 2 400 px (the app renders each imported page at ≈ 2 400 px before OCR).
// usage: ocr IMG_DIR MODALITY OUT.json   (IMG_DIR/<doc>_p<n>.jpg) → [{file, patient, pages:[[{t,x,y,w,h,c}]]}]
import Foundation
import Vision
import CoreGraphics
import ImageIO

let args = CommandLine.arguments
let dir = args[1], modality = args[2], outPath = args[3]
let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".jpg") }.sorted()

func scaled(_ img: CGImage, longSide: CGFloat = 2400) -> CGImage {
    let w = CGFloat(img.width), h = CGFloat(img.height)
    let s = longSide / max(w, h)
    let W = Int((w * s).rounded()), H = Int((h * s).rounded())
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
    return ctx.makeImage()!
}

var docs: [String: [Int: [[String: Any]]]] = [:]
var secs: [Double] = []
for f in files {
    let base = (f as NSString).deletingPathExtension          // HO-001-D03_p1
    guard let r = base.range(of: "_p", options: .backwards), let page = Int(base[r.upperBound...]) else { continue }
    let doc = String(base[..<r.lowerBound])
    let url = URL(fileURLWithPath: dir + "/" + f)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
    let t0 = Date()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    try VNImageRequestHandler(cgImage: scaled(img), options: [:]).perform([request])
    var frags: [[String: Any]] = []
    for o in request.results ?? [] {
        guard let c = o.topCandidates(1).first else { continue }
        let b = o.boundingBox
        frags.append(["t": c.string, "x": b.minX, "y": 1 - b.maxY, "w": b.width, "h": b.height, "c": Double(c.confidence)])
    }
    secs.append(Date().timeIntervalSince(t0))
    docs[doc, default: [:]][page] = frags
}
var out: [[String: Any]] = []
for doc in docs.keys.sorted() {
    let pages = docs[doc]!.keys.sorted().map { docs[doc]![$0]! }
    out.append(["file": "\(doc)_\(modality).pdf", "patient": String(doc.prefix(6)), "pages": pages])
}
let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
try data.write(to: URL(fileURLWithPath: outPath))
let mean = secs.isEmpty ? 0 : secs.reduce(0, +) / Double(secs.count)
print("OCR \(modality): \(files.count) images, \(out.count) documents, mean \(String(format: "%.2f", mean)) s/page")
