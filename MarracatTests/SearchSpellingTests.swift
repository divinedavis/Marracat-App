import XCTest
@testable import Marracat

/// Search fixes from a month of real searches (owner, 2026-12-01): "men hats"
/// led with a "Ban Hate" tee, "make up" found 138 products where "makeup"
/// found 7,547, and "tetera" was shown as a search for "era" (New Era caps).
/// The website does the same (web/tests/search-parity.test.js), and
/// scripts/search_parity.sh compares the two over the whole catalog.
final class SearchSpellingTests: XCTestCase {
    func testAPluralIsSOrEsAfterSXChAndSh() {
        for (text, word) in [("two hats", "hat"), ("gift boxes", "box"), ("maxi dresses", "dress"), ("watches", "watch"),
                             ("hair brushes", "brush"), ("tote", "tote")] {
            XCTAssertTrue(CatalogStore.matchesWord(text, word), "\(word) in \(text)")
        }
        for (text, word) in [("ban hate tee", "hat"), ("he hates it", "hat"), ("skin care", "car"), ("cute top", "cut"),
                             ("pine candle", "pin"), ("red wine", "win"), ("toe ring", "to")] {
            XCTAssertFalse(CatalogStore.matchesWord(text, word), "\(word) is not in \(text)")
        }
        // Still the start of a word, which search scores lower.
        XCTAssertTrue(CatalogStore.startsWord("ban hate tee", "hat"))
    }

    func testAPhraseIsSaidWithASpaceAHyphenOrAnyOneMark() {
        let said = { (phrase: String, text: String) in CatalogStore.matchesPhrase(SearchWords.fold(text), phrase) }
        XCTAssertTrue(said("t shirt", "Blue T-Shirt Dress"))
        XCTAssertTrue(said("t shirt", "Blue T Shirts"))
        XCTAssertTrue(said("leave in", "Leave-In Conditioner"))
        XCTAssertTrue(said("vitamin d", "Vitamin D3 Drops"))
        XCTAssertTrue(said("glass box", "Two Glass Boxes"))
        XCTAssertTrue(said("dress", "Dresses"), "one word is that word")
        XCTAssertFalse(said("t shirt", "Blue Tshirt"))
        XCTAssertFalse(said("t shirt", "Art Shirt"))
        XCTAssertFalse(said("bag charm", "Bag - Charm"), "one mark, not three")
        XCTAssertFalse(said("vitamin d", "Vitamin Dark"))
        XCTAssertFalse(said("key chain", "Monkey Chain"))
        XCTAssertFalse(said("key chain", "Key Chainmail"))
        XCTAssertFalse(said("key chain", "Key"))
    }

    func testOtherSpellingsJoinNeighboursAndOpenListedWords() {
        XCTAssertEqual(SearchWords.spellings(["key", "chain"]), [[.joined("keychain")]])
        XCTAssertEqual(SearchWords.spellings(["pink", "tshirts"]),
                       [[.joined("pinktshirts")], [.word("pink"), .phrase("t shirt")]])
        XCTAssertEqual(SearchWords.spellings(["a", "b"]), [], "too short to be a word")
        XCTAssertEqual(SearchWords.spellings(["dress"]), [])
        let many = "a b c d e f g h i".split(separator: " ").map { String($0) + String($0) }
        XCTAssertEqual(SearchWords.spellings(many).count, SearchWords.maxSpellings, "bounded")

        let wordings = SearchWords.wordings(tokens: ["key", "chains"], said: ["key", "chains"])
        XCTAssertEqual(wordings.map(\.phrase), ["key chain", "keychain"])
        XCTAssertEqual(wordings[1].terms, [SearchWords.Term(token: nil, text: "keychain", weight: 2, isPhrase: false, key: "keychain")])
        let opened = SearchWords.wordings(tokens: ["tshirt"], said: ["tshirt"])
        XCTAssertEqual(opened.map(\.phrase), ["", ""], "one typed word earns no phrase bonus")
        XCTAssertEqual(opened[1].terms, [SearchWords.Term(token: nil, text: "t shirt", weight: 1, isPhrase: true, key: "shirt")])
    }

