import XCTest
import UIKit
@testable import Marracat

/// The 3D pictures on Browse and Profile (owner, 2026-11-25: "replace with
/// images that are similar to what we use in Crease"). A picture that goes
/// missing, or is asked for by a name with a typo, quietly turns back into a
/// line icon, so the names the screens use are checked here.
final class ArtIconTests: XCTestCase {
    /// Browse's three tiles, then Profile's tiles and rows.
    private let screens = ["new", "deals", "brands",
                           "orders", "lists", "connect",
                           "share", "settings", "appearance", "help", "privacy", "shipping", "restock",
                           "notifications", "taste", "forbrands", "about", "logout", "signin",
                           "cart"]   // the empty cart
    /// Every department the catalog has today, by catalog id.
    private let departments = ["skincare", "makeup", "hair", "bags", "fragrance", "clothing", "jewelry", "accessories",
                               "home", "household", "wellness", "grocery", "baby", "pets", "toys", "sports", "books",
                               "crafts", "office", "tools", "electronics", "shoes", "luggage", "garden", "auto", "music",
                               "party", "alcohol"]

    func testEveryPictureTheScreensAskForIsInTheApp() {
        for name in screens + departments {
            XCTAssertTrue(ArtIcon.has(name), "Art/\(name) is missing: its row would fall back to a line icon")
        }
    }

    func testANameWithNoPictureFallsBackToItsSymbol() {
        XCTAssertFalse(ArtIcon.has("a-department-added-tomorrow"))
        XCTAssertFalse(ArtIcon.has(""), "a row that names no picture keeps its symbol")
    }

    /// All 28 departments are pictured (owner, 2026-11-26: "We are missing
    /// some new icons tho for the categories"); that is the first test. A
    /// department the catalog adds later has no picture until one is made,
    /// so its row must still have a symbol the system can draw.
    @MainActor func testADepartmentWithoutAPictureStillShowsItsSymbol() {
        let listed = CatalogStore(synchronously: true).categories
        XCTAssertGreaterThanOrEqual(listed.count, 20)
        for c in listed {
            XCTAssertTrue(ArtIcon.has(c.id) || UIImage(systemName: c.symbol) != nil, "\(c.name) has no picture and \(c.symbol) isn't an SF Symbol")
        }
        XCTAssertEqual(Set(listed.map(\.id)).subtracting(departments), [], "a new department needs its picture rendered (scripts and colour briefs in ~/Downloads/Marracat Colorful Icons (2026-12-02)/_source)")
    }

    /// The pictures are told apart by colour as well as by shape (owner,
    /// 2026-12-02: "Can our icons have distinct colors like airbnbs icons
    /// have?"). The first set was painted in one tan and sage family: every
    /// picture's main colour was a red or an orange, two of the twelve
    /// slices of the colour wheel. Today's set leads with seven.
    func testThePicturesAreNotAllOneColourFamily() throws {
        var families = Set<Int>()
        for name in screens + departments {
            if let family = Self.mainHue(try XCTUnwrap(UIImage(named: "Art/\(name)"))) { families.insert(family) }
        }
        XCTAssertGreaterThanOrEqual(families.count, 5, "the pictures have gone back to one colour family: \(families.sorted())")
    }

    /// Which twelfth of the colour wheel carries most of a picture's colour,
    /// counting only pixels that are opaque and have a colour to speak of.
    private static func mainHue(_ image: UIImage) -> Int? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = image.cgImage,
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var weight = [CGFloat](repeating: 0, count: 12)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 127 {
            let alpha = CGFloat(pixels[i + 3]) / 255
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
            UIColor(red: CGFloat(pixels[i]) / 255 / alpha, green: CGFloat(pixels[i + 1]) / 255 / alpha,
                    blue: CGFloat(pixels[i + 2]) / 255 / alpha, alpha: 1)
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            if saturation >= 0.25, brightness >= 0.2 { weight[Int(hue * 12) % 12] += saturation * brightness }
        }
        guard let most = weight.max(), most > 0 else { return nil }
        return weight.firstIndex(of: most)
    }

    /// The biggest a picture is drawn is 48 pt (144 px at 3x): 192 px is
    /// plenty, and keeps 48 pictures to about 2 MB of the download.
    func testPicturesAreSizedForAnIconNotAPoster() throws {
        for name in screens + departments {
            let image = try XCTUnwrap(UIImage(named: "Art/\(name)"))
            XCTAssertLessThanOrEqual(max(image.size.width, image.size.height) * image.scale, 192, name)
        }
    }
}
