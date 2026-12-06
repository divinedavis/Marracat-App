import XCTest
@testable import Marracat

/// Brand suggestions match every typed word in the name, not only the exact
/// typed text, so "skincare koba" still finds KOBA skincare.
final class BrandSuggestionTests: XCTestCase {
    @MainActor func testBrandWordsMatchInAnyOrder() {
        let store = CatalogStore(bundle: Bundle(for: CatalogStore.self), synchronously: true)
        func brands(_ q: String) -> [String] {
            store.suggestions(q).filter { if case .brand = $0.kind { return true }; return false }.map(\.text)
        }
        XCTAssertTrue(brands("koba").contains("KOBA skincare"), "exact prefix still matches")
        XCTAssertTrue(brands("skincare koba").contains("KOBA skincare"), "words in any order")
        XCTAssertTrue(brands("koba skin").contains("KOBA skincare"), "a half-typed last word")
        XCTAssertFalse(brands("koba zzqx").contains("KOBA skincare"), "every word has to match")
        XCTAssertLessThanOrEqual(brands("the co").count, 2, "brand rows stay capped")
    }

    /// Owner, 2026-12-05, typing "fear": "The brand should have priority in
    /// search". Fear of God sat last of ten rows, under the keyboard.
    @MainActor func testABrandTheWordsStartLeadsTheSuggestions() {
        let store = CatalogStore(bundle: Bundle(for: CatalogStore.self), synchronously: true)
        for typed in ["fear", "Fear of", "fearofgod"] {
            let rows = store.suggestions(typed)
            XCTAssertTrue(rows.first?.searchesAll == true, "the typed words still come first: \(typed)")
            XCTAssertEqual(rows.dropFirst().first?.kind, .brand("fear-of-god"), "\(typed): \(rows.map(\.text))")
            // A search row that only repeats the brand's name goes.
            XCTAssertFalse(rows.dropFirst(2).contains { $0.text.lowercased() == "fear of god" }, typed)
        }
        // Not over a department or an aisle the words name, nor a brand that
        // only contains the word: "shampoo" stays the Shampoo aisle.
        for typed in ["shampoo", "skincare"] {
            let second = store.suggestions(typed).dropFirst().first
            if case .brand = second?.kind { XCTFail("\(typed) led with brand \(second!.text)") }
        }
        // Two letters don't put an arbitrary brand on top.
        if case .brand = store.suggestions("fe").dropFirst().first?.kind { XCTFail("two letters led with a brand") }
        XCTAssertFalse(CatalogStore.brandsLead("fe"))
        XCTAssertTrue(CatalogStore.brandsLead(" fea "))
    }
}
