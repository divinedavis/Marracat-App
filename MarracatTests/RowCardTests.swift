import Foundation
import Testing
@testable import Marracat

/// Home's cards (owner, 2026-11-28: "All our rows should look like this"):
/// the event's colours while one runs, charcoal otherwise, and VoiceOver
/// hears the deal the card shows.
struct RowCardTests {
    private func day(_ month: Int, _ day: Int) -> Date {
        Calendar.holidays.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
    }

    private func product(compareAt: Double? = nil, available: Bool = true) -> Product {
        Product(id: "p", brand: "b", title: "Nesta Earbuds", category: "electronics",
                productType: nil, subs: [], price: 15, compareAt: compareAt, images: [],
                url: "https://b.example/p", available: available, variants: [], tags: [], description: nil,
                publishedAt: nil, bestRank: nil)
    }

    @Test func cardsWearTheEventRunning() throws {
        let blackFriday = try #require(HolidayCalendar.holidays.first { $0.id == "black-friday" })
        #expect(ProductCard.colors(on: day(11, 28)) == blackFriday.eventColors)
        let cyber = try #require(HolidayCalendar.holidays.first { $0.id == "cyber-monday" })
        #expect(ProductCard.colors(on: day(11, 30)) == cyber.eventColors)
    }

    @Test func cardsAreCharcoalWhenNoEventRuns() {
        let quiet = (1...28).map { day(3, $0) }.first { HolidayCalendar.events(on: $0).isEmpty }
        #expect(quiet != nil, "some day in March runs no event")
        if let quiet { #expect(ProductCard.colors(on: quiet) == ProductCard.everyday) }
    }

    /// White type keeps 4.5:1 on charcoal as on any event's colours.
    @Test func charcoalNeedsOnlyTheLightestShade() {
        #expect(Holiday.shade(over: ProductCard.everyday) <= 0.3)
    }

    /// Home's cards keep 5:1 for white type, a margin over the 4.5 the event
    /// tiles keep: at 4.5 Xcode's audit measured "Deals for you" on Black
    /// Friday's gold just under it (2026-11-28).
    @Test func cardsDarkenPastTheBareMinimum() {
        let gold = ["#D4AF37", "#0A0A0A"]
        #expect(Holiday.shade(over: gold, ratio: dealCardContrast) > Holiday.shade(over: gold))
        for h in HolidayCalendar.holidays where h.event != nil {
            #expect(Holiday.shade(over: h.eventColors, ratio: dealCardContrast) >= Holiday.shade(over: h.eventColors), "\(h.id)")
            #expect(Holiday.shade(over: h.eventColors, ratio: dealCardContrast) <= 0.6, "\(h.id) would need more than the darkest shade")
        }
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

/// Vision runs on two photos at a time however many cards ask.
struct LiftGateTests {
    actor Count {
        var now = 0, most = 0, done = 0
        func start() { now += 1; most = max(most, now) }
        func end() { now -= 1; done += 1 }
    }

    @Test func atMostTwoAtOnceAndEveryoneGetsATurn() async {
        let gate = LiftGate(limit: 2), count = Count()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await gate.enter()
                    await count.start()
                    try? await Task.sleep(for: .milliseconds(20))
                    await count.end()
                    await gate.leave()
                }
            }
        }
        #expect(await count.most <= 2)
        #expect(await count.done == 8)
        #expect(await gate.inside == 0)
    }
}
