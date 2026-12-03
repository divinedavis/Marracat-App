import XCTest

/// Drives the App Store preview: a paced walk across several departments
/// (body wash, hair, home, jewelry, fragrance), not just clothes, while the simulator
/// is recorded with `simctl io recordVideo`. It also saves stills for the
/// screenshot gallery. Opt-in with TEST_RUNNER_MARRACAT_TOUR=1 so the
/// release suite never pays its minute of sleeps.
final class AppStoreTourUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["MARRACAT_TOUR"] == "1" || env["MARRACAT_CPP_TOUR"] == "1",
                          "App Store tour is opt-in (TEST_RUNNER_MARRACAT_TOUR=1)")
        continueAfterFailure = false
        app = XCUIApplication()
        // Splash kept on purpose: the video opens on the wordmark.
        app.launchArguments = ["-UITEST_RESET", "-CHECKOUT_STUB"]
    }

    func testAppStoreTour() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MARRACAT_TOUR"] == "1", "opt-in")
        // Alerts stubbed so the brand page's bell works signed out. A shopper
        // with some history, who has closed the sign-up card: Home then leads
        // with products and its big "Inspired by your search" cards.
        app.launchArguments += ["-DEAL_ALERTS_STUB", "-SEED_HISTORY", "-\(signUpClosedKey)", "1"]
        app.launch()
        XCTAssertTrue(any("productTile").waitForExistence(timeout: 30), "Home never populated")
        pause(3)
        snap("home")
        mark("swipe0")
        app.swipeUp(velocity: .slow)
        pause(1.5)
        app.swipeDown(velocity: .slow)
        pause(1)

        // Browse: every department at a glance.
        mark("browse")
        tapTab("Browse")
        XCTAssertTrue(app.staticTexts["Shop by category"].waitForExistence(timeout: 5))
        pause(2)
        snap("browse")

        // Hair → an aisle → a product → cart.
        let hair = any("categoryRow.hair")
        XCTAssertTrue(hair.waitForExistence(timeout: 5))
        hair.tap()
        let aisle = app.buttons.matching(identifier: "subcategory").firstMatch
        XCTAssertTrue(aisle.waitForExistence(timeout: 5))
        pause(1.5)
        snap("hair-aisles")
        mark("sub")
        aisle.tap()
        XCTAssertTrue(any("productTile").waitForExistence(timeout: 5))
        pause(2.5)
        snap("hair-grid")

        // The $3,275 pendant is shown, not bagged: in the cart it made the
        // total read $3,383 (owner's listing review, 2026-11-01).
        // Each result is picked by what its title says, not its place: a
        // search for "candle" led with a candle maker's hand wash and one for
        // "parfum" with a perfume-bottle pendant (2026-12-02).
        for (term, name, wants, avoids, bag) in [("body wash", "bodywash", "body wash", [], true),
                                                 ("candle", "home", "candle", ["wash", "holder", "warmer", "soap", "lotion", "candle co"], true),
                                                 ("gold necklace", "jewelry", "gold necklace", ["bracelet", "choker"], false),
                                                 ("parfum", "fragrance", "buttered pound cake", ["sample"], true)] as [(String, String, String, [String], Bool)] {
            mark("\(name)-type")
            search(term)
            pause(2.5)
            snap("\(name)-results")
            var result = self.result(titled: wants, not: avoids)
            // The perfume the listing has shown since November; any other
            // eau de parfum if the list no longer draws it near the top.
            if name == "fragrance", !result.waitForExistence(timeout: 5) {
                result = self.result(titled: "eau de parfum", not: ["necklace", "pendant", "dupe", "sample"])
            }
            XCTAssertTrue(result.waitForExistence(timeout: 5), "no result for \(term)")
            mark("\(name)-res", at: result)
            result.tap()
            let add = any("addToCart")
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            pause(2.5)
            snap("\(name)-detail")
            mark("\(name)-swipe")
            // Scrolled: the bar carries the product's name and the actions
            // sit in one bar of symbols (owner, 2026-11-01).
            app.swipeUp(velocity: .slow)
            pause(2)
            snap("\(name)-detail-scrolled")
            app.swipeDown(velocity: .slow)
            pause(1)
            if bag && add.isEnabled {
                mark("\(name)-add")
                tapClearOfTabBar(add)
            }
            pause(1)
        }
        // Back to the top of the page, where the store card is.
        app.swipeDown(velocity: .fast)
        pause(1)

        // The store card → the brand's page, its bell, and its name centred
        // in the bar once the photo scrolls away (2026-11-01).
        let store = any("visitStore")
        if store.waitForExistence(timeout: 5) {
            mark("visit", at: store)
            store.tap()
            let sale = any("saleAlerts")
            XCTAssertTrue(sale.waitForExistence(timeout: 10), "the store card should open the brand page")
            pause(2.5)
            snap("brand")
            mark("sale", at: sale)
            sale.tap()
            pause(1)
            snap("brand-sale-alert")
            pause(1.5)
            app.swipeUp(velocity: .slow)
            pause(2)
            snap("brand-scrolled")
        }

        mark("cart")
        tapTab("Cart")
        XCTAssertTrue(any("cartCheckout").waitForExistence(timeout: 5))
        pause(2.5)
        snap("cart")
    }

    /// Stills for the custom product pages (owner, 2026-10-11): beauty, gifts,
    /// and deals with price and sale alerts. Opt-in with
    /// TEST_RUNNER_MARRACAT_CPP_TOUR=1 (it replaces the TOUR switch for this
    /// test) and TEST_RUNNER_MARRACAT_SHOT_DIR.
    func testCustomPageTour() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MARRACAT_CPP_TOUR"] == "1", "opt-in")
        app.launchArguments = ["-UITEST_RESET", "-SKIP_SPLASH", "-CHECKOUT_STUB", "-DEAL_ALERTS_STUB"]
        app.launch()
        XCTAssertTrue(any("productTile").waitForExistence(timeout: 30), "Home never populated")
        pause(4)
        snap("cpp-home")

        // Deals: the department chip, a deal, Track price, the brand's sale alerts.
        app.buttons["Deals"].firstMatch.tap()
        XCTAssertTrue(any("productTile").waitForExistence(timeout: 10))
        pause(3)
        snap("cpp-deals")
        app.buttons.matching(identifier: "productTile").element(boundBy: 0).tap()
        let track = any("trackPrice")
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        pause(2.5)
        snap("cpp-deal-detail")
        // The action chips sit below the fold (testTrackPricePromptAndAlertButtons).
        app.swipeUp()
        pause(1)
        track.tap()
        pause(1.2)
        snap("cpp-deal-tracked")
        let store = any("visitStore")
        if store.waitForExistence(timeout: 5) {
            store.tap()
            let sale = any("saleAlerts")
            if sale.waitForExistence(timeout: 10) {
                sale.tap()
                pause(2)
                snap("cpp-brand-sale-alerts")
            }
        }
        tapTab("You")
        let row = any("priceAlertsRow")
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        _ = any("priceAlert").waitForExistence(timeout: 5)
        pause(1.5)
        snap("cpp-price-alerts")

        // Skincare: the department's aisles and one aisle.
        tapTab("Browse")
        let skin = any("categoryRow.skincare")
        XCTAssertTrue(skin.waitForExistence(timeout: 5))
        skin.tap()
        let aisle = app.buttons.matching(identifier: "subcategory").firstMatch
        XCTAssertTrue(aisle.waitForExistence(timeout: 5))
        pause(2)
        snap("cpp-skincare-aisles")
        aisle.tap()
        XCTAssertTrue(any("productTile").waitForExistence(timeout: 5))
        pause(2.5)
        snap("cpp-skincare-grid")

        for (term, name, pick) in [("body butter", "bodybutter", 0), ("shampoo", "shampoo", 0), ("gold necklace", "necklace", 2),
                                   ("candle", "candle", 0), ("gift set", "giftset", 0)] {
            search(term)
            pause(2.5)
            snap("cpp-\(name)-results")
            let result = app.descendants(matching: .any).matching(identifier: "resultTitle").element(boundBy: pick)
            guard result.waitForExistence(timeout: 5) else { continue }
            result.tap()
            let add = any("addToCart")
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            pause(2.5)
            snap("cpp-\(name)-detail")
            if add.isEnabled { add.tap() }
            pause(1)
        }
        tapTab("Cart")
        _ = any("cartCheckout").waitForExistence(timeout: 5)
        pause(2.5)
        snap("cpp-cart")
    }

    private func search(_ term: String) {
        tapTab("Home")
        tapTab("Home")   // second tap pops to the top of Home
        let field = app.storeSearchField()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let input = any("searchInput")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        for ch in term { input.typeText(String(ch)); usleep(90_000) }   // visible typing
        input.typeText("\n")
        XCTAssertTrue(any("resultsHeader").waitForExistence(timeout: 5))
    }

    private func pause(_ seconds: Double) { usleep(useconds_t(seconds * 1_000_000)) }

    private func any(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func tapTab(_ name: String) {
        let tab = app.buttons["tab.\(name.lowercased())"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "\(name) tab missing")
        tab.tap()
    }

    /// SignUpBanner.closedKey: any time above zero means the card was closed.
    private let signUpClosedKey = "signUpBanner.closedAt"

    /// The first result whose title has `wants` in it and none of `avoids`.
    private func result(titled wants: String, not avoids: [String]) -> XCUIElement {
        var format = "identifier == 'resultTitle' AND label CONTAINS[c] %@"
        for _ in avoids { format += " AND NOT (label CONTAINS[c] %@)" }
        return app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: [wants] + avoids)).firstMatch
    }

    /// Add to Cart can sit under the floating tab bar, where a tap lands on
    /// a tab instead (2026-12-02: the tour went Home and never reached the
    /// store's page). Scroll it clear first, as MarracatUITests does.
    private func tapClearOfTabBar(_ e: XCUIElement) {
        let bar = app.buttons["tab.home"]
        for _ in 0..<4 where bar.exists && e.frame.maxY > bar.frame.minY - 4 {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        }
        e.tap()
    }

    /// When the tour asked for each step, as "name<TAB>seconds since 1970" lines
    /// (and, for a tap, where on the screen in points)
    /// in events.tsv beside the stills: make_preview.py lines the simulator
    /// recording up with them to place its captions and tap dots.
    private func mark(_ name: String, at element: XCUIElement? = nil) {
        guard let dir = ProcessInfo.processInfo.environment["MARRACAT_SHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("events.tsv")
        let spot = element.map { "\t\($0.frame.midX)\t\($0.frame.midY)" } ?? ""
        let line = "\(name)\t\(Date().timeIntervalSince1970)\(spot)\n"
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + line).write(to: url, atomically: true, encoding: .utf8)
    }

    private func snap(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["MARRACAT_SHOT_DIR"] else { return }
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}
