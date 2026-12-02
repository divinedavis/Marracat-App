import Foundation
import Testing
import UIKit
@testable import Marracat

/// Home's cards (owner, 2026-12-02, of ten styles: "#1 clean"): the photo
/// first, as the brand shot it, and VoiceOver hears the deal the card shows.
struct RowCardTests {
    private func product(compareAt: Double? = nil, available: Bool = true) -> Product {
        Product(id: "p", brand: "b", title: "Nesta Earbuds", category: "electronics",
                productType: nil, subs: [], price: 15, compareAt: compareAt, images: [],
                url: "https://b.example/p", available: available, variants: [], tags: [], description: nil,
                publishedAt: nil, bestRank: nil)
    }

    /// A photo `side` points square: `ground` everywhere, a `subject` block
    /// in the middle, and `corners` of the four painted `subject` too.
    private func photo(ground: UIColor, subject: UIColor = .brown, corners: Int = 0, size: CGSize = CGSize(width: 120, height: 120)) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            ground.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            subject.setFill()
            ctx.fill(CGRect(x: size.width * 0.3, y: size.height * 0.3, width: size.width * 0.4, height: size.height * 0.4))
            let spots = [CGPoint.zero, CGPoint(x: size.width * 0.8, y: 0), CGPoint(x: 0, y: size.height * 0.8), CGPoint(x: size.width * 0.8, y: size.height * 0.8)]
            for spot in spots.prefix(corners) {
                ctx.fill(CGRect(x: spot.x, y: spot.y, width: size.width * 0.2, height: size.height * 0.2))
            }
        }
    }

    /// A product shot on white is shown whole; a scene fills the well.
    @Test func aStudioShotIsToldFromAScene() {
        #expect(PhotoGround.isOnWhite(photo(ground: .white)))
        #expect(PhotoGround.isOnWhite(photo(ground: UIColor(white: 0.97, alpha: 1))), "an off-white studio ground")
        #expect(!PhotoGround.isOnWhite(photo(ground: UIColor(red: 0.76, green: 0.66, blue: 0.52, alpha: 1))), "a table, a wall, a model's room")
        #expect(!PhotoGround.isOnWhite(photo(ground: UIColor(white: 0.85, alpha: 1))), "grey is a ground of its own")
    }

    /// One corner may hold a shadow, a prop or the product's edge.
    @Test func oneBusyCornerIsStillAStudioShot() {
        #expect(PhotoGround.isOnWhite(photo(ground: .white, corners: 1)))
        #expect(!PhotoGround.isOnWhite(photo(ground: .white, corners: 2)))
    }

    /// A see-through PNG is drawn over white, as its well is.
    @Test func aCutOutCountsAsWhite() {
        #expect(PhotoGround.isOnWhite(photo(ground: .clear)))
    }

    /// A tall scene keeps its top (a model's face); a wide one its middle.
    @Test func aPortraitSceneIsCroppedFromTheBottom() {
        #expect(PhotoGround.startsAtTop(photo(ground: .gray, size: CGSize(width: 80, height: 120))))
        #expect(!PhotoGround.startsAtTop(photo(ground: .gray, size: CGSize(width: 120, height: 120))))
        #expect(!PhotoGround.startsAtTop(photo(ground: .gray, size: CGSize(width: 160, height: 120))))
    }

    /// A markdown is a tag on the photo only while there is one to take.
    @Test func onlyAProductInStockIsOnSale() {
        #expect(ProductCard.onSale(product(compareAt: 50)))
        #expect(!ProductCard.onSale(product()))
        #expect(!ProductCard.onSale(product(compareAt: 50, available: false)))
    }

    @Test func voiceOverReadsTheDeal() {
        let sale = ProductCard.spoken(product(compareAt: 50), brand: "House of Marley", seal: nil)
        #expect(sale.hasPrefix("Nesta Earbuds, House of Marley, 70 percent off"))
        #expect(sale.contains("regular price"))
        let new = ProductCard.spoken(product(), brand: "House of Marley", seal: "New!")
        #expect(new.contains("New!"))
        #expect(!new.contains("percent off"))
        let gone = ProductCard.spoken(product(compareAt: 50, available: false), brand: nil, seal: nil)
        #expect(gone.hasSuffix("Sold out"))
        #expect(!gone.contains("percent off"), "a sold-out product isn't a deal")
    }
}
