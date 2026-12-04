import CryptoKit
import CoreImage
import ImageIO
import SafariServices
import SwiftUI

/// Loads and memory-caches product images, sharing in-flight downloads.
///
/// Replaces AsyncImage: in a lazy grid, AsyncImage's load is cancelled when a
/// cell scrolls away mid-download and the cell is left on its failure
/// placeholder for good — the "some images aren't loading" bug. Here the
/// download runs in a detached task that outlives the cell, lands in the
/// cache, and any cell that shows the URL later gets it immediately.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    // By bytes, not count: 500 full-size photos could hold hundreds of MB,
    // and iOS ends apps that hold that much once they're in the background.
    private init() { cache.totalCostLimit = Self.costLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory) }

    /// The decoded-image budget for this device: a fortieth of its RAM, 96-256
    /// MB (2026-10-18). It was 160 MB everywhere, which is a lot on a 4 GB
    /// iPhone and little on a 16 GB iPad.
    nonisolated static func costLimit(physicalMemory: UInt64) -> Int {
        Int(min(max(physicalMemory / 40, 96 << 20), 256 << 20))
    }

    /// Memory warning: every decoded image goes; what's on screen is drawn
    /// already, and the rest reloads from disk or the URL cache.
    func shed() { cache.removeAllObjects() }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    // --- the images Home opens on ------------------------------------------
    //
    // The hero carousel and brand circles are the first thing a cold launch
    // shows. Their files are kept on disk (a couple of dozen, pruned every
    // launch) so the splash can put them in memory before Home appears,
    // instead of Home opening on blank tiles while they download.

    private static let folder: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HomeImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    nonisolated private static func file(for url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name)
    }

    /// The file this image was kept in on disk, if it was (Spotlight's
    /// thumbnails read it; they never download).
    nonisolated static func cachedFile(for url: URL) -> URL? {
        let f = file(for: url)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    /// Download (or read from disk) and decode, keeping the file on disk.
    /// `optional`: a prefetch nobody is waiting on, which Low Data Mode skips.
    nonisolated private static func fetch(_ url: URL, keep: Bool, optional: Bool = false) async -> UIImage? {
        let file = file(for: url)
        if let data = try? Data(contentsOf: file), let image = decode(data, for: url) {
            return image
        }
        var request = URLRequest(url: url)
        request.allowsConstrainedNetworkAccess = !optional
        for attempt in 0..<2 {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard ((response as? HTTPURLResponse)?.statusCode ?? 200) < 400,
                      let image = decode(data, for: url) else { return nil }
                if keep { try? data.write(to: file, options: .atomic) }
                return image
            } catch {
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(400)) }
            }
        }
        return nil
    }

    /// Decoded here, off the main thread, straight to a bitmap no bigger than it
    /// is shown: ImageIO's thumbnail decode reads only what that size needs.
    /// The size is the URL's `width` (Shopify) or its `#w=` fragment (others);
    /// twice it bounds the long side, so a tall photo still fills its width.
    nonisolated static func decode(_ data: Data, for url: URL) -> UIImage? {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let width = comps?.queryItems?.first { $0.name == "width" }?.value.flatMap(Int.init)
            ?? comps?.fragment.flatMap { $0.hasPrefix("w=") ? Int($0.dropFirst(2)) : nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width ?? 1200, 64) * 2, 4096),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data).map { $0.preparingForDisplay() ?? $0 }
        }
        return UIImage(cgImage: cg)
    }

    /// Put these in memory now, from disk where they're kept, and keep them on
    /// disk for the next launch. Gives up at `limit` so a slow network can't
    /// hold the launch; anything unfinished carries on loading in the background.
    func warm(_ urls: [URL], limit: Duration) async {
        let work = Task {
            await withTaskGroup(of: Void.self) { group in
                for url in urls where cached(url) == nil {
                    group.addTask { _ = await self.load(url, keep: true) }
                }
            }
        }
        // Whichever comes first: all loaded, or out of time.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(done)
            Task { await work.value; once.resume() }
            Task { try? await Task.sleep(for: limit); once.resume() }
        }
    }

    /// Save these to disk, at low priority, for a launch that hasn't happened
    /// yet. They don't go into memory.
    /// Skipped in Low Power Mode or when the phone is hot (DeviceBudget), and
    /// on Low Data Mode: the next launch loads these as it always could.
    func keepForLater(_ urls: [URL]) async {
        guard DeviceBudget.allowsOptionalWork else { return }
        await withTaskGroup(of: Void.self) { group in
            for url in urls where !FileManager.default.fileExists(atPath: Self.file(for: url).path) {
                group.addTask(priority: .background) { _ = await Self.fetch(url, keep: true, optional: true) }
            }
        }
    }

    /// Delete every kept file that isn't one of these.
    func prune(keeping urls: [URL]) {
        let keep = Set(urls.map { Self.file(for: $0).lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where !keep.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }

    func load(_ url: URL) async -> UIImage? { await load(url, keep: false) }

    func load(_ url: URL, keep: Bool) async -> UIImage? {
        if let hit = cached(url) { return hit }
        if let running = inFlight[url] { return await running.value }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            await Self.fetch(url, keep: keep)
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        store(image, for: url)
        return image
    }

    private func store(_ image: UIImage?, for url: URL) {
        guard let image else { return }
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }

    /// Start the photos of the tiles about to scroll in, at low priority and
    /// on whatever cores are free, so they're decoded before they're on screen.
    func prefetch(_ urls: [URL]) {
        for url in urls where cached(url) == nil && inFlight[url] == nil {
            let task = Task.detached(priority: .utility) { await Self.fetch(url, keep: false) }
            inFlight[url] = task
            Task {
                let image = await task.value
                inFlight[url] = nil
                store(image, for: url)
            }
        }
    }

    /// The next `count` products' photos after `index`, at `width`.
    func prefetch(after index: Int, in products: [Product], width: Int, count: Int = 8) {
        guard index + 1 < products.count else { return }
        prefetch(products[(index + 1)..<min(index + 1 + count, products.count)]
            .compactMap { sizedImageURL($0.images.first, width: width) })
    }
}

/// Resumes a continuation the first time it's asked to, and ignores the rest.
@MainActor
final class ResumeOnce {
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ c: CheckedContinuation<Void, Never>) { continuation = c }
    func resume() { continuation?.resume(); continuation = nil }
}

struct RemoteImage: View {
    let url: String?
    var width: Int = 400
    var contentMode: ContentMode = .fit
    @State private var image: UIImage?
    @State private var failed = false

    init(url: String?, width: Int = 400, contentMode: ContentMode = .fit) {
        self.url = url
        self.width = width
        self.contentMode = contentMode
        // An image already in memory is on screen from the first frame, not
        // one frame later from the task below.
        _image = State(initialValue: sizedImageURL(url, width: width).flatMap { ImageLoader.shared.cached($0) })
    }

    private var resolved: URL? { sizedImageURL(url, width: width) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else if failed {
                Image(systemName: "photo").brandFont(.title2).foregroundStyle(.tertiary)
            } else {
                Color.clear
            }
        }
        // Re-runs every time the cell reappears, so a failed or cancelled load retries.
        .task(id: resolved) {
            guard let u = resolved else { image = nil; failed = true; return }
            if let hit = ImageLoader.shared.cached(u) {
                image = hit
                return
            }
            // A new photo for the same place (pull to refresh) keeps the old
            // one up until it's in: clearing it first flashed the hero white
            // (owner, 2026-11-28).
            failed = false
            let loaded = await ImageLoader.shared.load(u)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.15)) { image = loaded }
            failed = loaded == nil
        }
    }
}

/// A product's photo in a Home card's white well, as the brand shot it
/// (owner, 2026-12-02, of ten styles for Home: "#1 clean", photo first on a
/// plain card). A product shot on white is shown whole with room around it,
/// so the well reads as the photo's own ground. A scene (a model, a set
/// table) fills the well to its edges, from the top when it is much taller
/// than wide, so a face isn't what gets cut.
///
/// Unless the card asks for the whole photo (`whole`, the well's width over
/// its height). 2026-12-03 the owner sent a Home card showing the top half of
/// a bottle: in a sample of 260 products, 164 first photos were scenes and
/// filling cut more than a quarter off half of them (a model's legs, a book's
/// title). Of three fixes he picked "option 1": the whole photo, and around
/// it a soft blurred copy of itself (PhotoBackdrop) so the well is still
/// full. A photo within a tenth of the well's shape (a square one in a big
/// card) still fills it: whole, it would leave slivers of blur at its sides.
struct CardPhoto: View {
    let url: String?
    var width: Int = 800
    /// Room around a product shot on white.
    var inset: CGFloat = 14
    /// The well's width over its height when the whole photo is wanted.
    var whole: CGFloat?
    @State private var image: UIImage?
    @State private var backdrop: UIImage?
    @State private var onWhite: Bool
    @State private var failed = false

