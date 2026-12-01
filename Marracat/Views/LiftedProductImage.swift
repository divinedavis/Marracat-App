import SwiftUI
import UIKit
import Vision
import CoreImage
import CryptoKit

/// A product lifted off its photo's background and set straight on what's
/// behind it: Home's event tiles show the product on the event's own colours,
/// not in a white box (owner, 2026-11-28, from a recording of another shop's
/// deal tiles: "use the … background behind the images"). The lift is Vision's
/// subject mask, worked out on the phone, once per photo, and kept on disk.
/// A photo it can't lift cleanly keeps today's white box (`LiftCheck`).
struct LiftedProductImage: View {
    let url: String?
    var width: Int = 800
    /// The light behind the product, in the tile's own colour.
    var glow: Color
    /// Room around the product: less in a small cell or circle.
    var inset: CGFloat = 22

    @State private var lifted: UIImage?
    @State private var boxed = false

    /// A photo already lifted, or already found not to lift, is drawn from
    /// the first frame: a pull to refresh rebuilds Home's carousel, and the
    /// pages its lifts were warmed for (`SubjectLift.warm`) came up empty
    /// for a frame until `.task` ran.
    init(url: String?, width: Int = 800, glow: Color, inset: CGFloat = 22) {
        self.url = url
        self.width = width
        self.glow = glow
        self.inset = inset
        let hit = SubjectLift.cached(url, width: width)
        _lifted = State(initialValue: hit)
        _boxed = State(initialValue: hit == nil && SubjectLift.knownUnliftable(url, width: width))
    }

    var body: some View {
        ZStack {
            // A soft pool of the tile's colour where the product stands,
            // gone before the frame's edge: a fixed 170 pt radius ran past a
            // small frame and drew its square edges on build 204's cards.
            EllipticalGradient(colors: [glow.opacity(0.55), glow.opacity(0)], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                .opacity(boxed ? 0 : 1)
            if let lifted {
                Image(uiImage: lifted)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .shadow(color: .black.opacity(0.35), radius: inset > 12 ? 10 : 3, x: 0, y: inset > 12 ? 8 : 2)
                    .padding(inset)
                    .transition(.opacity)
            } else if boxed {
                // The product on white, as the brand shot it.
                Color.white
                    .overlay { RemoteImage(url: url, width: width).padding(min(14, inset)) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            if let hit = SubjectLift.cached(url, width: width) { lifted = hit; boxed = false; return }
            if SubjectLift.knownUnliftable(url, width: width) { lifted = nil; boxed = true; return }
            lifted = nil
            boxed = false
            let found = await SubjectLift.lift(url, width: width)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.2)) {
                lifted = found
                boxed = found == nil
            }
        }
    }
}

/// Lifts a product off its photo's background (Vision's subject mask).
@MainActor
enum SubjectLift {
    private static let memory: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.totalCostLimit = 40 * 1024 * 1024
        return c
    }()
    /// Photos already found not to lift: their tile keeps the white box.
    private static var unliftable = Set<URL>()
    private static var running: [URL: Task<UIImage?, Never>] = [:]
    /// How many photos Vision works on at once.
    nonisolated static let gate = LiftGate(limit: 2)

    nonisolated static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    /// "-2": lifts kept before `LiftCheck` (build 204) include bad ones, so
    /// they're thrown away once (`dropOldLifts`) and every photo is judged again.
    nonisolated static let folder = caches.appendingPathComponent("LiftedPhotos-2", isDirectory: true)
    nonisolated static let oldFolders = ["LiftedPhotos"]
    /// Kept files past this many: the folder is emptied and starts again.
    /// Every Home row's cards lift (2026-11-28), not only the event tiles,
    /// and the four-photo cards, brand circles and Discover more too.
    nonisolated static let keep = 1000

    static func cached(_ url: String?, width: Int) -> UIImage? {
        guard let u = sizedImageURL(url, width: width) else { return nil }
        return memory.object(forKey: u as NSURL)
    }

    /// Already found not to lift this launch: its tile shows the white box.
    static func knownUnliftable(_ url: String?, width: Int) -> Bool {
        sizedImageURL(url, width: width).map(unliftable.contains) ?? false
    }

