import SwiftUI
import Testing
import UIKit
@testable import Marracat

/// Every product card is the same height, whatever it carries (owner,
/// 2026-11-16: "I still see too much space between the price and the bottom
/// border of a row"). A sale tag, badge icons or a second currency line made
/// some cards taller, and a sideways row reserves its tallest card, so every
/// other card in the row had a blank band under its price. Badges sit on the
/// photo, a sale and another currency share the price's own line.
@MainActor
struct TileHeightTests {
    private func product(_ id: String, compareAt: Double? = nil, currency: String? = nil, clean: Bool? = nil, available: Bool = true) -> Product {
        var p = Product(id: id, brand: "b", title: "A product name long enough to wrap onto two lines", category: "hair",
                        productType: nil, subs: [], price: 20, compareAt: compareAt, images: [],
                        url: "https://b.example/\(id)", available: available, variants: [], tags: [], description: nil,
                        publishedAt: nil, bestRank: nil)
        p.currency = currency
        p.clean = clean
        return p
    }

    private var cards: [Product] {
        [product("plain"), product("sale", compareAt: 40), product("euro", currency: "EUR"),
         product("clean", clean: true), product("all", compareAt: 40, currency: "EUR", clean: true),
         product("gone", compareAt: 40, available: false),
         product("long", compareAt: 1_234_567.89)]
    }

    private func store(_ cards: [Product]) -> CatalogStore {
        CatalogStore(catalog: Catalog(generatedAt: "2026-11-16T00:00:00Z", categories: [], subcategories: [],
                                      brands: [], products: cards))
    }

    private func size(_ view: some View, width: CGFloat) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    /// The tile in a sideways row anywhere but Home.
    @Test func aSaleABadgeAndAnotherCurrencyAddNoHeightToATile() {
        let cards = Array(cards.prefix(5)), store = store(cards), side = ProductRow.tileWidth
        func height(_ p: Product) -> CGFloat {
            size(ProductTile(product: p, imageSide: side).frame(width: side).environment(store), width: side).height
        }
        let plain = height(cards[0])
        #expect(plain > side)
        for card in cards.dropFirst() {
            #expect(abs(height(card) - plain) < 0.5, "\(card.id) is a different height")
        }
    }

    /// The card in Home's rows (owner, 2026-12-02: "#1 clean"): as wide as
    /// its row gives it, the photo over the price and its lines, and one
    /// height for all, a sale, a sticker, another currency or sold out
    /// included.
    @Test func everyRowCardIsOneSize() {
        let cards = cards, store = store(cards), width = ProductCard.width(in: 402)
        func measured(_ p: Product, seal: String? = nil) -> CGSize {
            size(ProductCard(product: p, seal: seal).frame(width: width).environment(store), width: 402)
        }
        let plain = measured(cards[0])
        let photo = width / ProductCard.photoAspect
        #expect(plain.width == width)
        #expect(plain.height > photo + 100, "the photo edge to edge, then the price, two lines of name and the brand")
        #expect(plain.height < photo + 170, "and nothing else: no button, no second price line")
        #expect(plain.height < width * 1.8, "one card fits a phone's screen with its row title")
        for card in cards.dropFirst() {
            let s = measured(card)
            #expect(abs(s.height - plain.height) < 0.5, "\(card.id) is a different height")
            #expect(s.width == width, "\(card.id) is a different width")
        }
        #expect(abs(measured(cards[0], seal: "New!").height - plain.height) < 0.5, "a sticker sits on the photo")
    }

    /// Discover more's small cards (owner, 2026-11-28): two to a row, one
    /// height for all, whatever the product carries.
    @Test func everyCompactCardIsOneSize() {
        let cards = cards, store = store(cards), width: CGFloat = 185
        func height(_ p: Product) -> CGFloat {
            size(ProductCard(product: p, compact: true).frame(width: width).environment(store), width: width).height
        }
        let plain = height(cards[0])
        #expect(plain > width, "a square photo over the price and its lines")
        #expect(plain < width * 1.9)
        #expect(plain < size(ProductCard(product: cards[0]).frame(width: 322).environment(store), width: 322).height, "smaller than a row's card")
        for card in cards.dropFirst() {
            #expect(abs(height(card) - plain) < 0.5, "\(card.id) is a different height")
        }
    }

    /// A four-photo card is one height whether its products carry "% off"
    /// tags or not: the tags sit on the photos.
    @Test func aQuadCardsTagsAddNoHeight() {
        let plain = Array(cards.prefix(1)) + [product("a"), product("b"), product("c")]
        let sale = [product("s1", compareAt: 40), product("s2", compareAt: 40), product("s3", compareAt: 40), product("s4", compareAt: 40)]
        func height(_ ps: [Product]) -> CGFloat { size(QuadCard(title: "Deals for you", products: ps, route: .deals), width: 190).height }
        #expect(abs(height(plain) - height(sale)) < 0.5)
    }

    /// A style card is the size its row's placeholder holds for it.
    @Test func aStyleCardIsTheSizeItsPlaceholderHolds() throws {
        let style = try #require(ShopStyle.all.first)
        let s = size(StyleDealCard(style: style, products: Array(cards.prefix(3))), width: 400)
        #expect(s.width == StyleDealCard.width)
        #expect(s.height == StyleDealCard.height)
    }

    /// A card takes four fifths of its row, so the next one shows at the
    /// edge, and stops growing where an iPad's column would make it a poster.
    @Test func aCardIsFourFifthsOfItsRow() {
        #expect(ProductCard.width(in: 402) == 322)   // iPhone 17 Pro
        #expect(ProductCard.width(in: 375) == 300)   // iPhone SE
        #expect(ProductCard.width(in: 440) == 352)   // iPhone 17 Pro Max
        #expect(ProductCard.width(in: 506) == 360)   // half an iPad
        #expect(ProductCard.width(in: 1024) == 360)
    }
}