    init(url: String?, width: Int = 800, inset: CGFloat = 14, whole: CGFloat? = nil) {
        self.url = url
        self.width = width
        self.inset = inset
        self.whole = whole
        let u = sizedImageURL(url, width: width)
        // An image already in memory is on screen from the first frame.
        _image = State(initialValue: u.flatMap { ImageLoader.shared.cached($0) })
        _backdrop = State(initialValue: whole == nil ? nil : u.flatMap(PhotoBackdrop.cached))
        _onWhite = State(initialValue: u.flatMap(PhotoGround.known) ?? true)
    }

    private var resolved: URL? { sizedImageURL(url, width: width) }

    /// Whether a scene this shape is shown whole in a well that shape: not
    /// when it is within `fillsWithin` of the well's own shape.
    nonisolated static let fillsWithin: CGFloat = 0.1
    nonisolated static func showsWhole(photo: CGSize, well: CGFloat?) -> Bool {
        guard let well, well > 0, photo.width > 0, photo.height > 0 else { return false }
        return abs(log((photo.width / photo.height) / well)) > fillsWithin
    }

    var body: some View {
        Color.white
            .overlay(alignment: image.map { whole == nil && PhotoGround.startsAtTop($0) ? .top : .center } ?? .center) {
                if let image {
                    if onWhite {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).padding(inset)
                            .transition(.opacity)
                    } else if Self.showsWhole(photo: image.size, well: whole) {
                        Color.clear
                            .overlay {
                                if let backdrop {
                                    Image(uiImage: backdrop).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                                }
                            }
                            // A touch darker than the photo, so its edge reads.
                            .overlay(Color.black.opacity(0.1))
                            .clipped()
                            .overlay { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
                            .transition(.opacity)
                    } else {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                            .transition(.opacity)
                    }
                } else if failed {
                    Image(systemName: "photo").brandFont(.title2).foregroundStyle(Color(white: 0.7))
                }
            }
            .clipped()
            // Re-runs every time the cell reappears, so a failed or cancelled load retries.
            .task(id: resolved) {
                guard let u = resolved else { image = nil; failed = true; return }
                failed = false
                let loaded: UIImage?
                if let hit = ImageLoader.shared.cached(u) { loaded = hit } else { loaded = await ImageLoader.shared.load(u) }
                if Task.isCancelled { return }
                guard let loaded else { failed = image == nil; return }
                let white = await PhotoGround.isOnWhite(loaded, at: u)
                if Task.isCancelled { return }
                // The blur is ready before the photo shows, so the two
                // arrive together.
                if !white, Self.showsWhole(photo: loaded.size, well: whole), backdrop == nil {
                    backdrop = await PhotoBackdrop.make(loaded, at: u)
                    if Task.isCancelled { return }
                }
                onWhite = white
                // A new photo for the same place (pull to refresh) keeps the
                // old one up until it's in.
                if image == nil { withAnimation(.easeOut(duration: 0.15)) { image = loaded } } else { image = loaded }
            }
    }
}

/// The soft copy of a photo behind it when a card shows it whole: the photo
/// drawn small, blurred, and stretched to the well by the GPU's own
/// smoothing. Worked out once per photo, off the main thread, and
/// remembered; it is a few kilobytes, where a blur filter on the full photo
/// would run on every card for every frame of a scroll.
enum PhotoBackdrop {
    /// The long side of the copy, in pixels.
    nonisolated static let side: CGFloat = 48
    nonisolated static let blur: Double = 3

    private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 600
        return c
    }()
    // CIContext is safe to share across threads (Core Image's own docs).
    nonisolated(unsafe) private static let context = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    static func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    static func make(_ image: UIImage, at url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        let made = await Task.detached(priority: .userInitiated) { make(image) }.value
        if let made { cache.setObject(made, forKey: url as NSURL) }
        return made
    }

    nonisolated static func make(_ image: UIImage) -> UIImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = side / max(image.size.width, image.size.height)
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = small.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        // Clamped, so the blur doesn't fade to clear at the edges.
        guard let blurred = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputImageKey: input.clampedToExtent(), kCIInputRadiusKey: blur])?
                .outputImage?.cropped(to: input.extent),
              let out = context.createCGImage(blurred, from: input.extent) else { return nil }
        return UIImage(cgImage: out)
    }
}

/// Whether a product's photo was shot on white: its four corners decide.
/// Worked out once per photo, off the main thread, and remembered.
enum PhotoGround {
    private static let cache: NSCache<NSURL, NSNumber> = {
        let c = NSCache<NSURL, NSNumber>()
        c.countLimit = 4_000
        return c
    }()
    /// A corner this light on every channel is the white of a studio shot.
    static let white: UInt8 = 244

    /// What was worked out for this photo before, if anything.
    static func known(_ url: URL) -> Bool? { cache.object(forKey: url as NSURL)?.boolValue }

    static func isOnWhite(_ image: UIImage, at url: URL) async -> Bool {
        if let hit = known(url) { return hit }
        let found = await Task.detached(priority: .userInitiated) { isOnWhite(image) }.value
        cache.setObject(NSNumber(value: found), forKey: url as NSURL)
        return found
    }

    /// At least three of the four corners are white (the fourth may hold a
    /// shadow, a prop or the product's edge). The photo is drawn 12 pixels
    /// square over white, so each corner is the average of its twelfth of
    /// the picture and a see-through PNG counts as white.
    nonisolated static func isOnWhite(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return true }
        let n = 12
        var pixels = [UInt8](repeating: 255, count: n * n * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: n, height: n))
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return true }
        let corners = [(0, 0), (n - 1, 0), (0, n - 1), (n - 1, n - 1)].filter { x, y in
            let i = (y * n + x) * 4
            return pixels[i] >= white && pixels[i + 1] >= white && pixels[i + 2] >= white
        }
        return corners.count >= 3
    }

    /// A scene much taller than wide is cropped from the bottom: what's at
    /// the top of a portrait is usually a face.
    nonisolated static func startsAtTop(_ image: UIImage) -> Bool {
        image.size.height > 0 && image.size.width / image.size.height < 0.85
    }
}

/// A square image well with the product centred on a light ground.
struct ProductImageWell: View {
    let url: String?
    var width: Int = 400
    var padding: CGFloat = 6

    var body: some View {
        Theme.tile
            .aspectRatio(1, contentMode: .fit)
            .overlay { RemoteImage(url: url, width: width).padding(padding) }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// "$129⁹⁹" — Amazon's superscript-cents price.
struct PriceView: View {
    let value: Double
    var currency: String = "USD"
    var size: CGFloat = 20
    var color: Color = .primary
    /// The brand's own amount beside the dollars rather than beneath them, so
    /// a card in another currency is no taller than the rest (owner,
    /// 2026-11-16: "too much space between the price and the bottom border").
    var inline = false

    init(_ value: Double, currency: String = "USD", size: CGFloat = 20, color: Color = .primary, inline: Bool = false) {
        self.value = value
        self.currency = currency
        self.size = size
        self.color = color
        self.inline = inline
    }

    /// Scales `size` with the reader's text size (the audit failed the fixed
    /// sizes as "Dynamic Type unsupported", 2026-10-03).
    @ScaledMetric(relativeTo: .title) private var scale: CGFloat = 1

    /// Dollars first (owner, 2026-11-08: "the app should lead with dollars",
    /// after the website did the same that day): a brand that charges in
    /// another currency shows the dollar figure as the price and its own
    /// amount beneath, since checkout still charges that amount. A currency
    /// with no known rate shows its own amount alone.
    static func approxUSD(_ value: Double, currency: String) -> Double? {
        currency == "USD" ? nil : FX.usd(value, currency)
    }

    var body: some View {
        let usd = Self.approxUSD(value, currency: currency)
        let p = Money.parts(usd ?? value)
        let s = size * scale
        let layout = inline ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 5))
                            : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(FX.symbol(usd == nil ? currency : "USD")).brandFont(.system(size: s * 0.5)).baselineOffset(s * 0.36)
                Text(p.dollars).brandFont(.system(size: s))
                Text(p.cents).brandFont(.system(size: s * 0.5)).baselineOffset(s * 0.36)
            }
            .foregroundStyle(color)
            .layoutPriority(1)
            if usd != nil {
                Text(Money.string(value, currency: currency))
                    .brandFont(.system(size: max(12, s * 0.55)))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("brandCurrencyPrice")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(usd.map { "About \(Money.spoken($0)), charged as \(Money.spoken(value, currency: currency))" }
                            ?? Money.spoken(value, currency: currency))
    }
}

