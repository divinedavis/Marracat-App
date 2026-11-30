// Cuts products out of their photos for marracat.com's phone homepage
// (scripts/web_cutouts.sh), with the app's own rule for a clean cut
// (Marracat/Views/LiftCheck.swift, compiled in alongside this file).
//
//   web_cutouts <list.tsv> <out-dir>
//
// Each line of the list is "<name>\t<photo URL>". A photo already judged has
// <name>.png (cut cleanly) or <name>.none (shown whole) in out-dir and is
// skipped. A cut is the subject alone, cropped to it, at most 500 px.
import AppKit
import CoreImage
import Foundation
import Vision

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: web_cutouts <list.tsv> <out-dir>\n".data(using: .utf8)!)
    exit(64)
}
let out = URL(fileURLWithPath: args[2], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let lines = try String(contentsOfFile: args[1], encoding: .utf8).split(separator: "\n")
let context = CIContext()
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let maxSide: CGFloat = 500

/// The photo at about 800 px wide: Shopify's CDN sizes it when asked.
func download(_ raw: String) -> CGImage? {
    guard var parts = URLComponents(string: raw), parts.scheme == "https" else { return nil }
    if parts.host?.hasSuffix("shopify.com") == true || parts.path.contains("/cdn/") {
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "width" } + [URLQueryItem(name: "width", value: "800")]
    }
    guard let url = parts.url else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.setValue("Marracat-cutouts/1", forHTTPHeaderField: "User-Agent")
    let done = DispatchSemaphore(value: 0)
    var body: Data?
    URLSession.shared.dataTask(with: request) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200 { body = data }
        done.signal()
    }.resume()
    done.wait()
    guard let body, body.count < 20_000_000, let source = CGImageSourceCreateWithData(body as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

/// The photo's pixels on white at the mask's size, measured against the mask
/// (as SubjectLift.measure in the app).
func measure(_ photo: CGImage, mask: CVPixelBuffer) -> LiftCheck.Measure? {
    CVPixelBufferLockBaseAddress(mask, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
    let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask), row = CVPixelBufferGetBytesPerRow(mask)
    guard w > 0, h > 0 else { return nil }
    var values = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        let line = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
        for x in 0..<w { values[y * w + x] = line[x] }
    }
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
        guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return drawn ? LiftCheck.measure(rgba: rgba, mask: values, width: w, height: h) : nil
}

/// The subject alone, cropped to it and scaled to fit `maxSide`; nil when
/// Vision finds none or LiftCheck turns the cut down.
func cutOut(_ photo: CGImage) -> CIImage? {
    let handler = VNImageRequestHandler(cgImage: photo)
    let request = VNGenerateForegroundInstanceMaskRequest()
    guard (try? handler.perform([request])) != nil, let found = request.results?.first, !found.allInstances.isEmpty,
          let mask = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler),
          let m = measure(photo, mask: mask), LiftCheck.accept(m),
          let cut = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: true)
    else { return nil }
    var image = CIImage(cvPixelBuffer: cut)
    let scale = min(1, maxSide / max(image.extent.width, image.extent.height))
    if scale < 1 { image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
    return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
}

var cut = 0, whole = 0, failed = 0, skipped = 0
for line in lines {
    let fields = line.split(separator: "\t", maxSplits: 1).map(String.init)
    guard fields.count == 2, fields[0].range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil else { continue }
    let png = out.appendingPathComponent(fields[0] + ".png"), none = out.appendingPathComponent(fields[0] + ".none")
    if FileManager.default.fileExists(atPath: png.path) || FileManager.default.fileExists(atPath: none.path) { skipped += 1; continue }
    // A download that fails is tried again next run; only Vision's verdict is kept.
    guard let photo = download(fields[1]) else { failed += 1; continue }
    if let image = cutOut(photo) {
        try context.writePNGRepresentation(of: image, to: png, format: .RGBA8, colorSpace: srgb)
        cut += 1
    } else {
        FileManager.default.createFile(atPath: none.path, contents: Data())
        whole += 1
    }
}
print("cut-outs: \(cut) cut, \(whole) shown whole, \(failed) not downloaded, \(skipped) already judged")
