import XCTest
import UIKit
@testable import Marracat

/// Home's cards show the product lifted onto the event's colours, not in a
/// white box (owner, 2026-11-28), and only when the lift is clean (`LiftCheck`).
final class LiftedProductImageTests: XCTestCase {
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

    /// Lifts kept by build 204 and before were made without the check: they
    /// go once, so every photo is judged again.
    func testLiftsKeptBeforeTheCheckAreThrownAway() throws {
        let old = SubjectLift.caches.appendingPathComponent("LiftedPhotos", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: old.appendingPathComponent("bad.png").path, contents: Data([1]))
        SubjectLift.dropOldLifts()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertNotEqual(SubjectLift.folder, old)
    }

    func testEachPhotoKeepsItsOwnFile() {
        let a = SubjectLift.file(for: URL(string: "https://cdn.shopify.com/a.png?width=800")!)
        let b = SubjectLift.file(for: URL(string: "https://cdn.shopify.com/b.png?width=800")!)
        XCTAssertEqual(a, SubjectLift.file(for: URL(string: "https://cdn.shopify.com/a.png?width=800")!), "the same photo finds its lift again")
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.pathExtension, "png")
        XCTAssertEqual(a.deletingLastPathComponent().lastPathComponent, "LiftedPhotos-2")
    }

    /// A photo that won't lift is remembered even before any lift has made
    /// the folder: the marker used to be lost, and Vision ran again on every
    /// launch.
    func testAnUnliftablePhotoIsRememberedWithNoFolderYet() throws {
        try? FileManager.default.removeItem(at: SubjectLift.folder)
        let none = SubjectLift.file(for: URL(string: "https://cdn.shopify.com/never-lifts.png?width=800")!).appendingPathExtension("none")
        SubjectLift.markUnliftable(none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: none.path))
        try FileManager.default.removeItem(at: none)
    }

    /// A product shot on white: the lift is the product alone, cropped to it.
    /// Vision's subject model doesn't run in every simulator; there the tile
    /// keeps the white box, and this test has nothing to check.
    func testAProductOnWhiteIsCutOutAndCropped() throws {
        let size = CGSize(width: 600, height: 600)
        let photo = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; return f }()).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.1, green: 0.2, blue: 0.7, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 180, y: 120, width: 240, height: 360), cornerRadius: 40).fill()
        }
        guard let cut = SubjectLift.cutOut(try XCTUnwrap(photo.cgImage)) else {
            throw XCTSkip("Vision found no subject here (the simulator may not run the model)")
        }
        XCTAssertLessThan(cut.width, 600, "cropped to the product")
        XCTAssertLessThan(cut.height, 600)
        XCTAssertNotEqual(cut.alphaInfo, .none, "the background is clear")
    }
}
