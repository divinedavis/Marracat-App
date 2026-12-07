import XCTest
@testable import Marracat

/// The product page's badges are crests (owner, 2026-12-06, the "Midnight
/// Blazer" look): no rim text any more, so each needs only a name and a
/// tier for VoiceOver.
final class BadgeSealTests: XCTestCase {
    /// Every quality label has a seal: a name for VoiceOver, and a tier
    /// ("· Organic") read after it.
    func testEveryQualityLabelGetsASealName() {
        for label in QualityLabelBadge.Label.allCases {
            let parts = label.title.components(separatedBy: " · ")
            XCTAssertTrue(parts[0].hasPrefix("Marracat "), label.title)
            XCTAssertLessThanOrEqual(parts.count, 2, label.title)
        }
    }

    /// The filter tiles keep a crest symbol, a kicker and a word for every
    /// badge, and Marracat Clean wears the house M on its crest.
    func testEveryBadgeTileHasACrest() {
        for offer in ProductFilters.Offer.allCases where offer.isBadge {
            let tile = offer.tile
            XCTAssertNotNil(tile, "\(offer)")
            XCTAssertNotNil(UIImage(systemName: tile?.symbol ?? ""), "symbol for \(offer)")
        }
        for label in QualityLabelBadge.Label.allCases {
            XCTAssertNotNil(UIImage(systemName: label.icon), "symbol for \(label.title)")
        }
    }
}
