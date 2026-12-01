import XCTest
@testable import Marracat

/// Home's pull to refresh builds its next page off the main thread, on a copy
/// of the catalog store (owner, 2026-11-30: "The refresh animation glitches";
/// building it on the main thread froze the M for a second). The page that
/// comes back must be the one the main thread would have built, product for
/// product: the refresh changes where the work runs, not what Home shows.
@MainActor
final class HomeBuildTests: XCTestCase {
    /// The bundled catalog, read from the JSON the build made it from.
    private static let whole: Catalog = {
        let data = try! Data(contentsOf: CatalogSourceFile.compactJSON)
        return try! CatalogStore.decodeInParallel(data, snakeCase: !data.starts(with: Data(#"{"generatedAt""#.utf8)))
    }()
    private static let store = CatalogStore(catalog: whole)

    override func tearDown() {
        FreshCatalog.shared.clear()
        super.tearDown()
    }

    /// A shopper with a long history: "candle" (thousands of matches) among
    /// their searches, products looked at, saved and bought.
    private func inputs(round: Int) -> HomeInputs {
        let c = Self.store
        let searches = ["candle", "gold necklace", "shea butter", "hoodie"]
        let looked = searches.flatMap { c.search($0).filter(\.available).prefix(2) }.map(\.id)
        var mix = BrandMix(seed: 42)
        for _ in 0..<round { mix.next() }
        let order = CheckoutRecord(brandID: c.product(looked[0])?.brand ?? "", date: .now.addingTimeInterval(-50 * 86_400), itemCount: 2,
                                   subtotal: 30, productIDs: Array(looked.prefix(2)))
        return HomeInputs(searches: searches, viewed: looked, saved: Array(looked.suffix(3)), hidden: [looked[1]],
                          checkouts: [order], personalized: true, mix: mix, visitSince: .now.addingTimeInterval(-30 * 86_400))
    }

    private func ids(_ products: [Product]) -> [String] { products.map(\.id) }

    private func assertSamePage(_ a: HomeRefresh, _ b: HomeRefresh, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.page.rows.map(\.id), b.page.rows.map(\.id), file: file, line: line)
        XCTAssertEqual(a.page.rows.map { ids($0.products) }, b.page.rows.map { ids($0.products) }, file: file, line: line)
        XCTAssertEqual(a.page.rows.map(\.reserved), b.page.rows.map(\.reserved), file: file, line: line)
        XCTAssertEqual(ids(a.page.keepShopping), ids(b.page.keepShopping), file: file, line: line)
        XCTAssertEqual(ids(a.page.restock), ids(b.page.restock), file: file, line: line)
        XCTAssertEqual(a.page.categories.map(\.id), b.page.categories.map(\.id), file: file, line: line)
        XCTAssertEqual(a.page.touched, b.page.touched, file: file, line: line)
        XCTAssertEqual(ids(a.page.deals), ids(b.page.deals), file: file, line: line)
        XCTAssertEqual(a.page.topPicks.mapValues(ids), b.page.topPicks.mapValues(ids), file: file, line: line)
        XCTAssertEqual(ids(a.page.newArrivals), ids(b.page.newArrivals), file: file, line: line)
        XCTAssertEqual(ids(a.page.dealsQuad), ids(b.page.dealsQuad), file: file, line: line)
        XCTAssertEqual(a.page.shopQuads.map { $0.category.id + ":" + ids($0.products).joined(separator: ",") },
                       b.page.shopQuads.map { $0.category.id + ":" + ids($0.products).joined(separator: ",") }, file: file, line: line)
        XCTAssertEqual(a.newSince.map { ids($0.products) }, b.newSince.map { ids($0.products) }, file: file, line: line)
    }

    /// The page a refresh builds on a copy, off the main thread, is the page
    /// the main thread builds from the store itself, round after round.
    func testTheRefreshBuiltOffTheMainThreadIsThePageTheMainThreadBuilds() async {
        for round in [1, 2] {
            let given = inputs(round: round)
            let copy = Self.store.detachedCopy()
            let off = await Task.detached { HomeBuild.refresh(given, affinity: ["jewelry": 0.4], catalog: copy) }.value
            let on = HomeBuild.refresh(given, affinity: ["jewelry": 0.4], catalog: Self.store)
            XCTAssertFalse(on.page.rows.isEmpty, "the shopper's rows were built")
            XCTAssertTrue(on.page.personal)
            assertSamePage(off, on)
        }
    }

    /// The copy answers a product as the main thread does, FreshCatalog's
    /// fresher copy and new arrivals included: its products are the ones the
    /// shopper would have seen.
    func testACopyReadsFreshCopiesAsTheMainThreadDoes() async throws {
        let c = Self.store
        let known = try XCTUnwrap(c.catalog.products.first { $0.available })
        var cheaper = known
        cheaper.price = known.price / 2
        // A product the catalog doesn't have: the brand's new arrival.
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(known)) as? [String: Any])
        fields["id"] = "fresh-arrival-test"
        let arrival = try JSONDecoder().decode(Product.self, from: JSONSerialization.data(withJSONObject: fields))
        FreshCatalog.shared.merge([cheaper, arrival], brand: known.brand, catalog: c)
        let copy = c.detachedCopy()
        let read = await Task.detached { (copy.product(known.id), copy.product("fresh-arrival-test")) }.value
        XCTAssertEqual(read.0?.price, c.product(known.id)?.price)
        XCTAssertEqual(read.0?.price, cheaper.price)
        XCTAssertEqual(read.1?.id, "fresh-arrival-test")
        // The store's own reads off the main thread stay the catalog's (Siri).
        let base = await Task.detached { c.product(known.id) }.value
        XCTAssertEqual(base?.price, known.price)
    }

    /// A page builds on a copy off the main thread while the main thread
    /// keeps using the store it was copied from: searching (and memoizing),
    /// working out "Discover more", reading products. Nothing they share may
    /// be written by both (run under Thread Sanitizer, 2026-11-30); the page
    /// comes out as it would alone, and the store takes the copy's work back.
    func testAPageBuildsOnACopyWhileTheStoreKeepsWorking() async {
        let given = inputs(round: 3)
        let copy = Self.store.detachedCopy()
        let job = Task.detached { HomeBuild.refresh(given, affinity: [:], catalog: copy) }
        var mix = BrandMix(seed: 7)
        for q in ["hoodie", "body butter", "hot sauce", "earrings", "laundry detergent", "candle"] {
            _ = Self.store.search(q)
            mix.next()
            _ = Self.store.discoverRow(mix: mix, hidden: [], limit: 40)
            _ = given.viewed.compactMap(Self.store.product)
            await Task.yield()
        }
        let off = await job.value
        Self.store.adopt(copy)
        let second = Self.store.detachedCopy()
        let alone = await Task.detached { HomeBuild.refresh(given, affinity: [:], catalog: second) }.value
        assertSamePage(off, alone)
    }

    /// The taste row's tail (reserved slots for other departments) comes out
    /// the same on a copy.
    func testTheTasteRowIsTheSameOnACopy() async {
        let given = inputs(round: 1)
        let found = Array(Self.store.search("gold necklace").filter(\.available).prefix(24))
        let copy = Self.store.detachedCopy()
        let off = await Task.detached { HomeBuild.tasteRow(found, given, catalog: copy) }.value
        let on = HomeBuild.tasteRow(found, given, catalog: Self.store)
        XCTAssertEqual(ids(off.products), ids(on.products))
        XCTAssertEqual(off.reserved, on.reserved)
        XCTAssertEqual(on.products.count, 12)
    }
}
