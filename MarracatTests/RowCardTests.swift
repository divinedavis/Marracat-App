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

    // 2026-12-03, owner: "I like option 1". A scene is shown whole on a
    // blurred copy of itself on Home's cards, not cut to fill the well.
    @Test func homeCardsShowAScenesWholePhotoUnlessItAlreadyFits() {
        let well = ProductCard.photoAspect
        #expect(CardPhoto.showsWhole(photo: CGSize(width: 800, height: 1484), well: well), "the owner's bottle, nearly twice as tall as wide")
        #expect(CardPhoto.showsWhole(photo: CGSize(width: 800, height: 533), well: well), "a wide photo")
        #expect(CardPhoto.showsWhole(photo: CGSize(width: 648, height: 976), well: 1), "a book cover in the small square cards")
        // Close to the well's own shape: filling cuts a sliver, whole would
        // leave slivers of blur.
        #expect(!CardPhoto.showsWhole(photo: CGSize(width: 1080, height: 1000), well: well))
        #expect(!CardPhoto.showsWhole(photo: CGSize(width: 1000, height: 1000), well: well))
        // Rows off Home and the small decorative photos still fill.
        #expect(!CardPhoto.showsWhole(photo: CGSize(width: 800, height: 1484), well: nil))
        #expect(!CardPhoto.showsWhole(photo: .zero, well: well))
    }

    @Test func theBlurBehindIsSmallSoftAndFullyOpaque() throws {
        // Black on the left half, white on the right: blurred, the middle is grey.
        let size = CGSize(width: 400, height: 800)
        let split = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 800))
        }
        let soft = try #require(PhotoBackdrop.make(split))
        #expect(max(soft.size.width, soft.size.height) == PhotoBackdrop.side)
        #expect(abs(soft.size.width / soft.size.height - 0.5) < 0.05, "the photo's own shape")
        let cg = try #require(soft.cgImage)
        var px = [UInt8](repeating: 0, count: 4)
        func grey(atX x: Int) -> Int {
            let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: -x, y: -(cg.height / 2), width: cg.width, height: cg.height))
            #expect(px[3] == 255, "no see-through edge at x \(x)")
            return Int(px[0])
        }
        #expect(grey(atX: 0) < 60, "dark side")
        #expect(grey(atX: cg.width - 1) > 195, "light side")
        // A hard edge would be 0 then 255 across the two middle columns.
        for x in [cg.width / 2 - 1, cg.width / 2] {
            let middle = grey(atX: x)
            #expect(middle > 20 && middle < 235, "a soft edge between them, not a hard one: \(middle) at x \(x)")
        }
    }

}