    /// Lifts these photos before they're shown, waiting `limit` at most (the
    /// lifts go on after). Home's pull to refresh warms its next carousel
    /// pages: they're drawn lifted, and the page came up as an empty card
    /// while Vision worked on its photo (owner's recording, 2026-11-30).
    static func warm(_ urls: [String], width: Int, limit: Duration) async {
        let work = Task {
            await withTaskGroup(of: Void.self) { group in
                for url in urls where cached(url, width: width) == nil {
                    group.addTask { _ = await lift(url, width: width) }
                }
            }
        }
        // Whichever comes first: all lifted, or out of time.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(done)
            Task { await work.value; once.resume() }
            Task { try? await Task.sleep(for: limit); once.resume() }
        }
    }

    /// The product without its background, or nil when it can't be lifted
    /// cleanly: no subject found, too small a subject, or nothing taken away
    /// (a photo that's all subject, or all scene).
    static func lift(_ url: String?, width: Int) async -> UIImage? {
        guard let u = sizedImageURL(url, width: width), !unliftable.contains(u) else { return nil }
        if let hit = memory.object(forKey: u as NSURL) { return hit }
        if let running = running[u] { return await running.value }
        let task = Task<UIImage?, Never> {
            if !droppedOld {
                droppedOld = true
                await Task.detached(priority: .utility) { dropOldLifts() }.value
            }
            let file = file(for: u)
            let none = file.appendingPathExtension("none")
            let fromDisk = await Task.detached(priority: .userInitiated) { () -> (UIImage?, Bool) in
                if FileManager.default.fileExists(atPath: none.path) { return (nil, true) }
                return (UIImage(contentsOfFile: file.path).map { $0.preparingForDisplay() ?? $0 }, false)
            }.value
            if fromDisk.1 { return nil }
            if let image = fromDisk.0 { return image }
            guard let photo = await ImageLoader.shared.load(u), let cg = photo.cgImage else { return nil }
            // Two at a time: every card on Home asks as it comes on screen,
            // and a fast scroll would otherwise start a dozen Vision runs.
            await gate.enter()
            let lifted = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let cut = cutOut(cg) else {
                    markUnliftable(none)
                    return nil
                }
                let image = UIImage(cgImage: cut)
                save(image, to: file)
                return image.preparingForDisplay() ?? image
            }.value
            await gate.leave()
            return lifted
        }
        running[u] = task
        let image = await task.value
        running[u] = nil
        if let image {
            memory.setObject(image, forKey: u as NSURL, cost: Int(image.size.width * image.size.height * image.scale * image.scale) * 4)
        } else {
            unliftable.insert(u)
        }
        return image
    }

    /// Throws away lifts kept by earlier builds. Once per launch, off the main thread.
    nonisolated static func dropOldLifts() {
        for name in oldFolders { try? FileManager.default.removeItem(at: caches.appendingPathComponent(name, isDirectory: true)) }
    }
    private static var droppedOld = false

    nonisolated static func file(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(String(digest.prefix(32)) + ".png")
    }

    /// The subject on a clear background, cropped to it; nil when Vision finds
    /// none (the simulator can't run the model) or `LiftCheck` turns it down.
    nonisolated static func cutOut(_ photo: CGImage) -> CGImage? {
        let handler = VNImageRequestHandler(cgImage: photo)
        let request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil, let found = request.results?.first,
              !found.allInstances.isEmpty else { return nil }
        guard let mask = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler),
              let measure = measure(photo, mask: mask), LiftCheck.accept(measure),
              let cut = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: true)
        else { return nil }
        let image = CIImage(cvPixelBuffer: cut)
        return context.createCGImage(image, from: image.extent)
    }

    private nonisolated(unsafe) static let context = CIContext()

    /// The photo's pixels at the mask's size, measured against the mask.
    nonisolated static func measure(_ photo: CGImage, mask: CVPixelBuffer) -> LiftCheck.Measure? {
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
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // Clear pixels read as white: a product on a see-through PNG sits on a plain edge.
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return LiftCheck.measure(rgba: rgba, mask: values, width: w, height: h)
    }

    /// Remembers on disk that a photo won't lift, so the next launch skips
    /// Vision for it. The folder first: until a lift succeeds it isn't
    /// there, and the marker was silently never written (2026-11-28).
    nonisolated static func markUnliftable(_ none: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: none.path, contents: Data())
    }

    private nonisolated static func save(_ image: UIImage, to file: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if let count = try? fm.contentsOfDirectory(atPath: folder.path).count, count > keep {
            try? fm.removeItem(at: folder)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try? image.pngData()?.write(to: file, options: .atomic)
    }
}

/// Lets `limit` callers through at once; the rest wait their turn, first
/// come first served.
actor LiftGate {
    let limit: Int
    private(set) var inside = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func enter() async {
        if inside < limit { inside += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the place straight to the next in line, if any.
    func leave() {
        if waiting.isEmpty { inside -= 1 } else { waiting.removeFirst().resume() }
    }
}
