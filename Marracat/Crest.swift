import SwiftUI
import UIKit

/// The badges' look since 2026-12-06: "Midnight Blazer". The owner asked for
/// the badge sheets to "represent heritage old money", picked #6 of ten
/// previews (navy, a gold crest, gold diamonds, serif type) and asked for it
/// on every badge and every sheet, in light and dark: "Let's go #6. Make
/// sure it has light and dark mode".
///
/// A badge is a navy shield edged in gold with its symbol in gold
/// (`CrestMark`); the marks look the same in both looks, as a crest does.
/// The sheets follow the look: ivory and navy ink in light, navy and ivory
/// ink in dark, gold in both.
enum Crest {
    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// The shield's navy and its gold, the same in both looks.
    static let navy = Color(uiColor: rgb(0x14213D))
    static let brass = Color(uiColor: rgb(0xC8A45C))

    /// A sheet's ground: ivory in light, midnight navy in dark.
    static let canvas = Theme.pair(light: rgb(0xF7F2E8), dark: rgb(0x0F1A2B))
    /// The card the rules sit on.
    static let card = Theme.pair(light: rgb(0xFFFDF8), dark: rgb(0x17253B))
    /// Type: navy on ivory, ivory on navy.
    static let ink = Theme.pair(light: rgb(0x1B2A41), dark: rgb(0xF1EBDD))
    static let soft = Theme.pair(light: rgb(0x545B69), dark: rgb(0xB9B3A4))
    /// Gold as type, rules and diamonds: a deep antique gold in light (the
    /// brass is 2:1 on ivory), the brass itself, a touch brighter, in dark.
    static let gold = Theme.pair(light: rgb(0x7A5A26), dark: rgb(0xD4B26A))
}

/// A badge's mark: a navy shield edged in gold, its symbol in gold, with a
/// small crown over the symbol when `crown` is set (the product page and the
/// sheets). `monogram` draws Marracat's "M" in place of a symbol (Marracat
/// Clean, the house mark). `size` is the shield's height.
struct CrestMark: View {
    var symbol: String? = nil
    var monogram = false
    var crown = false
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            Image(systemName: "shield.fill").resizable().scaledToFit().foregroundStyle(Crest.navy)
            Image(systemName: "shield").resizable().scaledToFit()
                .fontWeight(size >= 40 ? .ultraLight : .regular).foregroundStyle(Crest.brass)
            VStack(spacing: size * 0.02) {
                if crown {
                    Image(systemName: "crown").resizable().scaledToFit()
                        .fontWeight(.light).frame(height: size * 0.13)
                }
                if monogram {
                    CrestMonogram(size: size * (crown ? 0.36 : 0.46))
                } else if let symbol {
                    Image(systemName: symbol).resizable().scaledToFit()
                        .fontWeight(size >= 40 ? .light : .medium)
                        .frame(width: size * (crown ? 0.34 : 0.42), height: size * (crown ? 0.3 : 0.38))
                }
            }
            .foregroundStyle(Crest.brass)
            .offset(y: -size * 0.05)
        }
        .frame(width: size * 0.84, height: size)
        .accessibilityHidden(true)
    }
}

/// Marracat's serif "M", drawn rather than laid out as text: a letter laid
/// out as a fixed-size Text is an element to the accessibility audit (it
/// failed Dynamic Type on the old seals' rim letters, 2026-11-04) even inside
/// a hidden mark. Takes the foreground style it is given.
struct CrestMonogram: View {
    let size: CGFloat

    var body: some View {
        Canvas { ctx, box in
            let m = ctx.resolve(Text(verbatim: "M").font(.system(size: size, weight: .regular, design: .serif)))
            ctx.draw(m, at: CGPoint(x: box.width / 2, y: box.height / 2))
        }
        .frame(width: size * 1.1, height: size * 1.1)
        .accessibilityHidden(true)
    }
}

/// A badge spelled out beside its mark, as a search result lists them.
struct CrestBadgeLabel: View {
    let symbol: String
    var monogram = false
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            CrestMark(symbol: symbol, monogram: monogram, size: 17)
            Text(verbatim: title)
                .brandFont(.caption.serif().weight(.medium)).foregroundStyle(Crest.gold)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

/// What a badge means: every badge's sheet, in the crest look. The big crest,
/// "THE MARRACAT STANDARD", the badge's name and what it is, then its rules
/// on a gold-edged card, each led by a gold diamond, and `footer` beneath.
struct CrestStandardSheet<Footer: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let summary: String
    var symbol: String? = nil
    var monogram = false
    let rules: [(icon: String, title: String, line: String)]
    /// The sheet's and its Done button's accessibility identifiers.
    let sheetID: String
    let doneID: String
    @ViewBuilder var footer: Footer

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        CrestMark(symbol: symbol, monogram: monogram, crown: true, size: 88)
                        Text("THE MARRACAT STANDARD", comment: "Badge standard sheet: the line over the badge's name")
                            .brandFont(.caption2.weight(.medium)).tracking(2.4).foregroundStyle(Crest.gold)
                        Text(verbatim: title).brandFont(.title.serif()).foregroundStyle(Crest.ink)
                            .multilineTextAlignment(.center)
                        Text(verbatim: summary)
                            .brandFont(.subheadline.serif().italic()).foregroundStyle(Crest.soft).multilineTextAlignment(.center)
                    }
                    .padding(.top, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(rules.enumerated()), id: \.offset) { i, rule in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: "diamond.fill")
                                    .font(.system(size: 8)).foregroundStyle(Crest.gold)
                                    .frame(width: 20, height: 22)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: rule.title).brandFont(.headline.serif()).foregroundStyle(Crest.ink)
                                    Text(verbatim: rule.line).brandFont(.subheadline.serif()).foregroundStyle(Crest.soft)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            if i < rules.count - 1 {
                                Rectangle().fill(Crest.gold.opacity(0.35)).frame(height: 0.5).padding(.leading, 34)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Crest.card))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Crest.gold.opacity(0.7), lineWidth: 1))

                    footer
                }
                .padding(20)
            }
            .background(Crest.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(Crest.ink).accessibilityIdentifier(doneID)
                }
            }
        }
        .accessibilityIdentifier(sheetID)
    }
}
