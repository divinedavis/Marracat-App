import Foundation

/// What Home's page is built from: the shopper's history and the app state
/// it reads, taken on the main thread in one go (`HomeView.homeInputs`), so
/// the build itself (`HomeBuild`) can run on any thread. Pull to refresh runs
/// it off the main thread on a copy of the catalog store
/// (`CatalogStore.detachedCopy`); every other rebuild runs the same code on
/// the main thread, so both make the same page.
struct HomeInputs {
    var searches: [String] = []
    var viewed: [String] = []
    var saved: [String] = []
    var hidden: [String] = []
    var checkouts: [CheckoutRecord] = []
    var personalized = true
    var mix = BrandMix(seed: 0)
    var memory = SearchMemory()
    /// TasteProfile.recentProducts: ShoppingRhythm's products touched.
    var tasteRecent: [String] = []
    /// The aisles due by this shopper's rhythm, most due first
    /// (ShoppingRhythm.dueAisles).
    var dueAisles: [Rhythm] = []
    /// When this visit started (VisitClock.since), for "New since your last visit".
    var visitSince: Date?
    var now = Date()

    var purchased: [String] { checkouts.flatMap(\.productIDs) }
    var hiddenSet: Set<String> { Set(hidden) }
}

/// This shopper's rows: built from the whole catalog, or saved by the last
/// session (HomeRowsCache).
struct HomePersonal {
    var rows: [ForYouRow] = []
    var keepShopping: [Product] = []
    var restock: [Product] = []
    /// An aisle is due by this shopper's rhythm (ShoppingRhythm): the
    /// restock row leads Home.
    var restockFirst = false
}

/// Home's personalized sections, held still while the shopper browses.
struct HomePage {
    /// Built from the whole catalog, not Home's slice of it.
    var complete = false
    var rows: [ForYouRow] = []
    var keepShopping: [Product] = []
    var categories: [Category] = []
    var deals: [Product] = []
    var topPicks: [String: [Product]] = [:]
    var newArrivals: [Product] = []
    var dealsQuad: [Product] = []
    var restock: [Product] = []
    var restockFirst = false
    var shopQuads: [(category: Category, products: [Product])] = []
    /// The departments this shopper has shown interest in (empty: all).
    var touched: Set<String> = []
    /// Top picks rows: the shopper's departments only, once they have any.
    var topPickCategories: ArraySlice<Category> {
        (touched.isEmpty ? categories : categories.filter { touched.contains($0.id) }).prefix(8)
    }
    /// `rows`, `keepShopping` and `restock` are this shopper's: built from the
    /// whole catalog, or saved by the last session (HomeRowsCache).
    var personal = false

    mutating func setPersonal(_ p: HomePersonal) {
        rows = p.rows; keepShopping = p.keepShopping; restock = p.restock; restockFirst = p.restockFirst && !p.restock.isEmpty
        personal = true
    }
}

/// A pull to refresh's next page, worked out off the main thread
/// (`HomeBuild.refresh`) and put on Home in one assignment.
struct HomeRefresh {
    var page: HomePage
    /// "New since your last visit" for the visit `since`, when there is one.
    var newSince: (since: Date, products: [Product])?
}

/// Home's page, worked out from `HomeInputs` and a catalog store. Nothing
/// here reads the main thread's state: on the main thread it reads the app's
/// store, off it a copy only that job uses (`CatalogStore.detachedCopy`).
enum HomeBuild {
    /// How many cards "Discover more" shows.
    static let discoverLimit = 40

