import Foundation

/// UI tests start with a cart across several brands and saved details
/// instead of searching and typing for each: `-SEED_CART brand-a,brand-b`
/// puts one in-stock item from each brand in the cart, in that order, and
/// `-SEED_BUYER` saves details full of characters a URL has to encode.
/// `-SEED_HISTORY` gives the shopper a long history (`history`): what the
/// performance tests measure Home's slow paths with. `-SEED_LISTS` gives
/// them four saved lists of real products (`lists`), for the Saved tab.
/// Only with -UITEST_RESET, so nothing a shopper does can reach it.
enum UITestSeed {
    private static var done = false
    /// The variant id of a seeded line whose product's variants aren't bundled.
    static let seedVariantID: Int64 = 1

    /// Saved details that test the cart link's encoding: an accent, an
    /// apostrophe, "&" and "#" in the street, a unit number, "+" in the phone.
    static let buyer = BuyerDetails(firstName: "Zoë", lastName: "O'Brien", email: "zoe+test@example.com", phone: "+1 718 555 0100",
                                    street: "12 Rue & Co #4", extended: "Apt 4B", city: "Brooklyn", region: "NY", postalCode: "11201")

    @MainActor
    static func apply(catalog: CatalogStore, cart: CartStore, buyer store: BuyerStore, shopper: ShopperStore,
                      arguments: [String] = ProcessInfo.processInfo.arguments, defaults: UserDefaults = .standard) {
        guard !done, arguments.contains("-UITEST_RESET") else { return }
        done = true
        if arguments.contains("-SEED_BUYER") { store.save(buyer) }
        if arguments.contains("-SEED_HISTORY") { history(catalog: catalog, shopper: shopper) }
        if arguments.contains("-SEED_LISTS") { lists(catalog: catalog, shopper: shopper) }
        for id in (defaults.string(forKey: "SEED_CART") ?? "").split(separator: ",").map(String.init) {
            let products = catalog.products(for: id)
            if let p = products.first(where: { $0.available && $0.variants.contains { $0.available } }),
               let v = p.variants.first(where: { $0.available }) {
                cart.add(productID: p.id, variantID: v.id, option: v.isDefault ? nil : v.title, unitPrice: v.price, currency: p.currencyCode)
            } else if let p = products.first(where: \.available) {
                // The bundle carries variants only for one-variant products
                // (publish_snapshots.compact_product); a brand whose stock is
                // all sized that day (YEEZY, 2026-11-08) still gets a line, as
                // a shopper's pick from the product page would make.
                cart.add(productID: p.id, variantID: seedVariantID, option: "Seeded", unitPrice: p.price, currency: p.currencyCode)
            }
        }
    }

    /// The searches `history` makes, most recent last. "candle" has ~17,000
    /// matches: Home's personal rows were slow for shoppers with a search
    /// like it (2026-11-20), and a pull to refresh froze the M (2026-11-30).
    static let historySearches = ["dress", "earrings", "hot sauce", "laundry detergent", "hoodie", "shea butter", "gold necklace", "candle"]

    /// A shopper who has used the app for a while: eight recent searches, two
    /// products looked at from each, five saved, two orders, and the taste
    /// those make. Home's personal rows, "Picked for you" and the departments
    /// it leans toward all have real work to do for this shopper.
    @MainActor
    static func history(catalog: CatalogStore, shopper: ShopperStore) {
        var looked: [Product] = []
        for q in historySearches {
            shopper.searched(q)
            looked += catalog.search(q).filter(\.available).prefix(2)
        }
        for p in looked {
            shopper.viewed(p.id)
            TasteProfile.shared.viewed(p.id, dwell: 12)
        }
        for p in looked.suffix(5) { shopper.toggleSaved(p.id) }
        for pair in [Array(looked.prefix(2)), Array(looked.dropFirst(4).prefix(2))] where !pair.isEmpty {
            let lines = pair.map { CartLine(productID: $0.id, variantID: seedVariantID, quantity: 1, unitPrice: $0.price, currency: $0.currencyCode) }
            shopper.recordCheckout(brandID: pair[0].brand, lines: lines, subtotal: pair.reduce(0) { $0 + $1.price })
        }
    }

    /// Four lists a shopper might keep, each from a few searches, one
    /// product per search and no brand twice in a list.
    static let seededLists: [(String, [String])] = [
        ("Holiday gifts", ["candle", "earrings", "gift set", "scarf", "mug"]),
        ("Winter wardrobe", ["sweater", "coat", "boots", "beanie", "gloves"]),
        ("Glow routine", ["serum", "body oil", "lip gloss", "face mask"]),
        ("Home refresh", ["throw pillow", "vase", "wall art"]),
    ]

    @MainActor
    static func lists(catalog: CatalogStore, shopper: ShopperStore) {
        for (name, searches) in seededLists {
            guard let id = shopper.createList(named: name) else { continue }
            var brands = Set<String>()
            for q in searches {
                if let p = catalog.search(q).first(where: { $0.available && !$0.images.isEmpty && !brands.contains($0.brand) }) {
                    brands.insert(p.brand)
                    shopper.add(p.id, to: id)
                }
            }
        }
    }
}