    /// The best score over a search's spellings, as runSearch takes it.
    private func score(_ query: String, _ title: String) -> Int? {
        let said = SearchWords.tokens(query)
        let alternates = Dictionary(said.compactMap { t -> (String, [String])? in
            let alts = SearchWords.alternates(SearchWords.singular(t), beside: said.count > 1)
            return alts.isEmpty ? nil : (t, alts)
        }, uniquingKeysWith: { a, _ in a })
        return SearchWords.wordings(tokens: said, said: said).compactMap {
            CatalogStore.wordingScore($0, title: SearchWords.fold(title), brandName: "", categoryName: "", rest: "",
                                      alternates: alternates, comesIn: { _ in false })
        }.max()
    }

    func testTwoWordsOrOneFindBothSpellingsRankedAlike() {
        // Three spellings of one thing score the same; the words apart score less.
        XCTAssertEqual(score("key chain", "Knurly Key Chain"), 18)
        XCTAssertEqual(score("key chain", "Daisy Keychain"), 18)
        XCTAssertEqual(score("key chain", "Leather Key-Chain"), 18)
        XCTAssertEqual(score("key chain", "Key Lime Chain Necklace"), 8)
        XCTAssertEqual(score("tshirt", "Logo Tshirt"), 4)
        XCTAssertEqual(score("tshirt", "Classic T-Shirt"), 4)
        XCTAssertEqual(score("tshirts", "Plain T Shirt"), 4)
        XCTAssertNil(score("tshirt", "Art Shirt"))
        XCTAssertEqual(score("make up", "Makeup Bag"), 18)
        XCTAssertEqual(score("makeup", "Make Up Sponge"), 4)
        // Typed as one word, only the phrase is that thing: never the words apart.
        XCTAssertNil(score("makeup", "Make It Up Journal"))
        XCTAssertNil(score("necklace", "Lace V-Neck Top"))
        XCTAssertEqual(score("vneck", "Lace V-Neck Top"), 4)
    }

    func testAHatIsNotHateAndAPurseIsAHandbag() {
        XCTAssertEqual(score("hats", "Unisex Trucker Hat"), 4)
        XCTAssertEqual(score("hats", "Ban Hate Unisex Tee"), 1, "a word the search starts")
        XCTAssertEqual(score("purse", "Evening Clutch Purse"), 4)
        XCTAssertEqual(score("purse", "Studded Handbag"), 3, "another word for it scores below the word typed")
        XCTAssertEqual(score("purses", "Beaded Hand Bag"), 3)
        XCTAssertEqual(score("handbag", "Evening Clutch Purse"), 3)
        XCTAssertEqual(score("handbag", "Beaded Hand Bag"), 4)
        XCTAssertNil(score("purse", "Tote"))
    }

    func testAWordSplitInTwoStaysOneEntry() {
        let vocab = ["tet": 2, "era": 3, "pink": 2]
        let uses = { (w: String) in vocab[w] ?? 0 }
        XCTAssertEqual(SearchWords.respellWords("tetera pink", uses: uses, vocab: { [] }) ?? [], ["tet era", "pink"])
        XCTAssertEqual(SearchWords.respell("tetera pink", uses: uses, vocab: { [] }), "tet era pink")
        XCTAssertNil(SearchWords.respellWords("pink", uses: uses, vocab: { [] }))
    }

    /// "tetera" split into "tet era"; nothing holds both, and the pieces are
    /// not words the shopper typed, so the search is never cut down to "era".
    /// With a real word beside it, the split word goes whole.
    /// 2026-12-10: the catalog gained a "TETRA VELVET SWEATSHIRT", so
    /// "tetera" may now be respelled to that whole word, which is fine; what
    /// must never come back is a piece of it.
    func testANoMatchSearchIsNeverCutDownToAPieceOfAWord() {
        let catalog = CatalogStore(synchronously: true)
        catalog.buildSearchIndexNow()
        let pieces: Set<String> = ["tet", "era", "tet era"]
        if let alone = catalog.relaxedSearch("tetera")?.query {
            XCTAssertFalse(pieces.contains(alone), "cut down to \(alone)")
        }
        let paired = catalog.relaxedSearch("tetera pink")?.query ?? ""
        XCTAssertTrue(paired.hasSuffix("pink"), paired)
        XCTAssertFalse(paired.split(separator: " ").contains { pieces.contains(String($0)) }, "cut down to \(paired)")
        XCTAssertFalse(catalog.search("make up").isEmpty)
        XCTAssertGreaterThan(catalog.search("make up").count, 1000, "the joined spelling counts")
    }
}
