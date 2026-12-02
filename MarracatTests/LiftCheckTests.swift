import XCTest
import UIKit
@testable import Marracat

/// A product is cut out of its photo only when the cut is clean (`LiftCheck`).
/// The app no longer cuts photos out (Home's cards show them as shot since
/// 2026-12-02); the website's nightly cut-outs are judged by the same check
/// (scripts/web_cutouts.sh compiles LiftCheck.swift in).
final class LiftCheckTests: XCTestCase {
    /// A 200 x 200 photo: `paint` colours each pixel, `kept` is Vision's mask.
    private func measure(paint: (Int, Int) -> (UInt8, UInt8, UInt8), kept: (Int, Int) -> Bool) -> LiftCheck.Measure {
        let w = 200, h = 200
        var rgba = [UInt8](repeating: 255, count: w * h * 4), mask = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let c = paint(x, y), i = y * w + x
                rgba[i * 4] = c.0; rgba[i * 4 + 1] = c.1; rgba[i * 4 + 2] = c.2
                mask[i] = kept(x, y) ? 1 : 0
            }
        }
        return LiftCheck.measure(rgba: rgba, mask: mask, width: w, height: h)
    }
    private let white: (UInt8, UInt8, UInt8) = (255, 255, 255)
    private let blue: (UInt8, UInt8, UInt8) = (30, 50, 180)
    private func inProduct(_ x: Int, _ y: Int) -> Bool { (60..<140).contains(x) && (40..<160).contains(y) }

    func testAProductOnPlainWhiteWithAWholeMaskLifts() {
        let m = measure(paint: { inProduct($0, $1) ? self.blue : self.white }, kept: inProduct)
        XCTAssertEqual(m.plainBorder, 1, accuracy: 0.01)
        XCTAssertEqual(m.missed, 0, accuracy: 0.01)
        XCTAssertTrue(LiftCheck.accept(m), "\(m)")
    }

    /// Build 204's deodorant: Vision left a corner of the product out.
    func testABiteOutOfTheProductKeepsTheBox() {
        let m = measure(paint: { inProduct($0, $1) ? self.blue : self.white },
                        kept: { inProduct($0, $1) && !($0 >= 100 && $1 < 80) })
        XCTAssertGreaterThan(m.missed, 0.1)
        XCTAssertFalse(LiftCheck.accept(m), "\(m)")
    }

    /// Album and book covers, prints, scenes: no plain background to take
    /// away, so Vision cuts a figure out of the picture or tears its edge.
    func testAPhotoWithNoPlainEdgeKeepsTheBox() {
        let m = measure(paint: { x, y in (x / 10 + y / 10) % 2 == 0 ? (200, 40, 40) : (20, 120, 60) }, kept: inProduct)
        XCTAssertLessThan(m.plainBorder, 0.9)
        XCTAssertFalse(LiftCheck.accept(m), "\(m)")
    }

    /// A cut through the product, not round it: just outside the mask is
    /// more product (a torn edge).
    func testACutThroughTheProductKeepsTheBox() {
        let big = { (x: Int, y: Int) in (20..<180).contains(x) && (20..<180).contains(y) }
        let m = measure(paint: { big($0, $1) ? self.blue : self.white }, kept: { big($0, $1) && $1 < 150 })
        XCTAssertGreaterThan(m.missedNear, 0.3)
        XCTAssertFalse(LiftCheck.accept(m), "\(m)")
    }

    func testOnlyAClearSubjectIsLifted() {
        let clean = LiftCheck.Measure(coverage: 0.3, plainBorder: 1, missed: 0, missedNear: 0)
        XCTAssertTrue(LiftCheck.accept(clean))
        XCTAssertFalse(LiftCheck.accept(.init(coverage: 0.02, plainBorder: 1)), "a speck isn't the product")
        XCTAssertFalse(LiftCheck.accept(.init(coverage: 0.97, plainBorder: 1)), "nothing taken away")
        XCTAssertFalse(LiftCheck.accept(.init(coverage: 0.3, plainBorder: 0.67)), "the comb's floor ran to the photo's edge")
        XCTAssertFalse(LiftCheck.accept(.init(coverage: 0.3, plainBorder: 1, missed: 0.163)), "the deodorant's bite")
        XCTAssertFalse(LiftCheck.accept(.init(coverage: 0.3, plainBorder: 1, missedNear: 0.45)), "a torn edge")
    }
}