struct DealBadge: View {
    let percent: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("\(percent)% off")
                .brandFont(.caption2.bold())
                .foregroundStyle(Theme.onGold)
                .padding(.horizontal, 5).padding(.vertical, 3)
                .background(Theme.deal)
            Text("Sale").brandFont(.caption2.bold()).foregroundStyle(Theme.deal)
        }
    }
}

/// A badge's seal on the product page (owner, 2026-10-31, from the B3
/// preview): its name around the rim, its own symbol in a disc of its colour.
/// Decorative; the row beside it carries the words for VoiceOver.
struct BadgeSeal: View {
    let color: Color
    /// The rim text, e.g. "MARRACAT • CLEAN •".
    let ring: String
    let symbol: String
    var size: CGFloat = 56

    var body: some View {
        let chars = Array(ring + " ")
        ZStack {
            Circle().stroke(color, lineWidth: size * 0.03).padding(size * 0.015)
            Circle().fill(color).frame(width: size * 0.54, height: size * 0.54)
            Image(systemName: symbol)
                .brandFont(.system(size: size * 0.24, weight: .bold))
                .foregroundStyle(.white)
            // One letter per step around the circle, starting at nine o'clock.
            // Drawn, not laid out as Text views: twenty one-letter Texts were
            // each an element to the accessibility audit (Contrast and
            // Dynamic Type failures on "M", "A", "•" …, 2026-11-04) even with
            // the seal hidden, since the row around it combines its children.
            Canvas { ctx, box in
                ctx.translateBy(x: box.width / 2, y: box.height / 2)
                for i in chars.indices {
                    var c = ctx
                    c.rotate(by: .degrees(-90 + Double(i) / Double(chars.count) * 360))
                    let letter = c.resolve(Text(verbatim: String(chars[i]))
                        .brandFont(.system(size: size * 0.11, weight: .bold))
                        .foregroundStyle(Theme.ink(color)))
                    c.draw(letter, at: CGPoint(x: 0, y: -size * 0.37))
                }
            }
            .accessibilityHidden(true)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A badge on the product page: its seal and nothing beside it (owner,
/// 2026-11-20: "we only need to have the badges we don't need the text. When
/// someone clicks on the badge it'll show them what the badge means"). The
/// name, tier and one-line meaning that sat beside each seal are still what
/// VoiceOver reads; sighted shoppers get them from the sheet the seal opens.
struct BadgeSealMark: View {
    let color: Color
    let symbol: String
    /// "Marracat Clean"; badge names stay English everywhere.
    let name: String
    var tier: String? = nil
    let summary: String
    /// Tapping it opens the badge's standard.
    var explains = true
    var size: CGFloat = 52

    var body: some View {
        // Never a smaller target than 44 pt, however small the seal is drawn.
        ZStack { BadgeSeal(color: color, ring: Self.ring(for: name), symbol: symbol, size: size) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: tier.map { "\(name) · \($0)" } ?? name))
            .accessibilityValue(Text(summary))
            .accessibilityHint(explains ? Text("Shows what this badge means", comment: "VoiceOver hint on a product page badge seal") : Text(verbatim: ""))
    }

    /// "Marracat Pet Safe" -> "MARRACAT • PET SAFE •"; "Certified organic"
    /// -> "CERTIFIED • ORGANIC •".
    static func ring(for name: String) -> String {
        let words = name.uppercased().split(separator: " ", maxSplits: 1).map(String.init)
        return words.count == 2 ? "\(words[0]) • \(words[1]) •" : "\(name.uppercased()) •"
    }
}

/// Green leaf for products the brand lists as certified organic
/// (`Product.isCertifiedOrganic`).
struct OrganicBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "leaf.fill")
                .brandFont(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.organic))
            Text("Certified organic").brandFont(.caption2.bold()).foregroundStyle(Theme.ink(Theme.organic))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Certified organic")
        .accessibilityIdentifier("organicBadge")
    }
}

/// The blue "Marracat Clean" mark: the brand publishes its full ingredient
/// list and it clears catalog/clean_standard.md. Tap opens the standard.
struct CleanBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.shield.fill")
                .brandFont(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.clean))
            Text("Marracat Clean").brandFont(.caption2.bold()).foregroundStyle(Theme.ink(Theme.clean))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Marracat Clean ingredients")
        .accessibilityIdentifier("cleanBadge")
    }
}

/// What the blue badge means, in the shopper's words. Mirrors
/// catalog/clean_standard.md; keep the two in step.
struct CleanStandardSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var details = false

    /// (icon, short title, one line, the full wording). The one-liners lead
    /// (owner, 2026-10-04: "more simple and more beautiful"); the full wording
    /// stays one tap away under "Read the full standard".
    private let rules: [(icon: String, title: String, line: String, full: String)] = [
        ("list.bullet.rectangle", String(localized: "Ingredient list published", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"), String(localized: "The brand publishes an ingredient list.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"),
         String(localized: "The brand publishes an ingredient list on its product page, and the badge is checked against that list. We can\u{2019}t confirm the list is complete. No list, no badge.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)")),
        ("globe", String(localized: "Banned nowhere", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"), String(localized: "Nothing a major market bans.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"),
         String(localized: "No ingredient in it is banned in a major cosmetics market. Europe\u{2019}s list is the longest anywhere, over 1,700 substances, and where another market bans something Europe still permits, that fails too: chlorphenesin is allowed in Europe and not in Japan, and sunscreen filters banned in Palau fail in any sunscreen.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)")),
        ("shield.lefthalf.filled", String(localized: "Stricter than the law", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"), String(localized: "No parabens, triclosan, SLS or SLES.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"),
         String(localized: "Where a country sets a concentration limit rather than a ban, the ingredient is barred instead, because a list of ingredients can\u{2019}t prove how much is in the bottle. So no parabens at all, no isothiazolinone preservatives, no triclosan, no retinyl palmitate. EDTA goes too, on the EU Ecolabel\u{2019}s biodegradability rules, and so do SLS and SLES.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)")),
        ("wind", String(localized: "Fragrance named", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"), String(localized: "Allergens disclosed, or no fragrance.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"),
         String(localized: "\u{201C}Fragrance\u{201D}, \u{201C}parfum\u{201D} or \u{201C}scent\u{201D} alone doesn\u{2019}t pass. The brand names its fragrance allergens to the European standard that takes effect in July 2026, or uses no fragrance.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)")),
        ("flame", String(localized: "Candles too", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"), String(localized: "Named wax and wick, a clean scent.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"),
         String(localized: "Candles aren\u{2019}t cosmetics, so their badge asks for the wax and wick to be named, no metal-core wick, and a scent from essential oils, stated phthalate-free, or none.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)")),
        ("xmark.circle", String(localized: "Never badged", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"), String(localized: "Relaxers, keratin, permanent colour, skin bleaching.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)"),
         String(localized: "Relaxers, keratin and straightening treatments, permanent colour, and skin bleaching, whatever the formula.", comment: "Clean badge standard sheet: a rule (short title, one line, or full wording)")),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .brandFont(.system(size: 40, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 84, height: 84)
                            .background(Circle().fill(Theme.clean.gradient))
                            .shadow(color: Theme.clean.opacity(0.35), radius: 16, y: 6)
                            .accessibilityHidden(true)
                        Text("Marracat Clean").brandFont(.title.bold())
                        Text("Checked against the world\u{2019}s strictest ingredient rules, then a little stricter for textured hair and Black skin.")
                            .brandFont(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.top, 8)

                    VStack(spacing: 0) {
                        ForEach(Array(rules.enumerated()), id: \.offset) { i, rule in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: rule.icon)
                                    .brandFont(.body.weight(.semibold))
                                    .foregroundStyle(Theme.ink(Theme.clean))
                                    .frame(width: 36, height: 36)
                                    .background(Circle().fill(Theme.clean.opacity(0.14)))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.title).brandFont(.headline)
                                    Text(rule.line).brandFont(.subheadline).foregroundStyle(Theme.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            if i < rules.count - 1 { Divider().padding(.leading, 50) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface))

                    DisclosureGroup(isExpanded: $details) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(rules, id: \.title) { rule in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.title).brandFont(.subheadline.bold())
                                    Text(rule.full).brandFont(.footnote).foregroundStyle(Theme.secondary)
                                }
                            }
                            Text("Read from the brand\u{2019}s own published ingredient list at catalog build time. It is a check on the formula, not a safety certification, medical advice, or a claim that the product is registered to sell in any particular country. Petrolatum, mineral oil, linear silicones, the lye in traditional soap and paraffin candle wax are allowed.")
                                .brandFont(.caption).foregroundStyle(Theme.secondary)
                        }
                        .padding(.top, 10)
                    } label: {
                        Text("Read the full standard").brandFont(.subheadline.weight(.semibold))
                    }
                    .tint(Theme.clean)
                    .accessibilityIdentifier("cleanStandardDetails")
                }
                .padding(20)
            }
            .background(Theme.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("cleanStandardDone")
                }
            }
        }
        .accessibilityIdentifier("cleanStandardSheet")
    }
}