    /// This shopper's rows from the whole catalog. Nothing on the feed that
    /// can't be bought: a sold-out row is a dead end, and "Keep shopping for"
    /// was showing items that had gone out of stock since they were viewed.
    static func personal(_ i: HomeInputs, catalog: CatalogStore) -> HomePersonal {
        let rows = i.personalized ? catalog.forYou(searches: i.searches, viewed: i.viewed, saved: i.saved, hidden: i.hidden,
                                                   purchased: i.purchased, mix: i.mix, memory: i.memory, now: i.now) : []
        let hidden = i.hiddenSet
        let keepShopping = Array(i.viewed.compactMap(catalog.product)
            .filter { $0.available && !hidden.contains($0.id) }.distinctLooking().prefix(12)).rotated(by: i.mix.round * 3)
        // Aisles due by when this shopper usually shops them, then the
        // products bought before that are running out.
        let rhythmic = i.personalized
            ? ShoppingRhythm.products(for: i.dueAisles, catalog: catalog, bought: i.checkouts.reversed().flatMap(\.productIDs),
                                      touched: i.tasteRecent, hidden: hidden)
            : []
        var seen = Set<String>()
        // Most due first at launch; a pull to refresh leads with the next one.
        let restock = Array((rhythmic + Replenishment.due(checkouts: i.checkouts, catalog: catalog, now: i.now))
            .filter { seen.insert($0.id).inserted }.prefix(12)).rotated(by: i.mix.round)
        return HomePersonal(rows: rows, keepShopping: keepShopping, restock: restock, restockFirst: !rhythmic.isEmpty)
    }

    /// The departments this shopper has shown interest in
    /// (`CatalogStore.touchedDepartments(of:)`); empty with personalization off.
    static func touched(_ i: HomeInputs, catalog: CatalogStore) -> Set<String> {
        guard i.personalized else { return [] }
        return catalog.touchedDepartments(viewed: i.viewed, saved: i.saved, purchased: i.purchased, searches: i.searches)
    }

    /// "Top picks" rows for categories this shopper has shown interest in move
    /// up the page; the rest keep their usual order.
    static func orderedCategories(_ rows: [ForYouRow], keepShopping: [Product], affinity: [String: Float] = [:],
                                  catalog: CatalogStore) -> [Category] {
        var weight: [String: Double] = [:]
        for p in rows.flatMap(\.products) + keepShopping { weight[p.category, default: 0] += 1 }
        // Affinity is a cosine (about -0.2 to 0.6 here): scaled so a strong lean
        // counts like a few products of history.
        for (c, a) in affinity { weight[c, default: 0] += Double(a) * 8 }
        return catalog.categories.enumerated().sorted { a, b in
            let wa = weight[a.element.id, default: 0], wb = weight[b.element.id, default: 0]
            return wa != wb ? wa > wb : a.offset < b.offset
        }.map(\.element)
    }

    /// The departments in the order Home shows them: the shopper's own
    /// (`touched`) first, each part in `orderedCategories`' order.
    static func categories(_ rows: [ForYouRow], keepShopping: [Product], affinity: [String: Float], touched: Set<String>,
                           catalog: CatalogStore) -> [Category] {
        let ordered = orderedCategories(rows, keepShopping: keepShopping, affinity: affinity, catalog: catalog)
        return ordered.filter { touched.contains($0.id) } + ordered.filter { !touched.contains($0.id) }
    }

    /// A department's top picks: in stock, kept on Home, not hidden, spread
    /// across brands by this round's mix.
    static func picks(_ c: Category, _ limit: Int, hidden: Set<String>, mix: BrandMix, catalog: CatalogStore) -> [Product] {
        catalog.spread(catalog.homePicks(in: c.id).filter { !hidden.contains($0.id) }, limit: limit, mix: mix)
    }

    /// The deals row: the shopper's departments' only, once they have any.
    static func deals(touched: Set<String>, hidden: Set<String>, mix: BrandMix, catalog: CatalogStore) -> [Product] {
        let theirs = catalog.deals.filter { !hidden.contains($0.id) && (touched.isEmpty || touched.contains($0.category)) }
        return catalog.spread(theirs, limit: 12, mix: mix)
    }

