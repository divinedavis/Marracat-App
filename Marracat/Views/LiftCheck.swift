/// Checks Vision's subject mask against the photo's own pixels before a
/// product is shown lifted off its background (owner, 2026-11-28, on build
/// 204's Home: "these images seem to have weird edits"). Since 2026-12-02
/// the app shows every photo as the brand shot it ("#1 clean") and this
/// judges only the website's cut-outs: scripts/web_cutouts.sh compiles this
/// file into its tool, and the tests stay here (LiftCheckTests). Vision's mask alone
/// tore album and book covers, cut a figure out of a print, bit a corner off a
/// deodorant and kept part of a comb's floor. A lift is shown only when:
///   - the photo is a studio shot: its edge is one plain colour, so there is a
///     background to take away (not a scene, a cover or a print);
///   - the mask kept the product: almost nothing far from that colour was
///     left out (a bite out of the product shows up here);
///   - the cut runs through background: the strip just outside the mask is
///     background colour, not more product (a torn edge shows up here).
/// Anything else keeps the photo whole in its white box. Measured on 200
/// catalog photos on 2026-11-28: every bad lift failed, about 4 in 10 passed.
enum LiftCheck {
    struct Measure: Equatable {
        /// The share of the photo the mask covers.
        var coverage = 0.0
        /// The share of the photo's edge within reach of its median colour.
        var plainBorder = 0.0
        /// Of the pixels clearly not background colour, the share the mask left out.
        var missed = 0.0
        /// Of the pixels just outside the mask, the share clearly not background colour.
        var missedNear = 0.0
    }

    static func accept(_ m: Measure) -> Bool {
        m.coverage >= 0.04 && m.coverage <= 0.9 && m.plainBorder >= 0.9 && m.missed <= 0.10 && m.missedNear <= 0.3
    }

    /// `rgba`: the photo, 4 bytes a pixel, row after row; `mask`: Vision's
    /// mask at the same size, 0...1. Every second pixel each way is plenty.
    static func measure(rgba: [UInt8], mask: [Float], width w: Int, height h: Int) -> Measure {
        guard w > 8, h > 8, rgba.count >= w * h * 4, mask.count >= w * h else { return Measure() }
        func dist(_ i: Int, _ c: (Int, Int, Int)) -> Int {
            let r = Int(rgba[i * 4]) - c.0, g = Int(rgba[i * 4 + 1]) - c.1, b = Int(rgba[i * 4 + 2]) - c.2
            return r * r + g * g + b * b
        }
        let near = 30 * 30, far = 60 * 60
        // The edge: a ring 1/40 of the photo deep.
        let ring = max(2, min(w, h) / 40)
        var rs = [Int](), gs = [Int](), bs = [Int](), edge = [Int]()
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) where x < ring || y < ring || x >= w - ring || y >= h - ring {
                let i = y * w + x
                edge.append(i)
                rs.append(Int(rgba[i * 4])); gs.append(Int(rgba[i * 4 + 1])); bs.append(Int(rgba[i * 4 + 2]))
            }
        }
        func median(_ a: [Int]) -> Int { a.sorted()[a.count / 2] }
        let bg = (median(rs), median(gs), median(bs))
        var out = Measure()
        out.plainBorder = Double(edge.filter { dist($0, bg) < near }.count) / Double(edge.count)

        let reach = max(3, min(w, h) / 100)
        var on = 0, seen = 0, product = 0, left = 0, strip = 0, stripProduct = 0
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let i = y * w + x
                seen += 1
                let kept = mask[i] > 0.5
                let isProduct = dist(i, bg) > far
                if kept { on += 1; continue }
                if isProduct { product += 1; left += 1 }
                if x >= reach, y >= reach, x < w - reach, y < h - reach,
                   mask[i - reach] > 0.5 || mask[i + reach] > 0.5 || mask[i - reach * w] > 0.5 || mask[i + reach * w] > 0.5 {
                    strip += 1
                    if isProduct { stripProduct += 1 }
                }
            }
        }
        // Kept pixels far from the background count towards the product too.
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let i = y * w + x
                if mask[i] > 0.5, dist(i, bg) > far { product += 1 }
            }
        }
        out.coverage = Double(on) / Double(seen)
        out.missed = product == 0 ? 0 : Double(left) / Double(product)
        out.missedNear = strip == 0 ? 0 : Double(stripProduct) / Double(strip)
        return out
    }
}