/// A quality-label mark beside the Clean shield: Marracat Clear Scent on
/// fragrance, Marracat Safer Clean on household cleaners, Marracat Clean Food
/// on groceries, Marracat Baby Safe on baby products, Marracat Natural Fiber
/// and Marracat Safe Fabric on clothing, Marracat Lab Verified on wellness,
/// Marracat Pet Safe on pet products, Marracat True Material on bags and
/// Marracat Natural Home on home goods.
struct QualityLabelBadge: View {
    enum Label: Hashable, Identifiable, CaseIterable {
        case clearScent, saferClean, cleanFood, babySafe, naturalFiber, naturalFiberOrganic, safeFabric
        case labVerified, petSafe, trueMaterial, trueMaterialVeg, naturalHome, naturalHomeCertified
        var title: String {
            switch self {
            case .clearScent: "Marracat Clear Scent"
            case .saferClean: "Marracat Safer Clean"
            case .cleanFood: "Marracat Clean Food"
            case .babySafe: "Marracat Baby Safe"
            case .naturalFiber: "Marracat Natural Fiber"
            case .naturalFiberOrganic: "Marracat Natural Fiber · Organic"
            case .safeFabric: "Marracat Safe Fabric"
            case .labVerified: "Marracat Lab Verified"
            case .petSafe: "Marracat Pet Safe"
            case .trueMaterial: "Marracat True Material"
            case .trueMaterialVeg: "Marracat True Material · Vegetable Tanned"
            case .naturalHome: "Marracat Natural Home"
            case .naturalHomeCertified: "Marracat Natural Home · Certified"
            }
        }
        var icon: String {
            switch self {
            case .clearScent: "drop.fill"
            case .saferClean: "leaf.fill"
            case .cleanFood: "carrot.fill"
            case .babySafe: "heart.fill"
            case .naturalFiber, .naturalFiberOrganic: "tshirt.fill"
            case .safeFabric: "checkmark.shield.fill"
            case .labVerified: "flask.fill"
            case .petSafe: "pawprint.fill"
            case .trueMaterial, .trueMaterialVeg: "bag.fill"
            case .naturalHome, .naturalHomeCertified: "house.fill"
            }
        }
        var color: Color {
            switch self {
            case .clearScent: Theme.scent
            case .saferClean: Theme.saferClean
            case .cleanFood: Theme.cleanFood
            case .babySafe: Theme.babySafe
            case .naturalFiber, .naturalFiberOrganic: Theme.naturalFiber
            case .safeFabric: Theme.safeFabric
            case .labVerified: Theme.labVerified
            case .petSafe: Theme.petSafe
            case .trueMaterial, .trueMaterialVeg: Theme.trueMaterial
            case .naturalHome, .naturalHomeCertified: Theme.naturalHome
            }
        }
        var id: String {
            switch self {
            case .clearScent: "clearScent"
            case .saferClean: "saferClean"
            case .cleanFood: "cleanFood"
            case .babySafe: "babySafe"
            case .naturalFiber: "naturalFiber"
            case .naturalFiberOrganic: "naturalFiberOrganic"
            case .safeFabric: "safeFabric"
            case .labVerified: "labVerified"
            case .petSafe: "petSafe"
            case .trueMaterial: "trueMaterial"
            case .trueMaterialVeg: "trueMaterialVeg"
            case .naturalHome: "naturalHome"
            case .naturalHomeCertified: "naturalHomeCertified"
            }
        }
        /// What the sheet's subtitle says the badge is.
        var summary: String {
            switch self {
            case .clearScent: "A fragrance whose brand shows exactly what\u{2019}s in it, with nothing banned anywhere."
            case .saferClean: "A cleaner whose brand shows exactly what\u{2019}s in it, with nothing banned anywhere."
            case .cleanFood: "A food whose brand publishes its ingredient list, with no additive on it banned in any country."
            case .babySafe: "A baby product that says exactly what it\u{2019}s made of, with nothing banned for children anywhere."
            case .naturalFiber: "A garment whose brand states its fibres, at least 90% of them natural."
            case .naturalFiberOrganic: "A garment at least 90% natural fibre, and that fibre organic or GOTS certified."
            case .safeFabric: "A garment that states its fibres, with no finish banned anywhere and no harmful synthetics."
            case .labVerified: "A supplement tested by a named third-party programme or lab, with nothing banned anywhere."
            case .petSafe: "A pet product that says what it is, with nothing toxic to pets or banned anywhere."
            case .trueMaterial: "A bag whose brand names exactly what it\u{2019}s made of."
            case .trueMaterialVeg: "A leather bag named as such and vegetable-tanned or chrome-free."
            case .naturalHome: "A home product made of a named natural material, with nothing banned anywhere."
            case .naturalHomeCertified: "A home product of organic or GOTS textile, or FSC-certified wood."
            }
        }
        func applies(to p: Product) -> Bool {
            switch self {
            case .clearScent: p.isMarracatClearScent
            case .saferClean: p.isMarracatSaferClean
            case .cleanFood: p.isMarracatCleanFood
            case .babySafe: p.isMarracatBabySafe
            case .naturalFiber: p.isMarracatNaturalFiber && !p.isOrganicNaturalFiber
            case .naturalFiberOrganic: p.isOrganicNaturalFiber
            case .safeFabric: p.isMarracatSafeFabric
            case .labVerified: p.isMarracatLabVerified
            case .petSafe: p.isMarracatPetSafe
            case .trueMaterial: p.isMarracatTrueMaterial && !p.isVegetableTanned
            case .trueMaterialVeg: p.isVegetableTanned
            case .naturalHome: p.isMarracatNaturalHome && !p.isCertifiedNaturalHome
            case .naturalHomeCertified: p.isCertifiedNaturalHome
            }
        }
        /// The labels a product carries, in display order.
        static func all(for p: Product) -> [Label] { allCases.filter { $0.applies(to: p) } }
    }
    let label: Label

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: label.icon)
                .brandFont(.system(size: 9, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 16, height: 16)
                .background(Circle().fill(label.color))
            Text(label.title)
                .brandFont(.caption2.bold()).foregroundStyle(Theme.ink(label.color)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.title)
        .accessibilityIdentifier("\(label.id)Badge")
    }
}

/// What a quality-label badge means. Each mirrors its standard in catalog/
/// (scent_standard.md, safer_clean_standard.md, food_standard.md,
/// baby_standard.md, fiber_standard.md, fabric_standard.md, lab_standard.md,
/// pet_standard.md, material_standard.md, home_standard.md); keep the pairs in step.
struct QualityLabelStandardSheet: View {
    let label: QualityLabelBadge.Label
    @Environment(\.dismiss) private var dismiss

