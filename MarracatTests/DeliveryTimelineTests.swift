import XCTest
@testable import Marracat

/// The delivery timeline on Order details: an order's brand emails and the
/// carrier's word, in order, with what's still to come after them.
final class DeliveryTimelineTests: XCTestCase {
    private let placed = Date(timeIntervalSince1970: 1_796_000_000)
    private func at(_ hours: Double) -> Date { placed.addingTimeInterval(hours * 3600) }
    private func event(_ id: Int, _ hours: Double, _ kind: String, order: String? = nil, tracking: String? = nil,
                       step: String? = nil, said: String? = nil, updated: Double? = nil, est: String? = nil) -> RelayEvent {
        RelayEvent(id: id, received: at(hours).timeIntervalSince1970 * 1000, kind: kind, brandName: "Epara Skincare",
                   brandDomain: "eparaskincare.com", orderName: order, carrier: tracking == nil ? nil : "USPS",
                   trackingNumber: tracking, trackingStatus: nil, trackingStep: step, trackingDetail: said,
                   estDelivery: est, trackingUpdated: updated.map { at($0).timeIntervalSince1970 * 1000 })
    }
    private func trip(_ events: [RelayEvent]) -> DeliveryTimeline.Trip {
        DeliveryTimeline.trip(placed: placed, events: events, brand: "Epara Skincare", carrierName: OrderDetailView.carrierName)
    }

    func testAJustPlacedOrderIsNowWithEveryStepStillToCome() {
        let t = trip([])
        XCTAssertEqual(t.moments.map(\.title), ["Ordered", "Shipped", "Out for delivery", "Delivered"])
        XCTAssertEqual(t.current, 0)
        XCTAssertEqual(t.moments.map(\.expected), [false, true, true, true])
        XCTAssertTrue(t.moments.dropFirst().allSatisfy { $0.date == nil }, "no delivery day yet, so no dates to come")
        XCTAssertEqual(t.moments[1].detail, "Epara Skincare emails when it ships")
    }

    func testEmailsInOrderThenTheExpectedDayFromTheCarrier() throws {
        let t = trip([event(2, 30, "shipped", order: "#1042", tracking: "9400111899223197428490", est: "2026-12-11"),
                      event(1, 1, "confirmation", order: "#1042")])
        XCTAssertEqual(t.moments.map(\.title), ["Ordered", "Confirmed", "Shipped", "Out for delivery", "Delivered"])
        XCTAssertEqual(t.current, 2, "the latest thing that happened is the shipment")
        XCTAssertEqual(t.moments[0].detail, "Epara Skincare · order #1042")
        XCTAssertEqual(t.moments[2].detail, "USPS · tracking …8490")
        let day = try XCTUnwrap(DeliveryTimeline.day("2026-12-11"))
        XCTAssertTrue(Calendar.current.isDate(try XCTUnwrap(t.moments[4].date), inSameDayAs: day), "delivered is expected on the carrier's day")
        XCTAssertEqual(t.moments.map(\.id), Array(0..<5), "ids are positions, so the list can scroll to one")
    }

    func testANewerCarrierScanIsTheLatestStep() {
        let t = trip([event(1, 30, "shipped", tracking: "1Z999", step: "shipped", said: "Arrived at facility, Secaucus NJ", updated: 50)])
        XCTAssertEqual(t.moments.map(\.title), ["Ordered", "Shipped", "On its way", "Out for delivery", "Delivered"])
        XCTAssertEqual(t.current, 2)
        XCTAssertEqual(t.moments[2].detail, "USPS · Arrived at facility, Secaucus NJ")
    }

    func testTheCarrierSayingDeliveredEndsTheTripWithNothingToCome() {
        let t = trip([event(1, 30, "shipped", tracking: "1Z999", step: "delivered", said: "Left at front door", updated: 70)])
        XCTAssertEqual(t.moments.map(\.title), ["Ordered", "Shipped", "Delivered"])
        XCTAssertEqual(t.current, 2)
        XCTAssertFalse(t.moments.contains(where: \.expected))
        XCTAssertEqual(t.moments[2].detail, "USPS · Left at front door")
    }

    func testAProblemIsTheLatestStepAndNothingIsPromisedAfterIt() {
        let t = trip([event(1, 30, "shipped", tracking: "1Z999", step: "problem", said: "Returned to sender", updated: 90)])
        XCTAssertEqual(t.moments.last?.title, "Delivery problem")
        XCTAssertEqual(t.moments.last?.symbol, DeliveryTimeline.problemSymbol)
        XCTAssertEqual(t.current, t.moments.count - 1)
        XCTAssertFalse(t.moments.contains(where: \.expected))
    }

    func testVoiceOverSaysWhichStepIsTheLatest() {
        let t = trip([event(1, 30, "shipped", tracking: "1Z999")])
        XCTAssertTrue(DeliveryTimelineCard.spoken(t.moments[t.current], current: t.current).hasPrefix("Latest: Shipped"))
        XCTAssertTrue(DeliveryTimelineCard.spoken(t.moments[t.current + 1], current: t.current).hasPrefix("Out for delivery, not yet"))
    }
}