    /// The page's rows every shopper sees, for this order of departments. The
    /// shopper's own rows are set on it after (`HomePage.setPersonal`).
    static func page(categories: [Category], touched: Set<String>, hidden: Set<String>, mix: BrandMix, complete: Bool,
                     catalog: CatalogStore) -> HomePage {
        let deals = catalog.deals.filter { !hidden.contains($0.id) }
        var page = HomePage(complete: complete, categories: categories,
                            deals: Self.deals(touched: touched, hidden: hidden, mix: mix, catalog: catalog),
                            topPicks: Dictionary(categories.prefix(8).map { ($0.id, picks($0, 12, hidden: hidden, mix: mix, catalog: catalog)) },
                                                 uniquingKeysWith: { a, _ in a }),
                            newArrivals: catalog.spread(catalog.newArrivals.filter { !hidden.contains($0.id) }, limit: 4, mix: mix),
                            dealsQuad: catalog.spread(deals, limit: 4, mix: mix),
                            shopQuads: catalog.categories.compactMap { c in
                                let p = picks(c, 4, hidden: hidden, mix: mix, catalog: catalog)
                                return p.count == 4 ? (c, p) : nil
                            })
        page.touched = touched
        return page
    }

    /// Products the brands added since the last visit; brands this shopper
    /// looked at, saved or bought from first. Empty with personalization off
    /// for a shopper who has any of those.
    static func newSince(_ since: Date, _ i: HomeInputs, catalog: CatalogStore) -> [Product] {
        let favored = Set((i.viewed + i.saved + i.purchased).compactMap { catalog.product($0)?.brand })
        guard i.personalized || favored.isEmpty else { return [] }
        return VisitClock.newSince(since, candidates: catalog.newArrivals, favoredBrands: i.personalized ? favored : [],
                                   hidden: i.hiddenSet, mix: i.mix)
    }

    /// The whole page a pull to refresh puts up, as `HomeView.rebuild` builds
    /// it once the whole catalog is in, and "New since your last visit". It
    /// also works out "Discover more" for the new round, which the copy keeps
    /// for the app's store to take (`CatalogStore.adopt`).
    static func refresh(_ i: HomeInputs, affinity: [String: Float], catalog: CatalogStore) -> HomeRefresh {
        let personal = personal(i, catalog: catalog)
        let touched = touched(i, catalog: catalog)
        let categories = categories(personal.rows, keepShopping: personal.keepShopping, affinity: affinity, touched: touched, catalog: catalog)
        var page = page(categories: categories, touched: touched, hidden: i.hiddenSet, mix: i.mix, complete: true, catalog: catalog)
        page.setPersonal(personal)
        _ = catalog.discoverRow(mix: i.mix, hidden: i.hiddenSet, limit: discoverLimit, departments: touched)
        return HomeRefresh(page: page, newSince: i.visitSince.map { ($0, newSince($0, i, catalog: catalog)) })
    }

    /// "Picked for you right now" from the taste's matches (`found`, best
    /// first, already moved along for this round): the first twelve, with
    /// 3-4 slots kept for departments other than the shopper's main one
    /// (owner, 2026-10-10), one tile per product as a shopper sees it.
    static func tasteRow(_ found: [Product], _ i: HomeInputs, catalog: CatalogStore) -> (products: [Product], reserved: Set<String>) {
        let row = Array(found.prefix(12))
        guard row.count >= 4 else { return (row, []) }
        let hidden = i.hiddenSet, purchased = i.purchased
        let lean = catalog.departmentLean(viewed: i.viewed, saved: i.saved, purchased: purchased)
        let mixed = catalog.reservingOtherDepartments(row, pool: found, lean: lean,
                                                      searched: catalog.searchedDepartments(i.searches),
                                                      seeds: (i.saved + i.viewed + purchased).compactMap(catalog.product),
                                                      excluded: hidden.union(purchased), mix: i.mix)
        let products = mixed.products.distinctLooking()
        return (products, mixed.reserved.intersection(products.map(\.id)))
    }
}