    static func rules(_ label: QualityLabelBadge.Label) -> [(icon: String, title: String, line: String)] {
        switch label {
        case .clearScent:
            return [("list.bullet.rectangle", String(localized: "Ingredients published", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "The brand publishes the fragrance\u{2019}s ingredient list.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "Nothing banned anywhere", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No ingredient banned in any country: EU, UK, California, Canada, Japan and more.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("drop", String(localized: "Phthalate-free", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No phthalate of any kind, including DEP.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("eye", String(localized: "Scent disclosed", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Fragrance allergens are named, or the scent is named essential oils.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .saferClean:
            return [("list.bullet.rectangle", String(localized: "Ingredients published", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "The brand publishes an ingredient list, as California requires.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "Nothing banned anywhere", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No chlorine bleach, phosphates, NPEs, triclosan, PFAS, borates or 1,4-dioxane.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("eye", String(localized: "Fragrance disclosed", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Fragrance allergens are named, or the scent is named essential oils.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("info.circle", String(localized: "Noted, not failed", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Quats and optical brighteners are legal everywhere; we note them.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .cleanFood:
            return [("list.bullet.rectangle", String(localized: "Ingredients published", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "The brand publishes the food\u{2019}s ingredient list.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "Nothing banned anywhere", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No additive banned in any country: Red 3, synthetic dyes, titanium dioxide, potassium bromate, BVO and more.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("drop", String(localized: "No high-fructose corn syrup", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Not banned anywhere, but left out by the Marracat standard.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("info.circle", String(localized: "Noted, not failed", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "BHA, caramel colour and carrageenan are legal everywhere; we note them.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .babySafe:
            return [("list.bullet.rectangle", String(localized: "Made-of published", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "An ingredient list, or the material the product is made of.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "Nothing banned for children", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No BPA, phthalates, PVC, lead, flame retardants or PFAS, and nothing banned under 3 anywhere.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("drop", String(localized: "No fragrance at all", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Washes and creams have no fragrance and no essential oils.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("leaf", String(localized: "Natural fibres", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Clothing and bedding are cotton, linen, wool, silk or hemp, or certified organic.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .naturalFiber, .naturalFiberOrganic:
            return [("list.bullet.rectangle", String(localized: "Composition stated", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "The brand says exactly what the garment is made of.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("leaf", String(localized: "At least 90% natural", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Cotton, linen, hemp, wool, cashmere, alpaca or silk; up to 10% stretch is fine.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("arrow.triangle.2.circlepath", String(localized: "Viscose isn\u{2019}t natural", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Viscose, modal, lyocell and bamboo are chemically regenerated, so they don\u{2019}t count.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("checkmark.seal", String(localized: "Organic tier", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "When the fibre is organic or GOTS certified.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .safeFabric:
            return [("list.bullet.rectangle", String(localized: "Composition stated", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "The brand says exactly what the garment is made of.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "No finish banned anywhere", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No PFAS water-repellents, flame retardants, antimicrobial biocides or phthalate PVC.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("tshirt", String(localized: "No harmful synthetics", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Less than half polyester, nylon, acrylic or elastane, unless certified.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("checkmark.seal", String(localized: "Certified fabric", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "OEKO-TEX, bluesign or GOTS test for banned dyes and chemicals a label can\u{2019}t show.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .labVerified:
            return [("checkmark.seal", String(localized: "Named programme", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "NSF Certified for Sport, USP Verified, Informed Sport, BSCG or Clean Label Project.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("doc.text.magnifyingglass", String(localized: "Or a published lab report", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "A certificate of analysis from an independent, accredited lab.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("building.2", String(localized: "A facility audit isn\u{2019}t enough", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "\u{201C}GMP\u{201D} or an NSF-registered plant audits the factory, not the product.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "Nothing banned anywhere", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No DMAA, ephedra, kratom, phenibut, yohimbe, kava, CBD or delta-8.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .petSafe:
            return [("fork.knife", String(localized: "Food: complete or single-ingredient", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "An AAFCO complete-and-balanced statement, or one named ingredient.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("exclamationmark.triangle", String(localized: "Nothing toxic to pets", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No xylitol, grapes, onion, garlic, chocolate or macadamia; no propylene glycol for cats.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("drop", String(localized: "Grooming: no toxic oils", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Ingredients listed, with no tea tree, citrus, pine, peppermint or other oils toxic to pets.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("pawprint", String(localized: "Goods: material named", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Chew toys and bowls stated BPA- and phthalate-free; no PVC.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .trueMaterial, .trueMaterialVeg:
            return [("tag", String(localized: "Material named", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Real leather, canvas, jute, raffia, cork, or a named recycled or plant leather.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("questionmark.circle", String(localized: "No unnamed \u{201C}vegan leather\u{201D}", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Faux leather has to say what it is: PU, cactus, apple, mushroom.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "No phthalate PVC", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "PVC or vinyl must be stated phthalate-free.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("leaf", String(localized: "Vegetable Tanned tier", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Leather tanned without chrome, so no chromium VI.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        case .naturalHome, .naturalHomeCertified:
            return [("tag", String(localized: "Material named", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "The main material is stated: wood, linen, wool, stone, glass, rattan and more.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("cup.and.saucer", String(localized: "Lead-free ceramics", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Mugs, plates and bowls in ceramic are stated lead-free.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("globe", String(localized: "Nothing banned anywhere", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "No composite wood without CARB Phase 2, no phthalate PVC, no bamboo melamine.", comment: "Quality badge standard sheet: a rule (short title or one line)")),
                    ("checkmark.seal", String(localized: "Certified tier", comment: "Quality badge standard sheet: a rule (short title or one line)"), String(localized: "Organic or GOTS textiles, or FSC-certified wood.", comment: "Quality badge standard sheet: a rule (short title or one line)"))]
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        Image(systemName: label.icon)
                            .brandFont(.system(size: 38, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 84, height: 84)
                            .background(Circle().fill(label.color.gradient))
                            .accessibilityHidden(true)
                        Text(label.title).brandFont(.title.bold()).multilineTextAlignment(.center)
                        Text(label.summary)
                            .brandFont(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.top, 8)
                    VStack(spacing: 0) {
                        let rules = Self.rules(label)
                        ForEach(Array(rules.enumerated()), id: \.offset) { i, rule in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: rule.icon)
                                    .brandFont(.body.weight(.semibold))
                                    .foregroundStyle(Theme.ink(label.color))
                                    .frame(width: 36, height: 36)
                                    .background(Circle().fill(label.color.opacity(0.14)))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.title).brandFont(.headline)
                                    Text(rule.line).brandFont(.subheadline).foregroundStyle(Theme.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            if i < rules.count - 1 { Divider().padding(.leading, 50) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface))
                    Text("Read from the ingredient list the brand publishes, at catalog build time. A product without a published list isn\u{2019}t badged. It is a check on the list, not a lab test.")
                        .brandFont(.caption).foregroundStyle(Theme.secondary)
                }
                .padding(20)
            }
            .background(Theme.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("\(label.id)StandardDone")
                }
            }
        }
        .accessibilityIdentifier("\(label.id)StandardSheet")
    }
}

/// The gold "Marracat True Metal" mark on jewelry: every metal the listing
/// names is real and solid (catalog/metal_standard.md). With `ethical`, the
/// Ethically Sourced tier.
struct TrueMetalBadge: View {
    var ethical = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "seal.fill")
                .brandFont(.system(size: 9, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.metal))
            Text(ethical ? "Marracat True Metal · Ethically Sourced" : "Marracat True Metal")
                .brandFont(.caption2.bold()).foregroundStyle(Theme.ink(Theme.metal)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ethical ? "Marracat True Metal, ethically sourced" : "Marracat True Metal")
        .accessibilityIdentifier("trueMetalBadge")
    }
}

/// What the gold badge means. Mirrors catalog/metal_standard.md; keep the two in step.
struct TrueMetalStandardSheet: View {
    @Environment(\.dismiss) private var dismiss

    static let rules: [(icon: String, title: String, line: String)] = [
        ("seal", String(localized: "Solid, real metal", comment: "True Metal badge standard sheet: a rule (short title or one line)"), String(localized: "10k+ gold, sterling silver, platinum, 316L steel, titanium or niobium.", comment: "True Metal badge standard sheet: a rule (short title or one line)")),
        ("xmark.circle", String(localized: "Nothing plated as solid", comment: "True Metal badge standard sheet: a rule (short title or one line)"), String(localized: "No plating, gold-tone, PVD, gold-filled or vermeil over another metal.", comment: "True Metal badge standard sheet: a rule (short title or one line)")),
        ("hand.raised", String(localized: "Skin-safe", comment: "True Metal badge standard sheet: a rule (short title or one line)"), String(localized: "No nickel, lead or cadmium as a material: inside EU, US and California limits.", comment: "True Metal badge standard sheet: a rule (short title or one line)")),
        ("leaf", String(localized: "Ethically Sourced tier", comment: "True Metal badge standard sheet: a rule (short title or one line)"), String(localized: "Recycled or Fairmined/Fairtrade gold, RJC certified, lab-grown or conflict-free stones.", comment: "True Metal badge standard sheet: a rule (short title or one line)")),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        Image(systemName: "seal.fill")
                            .brandFont(.system(size: 40, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 84, height: 84)
                            .background(Circle().fill(Theme.metal.gradient))
                            .accessibilityHidden(true)
                        Text("Marracat True Metal").brandFont(.title.bold())
                        Text("Every metal the brand names is the real thing, and it\u{2019}s safe on skin.")
                            .brandFont(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.top, 8)
                    VStack(spacing: 0) {
                        ForEach(Array(Self.rules.enumerated()), id: \.offset) { i, rule in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: rule.icon)
                                    .brandFont(.body.weight(.semibold))
                                    .foregroundStyle(Theme.ink(Theme.metal))
                                    .frame(width: 36, height: 36)
                                    .background(Circle().fill(Theme.metal.opacity(0.14)))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.title).brandFont(.headline)
                                    Text(rule.line).brandFont(.subheadline).foregroundStyle(Theme.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            if i < Self.rules.count - 1 { Divider().padding(.leading, 50) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface))
                    Text("Read from what the brand publishes about the piece at catalog build time. A listing that doesn\u{2019}t name its metal isn\u{2019}t badged. It is a check on the listing, not an assay or a certification.")
                        .brandFont(.caption).foregroundStyle(Theme.secondary)
                }
                .padding(20)
            }
            .background(Theme.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("trueMetalStandardDone")
                }
            }
        }
        .accessibilityIdentifier("trueMetalStandardSheet")
    }
}

/// A card's labels as one row of icons, no words (owner, 2026-10-10: two
/// spelled-out labels took three lines of a narrow card and got cut off).
/// Each icon still reads its full name to VoiceOver and keeps the
/// identifier the full badge has, and the product page spells them out.
struct BadgeIconRow: View {
    let product: Product

    fileprivate struct Mark: Identifiable {
        let id: String, symbol: String, color: Color, ink: Color, name: String
    }

    private var marks: [Mark] { Self.marks(for: product) }

    /// Whether the product shows any badge icons (a row reserves their line).
    static func hasMarks(_ product: Product) -> Bool { !marks(for: product).isEmpty }

    /// The badges' names, for a card that VoiceOver reads as one.
    static func names(for product: Product) -> [String] { marks(for: product).map(\.name) }

    fileprivate static func marks(for product: Product) -> [Mark] {
        var out: [Mark] = []
        if product.isCertifiedOrganic { out.append(.init(id: "organicBadge", symbol: "leaf.fill", color: Theme.organic, ink: .white, name: "Certified organic")) }
        if product.isMarracatClean { out.append(.init(id: "cleanBadge", symbol: "checkmark.shield.fill", color: Theme.clean, ink: .white, name: "Marracat Clean ingredients")) }
        if product.isMarracatTrueMetal {
            out.append(.init(id: "trueMetalBadge", symbol: "seal.fill", color: Theme.metal, ink: .black,
                             name: product.isEthicallySourced ? "Marracat True Metal, ethically sourced" : "Marracat True Metal"))
        }
        for label in QualityLabelBadge.Label.all(for: product) {
            out.append(.init(id: "\(label.id)Badge", symbol: label.icon, color: label.color, ink: .black, name: label.title))
        }
        return out
    }

    var body: some View {
        let marks = marks
        if !marks.isEmpty {
            HStack(spacing: 5) {
                ForEach(marks) { m in
                    Image(systemName: m.symbol)
                        .brandFont(.system(size: 10, weight: .bold))
                        .foregroundStyle(m.ink)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(m.color))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(m.name)
                        .accessibilityIdentifier(m.id)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("badgeIconRow")
        }
    }
}

/// A product's badges on a grid tile: a tab hanging from the photo's top
/// right corner, one coloured segment per badge (owner, 2026-11-20, picked
/// "5 · Corner tab" from five previews; the grid tiles showed no badge at
/// all, so a list narrowed to Safe Fabric looked like any other). The same
/// icons, colours and names as `BadgeIconRow` on the row cards.
struct BadgeCornerTab: View {
    let product: Product

    static let width: CGFloat = 26

    var body: some View {
        let marks = BadgeIconRow.marks(for: product)
        if !marks.isEmpty {
            VStack(spacing: 0) {
                ForEach(marks) { m in
                    Image(systemName: m.symbol)
                        .brandFont(.system(size: 12, weight: .bold))
                        .foregroundStyle(m.ink)
                        // The first hangs from the photo's edge: a little taller.
                        .padding(.top, m.id == marks.first?.id ? 3 : 0)
                        .frame(width: Self.width, height: m.id == marks.first?.id ? 30 : 27)
                        .background(m.color)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(m.name)
                        .accessibilityIdentifier(m.id)
                }
            }
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("badgeCornerTab")
        }
    }
}

struct ProductTile: View {
    @Environment(CatalogStore.self) private var catalog
    let product: Product
    /// A fixed photo square, so every card in a row is the same size. Without
    /// it the well is only as wide as the layout proposes, and a row ended up
    /// mixing 150pt and 128pt cards.
    var imageSide: CGFloat?

    var body: some View {
        // Price and stock as fresh as this phone has them (FreshCatalog).
        let product = FreshCatalog.shared.current(self.product)
        NavigationLink(value: Route.product(product.id)) {
            VStack(alignment: .leading, spacing: 4) {
                // The sale tag and badge icons sit on the photo, as on the
                // masonry tiles, and another currency sits beside the price:
                // every card is then the same height under its photo, so a
                // row reserves nothing for lines most of its cards don't have
                // (owner, 2026-11-16: "too much space between the price and
                // the bottom border of a row").
                ProductImageWell(url: product.images.first)
                    .frame(width: imageSide, height: imageSide)
                    .overlay(alignment: .topLeading) {
                        if let off = product.percentOff, product.available { DealBadge(percent: off).padding(6) }
                    }
                    .overlay(alignment: .bottomLeading) { BadgeIconRow(product: product).padding(6) }
                    .modifier(ProductZoomSource(id: product.id, cornerRadius: 6))
                // No reserved second line: a one-line name sat a blank line
                // above its brand. Rows stay level because the grids align
                // tiles to the top, so the photos line up whatever the text.
                Text(product.title)
                    .brandFont(.subheadline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(catalog.brand(product.brand)?.name ?? "")
                    .brandFont(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    PriceView(product.price, currency: product.currencyCode, size: 20, inline: true)
                    if !product.available {
                        Text("Sold out").brandFont(.caption).foregroundStyle(Theme.deal)
                    }
                }
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("productTile")
    }
}

/// A product in one of Home's sideways rows: its photo first, as the brand
/// shot it, on a plain card with the price, the name and the brand beneath.
///
/// Its size came in steps, each from the owner with a recording of a big
/// retailer's app. 2026-11-23: "Let's do product tiles", so a card is four
/// fifths of its row wide and rows are one card high. 2026-11-28: every row
/// in the colours of the event running, the deal written big over a cut-out
/// of the product. 2026-12-02: of ten other styles the owner picked "#1
/// clean": photo first on a plain card, no colour. Rows off Home keep their
/// 150-pt tiles.
///
/// Every card is the same height, whatever the product carries: a markdown
/// is a tag on the photo, and the regular price, another currency or "Sold
/// out" shares the price's own line (see TileHeightTests for why nothing
/// may add a line).
struct ProductCard: View {
    @Environment(CatalogStore.self) private var catalog
    let product: Product
    /// A round sticker on the photo, "New!" in the row of new arrivals.
    var seal: String? = nil
    /// Half the size, two to a row: Home's Discover more grid (owner,
    /// 2026-11-28, "Yes" to the rest of Home in the cards' look). Smaller
    /// type, a square photo.
    var compact = false

    /// How much of its row a card takes: the next one shows at the edge.
    static let share: CGFloat = 0.8
    /// Where it stops growing (an iPad's column, a wide phone on its side).
    static let widest: CGFloat = 360
    static let inset: CGFloat = 16
    /// The photo's width over its height: a little wider than tall, so the
    /// card stays one screen's row with its title above it.
    static let photoAspect: CGFloat = 1.08
    /// A big card's corners; the small ones' are `compactCorner`.
    static let corner: CGFloat = 24
    static let compactCorner: CGFloat = 16

    /// The card's width in a row this wide.
    static func width(in row: CGFloat) -> CGFloat { min((row * share).rounded(), widest) }

    var body: some View {
        // Price and stock as fresh as this phone has them (FreshCatalog).
        let product = FreshCatalog.shared.current(self.product)
        NavigationLink(value: Route.product(product.id)) {
            ProductCardShell(compact: compact) {
                CardPhoto(url: product.images.first, width: compact ? 400 : 800, inset: compact ? 8 : 14,
                          whole: compact ? 1 : Self.photoAspect)
                    .overlay(alignment: .topLeading) { Self.markdown(product, compact: compact) }
                    .overlay(alignment: .bottomLeading) { BadgeIconRow(product: product).padding(10) }
                    .overlay(alignment: .bottomTrailing) {
                        if let seal { Self.sticker(seal) }
                    }
                    .modifier(ProductZoomSource(id: product.id, cornerRadius: 12))
            } lines: {
                Self.price(product, compact: compact)
                Text(product.title).brandFont(compact ? .footnote : .callout).lineLimit(2, reservesSpace: true).padding(.top, compact ? 2 : 3)
                Text(verbatim: catalog.brand(product.brand)?.name ?? " ").brandFont(compact ? .caption2 : .footnote)
                    .foregroundStyle(Theme.secondary).lineLimit(1).padding(.top, 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: compact ? Self.compactCorner : Self.corner, style: .continuous))
        }
        .buttonStyle(.plain)
        // One button that reads the card in order; its badges by name.
        .accessibilityLabel(Self.spoken(product, brand: catalog.brand(product.brand)?.name, seal: seal,
                                         badges: BadgeIconRow.names(for: product)))
        .accessibilityIdentifier(compact ? "discoverCard" : "productTile")
    }

    /// On sale: marked down by the brand, and still in stock.
    static func onSale(_ product: Product) -> Bool { product.percentOff != nil && product.available }

    /// The price in dollars, or the brand's own currency when it has no rate.
    private static func shownPrice(_ product: Product) -> String {
        let code = product.currencyCode
        let usd = PriceView.approxUSD(product.price, currency: code)
        return Money.string(usd ?? product.price, currency: usd == nil ? code : "USD")
    }

    /// "30% off" on the photo's corner while the product is on sale.
    @ViewBuilder static func markdown(_ product: Product, compact: Bool = false) -> some View {
        if onSale(product), let percent = product.percentOff, percent > 0 {
            Text("\(percent)% off")
                .brandFont(compact ? .caption2.weight(.medium) : .footnote.weight(.medium)).foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, compact ? 7 : 10).padding(.vertical, compact ? 3 : 5)
                .background(Capsule().fill(Color(white: 0.09)))
                .padding(compact ? 8 : 12)
        }
    }

    /// The price, and on the same line the regular price struck through,
    /// "Sold out", or the brand's own currency.
    static func price(_ product: Product, compact: Bool = false) -> some View {
        let code = product.currencyCode
        let usd = PriceView.approxUSD(product.price, currency: code)
        let note: Text?
        if !product.available {
            note = Text("Sold out")
        } else if onSale(product), let was = product.compareAt {
            note = Text(Money.string(PriceView.approxUSD(was, currency: code) ?? was, currency: usd == nil ? code : "USD")).strikethrough()
        } else if usd != nil {
            note = Text(verbatim: Money.string(product.price, currency: code))
        } else {
            note = nil
        }
        return HStack(alignment: .firstTextBaseline, spacing: compact ? 5 : 8) {
            Text(verbatim: shownPrice(product)).brandFont(CardType.price(compact: compact))
                .lineLimit(1).minimumScaleFactor(0.5).layoutPriority(1)
            if let note {
                note.brandFont(compact ? .caption : .subheadline).foregroundStyle(Theme.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .accessibilityIdentifier("cardPrice")
    }

    /// A round sticker on the photo's corner.
    static func sticker(_ text: String) -> some View {
        Text(text).brandFont(.subheadline.bold()).foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: 64, height: 64)
            .background(Circle().fill(Color(white: 0.09)))
            .padding(10)
    }

    /// What VoiceOver reads: the name, the brand, then the deal.
    static func spoken(_ product: Product, brand: String?, seal: String?, badges: [String] = []) -> String {
        let code = product.currencyCode
        var parts = [product.title]
        if let brand, !brand.isEmpty { parts.append(brand) }
        if let seal { parts.append(seal) }
        let usd = PriceView.approxUSD(product.price, currency: code)
        let price = usd.map { String(localized: "about \(Money.spoken($0)), charged as \(Money.spoken(product.price, currency: code))", comment: "VoiceOver: a price converted to dollars") }
            ?? Money.spoken(product.price, currency: code)
        if !product.available {
            parts.append(price)
            parts.append(String(localized: "Sold out"))
        } else if onSale(product), let percent = product.percentOff, percent > 0, let was = product.compareAt {
            parts.append(String(localized: "\(percent) percent off", comment: "VoiceOver: a Home card's discount"))
            parts.append(price)
            parts.append(String(localized: "regular price \(Money.spoken(was, currency: code))", comment: "VoiceOver: the price before a sale"))
        } else {
            parts.append(price)
        }
        return (parts + badges).joined(separator: ", ")
    }
}

/// The price on a Home card, growing with the reader's text size up to half
/// again its size (the card itself stops at the first accessibility size,
/// ProductCardShell).
enum CardType {
    static func price(compact: Bool = false) -> BrandFont { scaled(compact ? 17 : 26) }

    static func scaled(_ points: CGFloat) -> BrandFont {
        let font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: points), maximumPointSize: points * 1.5)
        return .system(size: font.pointSize, weight: .medium)
    }
}

/// The card's shape, shared with the placeholders that hold a row's place
/// (RowPlaceholder), so both come out the same height. It takes the width
/// it is given (`inRow`) and is as tall as that makes it: the photo at
/// `ProductCard.photoAspect`, then its lines.
struct ProductCardShell<Photo: View, Lines: View>: View {
    var compact = false
    @ViewBuilder var photo: Photo
    @ViewBuilder var lines: Lines

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(compact ? 1 : ProductCard.photoAspect, contentMode: .fit)
                .overlay { photo }
            VStack(alignment: .leading, spacing: 0) { lines }
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .padding(compact ? 10 : ProductCard.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Past the first accessibility size a card is taller than the
        // screen and its product is never seen (as EventTile).
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .homeCard(cornerRadius: compact ? ProductCard.compactCorner : ProductCard.corner)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// The plain ground of a Home card (owner, 2026-12-02: "#1 clean"): the
    /// product cards, the event tiles, the hero, the four-photo cards and
    /// the style cards all sit on it, and a photo runs to its corners.
    func homeCard(cornerRadius: CGFloat = ProductCard.corner) -> some View {
        background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // A photo's white well is the White look's page colour: the
            // faint edge keeps the card a card. Black on the Dark look's
            // black, it shows nothing there.
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
    }
}

extension View {
    /// A card's width in the sideways row it scrolls in (ProductCard.width).
    func cardWidthInRow() -> some View {
        containerRelativeFrame(.horizontal) { row, _ in ProductCard.width(in: row) }
    }
}

struct SectionHeader: View {
    let title: String
    var route: Route?
    /// A dot in a holiday's colour before the title (HolidayEventRows).
    var accent: Color? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let accent { Circle().fill(accent).frame(width: 10, height: 10).accessibilityHidden(true) }
            Text(title).brandFont(.title3.bold())
            Spacer()
            if let route {
                NavigationLink(value: route) {
                    Image(systemName: "arrow.right").brandFont(.headline).foregroundStyle(.primary)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)   // Apple's 44 pt hit target
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("See all \(title)")
            }
        }
    }
}

/// Amazon's 2×2 "For you" card on Home's plain ground: four products'
/// photos in white wells under the card's title.
struct QuadCard: View {
    let title: String
    let products: [Product]
    let route: Route

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: route) {
                Text(title)
                    .brandFont(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            // One labelled button, as every Home card is.
            .accessibilityLabel(title)
            .accessibilityIdentifier("quadTitle")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(products.prefix(4)) { p in
                    NavigationLink(value: Route.product(p.id)) {
                        // The tag sits on the photo, not under it: under it,
                        // a card with tags grew taller than the row (sized by
                        // the untagged New arrivals card) and its bottom row
                        // was cut off (2026-10-11).
                        CardPhoto(url: p.images.first, width: 240, inset: 5)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(p.title)   // a photo alone read as an unlabeled button
                            .overlay(alignment: .bottomLeading) {
                                if let off = p.percentOff {
                                    Text("\(off)% off")
                                        .brandFont(.caption2.bold()).foregroundStyle(.white)
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(white: 0.09)))
                                        .padding(4)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(width: 190)
        .homeCard(cornerRadius: 20)
    }
}

/// A row of cards scrolls sideways in a lazy stack, which takes its height
/// from the cards first on screen; a taller one scrolled in later (a sale
/// line, badge icons, a second line of name) was cut off at the bottom
/// (owner, 2026-11-15, "More for your hair oils & serums"). The row reserves
/// the tallest a card in it can be, measured in the current text size.
struct TileRowHeight: ViewModifier {
    let products: [Product]
    let width: CGFloat
    @State private var text: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .frame(minHeight: text > 0 ? width + 4 + text : nil, alignment: .top)
            .background(alignment: .topLeading) {
                TileTextProbe(products: products)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { text = $0 }
            }
    }
}

/// ProductTile's text at its tallest: two lines of name, the brand and the
/// price. Nothing else varies under a card's photo, so this is every card's
/// height but for a one-line name.
private struct TileTextProbe: View {
    let products: [Product]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "M\nM").brandFont(.subheadline).lineLimit(2)
            Text(verbatim: "M").brandFont(.caption)
            PriceView(10, size: 20, inline: true)
        }
    }
}

extension EnvironmentValues {
    /// Home's rows of products are drawn as big cards (`ProductCard`), one
    /// product at a time.
    /// Only Home's (owner, 2026-11-22: "I only want to change the Home
    /// Screen tile layout"): a row on a product page, the cart or Profile
    /// keeps the tiles it had.
    @Entry var productRowCards = false
}

struct ProductRow: View {
    /// Off Home, every tile in every row is this wide, photo included.
    static let tileWidth: CGFloat = 150
    /// The gap between Home's cards.
    static let spacing: CGFloat = 10
    @Environment(\.productRowCards) private var cards
    let title: String
    let products: [Product]
    var route: Route?
    /// The name this row's views and taps are counted under (Analytics); nil
    /// for rows that aren't recommendations.
    var track: String? = nil
    /// Products in reserved other-department slots, counted as "dept_mix".
    var reserved: Set<String> = []
    var accent: Color? = nil
    /// A sticker on every card's photo, "New!" in the row of new arrivals.
    var seal: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, route: route, accent: accent).padding(.horizontal, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                if cards {
                    LazyHStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(Array(products.enumerated()), id: \.element.id) { index, product in
                            ProductCard(product: product, seal: seal).cardWidthInRow().simultaneousGesture(tap(index))
                        }
                    }
                    .padding(.horizontal, 12)
                } else {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(products.enumerated()), id: \.element.id) { index, product in
                            ProductTile(product: product, imageSide: Self.tileWidth).frame(width: Self.tileWidth)
                                .simultaneousGesture(tap(index))
                        }
                    }
                    .modifier(TileRowHeight(products: products, width: Self.tileWidth))
                    .padding(.horizontal, 12)
                }
            }
        }
        .padding(.vertical, 14)
        // Home's cards sit on the page's own ground, so they read as cards.
        .background(cards ? Theme.canvas : Theme.surface)
        .modifier(RecRowTracking(row: track, first: products.first))
    }

    private func tap(_ index: Int) -> some Gesture {
        TapGesture().onEnded {
            guard let track else { return }
            let product = products[index]
            Analytics.shared.tapped(row: reserved.contains(product.id) ? "dept_mix" : track, product: product, position: index)
        }
    }
}

struct FilterChips: View {
    let options: [(id: String, name: String)]
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // Lazy: a department can carry 150+ brands, and building every chip
            // up front stalled the push that follows a search suggestion.
            LazyHStack(spacing: 8) {
                chip(String(localized: "All", comment: "Filter chip that clears the brand or category filter"), selected: selection == nil) { selection = nil }
                ForEach(options, id: \.id) { o in
                    chip(o.name, selected: selection == o.id) { selection = o.id }
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func chip(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name)
                .brandFont(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(selected ? Theme.inverse : Theme.field))
                .foregroundStyle(selected ? Theme.onGold : Color.primary)
                .overlay(Capsule().stroke(Theme.hairline, lineWidth: selected ? 0 : 1))
        }
        .buttonStyle(.plain)
    }
}

/// A shopper who sorts by price keeps that sort (owner, 2026-11-16, after a
/// new shopper's first move on "heels" was Price: low to high: "lets auto sort
/// for users who do that because price seems to be an important feature").
/// The last price sort picked opens every later search, department and brand
/// page; picking Featured or Newest forgets it. Kept on this phone only.
enum SortPreference {
    static let key = "sortPreference"
    static var defaults: UserDefaults = .standard

    static var current: ProductSort {
        guard let s = defaults.string(forKey: key).flatMap(ProductSort.init(rawValue:)), s.isPrice else { return .featured }
        return s
    }

    static func record(_ sort: ProductSort) {
        if sort.isPrice { defaults.set(sort.rawValue, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

extension ProductFilters {
    /// A list's filters when it opens: none, in the shopper's kept sort.
    static var starting: ProductFilters {
        var f = ProductFilters()
        f.sort = SortPreference.current
        return f
    }
}

enum ProductSort: String, CaseIterable, Identifiable {
    case featured = "Featured"
    case newest = "Newest arrivals"
    case priceLow = "Price: Low to High"
    case priceHigh = "Price: High to Low"
    var id: String { rawValue }
    var isPrice: Bool { self == .priceLow || self == .priceHigh }

    /// The long names read well in a menu but not on a chip.
    var shortName: String {
        switch self {
        case .featured: return String(localized: "Featured", comment: "Sort order picker option")
        case .newest: return String(localized: "Newest", comment: "Sort order picker option")
        case .priceLow: return String(localized: "Price: low to high", comment: "Sort order picker option")
        case .priceHigh: return String(localized: "Price: high to low", comment: "Sort order picker option")
        }
    }

    func apply(_ products: [Product]) -> [Product] {
        switch self {
        case .featured:
            // In stock first, otherwise keep the brand's own ordering.
            return products.enumerated().sorted {
                ($0.element.available ? 0 : 1, $0.offset) < ($1.element.available ? 0 : 1, $1.offset)
            }.map(\.element)
        case .newest: return products.sorted { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        // Compared in dollars, so a euro bag sits among dollar bags at its
        // dollar price. Grouping by currency code put every euro item before
        // any dollar one (a creator's "handbags" low to high opened on €350
        // bags, 2026-10-16).
        case .priceLow: return products.sorted { $0.usdPrice < $1.usdPrice }
        case .priceHigh: return products.sorted { $0.usdPrice > $1.usdPrice }
        }
    }
}

struct QuantityPill: View {
    let quantity: Int
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button { onChange(quantity - 1) } label: {
                Image(systemName: quantity == 1 ? "trash" : "minus").frame(width: 44, height: 44).contentShape(Rectangle())   // 44 pt target
            }
            .accessibilityLabel(quantity == 1 ? "Delete" : "Decrease quantity")
            Text("\(quantity)").brandFont(.subheadline.bold()).frame(minWidth: 30)
            Button { onChange(quantity + 1) } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())   // 44 pt target
            }
            .disabled(quantity >= 10)
            .accessibilityLabel("Increase quantity")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .overlay(Capsule().stroke(Theme.gold, lineWidth: 3))
    }
}

struct IdentifiedURL: Identifiable {
    let id = UUID()
    let url: URL
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        // Charcoal controls on the always-light page below (the dark look's
        // panel colour, fixed: `Theme.cocoa` is pale in the light look).
        vc.preferredControlTintColor = UIColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1)
        // In the dark look the web view would inherit dark: a store whose
        // dark-mode CSS is half-finished renders its checkout labels white on
        // white (Ten To One's form came through as unlabelled boxes). Brand
        // sites are designed light, so show them light.
        vc.overrideUserInterfaceStyle = .light
        return vc
    }

    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

/// Swipe a row left to remove it, as in Mail (owner, 2026-09-30: "we should be
/// able to swipe to remove items in the cart"). A short swipe opens a red
/// Remove button; a long one removes straight away. The cart lives in a
/// ScrollView, not a List, so `.swipeActions` isn't available; the drag only
/// takes over once it's clearly sideways, so vertical scrolling still works.
struct SwipeToRemove: ViewModifier {
    let label: String
    let onRemove: () -> Void
    @State private var offset: CGFloat = 0
    @State private var settled: CGFloat = 0
    @State private var sideways: Bool?
    @State private var width: CGFloat = 0
    private let button: CGFloat = 88

    func body(content: Content) -> some View {
        ZStack(alignment: .trailing) {
            Button(role: .destructive) { remove() } label: {
                Label("Remove", systemImage: "trash")
                    .labelStyle(.iconOnly)
                    .brandFont(.title3)
                    .foregroundStyle(.white)
                    .frame(width: max(button, -offset))
                    .frame(maxHeight: .infinity)
                    .background(Color.red)
            }
            .opacity(offset < 0 ? 1 : 0)
            .accessibilityHidden(offset == 0)
            .accessibilityLabel(label)
            .accessibilityIdentifier("swipeRemove")
            if offset < 0 && sideways == nil {
                // An open row: tapping the item closes it again.
                Color.clear.contentShape(Rectangle())
                    .padding(.trailing, button)
                    .onTapGesture { withAnimation(.snappy) { offset = 0; settled = 0 } }
            }
            content
                // Full width, so "a long swipe" is measured against the row,
                // not just its text (a 110 pt drag counted as a full swipe).
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface)
                .allowsHitTesting(sideways != true && offset == 0)
                .offset(x: offset)
                .background(GeometryReader { geo in
                    Color.clear.onAppear { width = geo.size.width }
                        .onChange(of: geo.size.width) { _, w in width = w }
                })
        }
        .clipped()
        // Simultaneous, so a vertical drag still scrolls the cart. While a
        // sideways swipe is under way the row's links are switched off, so the
        // swipe can't end as a tap that opens the product (XCUITest caught it).
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { drag in
                    if sideways == nil {
                        sideways = abs(drag.translation.width) > abs(drag.translation.height)
                    }
                    guard sideways == true else { return }
                    offset = min(0, settled + drag.translation.width)
                }
                .onEnded { _ in
                    defer { sideways = nil }
                    guard sideways == true else { return }
                    if width > 0, -offset > width * 0.45 {
                        remove()
                    } else {
                        withAnimation(.snappy) { offset = -offset > button / 2 ? -button : 0 }
                        settled = offset
                    }
                }
        )
        .accessibilityAction(named: label) { onRemove() }
    }

    private func remove() {
        withAnimation(.easeOut(duration: 0.2)) { offset = -max(width, button) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            onRemove()
            offset = 0
            settled = 0
        }
    }
}

extension View {
    func swipeToRemove(_ label: String = String(localized: "Remove", comment: "Default accessibility action name for swiping a row away"), perform: @escaping () -> Void) -> some View {
        modifier(SwipeToRemove(label: label, onRemove: perform))
    }
}
